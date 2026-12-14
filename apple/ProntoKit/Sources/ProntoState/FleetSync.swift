import Foundation
import ProntoClient
import ProntoModels
import struct ProntoModels.Host
import os

public enum FleetSyncError: Error, LocalizedError, Equatable, Sendable {
    case unavailable(host: String)
    case mismatchedHost

    public var errorDescription: String? {
        switch self {
        case .unavailable(let host): "Host unreachable — check Tailscale or wake \(host)"
        case .mismatchedHost: "The bridge returned a different host identity. Check the host URL in Pronto."
        }
    }
}

public struct TaskDetailSnapshot: Equatable, Sendable {
    public enum Source: Sendable { case live, offline }
    public let detail: TaskDetail
    public let syncedAt: Date
    public let source: Source

    public var isOffline: Bool { source == .offline }
}

/// Start one structured `run(host:)` task per discovered host. Cancelling it stops the stream and retries.
public actor FleetSync {
    public nonisolated let store: OfflineSnapshotStore
    public nonisolated let reachability: ReachabilityMonitor
    private let session: URLSession?
    private let prefetcher: DetailPrefetcher
    private let summarizer: OnDeviceSessionSummarizer
    private var running: Set<String> = []
    private let logger = Logger(subsystem: "app.pronto.client", category: "fleet")

    public init(store: OfflineSnapshotStore, reachability: ReachabilityMonitor = ReachabilityMonitor(),
                session: URLSession? = nil, summarizer: OnDeviceSessionSummarizer = OnDeviceSessionSummarizer()) {
        self.store = store
        self.reachability = reachability
        self.session = session
        self.summarizer = summarizer
        prefetcher = DetailPrefetcher(store: store)
    }

    /// Discover from a direct bridge URL and save the seed's current feed. Retain prior offline hosts.
    @discardableResult
    public func refresh(seed: URL, prefetch: Bool = true) async throws -> CachedFleetSnapshot {
        let client = makeClient(seed)
        async let discovered = client.hosts()
        async let currentFeed = client.feed()
        let hosts = try await discovered
        let hostId = hosts.selfHost.hostId
        let routes = [hosts.selfHost.withBaseURL(seed)] + hosts.discoveredHosts.filter { $0.hostId != hostId }
        let feed: Feed
        do {
            feed = try await currentFeed
        } catch {
            try Task.checkCancellation()
            guard Self.isPaseoStarting(error) else { throw error }
            // Paseo 0.19 can respond to discovery before the plugin has its SDK
            // context. Pair the verified bridge but preserve any earlier feed.
            await reachability.record(.offline, hostId: hostId)
            return try await store.mergeDiscoveredFleet(hosts: routes, verifiedSeedId: hostId)
        }
        guard hostId == feed.hostId else { throw FleetSyncError.mismatchedHost }
        let snapshot = try await store.mergeDiscoveredFleet(hosts: routes, feed: feed, verifiedSeedId: hostId)
        if prefetch { await prefetcher.schedule(feed, client: client) }
        return snapshot
    }

    public func run(host: Host) async {
        let hostId = host.hostId
        guard running.insert(hostId).inserted else { return }
        await reachability.start()
        let client = makeClient(host.baseUrl, hostId: hostId)
        var backoff = ReconnectBackoff()
        var heartbeatWindowStart = ContinuousClock.now
        while !Task.isCancelled {
            if await reachability.mayConnect() {
                do {
                    let feed = try await client.feed()
                    guard feed.hostId == hostId else { throw FleetSyncError.mismatchedHost }
                    try Task.checkCancellation()
                    await persist(feed: feed, client: client)
                    let offline = await reachability.status(for: hostId).status == .offline
                    await reachability.record(.connected, hostId: hostId, seenAt: .now)
                    let liveness = StreamLiveness(startedAt: offline ? .now : heartbeatWindowStart)
                    await monitor(client: client, host: host, initialFeed: feed, liveness: liveness)
                    if let seen = await liveness.lastHeartbeat {
                        heartbeatWindowStart = seen
                        backoff.reset()
                    }
                } catch {
                    await reachability.record(.offline, hostId: hostId)
                }
            } else {
                await reachability.record(.offline, hostId: hostId)
            }
            await prefetcher.suspend(hostId: hostId)
            do {
                let retry = ContinuousClock.now.advanced(by: backoff.next())
                // A stream that repeatedly closes must not reset the host's silence deadline.
                if await reachability.status(for: hostId).status == .reconnecting {
                    let deadline = heartbeatWindowStart.advanced(by: HeartbeatWatchdog.offlineAfter)
                    if deadline <= retry {
                        try await Task.sleep(until: deadline, clock: .continuous)
                        await reachability.record(.offline, hostId: hostId)
                    }
                }
                try await Task.sleep(until: retry, clock: .continuous)
            } catch { break }
        }
        await prefetcher.forget(hostId: hostId)
        await reachability.record(.offline, hostId: hostId)
        running.remove(hostId)
    }

    public func taskDetail(host: Host, taskId: String, summary: TaskDetailSummaryMode? = TaskDetailSummaryMode.none) async throws -> TaskDetailSnapshot {
        let status = await reachability.status(for: host.hostId).status
        if status != .offline && status != .tailscaleOff {
            var detail: TaskDetail
            let requestedAt = Date.now
            do {
                detail = try await makeClient(host.baseUrl, hostId: host.hostId).taskDetail(taskId: taskId, summary: summary)
                guard detail.hostId == host.hostId, detail.id == taskId else { throw FleetSyncError.mismatchedHost }
            } catch {
                try Task.checkCancellation()
                if Self.isPaseoStarting(error) {
                    await reachability.record(.offline, hostId: host.hostId)
                    return try await offlineDetail(host: host, taskId: taskId)
                }
                guard let clientError = error as? ProntoClientError else { throw error }
                switch clientError {
                case .hostUnreachable, .tailscaleUnavailable:
                    return try await offlineDetail(host: host, taskId: taskId)
                default: throw error
                }
            }
            if detail.sessionSummary?.status != .ready,
               let existing = try? await store.loadTask(hostId: host.hostId, taskId: taskId),
               let savedSummary = existing.detail.sessionSummary,
               savedSummary.status == .ready,
               let savedFingerprint = savedSummary.fingerprint,
               savedFingerprint == OnDeviceSessionSummarizer.computeFingerprint(for: detail) {
                detail.sessionSummary = savedSummary
            }
            let cached = CachedTaskDetail(syncedAt: requestedAt, detail: detail)
            try await store.saveTask(cached)
            return TaskDetailSnapshot(detail: detail, syncedAt: cached.syncedAt, source: .live)
        }
        return try await offlineDetail(host: host, taskId: taskId)
    }

    public func refreshTaskSummary(host: Host, taskId: String, force: Bool = false) async throws -> TaskDetailSnapshot {
        let status = await reachability.status(for: host.hostId).status
        var detail: TaskDetail
        let syncedAt: Date
        let source: TaskDetailSnapshot.Source
        if let existing = try await store.loadTask(hostId: host.hostId, taskId: taskId) {
            detail = existing.detail
            syncedAt = existing.syncedAt
            source = (status != .offline && status != .tailscaleOff) ? .live : .offline
        } else if status != .offline && status != .tailscaleOff {
            let client = makeClient(host.baseUrl, hostId: host.hostId)
            detail = try await client.taskDetail(taskId: taskId, summary: TaskDetailSummaryMode.none)
            syncedAt = Date.now
            source = .live
        } else {
            throw FleetSyncError.unavailable(host: host.hostname)
        }
        guard detail.hostId == host.hostId, detail.id == taskId else { throw FleetSyncError.mismatchedHost }
        let summary = await summarizer.summarize(detail, force: force)
        try Task.checkCancellation()
        detail.sessionSummary = summary
        let cached = CachedTaskDetail(syncedAt: syncedAt, detail: detail)
        try await store.saveTask(cached)
        return TaskDetailSnapshot(detail: detail, syncedAt: cached.syncedAt, source: source)
    }

    private static func isPaseoStarting(_ error: any Error) -> Bool {
        guard case let .httpError(status, body) = error as? ProntoClientError, status == 503 else { return false }
        return (try? ProntoJSON.decoder().decode(APIError.self, from: body))?.error == "paseo_unavailable"
    }

    private func offlineDetail(host: Host, taskId: String) async throws -> TaskDetailSnapshot {
        guard let cached = try await store.loadTask(hostId: host.hostId, taskId: taskId) else {
            throw FleetSyncError.unavailable(host: host.hostname)
        }
        return TaskDetailSnapshot(detail: cached.detail, syncedAt: cached.syncedAt, source: .offline)
    }

    private func monitor(client: ProntoClient, host: Host, initialFeed: Feed, liveness: StreamLiveness) async {
        let hostId = host.hostId
        await withTaskGroup(of: Void.self) { group in
            group.addTask {
                do {
                    var feed = initialFeed
                    var refreshedAfterOpen = false
                    for try await event in client.events() {
                        try Task.checkCancellation()
                        if case let .hostChanged(changed) = event.payload {
                            // A host_changed payload identifies the subject, not the stream owner.
                            await self.persist(discoveredHost: changed)
                            continue
                        }
                        guard event.hostId == hostId else { throw FleetSyncError.mismatchedHost }
                        switch event.payload {
                        case .heartbeat:
                            await liveness.receive()
                            await self.reachability.record(.connected, hostId: hostId, seenAt: .now)
                            if !refreshedAfterOpen {
                                refreshedAfterOpen = true
                                // Close the gap between the initial GET and SSE subscription.
                                if let latest = try? await client.feed(), latest.hostId == hostId,
                                   latest.generatedAt >= feed.generatedAt, !Task.isCancelled {
                                    feed = latest
                                    await self.persist(feed: feed, client: client)
                                }
                            }
                            await self.prefetcher.schedule(feed, client: client)
                        case .feedPatch(let replacement):
                            guard replacement.generatedAt >= feed.generatedAt else { continue }
                            feed = replacement
                            refreshedAfterOpen = true
                            await self.persist(feed: feed, client: client)
                            await liveness.receive()
                            await self.reachability.record(.connected, hostId: hostId, seenAt: .now)
                        case .permissionResolved(let resolution):
                            do {
                                try await self.store.resolvePermission(hostId: hostId, taskId: resolution.agentId,
                                                                       permissionId: resolution.permissionId)
                            } catch { self.logger.error("Failed to persist a permission resolution") }
                            await liveness.receive()
                            await self.reachability.record(.connected, hostId: hostId, seenAt: .now)
                        default: break // The replacement feed is the source of truth for lane membership.
                        }
                    }
                } catch {
                    if !Task.isCancelled { self.logger.debug("Bridge event stream ended with an error") }
                }
                if !Task.isCancelled {
                    await self.reachability.streamInterrupted(hostId: hostId)
                }
            }
            group.addTask {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(1)) }
                    catch { return }
                    guard await self.reachability.mayConnect() else { break }
                    let (decision, sequence) = await liveness.check()
                    switch decision {
                    case .wait: continue
                    case .probe:
                        await self.reachability.streamInterrupted(hostId: hostId)
                        await self.prefetcher.suspend(hostId: hostId)
                        if let health = try? await client.health(), health.hostId == hostId { continue }
                        // A heartbeat arriving during the probe is better evidence than a failed probe.
                        if await liveness.sequence != sequence { continue }
                    case .disconnect: break
                    }
                    break
                }
                if !Task.isCancelled { await self.reachability.record(.offline, hostId: hostId) }
            }
            await group.next()
            group.cancelAll()
        }
    }

    private func persist(feed: Feed, client: ProntoClient) async {
        do { try await store.mergeFleet(feed: feed) }
        catch { logger.error("Failed to persist a bridge feed; retained the prior snapshot") }
        await prefetcher.schedule(feed, client: client)
    }

    private func persist(discoveredHost host: Host) async {
        do { try await store.mergeDiscoveredFleet(hosts: [host]) }
        catch { logger.error("Failed to persist a host change; retained the prior snapshot") }
    }

    private func makeClient(_ url: URL, hostId: String? = nil) -> ProntoClient {
        if let session { return ProntoClient(baseURL: url, hostId: hostId, session: session) }
        return ProntoClient(baseURL: url, hostId: hostId)
    }
}

private actor StreamLiveness {
    private var watchdog: HeartbeatWatchdog
    private(set) var lastHeartbeat: ContinuousClock.Instant?
    private(set) var sequence = 0

    init(startedAt: ContinuousClock.Instant) {
        watchdog = HeartbeatWatchdog(startedAt: startedAt)
    }

    func receive() {
        sequence += 1
        let now = ContinuousClock.now
        lastHeartbeat = now
        watchdog.receive(at: now)
    }

    func check() -> (HeartbeatWatchdog.Decision, Int) { (watchdog.check(at: .now), sequence) }
}

extension Host {
    func withBaseURL(_ url: URL) -> Host {
        Host(hostId: hostId, hostname: hostname, dnsName: dnsName, baseUrl: url,
             online: online, bridgeReachable: bridgeReachable, lastSeenAt: lastSeenAt, paseoVersion: paseoVersion,
             waitingCount: waitingCount, runningCount: runningCount, reviewCount: reviewCount)
    }
}
