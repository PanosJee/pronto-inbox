#if os(macOS)
import Foundation
import ProntoIntents
import ProntoModels
import ProntoState
import Testing

@Test func bridgeProcessLossPreservesDetailAndRecoversSSEWithoutReplayingActions() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let server = try FixtureBridge(port: 0)
    defer { server.stop() }
    let store = try OfflineSnapshotStore(directory: folder)
    let fleet = FleetSync(store: store)
    let first = try await fleet.refresh(seed: server.url)
    let host = try #require(first.hosts.first)
    let summary = try #require(first.feeds.first?.lanes.waiting.first)
    let permission = try #require(summary.topPermission)
    let connection = Task { await fleet.run(host: host) }
    defer { connection.cancel() }
    try await waitFor { await fleet.reachability.status(for: host.hostId).status == .connected }
    try await waitFor { try await store.loadTask(hostId: host.hostId, taskId: summary.id) != nil }
    let warm = try #require(await store.loadTask(hostId: host.hostId, taskId: summary.id))

    server.stop()
    try await waitFor { await fleet.reachability.status(for: host.hostId).status == .offline }
    let cold = try await fleet.taskDetail(host: host, taskId: summary.id)
    #expect(cold.isOffline)
    #expect(cold.detail == warm.detail)
    #expect(cold.syncedAt == warm.syncedAt)
    #expect(cold.detail.firstPrompt != nil && cold.detail.lastReply != nil)

    let executor = IntentExecutor(store: store, reachability: fleet.reachability)
    let offline = IntentActionError.unreachable(host: host.hostname)
    for response in [PermissionResponse.Behavior.allow, .deny] {
        await #expect(throws: offline) {
            try await executor.respond(hostId: host.hostId, taskId: summary.id, permissionId: permission.id,
                                       response: PermissionResponse(agentId: summary.id, behavior: response))
        }
    }
    #expect(try await store.loadIntentFeedback(hostId: host.hostId)?.message == offline.localizedDescription)

    let restarted = try FixtureBridge(port: try #require(server.url.port))
    defer { restarted.stop() }
    try await waitFor { await fleet.reachability.status(for: host.hostId).status == .connected }
    let newFeed = try #require(await store.loadFleet()?.feeds.first)
    #expect(newFeed.pendingPermissions.map(\.id) == [permission.id])
    #expect(try await fleet.taskDetail(host: host, taskId: summary.id).source == .live)
}

private func waitFor(_ predicate: () async throws -> Bool) async throws {
    let deadline = ContinuousClock.now.advanced(by: .seconds(12))
    while try await !predicate() {
        guard ContinuousClock.now < deadline else { throw BridgeFixtureError.deadline }
        try await Task.sleep(for: .milliseconds(50))
    }
}

private enum BridgeFixtureError: Error { case invalidStart, deadline }

private final class FixtureBridge {
    let url: URL
    private let process: Process

    init(port: Int) throws {
        var root = URL(filePath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let output = Pipe()
        let child = Process()
        child.executableURL = URL(filePath: "/usr/bin/env")
        child.arguments = ["node", root.appending(path: "scripts/serve-qa-fixtures.mjs").path(), String(port)]
        child.standardOutput = output
        try child.run()
        let line = String(decoding: output.fileHandleForReading.availableData, as: UTF8.self)
        let prefix = "Fixture host: "
        guard line.hasPrefix(prefix), let url = URL(string: line.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)) else {
            if child.isRunning { child.terminate(); child.waitUntilExit() }
            throw BridgeFixtureError.invalidStart
        }
        process = child
        self.url = url
    }

    func stop() {
        if process.isRunning { process.terminate(); process.waitUntilExit() }
    }
}
#endif
