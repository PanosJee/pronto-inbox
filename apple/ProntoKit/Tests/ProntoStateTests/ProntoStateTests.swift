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
    let accepted = DetailPrefetcher.candidates(feed)
    let review = (4..<12).reversed().map { "review-\($0)" }
    #expect(accepted == [feed.lanes.waiting[0].id, "r"] + review)
}
