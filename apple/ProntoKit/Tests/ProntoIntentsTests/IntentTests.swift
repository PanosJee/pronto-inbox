import Foundation
import ProntoIntents
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import Synchronization
import Testing

private func fixture(_ name: String) throws -> Data {
    var root = URL(filePath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    return try Data(contentsOf: root.appending(path: "contracts/fixtures/\(name).json"))
}

private struct UnansweredRequest: Error {}

private final class BridgeProtocol: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)
    static let routes = Mutex<[Int: Handler]>([:])

    override class func canInit(with request: URLRequest) -> Bool { request.url?.host() == "127.0.0.1" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            let url = try #require(request.url)
            let port = try #require(url.port)
            let handler = try #require(Self.routes.withLock { $0[port] })
            let (status, data) = try handler(request)
            let response = try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1",
                                                        headerFields: ["Content-Type": "application/json"]))
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch is UnansweredRequest {
            // Deliberately leave the URLSession request open until it is cancelled.
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

private func withBridge(port: Int, handler: @escaping BridgeProtocol.Handler,
                        operation: (OfflineSnapshotStore, URLSession) async throws -> Void) async throws {
    let root = FileManager.default.temporaryDirectory.appending(component: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: root) }
    let store = try OfflineSnapshotStore(directory: root)
    var snapshot = try ProntoJSON.decoder().decode(CachedFleetSnapshot.self, from: fixture("cached-fleet"))
    let host = try #require(snapshot.hosts.first(where: { $0.hostId == "host-mac-mini" }))
    let url = try #require(URL(string: "http://127.0.0.1:\(port)"))
    snapshot.hosts = [Host(hostId: host.hostId, hostname: host.hostname, dnsName: host.dnsName, baseUrl: url,
                           online: host.online, bridgeReachable: host.bridgeReachable,
                           waitingCount: host.waitingCount, runningCount: host.runningCount, reviewCount: host.reviewCount)]
    try await store.saveFleet(snapshot)
    let cached = try ProntoJSON.decoder().decode(CachedTaskDetail.self, from: fixture("cached-task"))
    try await store.saveTask(cached)
    BridgeProtocol.routes.withLock { $0[port] = handler }
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [BridgeProtocol.self]
    let session = URLSession(configuration: config)
    defer {
        session.invalidateAndCancel()
        BridgeProtocol.routes.withLock { $0[port] = nil }
    }
    try await operation(store, session)
}

private struct ObservedRequest: Sendable, Equatable {
    let method: String
    let path: String
    let body: Data?

    init(_ request: URLRequest) {
        method = request.httpMethod ?? ""
        path = request.url?.path() ?? ""
        if let direct = request.httpBody {
            body = direct
        } else if let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 1024)
            var data = Data()
            while true {
                let size = stream.read(&bytes, maxLength: bytes.count)
                guard size > 0 else { break }
                data.append(contentsOf: bytes.prefix(size))
            }
            body = data
        } else { body = nil }
    }
}

@Test(arguments: [PermissionResponse.Behavior.allow, .deny])
func permissionIntentPostsExactShapeAndReconcilesCache(behavior: PermissionResponse.Behavior) async throws {
    let health = try fixture("health")
    let hostId = "host-mac-mini"
    let taskId = "task-42"
    let permissionId = "permission-1"
    let observed = Mutex<[ObservedRequest]>([])
    try await withBridge(port: behavior == .allow ? 49121 : 49122, handler: { request in
        let captured = ObservedRequest(request)
        observed.withLock { $0.append(captured) }
        if captured.path == "/v1/health" { return (200, health) }
        return (200, Data(#"{"ok":true}"#.utf8))
    }) { store, session in
        let response = PermissionResponse(agentId: taskId, behavior: behavior)
        try await IntentExecutor(store: store, session: session).respond(hostId: hostId, taskId: taskId,
                                                                          permissionId: permissionId, response: response)
        let requests = observed.withLock { $0 }
        #expect(requests.map(\.method) == ["GET", "POST"])
        #expect(requests.map(\.path) == ["/v1/health", "/v1/permissions/permission-1/respond"])
        let payload = try #require(requests.last?.body)
        #expect(try ProntoJSON.decoder().decode(PermissionResponse.self, from: payload) == response)
        let fleet = try #require(await store.loadFleet())
        let feed = try #require(fleet.feeds.first(where: { $0.hostId == hostId }))
        #expect(!feed.pendingPermissions.contains(where: { $0.id == permissionId }))
        #expect(feed.lanes.waiting.first?.topPermission == nil)
        let detail = try #require(await store.loadTask(hostId: hostId, taskId: taskId))
        #expect(detail.detail.summary.topPermission == nil)
        #expect(detail.detail.firstPrompt != nil)
        #expect(try await store.loadIntentFeedback(hostId: hostId) == nil)
    }
}

@Test func offlineIntentNeverPostsAndPersistsActionableFailure() async throws {
    let observed = Mutex<[String]>([])
    try await withBridge(port: 49123, handler: { request in
        observed.withLock { $0.append(request.httpMethod ?? "") }
        throw URLError(.cannotConnectToHost)
    }) { store, session in
        let before = try await store.loadFleet()
        let error = IntentActionError.unreachable(host: "mac-mini")
        await #expect(throws: error) {
            try await IntentExecutor(store: store, session: session).action(hostId: "host-mac-mini", taskId: "task-42", action: .stop)
        }
        #expect(observed.withLock { $0 } == ["GET"])
        #expect(try await store.loadFleet() == before)
        let feedback = try #require(await store.loadIntentFeedback(hostId: "host-mac-mini"))
        #expect(feedback.taskId == "task-42")
        #expect(feedback.message == "Host unreachable — check Tailscale or wake mac-mini")
    }
}

@Test func mismatchedIdentityCannotMutateAndKnownOfflineSkipsNetwork() async throws {
    let health = Data(String(decoding: try fixture("health"), as: UTF8.self)
        .replacingOccurrences(of: "host-mac-mini", with: "different-host").utf8)
    let calls = Mutex<[String]>([])
    try await withBridge(port: 49124, handler: { request in
        calls.withLock { $0.append(request.httpMethod ?? "") }
        return (200, health)
    }) { store, session in
        let monitor = ReachabilityMonitor()
        let executor = IntentExecutor(store: store, reachability: monitor, session: session)
        await #expect(throws: IntentActionError.mismatchedHost) {
            try await executor.action(hostId: "host-mac-mini", taskId: "task-42", action: .stop)
        }
        await monitor.setTailscaleAvailability(.unavailable)
        await #expect(throws: IntentActionError.unreachable(host: "mac-mini")) {
            try await executor.action(hostId: "host-mac-mini", taskId: "task-42", action: .stop)
        }
        #expect(calls.withLock { $0 } == ["GET"])
    }
}

@Test func preflightTimeoutCancelsWithoutPosting() async throws {
    let methods = Mutex<[String]>([])
    try await withBridge(port: 49126, handler: { request in
        methods.withLock { $0.append(request.httpMethod ?? "") }
        throw UnansweredRequest()
    }) { store, session in
        let start = ContinuousClock.now
        let executor = IntentExecutor(store: store, session: session, timeout: .milliseconds(500))
        await #expect(throws: IntentActionError.unreachable(host: "mac-mini")) {
            try await executor.action(hostId: "host-mac-mini", taskId: "task-42", action: .stop)
        }
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(methods.withLock { $0 } == ["GET"])
        let feedback = try await store.loadIntentFeedback(hostId: "host-mac-mini")
        #expect(feedback?.taskId == "task-42")
    }
}

@Test func acknowledgedStopStaysSuccessfulWhenFeedRefreshFails() async throws {
    let health = try fixture("health")
    let calls = Mutex<[ObservedRequest]>([])
    try await withBridge(port: 49127, handler: { request in
        let captured = ObservedRequest(request)
        calls.withLock { $0.append(captured) }
        switch captured.path {
        case "/v1/health": return (200, health)
        case "/v1/tasks/task-42/action": return (200, Data(#"{"ok":true}"#.utf8))
        default: return (503, Data())
        }
    }) { store, session in
        try await IntentExecutor(store: store, session: session)
            .action(hostId: "host-mac-mini", taskId: "task-42", action: .stop)
        let requests = calls.withLock { $0 }
        #expect(requests.map(\.method) == ["GET", "POST", "GET"])
        let payload = try #require(requests.first(where: { $0.method == "POST" })?.body)
        #expect(try ProntoJSON.decoder().decode(TaskAction.self, from: payload) == .stop)
        #expect(try await store.loadIntentFeedback(hostId: "host-mac-mini") == nil)
    }
}

@Test func liveRefreshWarmsFullDetailForImmediateOfflineRead() async throws {
    let feed = try fixture("feed")
    let detail = try fixture("task-detail")
    let calls = Mutex<[String]>([])
    let port = 49125
    var hosts = try #require(JSONSerialization.jsonObject(with: fixture("hosts")) as? [String: Any])
    var selfHost = try #require(hosts["selfHost"] as? [String: Any])
    selfHost["baseUrl"] = "http://127.0.0.1:\(port)"
    hosts["selfHost"] = selfHost
    let hostPayload = try JSONSerialization.data(withJSONObject: hosts)
    try await withBridge(port: port, handler: { request in
        let path = request.url?.path() ?? ""
        calls.withLock { $0.append(path) }
        switch path {
        case "/v1/hosts": return (200, hostPayload)
        case "/v1/feed": return (200, feed)
        case "/v1/tasks/task-42": return (200, detail)
        default: return (404, Data())
        }
    }) { store, session in
        // Use an empty cache to prove the offline record was fetched proactively, not by opening the task.
        let fresh = try OfflineSnapshotStore(directory: store.directory.appending(component: "fresh"))
        let monitor = ReachabilityMonitor()
        let fleet = FleetSync(store: fresh, reachability: monitor, session: session)
        let seed = try #require(URL(string: "http://127.0.0.1:\(port)"))
        let snapshot = try await fleet.refresh(seed: seed)
        let host = try #require(snapshot.hosts.first(where: { $0.hostId == "host-mac-mini" }))
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while try await fresh.loadTask(hostId: host.hostId, taskId: "task-42") == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        await monitor.setTailscaleAvailability(.unavailable)
        let cached = try await fleet.taskDetail(host: host, taskId: "task-42")
        #expect(cached.source == .offline)
        #expect(cached.detail == (try ProntoJSON.decoder().decode(TaskDetail.self, from: detail)))
        #expect(calls.withLock { $0.filter { $0 == "/v1/tasks/task-42" }.count } == 1)
    }
}

@Test func permissionIntentRunsAgainstLocalFallbackStoreWithoutAppGroup() async throws {
    let health = try fixture("health")
    let hostId = "host-mac-mini"
    let taskId = "task-42"
    let permissionId = "permission-1"
    let observed = Mutex<[ObservedRequest]>([])
    try await withBridge(port: 49128, handler: { request in
        let captured = ObservedRequest(request)
        observed.withLock { $0.append(captured) }
        if captured.path == "/v1/health" { return (200, health) }
        return (200, Data(#"{"ok":true}"#.utf8))
    }) { seededStore, session in
        let support = FileManager.default.temporaryDirectory
            .appending(component: UUID().uuidString, directoryHint: .isDirectory)
        defer { try? FileManager.default.removeItem(at: support) }
        let fallbackStore = try OfflineSnapshotStore(appGroupDirectory: nil, applicationSupportDirectory: support)
        #expect(fallbackStore.location == .applicationSupport)
        let seededFleet = try #require(await seededStore.loadFleet())
        try await fallbackStore.saveFleet(seededFleet)

        let response = PermissionResponse(agentId: taskId, behavior: .allow)
        try await IntentExecutor(store: fallbackStore, session: session).respond(
            hostId: hostId, taskId: taskId, permissionId: permissionId, response: response
        )
        let requests = observed.withLock { $0 }
        #expect(requests.map(\.method) == ["GET", "POST"])
        #expect(requests.map(\.path) == ["/v1/health", "/v1/permissions/permission-1/respond"])
        let payload = try #require(requests.last?.body)
        #expect(try ProntoJSON.decoder().decode(PermissionResponse.self, from: payload) == response)
        let fleet = try #require(await fallbackStore.loadFleet())
        let feed = try #require(fleet.feeds.first(where: { $0.hostId == hostId }))
        #expect(!feed.pendingPermissions.contains(where: { $0.id == permissionId }))
        #expect(try await fallbackStore.loadIntentFeedback(hostId: hostId) == nil)
    }
}
