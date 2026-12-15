import Foundation
import Observation
import ProntoClient
import ProntoIntents
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import WidgetKit
import os

/// Persisted identity and verified bridge route of the user-selected seed host.
/// Push device registrations are strictly scoped to this host so APNs / Live Activity
/// tokens are never broadcast to self-advertising discovery peers.
public struct VerifiedSeedHost: Codable, Equatable, Sendable {
    public let hostId: String
    public let baseURL: URL
    public let verifiedAt: Date

    public init(hostId: String, baseURL: URL, verifiedAt: Date = .now) {
        self.hostId = hostId
        self.baseURL = baseURL
        self.verifiedAt = verifiedAt
    }
}

/// Standalone, main-actor app service container owning the single `OfflineSnapshotStore`,
/// single `FleetSync`, per-host `run(host:)` tasks, reachability observations, verified seed
/// host persistence, and deep-link route state.
///
/// Downstream feature modules (T6 Live Activity observers, T7 macOS MenuBar, T8 Onboarding/Hosts,
/// T9 DuoLayout/Feed, T10 TaskDetail) consume this via `@Environment(ProntoAppServices.self)`
/// without needing to modify `ProntoApp.swift`.
@MainActor
@Observable
public final class ProntoAppServices {
    public nonisolated let store: OfflineSnapshotStore?
    public nonisolated let fleetSync: FleetSync?
    public nonisolated let intentExecutor: IntentExecutor?
    public let storeInitializationError: String?

    public private(set) var snapshot: CachedFleetSnapshot?
    public private(set) var verifiedSeedHost: VerifiedSeedHost?
    public private(set) var reachabilityByHost: [String: HostReachability] = [:]
    public private(set) var intentFeedbackByHost: [String: OfflineSnapshotStore.IntentFeedback] = [:]
    public private(set) var isRefreshing = false
    public private(set) var lastRefreshError: String?
    public private(set) var hasLoadedInitialCache = false
    public private(set) var isStarted = false

    public var activeRoute: ProntoRoute?
    public private(set) var pendingOnboardingDraft: ProntoOnboardingDraft?
    public var selectedHostId: String?
    public var selectedTaskKey: ProntoTaskKey?
    public var selectedLane: TaskSummary.Lane = .waiting

    private var hostStreamTasks: [String: HostStreamTask] = [:]
    private var reachabilityObserverTask: Task<Void, Never>?
    private var platformServicesTask: Task<Void, Never>?
    private let logger = Logger(subsystem: "app.pronto.client", category: "app-services")
    @ObservationIgnored private let mediaCache: NSCache<NSString, NSData> = {
        let cache = NSCache<NSString, NSData>()
        cache.totalCostLimit = 40 * 1024 * 1024
        return cache
    }()

    private struct HostStreamTask {
        let baseURL: URL
        let task: Task<Void, Never>
    }

    public init() {
        do {
            let store = try OfflineSnapshotStore()
            let fleetSync = FleetSync(store: store)
            self.store = store
            self.fleetSync = fleetSync
            self.intentExecutor = IntentExecutor(store: store, reachability: fleetSync.reachability)
            self.storeInitializationError = nil
        } catch {
            self.store = nil
            self.fleetSync = nil
            self.intentExecutor = nil
            self.storeInitializationError = error.localizedDescription
            logger.error("Failed to initialize OfflineSnapshotStore: \(error.localizedDescription, privacy: .public)")
        }
    }

    public var storageLocation: OfflineSnapshotStore.Location? {
        store?.location
    }

    public var hosts: [Host] {
        snapshot?.hosts ?? []
    }

    public var feeds: [Feed] {
        snapshot?.feeds ?? []
    }

    /// True only when at least one host is known and every host in the fleet is offline or Tailscale-off.
    public var areAllHostsOffline: Bool {
        guard !hosts.isEmpty else { return false }
        return hosts.allSatisfy { host in
            let status = HostReachabilityPresentation(host: host, reachability: reachabilityByHost[host.hostId]).status
            return status == .offline || status == .tailscaleOff
        }
    }

    public var totalCounts: LaneCounts {
        var waiting = 0
        var running = 0
        var review = 0
        var done = 0
        var archived = 0
        for feed in feeds {
            waiting += feed.counts.waiting
            running += feed.counts.running
            review += feed.counts.review
            done += feed.counts.done
            archived += feed.counts.archived
        }
        return LaneCounts(waiting: waiting, running: running, review: review, done: done, archived: archived)
    }

    /// Starts cache hydration, reachability streaming, per-host monitors (if cached hosts exist),
    /// and platform-specific observers (such as iOS ActivityKit token sync in T6).
    public func start() async {
        guard !isStarted else { return }
        isStarted = true

        await reloadFromCache()
        startReachabilityObserver()
        reconcileHostMonitors()

        platformServicesTask = Task { [weak self] in
            guard let self else { return }
            await self.runPlatformServices()
        }
    }

    /// Stops all background streams, reachability observation, and platform observers.
    public func stop() {
        reachabilityObserverTask?.cancel()
        reachabilityObserverTask = nil

        platformServicesTask?.cancel()
        platformServicesTask = nil

        for entry in hostStreamTasks.values {
            entry.task.cancel()
        }
        hostStreamTasks.removeAll()
        isStarted = false
    }

    /// Reloads the on-disk snapshot, persisted verified seed host, and per-host intent feedback
    /// without making network requests.
    public func reloadFromCache() async {
        defer { hasLoadedInitialCache = true }
        guard let store else { return }
        do {
            verifiedSeedHost = try loadVerifiedSeedHost(in: store.directory)
            let loaded = try await store.loadFleet()
            snapshot = loaded
            var feedback: [String: OfflineSnapshotStore.IntentFeedback] = [:]
            if let hosts = loaded?.hosts {
                for host in hosts {
                    if let item = try await store.loadIntentFeedback(hostId: host.hostId) {
                        feedback[host.hostId] = item
                    }
                }
            }
            intentFeedbackByHost = feedback
            reconcileHostMonitors()
        } catch {
            lastRefreshError = error.localizedDescription
            logger.error("Failed to load cached fleet snapshot: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Normalizes a user-entered seed host (short MagicDNS name or full HTTP(S) URL).
    public nonisolated static func normalizeSeed(_ seed: String, tailnet: String? = nil) throws -> URL {
        try ProntoClient.normalizeSeed(seed, tailnet: tailnet)
    }

    /// Connects to a user-selected seed host, confirms its identity via `/v1/health`, discovers
    /// sibling hosts, persists the snapshot and verified seed host, and starts live host streams.
    @discardableResult
    public func connectSeed(_ seed: String, tailnet: String? = nil) async throws -> CachedFleetSnapshot {
        guard let fleetSync, let store else {
            throw ProntoServicesError.storeUnavailable(storeInitializationError ?? "Offline store unavailable.")
        }
        let normalizedURL = try Self.normalizeSeed(seed, tailnet: tailnet)
        isRefreshing = true
        lastRefreshError = nil
        defer { isRefreshing = false }

        do {
            let health = try await ProntoClient(baseURL: normalizedURL).health()
            let updated = try await fleetSync.refresh(seed: normalizedURL)
            guard updated.hosts.contains(where: { $0.hostId == health.hostId && $0.baseUrl == normalizedURL }) else {
                throw ProntoServicesError.mismatchedSeedHostIdentity
            }
            let verified = VerifiedSeedHost(hostId: health.hostId, baseURL: normalizedURL)
            try saveVerifiedSeedHost(verified, in: store.directory)
            verifiedSeedHost = verified
            snapshot = updated
            hasLoadedInitialCache = true
            reconcileHostMonitors()
            WidgetCenter.shared.reloadAllTimelines()
            return updated
        } catch {
            lastRefreshError = error.localizedDescription
            throw error
        }
    }

    /// Consumes and clears any pending unverified onboarding draft captured from a deep link.
    public func consumePendingOnboardingDraft() -> ProntoOnboardingDraft? {
        defer { pendingOnboardingDraft = nil }
        return pendingOnboardingDraft
    }

    /// Refreshes all currently configured hosts using the shared `IntentExecutor` (6s bounded timeout).
    public func refreshFleet(hostId: String? = nil) async {
        guard let intentExecutor else { return }
        isRefreshing = true
        lastRefreshError = nil
        defer { isRefreshing = false }

        do {
            try await intentExecutor.refreshFleet(hostId: hostId)
            await reloadFromCache()
            await reconnectOfflineHosts()
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            lastRefreshError = error.localizedDescription
            await reloadFromCache()
        }
    }

    /// Wakes any host monitor sleeping in reconnect backoff when returning to foreground or refreshing.
    public func reconnectOfflineHosts() async {
        guard let fleetSync, isStarted else { return }
        var restartedAny = false
        for host in hosts where reachabilityByHost[host.hostId]?.status != .connected {
            if let existing = hostStreamTasks.removeValue(forKey: host.hostId) {
                existing.task.cancel()
                await existing.task.value
            }
            await fleetSync.reachability.markReconnecting(hostId: host.hostId)
            restartedAny = true
        }
        if restartedAny {
            reconcileHostMonitors()
        }
    }

    /// Loads live task detail when reachable, falling back to `OfflineSnapshotStore` when offline.
    public func taskDetail(
        host: Host,
        taskId: String,
        summary: TaskDetailSummaryMode? = nil
    ) async throws -> TaskDetailSnapshot {
        guard let fleetSync else {
            throw ProntoServicesError.storeUnavailable(storeInitializationError ?? "Offline store unavailable.")
        }
        return try await fleetSync.taskDetail(host: host, taskId: taskId, summary: summary)
    }

    public func refreshTaskSummary(host: Host, taskId: String, force: Bool = false) async throws -> TaskDetailSnapshot {
        guard let fleetSync else {
            throw ProntoServicesError.storeUnavailable(storeInitializationError ?? "Offline store unavailable.")
        }
        return try await fleetSync.refreshTaskSummary(host: host, taskId: taskId, force: force)
    }

    public func cachedTaskImageData(hostId: String, taskId: String, mediaId: String) -> Data? {
        let cacheKey = "\(hostId)/\(taskId)/\(mediaId)" as NSString
        return mediaCache.object(forKey: cacheKey) as Data?
    }

    /// Fetches authenticated task screenshot/image bytes over the bridge with a bounded 40 MiB memory cache.
    public func fetchTaskImageData(hostId: String, taskId: String, mediaId: String) async throws -> Data {
        let cacheKey = "\(hostId)/\(taskId)/\(mediaId)" as NSString
        if let cached = mediaCache.object(forKey: cacheKey) {
            return cached as Data
        }
        if let status = reachabilityByHost[hostId]?.status, status == .offline || status == .tailscaleOff {
            throw ProntoClientError.hostUnreachable(hostId: hostId, underlying: URLError(.notConnectedToInternet))
        }
        guard let host = hosts.first(where: { $0.hostId == hostId }) else {
            throw ProntoClientError.hostUnreachable(hostId: hostId, underlying: URLError(.cannotFindHost))
        }
        let data = try await ProntoClient(baseURL: host.baseUrl, hostId: host.hostId)
            .taskMedia(taskId: taskId, mediaId: mediaId)
        mediaCache.setObject(data as NSData, forKey: cacheKey, cost: data.count)
        return data
    }

    /// Submits a permission allow/deny response through the verified `IntentExecutor`.
    public func respondToPermission(
        hostId: String,
        taskId: String,
        permissionId: String,
        response: PermissionResponse
    ) async throws {
        guard let intentExecutor else {
            throw ProntoServicesError.storeUnavailable(storeInitializationError ?? "Offline store unavailable.")
        }
        do {
            try await intentExecutor.respond(
                hostId: hostId,
                taskId: taskId,
                permissionId: permissionId,
                response: response
            )
            await reloadFromCache()
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            await reloadFromCache()
            throw error
        }
    }

    /// Forgets a host: stops its stream, removes it and its cached artifacts from the store,
    /// and clears the verified seed when it pointed at the removed host.
    public func forgetHost(hostId: String) async {
        guard let store else { return }
        if let existing = hostStreamTasks.removeValue(forKey: hostId) {
            existing.task.cancel()
            await existing.task.value
        }
        do {
            try await store.removeHost(hostId: hostId)
        } catch {
            logger.error("Failed to forget host \(hostId, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
        if verifiedSeedHost?.hostId == hostId {
            verifiedSeedHost = nil
            try? FileManager.default.removeItem(at: verifiedSeedHostFile(in: store.directory))
        }
        intentFeedbackByHost[hostId] = nil
        reachabilityByHost[hostId] = nil
        if selectedHostId == hostId {
            selectedHostId = nil
            selectedTaskKey = nil
        }
        await reloadFromCache()
        WidgetCenter.shared.reloadAllTimelines()
    }

    /// Executes a task action (`stop`, `markRead`, `keepUnread`, `archive`, `unarchive`, `reply`).
    public func performTaskAction(hostId: String, taskId: String, action: TaskAction) async throws {
        guard let intentExecutor else {
            throw ProntoServicesError.storeUnavailable(storeInitializationError ?? "Offline store unavailable.")
        }
        do {
            try await intentExecutor.action(hostId: hostId, taskId: taskId, action: action)
            await reloadFromCache()
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            await reloadFromCache()
            throw error
        }
    }

    /// Registers APNs / Live Activity tokens strictly with the user-selected verified seed host,
    /// confirming live `health.hostId` identity before POSTing so tokens are never sent to
    /// self-advertising discovery peers. The shared per-user DO distributes pushes across hosts.
    public func registerDevice(_ registration: DeviceRegistration) async throws {
        guard let seed = verifiedSeedHost else {
            throw ProntoServicesError.noVerifiedSeedHost
        }
        let client = ProntoClient(baseURL: seed.baseURL, hostId: seed.hostId)
        let health = try await client.health()
        guard health.hostId == seed.hostId else {
            throw ProntoServicesError.mismatchedSeedHostIdentity
        }
        _ = try await client.registerDevice(registration)
    }

    /// Updates explicit Tailscale availability evidence on `ReachabilityMonitor` (used by T8).
    public func setTailscaleAvailability(_ availability: TailscaleAvailability) async {
        guard let fleetSync else { return }
        await fleetSync.reachability.setTailscaleAvailability(availability)
    }

    /// Handles incoming `pronto://` URLs from widgets, Live Activities, or system shortcuts.
    public func handleOpenURL(_ url: URL) {
        guard let route = ProntoRoute(url: url) else {
            logger.debug("Ignored unsupported URL route")
            return
        }
        activeRoute = route
        switch route {
        case .home:
            break
        case .onboarding:
            pendingOnboardingDraft = ProntoOnboardingDraft(deepLinkURL: url)
        case .host(let hostId):
            selectedHostId = hostId
        case .lane(let lane):
            selectedLane = lane
        case .task(let hostId, let taskId):
            selectedHostId = hostId
            selectedTaskKey = ProntoTaskKey(hostId: hostId, taskId: taskId)
        case .permission(let hostId, let taskId, _):
            selectedHostId = hostId
            selectedTaskKey = ProntoTaskKey(hostId: hostId, taskId: taskId)
            selectedLane = .waiting
        }
    }

    private func startReachabilityObserver() {
        guard reachabilityObserverTask == nil, let fleetSync else { return }
        reachabilityObserverTask = Task { [weak self] in
            let stream = await fleetSync.reachability.updates()
            for await updates in stream {
                guard !Task.isCancelled, let self else { break }
                self.reachabilityByHost = updates
                await self.refreshSnapshotFromDiskQuietly()
            }
        }
    }

    private func refreshSnapshotFromDiskQuietly() async {
        guard let store else { return }
        if let loaded = try? await store.loadFleet(), loaded != snapshot {
            snapshot = loaded
            reconcileHostMonitors()
        }
    }

    /// Maintains one caller-owned `Task` running `fleetSync.run(host:)` per monitored host.
    /// Restarts a host's task if its `baseUrl` changes and cancels removed hosts.
    private func reconcileHostMonitors() {
        guard let fleetSync, isStarted else { return }
        let currentHosts = Dictionary(uniqueKeysWithValues: hosts.map { ($0.hostId, $0) })

        for (hostId, running) in hostStreamTasks {
            if let host = currentHosts[hostId] {
                if running.baseURL != host.baseUrl {
                    running.task.cancel()
                    hostStreamTasks.removeValue(forKey: hostId)
                }
            } else {
                running.task.cancel()
                hostStreamTasks.removeValue(forKey: hostId)
            }
        }

        for host in hosts where hostStreamTasks[host.hostId] == nil {
            let task = Task {
                await fleetSync.run(host: host)
            }
            hostStreamTasks[host.hostId] = HostStreamTask(baseURL: host.baseUrl, task: task)
        }
    }

    private func verifiedSeedHostFile(in directory: URL) -> URL {
        directory.appending(component: "verified-seed-host.json")
    }

    private func loadVerifiedSeedHost(in directory: URL) throws -> VerifiedSeedHost? {
        let file = verifiedSeedHostFile(in: directory)
        do {
            let data = try Data(contentsOf: file)
            return try ProntoJSON.decoder().decode(VerifiedSeedHost.self, from: data)
        } catch let error as CocoaError where error.code == .fileReadNoSuchFile {
            return nil
        }
    }

    private func saveVerifiedSeedHost(_ seed: VerifiedSeedHost, in directory: URL) throws {
        let file = verifiedSeedHostFile(in: directory)
        let data = try ProntoJSON.encoder().encode(seed)
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        try data.write(to: file, options: options)
    }
}

public enum ProntoServicesError: LocalizedError, Sendable {
    case storeUnavailable(String)
    case noVerifiedSeedHost
    case mismatchedSeedHostIdentity

    public var errorDescription: String? {
        switch self {
        case .storeUnavailable(let reason):
            reason
        case .noVerifiedSeedHost:
            "No verified seed host configured — pair a seed bridge host before registering push tokens."
        case .mismatchedSeedHostIdentity:
            "The seed host returned a different host identity. Verify the seed URL in Pronto before sending tokens."
        }
    }
}
