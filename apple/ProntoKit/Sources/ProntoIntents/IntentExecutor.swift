import Foundation
import ProntoClient
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import os

public enum IntentActionError: LocalizedError, Equatable, Sendable {
    case noHost
    case unreachable(host: String)
    case mismatchedHost
    case readOnlyTask
    case answersRequired
    case alreadyResolved
    case rejected(status: Int)
    case invalidResponse

    public var errorDescription: String? {
        switch self {
        case .noHost: "Host not configured — open Pronto and connect to a bridge first."
        case .unreachable(let host): "Host unreachable — check Tailscale or wake \(host)"
        case .mismatchedHost: "Host identity changed — check its bridge URL in Pronto. No action was sent."
        case .readOnlyTask: "This subtask is read-only. Open its parent task in Pronto."
        case .answersRequired: "This permission requires answers. Open the task in Pronto."
        case .alreadyResolved: "This permission has already been resolved."
        case .rejected(401), .rejected(403): "The bridge denied access — check your tailnet permissions."
        case .rejected(404): "The bridge could not find this task or permission. Refresh it in Pronto."
        case .rejected(let status): "The bridge rejected the action (HTTP \(status)). Refresh the task in Pronto."
        case .invalidResponse: "Could not confirm the action. Refresh the task in Pronto before trying again."
        }
    }
}

/// Shared by AppIntents and foreground UI. The cached snapshot routes the request but is
/// never authority for a mutation: a live v1 host identity check must pass before any POST.
public struct IntentExecutor: Sendable {
    private let store: OfflineSnapshotStore
    private let reachability: ReachabilityMonitor?
    private let session: URLSession?
    private let timeout: Duration
    private let logger = Logger(subsystem: "app.pronto.client", category: "intents")

    public init(store: OfflineSnapshotStore, reachability: ReachabilityMonitor? = nil,
                session: URLSession? = nil, timeout: Duration = .seconds(6)) {
        self.store = store
        self.reachability = reachability
        self.session = session
        self.timeout = timeout
    }

    public func respond(hostId: String, taskId: String, permissionId: String,
                        response: PermissionResponse) async throws {
        let host = try await configuredHost(hostId)
        do {
            guard response.agentId == taskId else { throw IntentActionError.invalidResponse }
            try await guardMutation(host: host, taskId: taskId, permissionId: permissionId, response: response)
            let client = makeClient(host)
            try await withinDeadline(host: host.hostname) {
                try await self.verifyIdentity(host, client: client)
                _ = try await client.respond(permissionId: permissionId, response: response)
            }
        } catch {
            try Task.checkCancellation()
            let failure = Self.presentation(of: error, host: host.hostname)
            if failure == .alreadyResolved { await resolve(hostId: hostId, taskId: taskId, permissionId: permissionId) }
            await record(failure, hostId: hostId, taskId: taskId)
            throw failure
        }
        await resolve(hostId: hostId, taskId: taskId, permissionId: permissionId)
        await clearFeedback(hostId: hostId, taskId: taskId)
    }

    public func action(hostId: String, taskId: String, action: TaskAction) async throws {
        let host = try await configuredHost(hostId)
        let client = makeClient(host)
        let deadline = ContinuousClock.now.advanced(by: timeout)
        do {
            try await guardMutation(host: host, taskId: taskId)
            try await withinDeadline(host: host.hostname, deadline: deadline) {
                try await self.verifyIdentity(host, client: client)
                _ = try await client.action(taskId: taskId, action: action)
            }
        } catch {
            try Task.checkCancellation()
            let failure = Self.presentation(of: error, host: host.hostname)
            await record(failure, hostId: hostId, taskId: taskId)
            throw failure
        }
        // A failed refresh must not turn an acknowledged POST into a failed mutation.
        if let feed = try? await withinDeadline(host: host.hostname, deadline: deadline, { try await client.feed() }),
           feed.hostId == hostId {
            do { try await store.mergeFleet(feed: feed) }
            catch { logger.error("Action was accepted, but the refreshed feed could not be cached") }
        }
        await clearFeedback(hostId: hostId, taskId: taskId)
    }

    public func refreshFleet(hostId: String? = nil) async throws {
        let hosts: [Host]
        if let hostId { hosts = [try await configuredHost(hostId)] }
        else { hosts = try await loadFleetSnapshot()?.hosts ?? [] }
        guard let first = hosts.first else { throw IntentActionError.noHost }
        let deadline = ContinuousClock.now.advanced(by: timeout)
        let refreshed = await withTaskGroup(of: Bool.self) { group in
            var queue = hosts.makeIterator()
            func submit(_ host: Host) { group.addTask { await self.refresh(host, deadline: deadline) } }
            for _ in 0..<4 {
                guard let host = queue.next() else { break }
                submit(host)
            }
            var any = false
            for await success in group {
                any = any || success
                if ContinuousClock.now < deadline, let host = queue.next() { submit(host) }
            }
            return any
        }
        try Task.checkCancellation()
        guard !refreshed else { return }
        if let feedback = try await store.loadIntentFeedback(hostId: first.hostId) {
            throw RefreshFailure(message: feedback.message)
        }
        throw IntentActionError.unreachable(host: first.hostname)
    }

    private func refresh(_ host: Host, deadline: ContinuousClock.Instant) async -> Bool {
        do {
            let client = makeClient(host)
            let feed = try await withinDeadline(host: host.hostname, deadline: deadline) { try await client.feed() }
            guard feed.hostId == host.hostId else { throw IntentActionError.mismatchedHost }
            let merged = try await store.mergeFleet(feed: feed)
            mirrorKeychainSnapshot(snapshot: merged)
            await clearFeedback(hostId: host.hostId, taskId: nil)
            return true
        } catch {
            if !Task.isCancelled { await record(Self.presentation(of: error, host: host.hostname), hostId: host.hostId, taskId: nil) }
            return false
        }
    }

    private func loadFleetSnapshot() async throws -> CachedFleetSnapshot? {
        if let local = try await store.loadFleet(), !local.hosts.isEmpty {
            return local
        }
        #if os(iOS)
        if store.location == .applicationSupport,
           case .loaded(let shared) = WidgetKeychainSnapshotStore.load() {
            return shared.snapshot
        }
        #endif
        return try await store.loadFleet()
    }

    private func configuredHost(_ hostId: String) async throws -> Host {
        guard let host = try await loadFleetSnapshot()?.hosts.first(where: { $0.hostId == hostId }) else {
            throw IntentActionError.noHost
        }
        return host
    }

    private func guardMutation(host: Host, taskId: String, permissionId: String? = nil,
                               response: PermissionResponse? = nil) async throws {
        if let status = await reachability?.status(for: host.hostId).status,
           status == .offline || status == .tailscaleOff {
            throw IntentActionError.unreachable(host: host.hostname)
        }
        let feed = try await loadFleetSnapshot()?.feeds.first(where: { $0.hostId == host.hostId })
        let summary = feed.flatMap { feed in
            [feed.lanes.waiting, feed.lanes.running, feed.lanes.review, feed.lanes.done]
                .lazy.compactMap { $0.first(where: { $0.id == taskId }) }.first
        }
        if summary?.isSubagentReadOnly == true { throw IntentActionError.readOnlyTask }
        if let permissionId, let response, response.behavior == .allow, response.answers?.isEmpty != false,
           feed?.pendingPermissions.contains(where: { $0.id == permissionId && $0.agentId == taskId && $0.kind == .question }) == true {
            throw IntentActionError.answersRequired
        }
    }

    private func verifyIdentity(_ host: Host, client: ProntoClient) async throws {
        let health = try await client.health()
        guard health.hostId == host.hostId else { throw IntentActionError.mismatchedHost }
        try Task.checkCancellation()
    }

    private func makeClient(_ host: Host) -> ProntoClient {
        if let session { return ProntoClient(baseURL: host.baseUrl, session: session) }
        return ProntoClient(baseURL: host.baseUrl)
    }

    private func withinDeadline<T: Sendable>(host: String, deadline: ContinuousClock.Instant? = nil,
                                             _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        let until = deadline ?? ContinuousClock.now.advanced(by: timeout)
        guard ContinuousClock.now < until else { throw IntentActionError.unreachable(host: host) }
        return try await withThrowingTaskGroup(of: T.self) { group in
            group.addTask(operation: operation)
            group.addTask {
                try await Task.sleep(until: until, clock: .continuous)
                throw IntentActionError.unreachable(host: host)
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw CancellationError() }
            return result
        }
    }

    private func resolve(hostId: String, taskId: String, permissionId: String) async {
        do { try await store.resolvePermission(hostId: hostId, taskId: taskId, permissionId: permissionId) }
        catch { logger.error("Permission resolved on the bridge, but cache reconciliation failed") }
        #if os(iOS)
        if store.location == .applicationSupport,
           case .loaded(let shared) = WidgetKeychainSnapshotStore.load() {
            var updated = shared.snapshot
            if let index = updated.feeds.firstIndex(where: { $0.hostId == hostId }) {
                var feed = updated.feeds[index]
                feed.pendingPermissions.removeAll { $0.id == permissionId && $0.agentId == taskId }
                updated.feeds[index] = feed
            }
            WidgetKeychainSnapshotStore.save(WidgetSharedSnapshot(
                snapshot: updated, reachability: shared.reachability, intentFeedback: shared.intentFeedback
            ))
        }
        #endif
    }

    private func record(_ failure: IntentActionError, hostId: String, taskId: String?) async {
        do { try await store.saveIntentFeedback(hostId: hostId, taskId: taskId, message: failure.localizedDescription) }
        catch { logger.error("Could not persist intent feedback") }
        #if os(iOS)
        if store.location == .applicationSupport,
           case .loaded(let shared) = WidgetKeychainSnapshotStore.load() {
            var feedback = shared.intentFeedback
            feedback[hostId] = OfflineSnapshotStore.IntentFeedback(
                taskId: taskId, message: failure.localizedDescription, recordedAt: .now
            )
            WidgetKeychainSnapshotStore.save(WidgetSharedSnapshot(
                snapshot: shared.snapshot, reachability: shared.reachability, intentFeedback: feedback
            ))
        }
        #endif
    }

    private func clearFeedback(hostId: String, taskId: String?) async {
        do { try await store.clearIntentFeedback(hostId: hostId, taskId: taskId) }
        catch { logger.error("Could not clear previous intent feedback") }
        #if os(iOS)
        if store.location == .applicationSupport,
           case .loaded(let shared) = WidgetKeychainSnapshotStore.load(),
           shared.intentFeedback[hostId]?.taskId == taskId {
            var feedback = shared.intentFeedback
            feedback.removeValue(forKey: hostId)
            WidgetKeychainSnapshotStore.save(WidgetSharedSnapshot(
                snapshot: shared.snapshot, reachability: shared.reachability, intentFeedback: feedback
            ))
        }
        #endif
    }

    private func mirrorKeychainSnapshot(snapshot: CachedFleetSnapshot) {
        #if os(iOS)
        guard store.location == .applicationSupport else { return }
        if case .loaded(let shared) = WidgetKeychainSnapshotStore.load() {
            var merged = shared.snapshot
            for feed in snapshot.feeds {
                if let index = merged.feeds.firstIndex(where: { $0.hostId == feed.hostId }) {
                    if merged.feeds[index].generatedAt <= feed.generatedAt { merged.feeds[index] = feed }
                } else {
                    merged.feeds.append(feed)
                }
            }
            merged.savedAt = max(merged.savedAt, snapshot.savedAt)
            WidgetKeychainSnapshotStore.save(WidgetSharedSnapshot(
                snapshot: merged, reachability: shared.reachability, intentFeedback: shared.intentFeedback
            ))
        }
        #endif
    }

    private static func presentation(of error: any Error, host: String) -> IntentActionError {
        if let error = error as? IntentActionError { return error }
        if let error = error as? ProntoClientError {
            switch error {
            case .hostUnreachable, .tailscaleUnavailable: return .unreachable(host: host)
            case .permissionAlreadyResolved: return .alreadyResolved
            case .httpError(let status, _): return .rejected(status: status)
            default: break
            }
        }
        return .invalidResponse
    }
}

private struct RefreshFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
