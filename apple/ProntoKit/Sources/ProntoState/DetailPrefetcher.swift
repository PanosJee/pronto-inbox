import Foundation
import ProntoClient
import ProntoModels
import os

actor DetailPrefetcher {
    private struct Batch {
        let client: ProntoClient
        var ids: ArraySlice<String>
    }

    private let store: OfflineSnapshotStore
    private var batches: [String: Batch] = [:]
    private var order: [String] = []
    private var attemptedAt: [String: [String: ContinuousClock.Instant]] = [:]
    private var worker: Task<Void, Never>?
    private var activeHost: String?
    private let logger = Logger(subsystem: "app.pronto.client", category: "prefetch")

    init(store: OfflineSnapshotStore) { self.store = store }

    static func candidates(_ feed: Feed, limit: Int) -> [String] {
        var seen = Set<String>()
        var ids: [String] = []
        func add(_ tasks: [TaskSummary], limit: Int) {
            for task in tasks {
                guard ids.count < limit else { break }
                guard task.hostId == feed.hostId else { continue }
                if seen.insert(task.id).inserted { ids.append(task.id) }
            }
        }
        add(feed.lanes.waiting, limit: limit)
        add(feed.lanes.running, limit: limit)
        let review = feed.lanes.review.filter { $0.lane == .review }.sorted {
            ($0.turnEndedAt ?? .distantPast) > ($1.turnEndedAt ?? .distantPast)
        }
        add(review, limit: min(ids.count + 8, limit))
        return ids
    }

    func schedule(_ feed: Feed, client: ProntoClient) {
        let now = ContinuousClock.now
        let ids = Self.candidates(feed, limit: store.tasksPerHost)
        let eligible = Set(ids)
        attemptedAt[feed.hostId] = attemptedAt[feed.hostId]?.filter {
            eligible.contains($0.key) && $0.value.duration(to: now) < .seconds(60)
        }
        let queued = ids.filter { attemptedAt[feed.hostId]?[$0] == nil }
        let alreadyQueued = batches[feed.hostId] != nil
        if queued.isEmpty {
            batches[feed.hostId] = nil
            order.removeAll { $0 == feed.hostId }
        } else {
            batches[feed.hostId] = Batch(client: client, ids: queued[...])
            if !alreadyQueued { order.append(feed.hostId) }
        }
        startWorkerIfNeeded()
    }

    func suspend(hostId: String) {
        batches[hostId] = nil
        order.removeAll { $0 == hostId }
        if activeHost == hostId { worker?.cancel() }
    }

    func forget(hostId: String) {
        suspend(hostId: hostId)
        attemptedAt[hostId] = nil
    }

    private func startWorkerIfNeeded() {
        if worker == nil, !order.isEmpty { worker = Task { await drain() } }
    }

    private func drain() async {
        while !Task.isCancelled, !order.isEmpty {
            let hostId = order.removeFirst()
            guard var batch = batches[hostId], let taskId = batch.ids.popFirst() else { continue }
            batches[hostId] = batch.ids.isEmpty ? nil : batch
            if !batch.ids.isEmpty { order.append(hostId) }
            attemptedAt[hostId, default: [:]][taskId] = .now
            activeHost = hostId
            do {
                let requestedAt = Date.now
                var detail = try await batch.client.taskDetail(taskId: taskId, summary: TaskDetailSummaryMode.none)
                try Task.checkCancellation()
                guard detail.hostId == hostId, detail.id == taskId else { throw SnapshotStoreError.mismatchedIdentity }
                if detail.sessionSummary?.status != .ready,
                   let existing = try? await store.loadTask(hostId: hostId, taskId: taskId),
                   let savedSummary = existing.detail.sessionSummary,
                   savedSummary.status == .ready,
                   let savedFingerprint = savedSummary.fingerprint,
                   savedFingerprint == OnDeviceSessionSummarizer.computeFingerprint(for: detail) {
                    detail.sessionSummary = savedSummary
                }
                try await store.saveTask(CachedTaskDetail(syncedAt: requestedAt, detail: detail))
            } catch {
                if Task.isCancelled { attemptedAt[hostId]?[taskId] = nil }
                else { logger.debug("Detail prefetch failed; retained the prior snapshot") }
            }
            activeHost = nil
            try? await Task.sleep(for: .milliseconds(250))
        }
        worker = nil
        startWorkerIfNeeded()
    }
}
