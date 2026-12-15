import Foundation
import ProntoClient
import ProntoModels
@testable import ProntoState
import Testing

private func fixture(_ name: String) throws -> Data {
    var root = URL(filePath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    return try Data(contentsOf: root.appending(path: "contracts/fixtures/\(name).json"))
}

private func temporaryDirectory() -> URL {
    FileManager.default.temporaryDirectory.appending(component: UUID().uuidString, directoryHint: .isDirectory)
}

@Test func watchdogUsesHeartbeatDeadlinesAndCappedBackoff() {
    let t = ContinuousClock.now
    var watchdog = HeartbeatWatchdog(startedAt: t)
    #expect(watchdog.check(at: t.advanced(by: .milliseconds(19_999))) == .wait)
    #expect(watchdog.check(at: t.advanced(by: .seconds(20))) == .probe)
    #expect(watchdog.check(at: t.advanced(by: .milliseconds(44_999))) == .wait)
    #expect(watchdog.check(at: t.advanced(by: .seconds(45))) == .disconnect)
    watchdog.receive(at: t.advanced(by: .seconds(46)))
    #expect(watchdog.check(at: t.advanced(by: .seconds(65))) == .wait)
    #expect(watchdog.check(at: t.advanced(by: .seconds(66))) == .probe)

    var backoff = ReconnectBackoff()
    #expect((0..<7).map { _ in backoff.next() } == [2, 4, 8, 16, 30, 30, 30].map { .seconds($0) })
    backoff.reset()
    #expect(backoff.next() == .seconds(2))
}

@Test func reachabilitySeparatesHostPathAndExplicitTailscaleState() async {
    let monitor = ReachabilityMonitor()
    #expect(await monitor.status(for: "seed").status == .reconnecting)
    await monitor.updatePath(usable: true)
    let now = Date.now
    await monitor.record(.connected, hostId: "seed", seenAt: now)
    await monitor.record(.offline, hostId: "sleeping")
    #expect(await monitor.status(for: "seed") == HostReachability(status: .connected, lastSeenAt: now))
    #expect(await monitor.status(for: "sleeping").status == .offline)
    await monitor.record(.reconnecting, hostId: "seed")
    #expect(await monitor.status(for: "seed").status == .reconnecting)
    await monitor.updatePath(usable: false)
    #expect(await monitor.status(for: "seed") == HostReachability(status: .offline, lastSeenAt: now))
    #expect(await monitor.mayConnect() == false)
    await monitor.updatePath(usable: true)
    #expect(await monitor.status(for: "seed").status == .offline)
    await monitor.setTailscaleAvailability(.unavailable)
    #expect(await monitor.status(for: "seed").status == .tailscaleOff)
    await monitor.setTailscaleAvailability(.unknown)
    #expect(await monitor.status(for: "seed").status == .offline)
    await monitor.record(.connected, hostId: "seed")
    #expect(await monitor.status(for: "seed").status == .connected)
}

@Test(arguments: [false, true]) func unsignedFallbackPersistsCanonicalSnapshots(unusableGroup: Bool) async throws {
    let root = temporaryDirectory()
    let support = root.appending(component: "Support", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: root) }
    let unusable = root.appending(component: "not-a-directory")
    if unusableGroup {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try Data("preserve me".utf8).write(to: unusable)
    }
    let group = unusableGroup ? unusable : nil
    let store = try OfflineSnapshotStore(appGroupDirectory: group, applicationSupportDirectory: support)
    #expect(store.location == .applicationSupport)
    let expectedFleet = try ProntoJSON.decoder().decode(CachedFleetSnapshot.self, from: fixture("cached-fleet"))
    let expectedTask = try ProntoJSON.decoder().decode(CachedTaskDetail.self, from: fixture("cached-task"))
    try await store.saveFleet(expectedFleet)
    try await store.saveTask(expectedTask)
    let reopened = try OfflineSnapshotStore(appGroupDirectory: group, applicationSupportDirectory: support)
    let cached = try #require(await reopened.loadTask(hostId: expectedTask.detail.hostId, taskId: expectedTask.detail.id))
    #expect(try await reopened.loadFleet() == expectedFleet)
    #expect(cached == expectedTask)
    let host = try #require(expectedFleet.hosts.first(where: { $0.hostId == expectedTask.detail.hostId }))
    let monitor = ReachabilityMonitor()
    await monitor.record(.offline, hostId: host.hostId)
    let detail = try await FleetSync(store: reopened, reachability: monitor).taskDetail(host: host, taskId: expectedTask.detail.id)
    #expect(detail.source == .offline)
    #expect(detail.detail == expectedTask.detail)
    #expect(detail.syncedAt == expectedTask.syncedAt)
    #expect(detail.detail.firstPrompt != nil && detail.detail.lastReply != nil)
    #expect(detail.detail.properties.linkedPrUrl != nil)
    #expect(detail.detail.timeline.contains(where: { $0.diff != nil }))
}

@Test func removeHostDropsHostFeedTasksAndFeedback() async throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try OfflineSnapshotStore(directory: root)
    let fleet = try ProntoJSON.decoder().decode(CachedFleetSnapshot.self, from: fixture("cached-fleet"))
    let task = try ProntoJSON.decoder().decode(CachedTaskDetail.self, from: fixture("cached-task"))
    try await store.saveFleet(fleet)
    try await store.saveTask(task)
    let hostId = task.detail.hostId
    try await store.saveIntentFeedback(hostId: hostId, taskId: nil, message: "stale")

    try await store.removeHost(hostId: hostId)

    let snapshot = try #require(await store.loadFleet())
    #expect(snapshot.hosts.allSatisfy { $0.hostId != hostId })
    #expect(snapshot.feeds.allSatisfy { $0.hostId != hostId })
    #expect(try await store.loadTask(hostId: hostId, taskId: task.detail.id) == nil)
    #expect(try await store.loadIntentFeedback(hostId: hostId) == nil)
    // Forgetting an unknown host is a no-op.
    try await store.removeHost(hostId: "host-that-never-existed")
    #expect(try await store.loadFleet() == snapshot)
}

@Test func coldBridgeKeepsCachedDetailsAndAcceptsASeedBeforePaseoAttaches() async throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try OfflineSnapshotStore(directory: root)
    let configuration = URLSessionConfiguration.ephemeral
    configuration.protocolClasses = [StartingBridgeProtocol.self]
    let session = URLSession(configuration: configuration)
    defer { session.invalidateAndCancel() }
    let fleet = FleetSync(store: store, session: session)
    let seed = try #require(URL(string: "https://cold-bridge.invalid:6789"))

    let paired = try await fleet.refresh(seed: seed)
    let host = try #require(paired.hosts.first(where: { $0.baseUrl == seed }))
    #expect(paired.feeds.isEmpty)
    let expectedFeed = try ProntoJSON.decoder().decode(Feed.self, from: fixture("feed"))
    let expectedTask = try ProntoJSON.decoder().decode(CachedTaskDetail.self, from: fixture("cached-task"))
    try await store.mergeFleet(feed: expectedFeed)
    try await store.saveTask(expectedTask)
    await fleet.reachability.record(.connected, hostId: host.hostId)

    // The bridge restarted after the last heartbeat; the client still thought it was connected.
    let detail = try await fleet.taskDetail(host: host, taskId: expectedTask.detail.id)
    #expect(detail.isOffline)
    #expect(detail.detail == expectedTask.detail)
    #expect(detail.syncedAt == expectedTask.syncedAt)
    #expect(await fleet.reachability.status(for: host.hostId).status == .offline)
    #expect(try await fleet.refresh(seed: seed).feeds == [expectedFeed])
}

private final class StartingBridgeProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func stopLoading() {}

    override func startLoading() {
        guard let url = request.url else { return }
        do {
            let hosts = url.path == "/v1/hosts"
            let data = try hosts ? fixture("hosts") :
                Data(#"{"error":"paseo_unavailable","message":"Waiting for the local Paseo SDK."}"#.utf8)
            let response = try #require(HTTPURLResponse(
                url: url, statusCode: hosts ? 200 : 503, httpVersion: "HTTP/1.1",
                headerFields: ["Content-Type": "application/json"]
            ))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }
}

private func detail(id: String, hostId: String) throws -> CachedTaskDetail {
    var object = try #require(JSONSerialization.jsonObject(with: fixture("task-detail")) as? [String: Any])
    object["id"] = id
    object["hostId"] = hostId
    let task = try ProntoJSON.decoder().decode(TaskDetail.self, from: JSONSerialization.data(withJSONObject: object))
    return CachedTaskDetail(syncedAt: Date(timeIntervalSince1970: 0), detail: task)
}

@Test func lruUsesReadAccessAndSeparatesCaseSensitiveHostAndTaskIDs() async throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try OfflineSnapshotStore(directory: root, tasksPerHost: 2)
    try await store.saveTask(detail(id: "task", hostId: "host"))
    try await store.saveTask(detail(id: "other", hostId: "host"))
    try await store.saveTask(detail(id: "task", hostId: "Host"))
    let older = Date(timeIntervalSince1970: 1)
    let newer = Date(timeIntervalSince1970: 2)
    try FileManager.default.setAttributes([.modificationDate: older], ofItemAtPath: root.appending(path: "tasks/host/task.json").path)
    try FileManager.default.setAttributes([.modificationDate: newer], ofItemAtPath: root.appending(path: "tasks/host/other.json").path)
    #expect(try await store.loadTask(hostId: "host", taskId: "task")?.detail.id == "task")
    try await store.saveTask(detail(id: "Task", hostId: "host"))
    let reopened = try OfflineSnapshotStore(directory: root, tasksPerHost: 2)
    #expect(try await reopened.loadTask(hostId: "host", taskId: "other") == nil)
    #expect(try await reopened.loadTask(hostId: "host", taskId: "task")?.detail.id == "task")
    #expect(try await reopened.loadTask(hostId: "host", taskId: "Task")?.detail.id == "Task")
    #expect(try await reopened.loadTask(hostId: "Host", taskId: "task")?.detail.hostId == "Host")
    await #expect(throws: SnapshotStoreError.invalidIdentifier) {
        try await reopened.loadTask(hostId: "../host", taskId: "task")
    }
}

@Test func independentStoresMergeWithoutDroppingOtherHostsAndSurfaceCorruption() async throws {
    let group = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: group) }
    let store = try OfflineSnapshotStore(appGroupDirectory: group, applicationSupportDirectory: group)
    let another = try OfflineSnapshotStore(appGroupDirectory: group, applicationSupportDirectory: group)
    #expect(store.location == .appGroup)
    let hosts = try ProntoJSON.decoder().decode(Hosts.self, from: fixture("hosts"))
    let peer = try #require(hosts.discoveredHosts.first)
    async let left = store.mergeFleet(hosts: [hosts.selfHost])
    async let right = another.mergeFleet(hosts: [peer])
    _ = try await (left, right)
    let fleet = try #require(await store.loadFleet())
    #expect(Set(fleet.hosts.map(\.hostId)) == [hosts.selfHost.hostId, peer.hostId])
    try Data("not JSON".utf8).write(to: group.appending(component: "fleet-summary.json"), options: .atomic)
    await #expect(throws: DecodingError.self) { try await another.loadFleet() }
}

@Test func prefetchFiltersDeduplicatesAndCapsReview() throws {
    let data = try fixture("feed")
    var object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
    var lanes = try #require(object["lanes"] as? [String: [[String: Any]]])
    let task = try #require(lanes["waiting"]?.first)
    lanes["running"] = [task, task.merging(["id": "r", "lane": "running"], uniquingKeysWith: { _, new in new })]
    lanes["review"] = (0..<12).map { i in
        task.merging(["id": "review-\(i)", "lane": "review", "turnEndedAt": "2026-12-04T10:\(10 + i):00Z"],
                     uniquingKeysWith: { _, new in new })
    }
    object["lanes"] = lanes
    let feed = try ProntoJSON.decoder().decode(Feed.self, from: JSONSerialization.data(withJSONObject: object))
    let accepted = DetailPrefetcher.candidates(feed, limit: 100)
    let review = (4..<12).reversed().map { "review-\($0)" }
    #expect(accepted == [feed.lanes.waiting[0].id, "r"] + review)
    #expect(DetailPrefetcher.candidates(feed, limit: 3) == [feed.lanes.waiting[0].id, "r", "review-11"])
}

@Test func prefetchCoversAllActiveTasksThatFitInTheOfflineCache() throws {
    var object = try #require(JSONSerialization.jsonObject(with: fixture("feed")) as? [String: Any])
    var lanes = try #require(object["lanes"] as? [String: [[String: Any]]])
    let task = try #require(lanes["waiting"]?.first)
    lanes["running"] = (0..<40).map { index in
        task.merging(["id": "run-\(index)", "lane": "running"], uniquingKeysWith: { _, new in new })
    }
    object["lanes"] = lanes
    let feed = try ProntoJSON.decoder().decode(Feed.self, from: JSONSerialization.data(withJSONObject: object))
    #expect(DetailPrefetcher.candidates(feed, limit: 100) ==
            [feed.lanes.waiting[0].id] + (0..<40).map { "run-\($0)" })
}

@Test func discoveryUpdatesHostMetadataWithoutReplacingKnownRoutes() async throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try OfflineSnapshotStore(directory: root)
    let hosts = try ProntoJSON.decoder().decode(Hosts.self, from: fixture("hosts"))
    let peer = try #require(hosts.discoveredHosts.first)
    try await store.mergeFleet(hosts: [hosts.selfHost, peer])
    let differentURL = try #require(URL(string: "https://different.example.ts.net:6789"))
    let changed = Host(hostId: peer.hostId, hostname: peer.hostname, dnsName: peer.dnsName, baseUrl: differentURL,
                       online: true, bridgeReachable: true, waitingCount: 2, runningCount: 0, reviewCount: 0)
    let newSeed = hosts.selfHost.withBaseURL(differentURL)
    let discovered = try await store.mergeDiscoveredFleet(hosts: [newSeed, changed], verifiedSeedId: newSeed.hostId)
    #expect(discovered.hosts.first(where: { $0.hostId == newSeed.hostId })?.baseUrl == differentURL)
    let updatedPeer = try #require(discovered.hosts.first(where: { $0.hostId == peer.hostId }))
    #expect(updatedPeer == changed.withBaseURL(peer.baseUrl))
    let streamed = try await store.mergeDiscoveredFleet(hosts: [hosts.selfHost, changed])
    #expect(streamed.hosts == discovered.hosts)
}

@Test func resolvesConfiguredAppGroupIdentifierWithFallback() {
    #expect(
        OfflineSnapshotStore.resolveAppGroupIdentifier(infoDictionary: ["ProntoAppGroupIdentifier": " group.com.example.pronto "])
            == "group.com.example.pronto"
    )
    #expect(
        OfflineSnapshotStore.resolveAppGroupIdentifier(infoDictionary: ["ProntoAppGroupIdentifier": "   "])
            == OfflineSnapshotStore.defaultAppGroupIdentifier
    )
    #expect(
        OfflineSnapshotStore.resolveAppGroupIdentifier(infoDictionary: ["ProntoAppGroupIdentifier": "$(PRONTO_APP_GROUP)"])
            == OfflineSnapshotStore.defaultAppGroupIdentifier
    )
    #expect(
        OfflineSnapshotStore.resolveAppGroupIdentifier(infoDictionary: nil)
            == OfflineSnapshotStore.defaultAppGroupIdentifier
    )
}

@Test func prunesUnverifiedProvisionalHostsWhileKeepingVerifiedOfflineHosts() async throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try OfflineSnapshotStore(directory: root)
    let hosts = try ProntoJSON.decoder().decode(Hosts.self, from: fixture("hosts"))
    let verifiedOffline = try #require(hosts.discoveredHosts.first)
    let iphone = Host(
        hostId: "ts-node-iphone123",
        hostname: "iphone",
        dnsName: "iphone.example.ts.net",
        baseUrl: try #require(URL(string: "https://iphone.example.ts.net:6789")),
        online: false,
        bridgeReachable: false,
        waitingCount: 0,
        runningCount: 0,
        reviewCount: 0
    )
    let legacy = CachedFleetSnapshot(savedAt: .now, hosts: [hosts.selfHost, verifiedOffline, iphone], feeds: [])
    try await store.saveFleet(legacy)

    let loaded = try #require(await store.loadFleet())
    #expect(loaded.hosts.map(\.hostId) == [hosts.selfHost.hostId, verifiedOffline.hostId])

    let merged = try await store.mergeDiscoveredFleet(hosts: [hosts.selfHost, iphone])
    #expect(merged.hosts.map(\.hostId) == [hosts.selfHost.hostId, verifiedOffline.hostId])
}

private actor CallCounter {
    var digests: [String] = []
    func record(_ digest: String) -> Int {
        digests.append(digest)
        return digests.count
    }
}

@Test func onDeviceSummarizerCachesByFingerprintAndRetriesCompactDigest() async throws {
    let expectedTask = try ProntoJSON.decoder().decode(CachedTaskDetail.self, from: fixture("cached-task"))
    var detail = expectedTask.detail
    detail.sessionSummary = nil

    let counter = CallCounter()
    let fixedDate = Date(timeIntervalSince1970: 1_750_000_000)
    let summarizer = OnDeviceSessionSummarizer(
        backend: { digest, _ in
            let attempt = await counter.record(digest)
            if attempt == 1 {
                return .contextWindowExceeded
            }
            return .generated(.init(
                headline: "  Refactored cache layer  ",
                bullets: ["Updated snapshot store", "Updated snapshot store", "Added retry path"],
                nextStep: "none"
            ))
        },
        now: { fixedDate }
    )

    let first = await summarizer.summarize(detail)
    #expect(first.status == .ready)
    #expect(first.source == .localModel)
    #expect(first.provider == "apple-fm")
    #expect(first.model == "Apple Intelligence")
    #expect(first.headline == "Refactored cache layer")
    #expect(first.bullets == ["Updated snapshot store", "Added retry path"])
    #expect(first.nextStep == nil)
    #expect(first.generatedAt == fixedDate)
    #expect(first.fingerprint == OnDeviceSessionSummarizer.computeFingerprint(for: detail))
    let digestsAfterFirst = await counter.digests
    #expect(digestsAfterFirst.count == 2)
    #expect(digestsAfterFirst[1].count <= 2000)

    detail.sessionSummary = first
    let cached = await summarizer.summarize(detail)
    #expect(cached == first)
    #expect(await counter.digests.count == 2)

    let forced = await summarizer.summarize(detail, force: true)
    #expect(forced == first)
    #expect(await counter.digests.count == 3)
}

@Test func onDeviceSummarizerFallsBackDeterministicallyWhenModelUnavailable() async throws {
    let expectedTask = try ProntoJSON.decoder().decode(CachedTaskDetail.self, from: fixture("cached-task"))
    var detail = expectedTask.detail
    detail.sessionSummary = nil

    let summarizer = OnDeviceSessionSummarizer(backend: { _, _ in
        .unavailable("Apple Intelligence is unavailable.")
    })

    let summary = await summarizer.summarize(detail)
    #expect(summary.status == .ready)
    #expect(summary.source == .fallback)
    #expect(!summary.bullets.isEmpty)
    #expect(summary.headline != nil)
    #expect(summary.fingerprint == OnDeviceSessionSummarizer.computeFingerprint(for: detail))
    #expect(summary.error == "Apple Intelligence is unavailable.")
}

@Test func fleetSyncSummarizesOfflineCachedTaskLocallyWithoutServer() async throws {
    let root = temporaryDirectory()
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try OfflineSnapshotStore(directory: root)
    let expectedFleet = try ProntoJSON.decoder().decode(CachedFleetSnapshot.self, from: fixture("cached-fleet"))
    var cachedTask = try ProntoJSON.decoder().decode(CachedTaskDetail.self, from: fixture("cached-task"))
    var detail = cachedTask.detail
    detail.sessionSummary = nil
    cachedTask = CachedTaskDetail(syncedAt: cachedTask.syncedAt, detail: detail)
    try await store.saveTask(cachedTask)

    let host = try #require(expectedFleet.hosts.first(where: { $0.hostId == detail.hostId }))
    let monitor = ReachabilityMonitor()
    await monitor.record(.offline, hostId: host.hostId)
    let fixedDate = Date(timeIntervalSince1970: 1_750_000_000)
    let summarizer = OnDeviceSessionSummarizer(
        backend: { _, _ in
            .generated(.init(
                headline: "Offline on-device summary",
                bullets: ["Summarized directly from cached task detail"],
                nextStep: "Approve pending command"
            ))
        },
        now: { fixedDate }
    )

    let sync = FleetSync(store: store, reachability: monitor, summarizer: summarizer)
    let updated = try await sync.refreshTaskSummary(host: host, taskId: detail.id)
    #expect(updated.source == .offline)
    #expect(updated.syncedAt == cachedTask.syncedAt)
    #expect(updated.detail.sessionSummary?.headline == "Offline on-device summary")
    #expect(updated.detail.sessionSummary?.provider == "apple-fm")
    #expect(updated.detail.sessionSummary?.nextStep == "Approve pending command")

    let persisted = try #require(await store.loadTask(hostId: host.hostId, taskId: detail.id))
    #expect(persisted.detail.sessionSummary == updated.detail.sessionSummary)
}
