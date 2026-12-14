import Foundation
import Network
import ProntoClient
import ProntoModels
import Testing

@Test func URLSessionStreamsCanonicalEventsBeforeTheHTTPBodyEnds() async throws {
    let (listener, baseURL) = try await loopbackListener()
    defer { listener.listener.cancel() }
    let fixtures = try sseFixture()
    var events = testClient(baseURL).events().makeAsyncIterator()
    let connection = try await listener.accept()
    defer { connection.cancel() }
    let request = try await receiveHeaders(connection)
    #expect(request.hasPrefix("GET /v1/events HTTP/1.1\r\n"))
    #expect(request.lowercased().contains("accept: text/event-stream"))

    try await openEventStream(connection)
    let first = Data(fixtures.wire[0].utf8)
    // End the first HTTP chunk at CR, leaving LF for the next chunk.
    try await sendChunk(first.prefix(6), to: connection)
    try await sendChunk(first.dropFirst(6), to: connection)
    #expect(try await events.next() == fixtures.events.first)

    for frame in fixtures.wire.dropFirst() {
        try await sendChunk(Data(frame.utf8), to: connection)
    }
    // EOF must not dispatch the last frame unless it has an empty separator line.
    try await sendChunk(Data(fixtures.wire[0].dropLast().utf8), to: connection)
    try await send(Data("0\r\n\r\n".utf8), to: connection)
    var received: [ProntoSSEEvent] = []
    while let event = try await events.next() { received.append(event) }
    #expect(received == Array(fixtures.events.dropFirst()))
}

@Test func cancelingStreamConsumerClosesItsURLSessionConnection() async throws {
    let (listener, baseURL) = try await loopbackListener()
    defer { listener.listener.cancel() }
    let (started, firstEvent) = AsyncStream<Void>.makeStream()
    let client = testClient(baseURL)
    let consumer = Task {
        defer { firstEvent.finish() }
        for try await _ in client.events() { firstEvent.yield() }
    }
    defer { consumer.cancel() }
    let connection = try await listener.accept()
    defer { connection.cancel() }
    _ = try await receiveHeaders(connection)
    try await openEventStream(connection)
    try await sendChunk(Data(try sseFixture().wire[0].utf8), to: connection)
    try await withDeadline {
        var iterator = started.makeAsyncIterator()
        guard await iterator.next() != nil else { throw LoopbackError.ended }
    }
    consumer.cancel()
    do {
        let (_, ended) = try await withDeadline { try await receive(connection) }
        #expect(ended)
    } catch NWError.posix(.ECONNRESET) {
        // A TCP reset also proves the client tore down the active request.
    }
}

@Test func rejectsAResponseWithoutTheEventStreamContentType() async throws {
    let (listener, baseURL) = try await loopbackListener()
    defer { listener.listener.cancel() }
    var events = testClient(baseURL).events().makeAsyncIterator()
    let connection = try await listener.accept()
    defer { connection.cancel() }
    _ = try await receiveHeaders(connection)
    try await send(Data("HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: 2\r\n\r\n{}".utf8), to: connection)
    do {
        _ = try await events.next()
        Issue.record("Treated JSON as an event stream")
    } catch ProntoClientError.invalidEventStreamContentType {}
}

@Test(arguments: [false, true])
func refusesRedirectsForReplyBodiesAndEventStreams(streaming: Bool) async throws {
    let (listener, baseURL) = try await loopbackListener()
    defer { listener.listener.cancel() }
    let client = testClient(baseURL)
    let operation = Task {
        if streaming {
            for try await _ in client.events() {}
        } else {
            _ = try await client.action(taskId: "Task.Case_1", action: .reply(text: "Private reply"))
        }
    }
    defer { operation.cancel() }
    let connection = try await listener.accept()
    defer { connection.cancel() }
    let request = try await receiveHeaders(connection)
    #expect(request.hasPrefix(streaming ? "GET /v1/events " : "POST /v1/tasks/Task.Case_1/action "))
    try await send(Data("HTTP/1.1 307 Temporary Redirect\r\nLocation: /must-not-follow\r\nContent-Length: 0\r\n\r\n".utf8), to: connection)
    do {
        try await operation.value
        Issue.record("Did not surface the blocked redirect")
    } catch let ProntoClientError.httpError(status, body) {
        #expect(status == 307)
        #expect(body.isEmpty)
    }
}

@Test(arguments: ["permission_already_resolved", "other_conflict"])
func onlyCanonicalPermissionConflictMapsToAlreadyResolved(code: String) async throws {
    let (listener, baseURL) = try await loopbackListener()
    defer { listener.listener.cancel() }
    let response = try ProntoJSON.decoder().decode(
        PermissionResponse.self, from: Data(#"{"agentId":"Task.Case_1","behavior":"allow"}"#.utf8)
    )
    let client = testClient(baseURL)
    let operation = Task { try await client.respond(permissionId: "Permission_1", response: response) }
    defer { operation.cancel() }
    let connection = try await listener.accept()
    defer { connection.cancel() }
    let request = try await receiveHeaders(connection)
    #expect(request.hasPrefix("POST /v1/permissions/Permission_1/respond "))
    let json = #"{"error":"\#(code)","message":"Permission conflict"}"#
    try await send(Data("HTTP/1.1 409 Conflict\r\nContent-Type: application/json\r\nContent-Length: \(json.utf8.count)\r\n\r\n\(json)".utf8), to: connection)
    do {
        _ = try await operation.value
        Issue.record("Accepted a permission conflict")
    } catch ProntoClientError.permissionAlreadyResolved {
        #expect(code == "permission_already_resolved")
    } catch let ProntoClientError.httpError(status, body) {
        #expect(code == "other_conflict")
        #expect(status == 409)
        #expect(body == Data(json.utf8))
    }
}

@Test(arguments: [false, true])
func taskCreationLoadsTheCanonicalOptions(selected: Bool) async throws {
    let (listener, baseURL) = try await loopbackListener()
    defer { listener.listener.cancel() }
    let fixture = try fixtureData(selected ? "task-creation-models.json" : "task-creation-projects.json")
    let expected = try ProntoJSON.decoder().decode(TaskCreationOptions.self, from: fixture)
    let projectId = try #require(expected.projects.first(where: { $0.kind == .git })?.id)
    let client = testClient(baseURL)
    let operation = Task { try await client.taskCreationOptions(target: selected ? .project(id: projectId) : nil) }
    defer { operation.cancel() }
    let connection = try await listener.accept()
    defer { connection.cancel() }
    let request = try await receiveHeaders(connection)
    let target = try #require(request.split(separator: " ").dropFirst().first)
    if selected {
        #expect(target == "/v1/task-creation?projectId=proj%2Bteam%26blue")
    } else {
        #expect(target == "/v1/task-creation")
    }
    try await sendJSON("200 OK", body: fixture, to: connection)
    #expect(try await operation.value == expected)
}

@Test func taskCreationLoadsCanonicalFolders() async throws {
    let (listener, baseURL) = try await loopbackListener()
    defer { listener.listener.cancel() }
    let fixture = try fixtureData("task-creation-folders.json")
    let expected = try ProntoJSON.decoder().decode(TaskCreationFoldersResponse.self, from: fixture)
    let client = testClient(baseURL)
    let operation = Task { try await client.taskCreationFolders(path: "/private") }
    defer { operation.cancel() }
    let connection = try await listener.accept()
    defer { connection.cancel() }
    let request = try await receiveHeaders(connection)
    let target = try #require(request.split(separator: " ").dropFirst().first)
    #expect(target == "/v1/task-creation/folders?path=/private")
    try await sendJSON("200 OK", body: fixture, to: connection)
    #expect(try await operation.value == expected)
}

@Test func taskCreationPostsOnlyTheFixtureFieldsAndReturnsTheCreatedTaskId() async throws {
    let (listener, baseURL) = try await loopbackListener()
    defer { listener.listener.cancel() }
    let fixture = try fixtureData("create-task-request.json")
    let submission = try ProntoJSON.decoder().decode(CreateTaskRequest.self, from: fixture)
    let client = testClient(baseURL)
    let operation = Task { try await client.createTask(submission) }
    defer { operation.cancel() }
    let connection = try await listener.accept()
    defer { connection.cancel() }
    let request = try await receiveHeaders(connection, includeBody: true)
    #expect(request.hasPrefix("POST /v1/tasks HTTP/1.1\r\n"))
    #expect(request.lowercased().contains("content-type: application/json"))
    let bodyStart = try #require(request.range(of: "\r\n\r\n")).upperBound
    let body = Data(request[bodyStart...].utf8)
    var sent = try #require(JSONSerialization.jsonObject(with: body) as? [String: String])
    sent["requestId"] = sent["requestId"]?.lowercased()
    #expect(sent == (try JSONSerialization.jsonObject(with: fixture) as? [String: String]))
    try await sendJSON("201 Created", body: fixtureData("create-task-result.json"), to: connection)
    #expect(try await operation.value.taskId == "task-release-review")
}

@Test(arguments: ["paseo_unavailable", "paseo_offline", "unknown"])
func taskCreationMapsOnlyCanonicalSetupAndOfflineCodes(code: String) async throws {
    let (listener, baseURL) = try await loopbackListener()
    defer { listener.listener.cancel() }
    let client = testClient(baseURL)
    let operation = Task { try await client.taskCreationOptions() }
    defer { operation.cancel() }
    let connection = try await listener.accept()
    defer { connection.cancel() }
    _ = try await receiveHeaders(connection)
    let body = Data(#"{"error":"\#(code)","message":"Unavailable"}"#.utf8)
    try await sendJSON("503 Service Unavailable", body: body, to: connection)
    do {
        _ = try await operation.value
        Issue.record("Accepted an unavailable bridge response")
    } catch ProntoClientError.paseoSetupRequired {
        #expect(code == "paseo_unavailable")
    } catch ProntoClientError.paseoOffline {
        #expect(code == "paseo_offline")
    } catch let ProntoClientError.httpError(status, returnedBody) {
        #expect(code == "unknown")
        #expect(status == 503)
        #expect(returnedBody == body)
    }
}

@Test func taskMediaFetchesRawImageBytes() async throws {
    let (listener, baseURL) = try await loopbackListener()
    defer { listener.listener.cancel() }
    let client = testClient(baseURL)
    let pngHeader = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x01])
    let operation = Task { try await client.taskMedia(taskId: "task-1", mediaId: "img-abc") }
    defer { operation.cancel() }
    let connection = try await listener.accept()
    defer { connection.cancel() }
    let request = try await receiveHeaders(connection)
    #expect(request.hasPrefix("GET /v1/tasks/task-1/media/img-abc HTTP/1.1\r\n"))
    var response = Data("HTTP/1.1 200 OK\r\nContent-Type: image/png\r\nContent-Length: \(pngHeader.count)\r\nConnection: close\r\n\r\n".utf8)
    response.append(pngHeader)
    try await send(response, to: connection)
    let received = try await operation.value
    #expect(received == pngHeader)
}

@Test func taskSummarySupportsGetAndPostRefresh() async throws {
    let (listener, baseURL) = try await loopbackListener()
    defer { listener.listener.cancel() }
    let client = testClient(baseURL)

    let getOp = Task { try await client.taskSummary(taskId: "task-1", refresh: false) }
    defer { getOp.cancel() }
    let conn1 = try await listener.accept()
    defer { conn1.cancel() }
    let req1 = try await receiveHeaders(conn1)
    #expect(req1.hasPrefix("GET /v1/tasks/task-1/summary HTTP/1.1\r\n"))
    let body1 = Data(#"{"status":"ready","headline":"Done","bullets":["Edited auth.ts"],"source":"local_model"}"#.utf8)
    try await sendJSON("200 OK", body: body1, to: conn1)
    let sum1 = try await getOp.value
    #expect(sum1.status == .ready)
    #expect(sum1.source == .localModel)
    #expect(sum1.bullets == ["Edited auth.ts"])

    let postOp = Task { try await client.taskSummary(taskId: "task-1", refresh: true) }
    defer { postOp.cancel() }
    let conn2 = try await listener.accept()
    defer { conn2.cancel() }
    let req2 = try await receiveHeaders(conn2)
    #expect(req2.hasPrefix("POST /v1/tasks/task-1/summary HTTP/1.1\r\n"))
    let body2 = Data(#"{"status":"ready","headline":"Refreshed","bullets":["Ran tests"],"source":"running_agent","provider":"omp"}"#.utf8)
    try await sendJSON("200 OK", body: body2, to: conn2)
    let sum2 = try await postOp.value
    #expect(sum2.headline == "Refreshed")
    #expect(sum2.source == .runningAgent)
    #expect(sum2.provider == "omp")
}

private func sendJSON(_ status: String, body: Data, to connection: NWConnection) async throws {
    var response = Data("HTTP/1.1 \(status)\r\nContent-Type: application/json\r\nContent-Length: \(body.count)\r\nConnection: close\r\n\r\n".utf8)
    response.append(body)
    try await send(response, to: connection)
}

private func fixtureData(_ name: String) throws -> Data {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    return try Data(contentsOf: root.appendingPathComponent("contracts/fixtures").appendingPathComponent(name))
}

private func sseFixture() throws -> (wire: [String], events: [ProntoSSEEvent]) {
    let source = String(decoding: try fixtureData("sse-events.ndjson"), as: UTF8.self)
    let decoder = ProntoJSON.decoder()
    var wire: [String] = []
    var events: [ProntoSSEEvent] = []
    for line in source.split(separator: "\n") {
        let data = Data(line.utf8)
        let event = try decoder.decode(ProntoSSEEvent.self, from: data)
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let name = try #require(object["event"] as? String)
        let payload = try JSONSerialization.data(withJSONObject: #require(object["data"]))
        wire.append("id: \(event.id)\r\nevent: \(name)\r\ndata: \(String(decoding: payload, as: UTF8.self))\r\n\r\n")
        events.append(event)
    }
    return (wire, events)
}

private func testClient(_ baseURL: URL) -> ProntoClient {
    let configuration = URLSessionConfiguration.ephemeral
    configuration.timeoutIntervalForResource = 5
    return ProntoClient(baseURL: baseURL, session: URLSession(configuration: configuration))
}

private enum LoopbackError: Error { case ended, timeout, oversizedHeaders }

private struct LoopbackListener {
    let listener: NWListener
    let connections: AsyncStream<NWConnection>

    func accept() async throws -> NWConnection {
        try await withDeadline {
            var iterator = connections.makeAsyncIterator()
            guard let connection = await iterator.next() else { throw LoopbackError.ended }
            return connection
        }
    }
}

private func loopbackListener() async throws -> (LoopbackListener, URL) {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    let listener = try NWListener(using: parameters)
    let (connections, accepted) = AsyncStream<NWConnection>.makeStream(bufferingPolicy: .bufferingOldest(1))
    let (ports, ready) = AsyncThrowingStream<NWEndpoint.Port, Error>.makeStream()
    let queue = DispatchQueue(label: "ProntoClientTests.loopback")
    listener.stateUpdateHandler = { [weak listener] state in
        switch state {
        case .ready:
            if let port = listener?.port { ready.yield(port); ready.finish() }
            else { ready.finish(throwing: LoopbackError.ended) }
        case let .failed(error): ready.finish(throwing: error); accepted.finish()
        case .cancelled: ready.finish(); accepted.finish()
        default: break
        }
    }
    listener.newConnectionHandler = { connection in
        connection.start(queue: queue)
        if case .enqueued = accepted.yield(connection) {} else { connection.cancel() }
    }
    listener.start(queue: queue)
    do {
        let port = try await withDeadline {
            var iterator = ports.makeAsyncIterator()
            guard let port = try await iterator.next() else { throw LoopbackError.ended }
            return port
        }
        let url = try #require(URL(string: "http://127.0.0.1:\(port.rawValue)"))
        return (LoopbackListener(listener: listener, connections: connections), url)
    } catch {
        listener.cancel()
        throw error
    }
}

private func receiveHeaders(_ connection: NWConnection, includeBody: Bool = false) async throws -> String {
    try await withDeadline {
        var request = Data()
        let separator = Data("\r\n\r\n".utf8)
        while request.count < 8192 {
            let (body, ended) = try await receive(connection)
            request.append(body)
            if let range = request.range(of: separator) {
                let headers = String(decoding: request[..<range.upperBound], as: UTF8.self)
                guard includeBody else { return headers }
                let field = headers.lowercased().components(separatedBy: "\r\n").first { $0.hasPrefix("content-length: ") }
                let length = try #require(field.flatMap { Int($0.dropFirst("content-length: ".count)) })
                let end = range.upperBound + length
                if request.count >= end { return String(decoding: request[..<end], as: UTF8.self) }
            }
            if ended { throw LoopbackError.ended }
        }
        throw LoopbackError.oversizedHeaders
    }
}

private func receive(_ connection: NWConnection) async throws -> (Data, Bool) {
    try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 8_192) { data, _, ended, error in
                if let error { continuation.resume(throwing: error) }
                else { continuation.resume(returning: (data ?? Data(), ended)) }
            }
        }
    } onCancel: { connection.cancel() }
}

private func openEventStream(_ connection: NWConnection) async throws {
    let response = "HTTP/1.1 200 OK\r\nContent-Type: text/event-stream; charset=utf-8\r\nTransfer-Encoding: chunked\r\n\r\n"
    try await send(Data(response.utf8), to: connection)
}

private func sendChunk(_ data: Data, to connection: NWConnection) async throws {
    var chunk = Data("\(String(data.count, radix: 16))\r\n".utf8)
    chunk.append(data)
    chunk.append(contentsOf: [13, 10])
    try await send(chunk, to: connection)
}

private func send(_ data: Data, to connection: NWConnection) async throws {
    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
        connection.send(content: data, completion: .contentProcessed { error in
            if let error { continuation.resume(throwing: error) }
            else { continuation.resume() }
        })
    }
}

private func withDeadline<Value: Sendable>(_ operation: @escaping @Sendable () async throws -> Value) async throws -> Value {
    try await withThrowingTaskGroup(of: Value.self) { group in
        group.addTask(operation: operation)
        group.addTask {
            try await Task.sleep(for: .seconds(4))
            throw LoopbackError.timeout
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() else { throw LoopbackError.ended }
        return result
    }
}
