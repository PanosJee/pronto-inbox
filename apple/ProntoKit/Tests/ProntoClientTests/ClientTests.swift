import Foundation
import ProntoModels
import Testing
@testable import ProntoClient

@Test func normalizesMagicDNSAndExplicitBridgeURLs() throws {
    #expect(try ProntoClient.normalizeSeed(" mac-mini \n").absoluteString == "https://mac-mini:6789")
    #expect(try ProntoClient.normalizeSeed("mac-mini", tailnet: "example").absoluteString == "https://mac-mini.example.ts.net:6789")
    #expect(try ProntoClient.normalizeSeed("mac-mini:443", tailnet: "example.ts.net").absoluteString == "https://mac-mini.example.ts.net:443")
    #expect(try ProntoClient.normalizeSeed("mac-mini.other.ts.net", tailnet: "example").absoluteString == "https://mac-mini.other.ts.net:6789")
    #expect(try ProntoClient.normalizeSeed("http://127.0.0.1:8123/", tailnet: "example").absoluteString == "http://127.0.0.1:8123")
}

@Test(arguments: ["", "mac mini", "ftp://mac-mini", "https://user@mac-mini", "mac-mini?query", "mac-mini:65536",
                  "http://mac-mini.example.ts.net:6789", "http://localhost.example.com", "http://100.64.0.1"])
func rejectsInvalidSeeds(seed: String) throws {
    do {
        _ = try ProntoClient.normalizeSeed(seed)
        Issue.record("Accepted invalid seed \(seed)")
    } catch ProntoClientError.invalidSeed {}
}

@Test func explicitClientConstructionCannotBypassTheLoopbackHTTPRequirement() async throws {
    let url = try #require(URL(string: "http://insecure.invalid:6789"))
    do {
        _ = try await ProntoClient(baseURL: url).action(taskId: "task-1", action: .reply(text: "Private reply"))
        Issue.record("Sent a mutation to a cleartext remote route")
    } catch ProntoClientError.invalidSeed {}
}

@Test(arguments: ["", "../task", "a/b", "a%2fb", "a?b", "a\n", ".", "café", String(repeating: "a", count: 129)])
func rejectsIDsOutsideTheWireGrammar(ID: String) async throws {
    let client = ProntoClient(baseURL: try ProntoClient.normalizeSeed("http://127.0.0.1:1"))
    do {
        _ = try await client.taskDetail(taskId: ID)
        Issue.record("Accepted invalid resource ID \(ID)")
    } catch ProntoClientError.invalidIdentifier {}
    do {
        _ = try await client.taskMedia(taskId: "task-1", mediaId: ID)
        Issue.record("Accepted invalid media ID \(ID)")
    } catch ProntoClientError.invalidIdentifier {}
}

@Test func parserFramesAcrossEveryByteAndRejectsAnIDResetWithinOneConnection() throws {
    let input = "\u{FEFF}: keepalive\r\nretry: 1\rid: 4\r\nevent: permission_requested\n" +
        "data: {\"id\":\"Permission.1\",\"agentId\":\"Agent_2\",\r" +
        "data: \"hostId\":\"Mac-Mini\",\"requestedAt\":\"2026-12-04T10:00:00Z\",\n" +
        "data: \"kind\":\"diff\",\"summary\":\"Café ☕\"}\r\n\r\n"
    var parser = SSEParser()
    let events = try input.utf8.compactMap { try parser.append($0) }
    let event = try #require(events.first)
    #expect(events.count == 1)
    #expect(event.id == 4)
    guard case let .permissionRequested(permission) = event.payload else {
        Issue.record("Wrong event type")
        return
    }
    #expect(permission.summary == "Café ☕")
    do {
        for byte in input.utf8.dropFirst(3) { _ = try parser.append(byte) }
        Issue.record("Accepted a repeated event ID within a connection")
    } catch ProntoClientError.decodingError {}

    var reconnected = SSEParser()
    let eventOnNewConnection = try input.utf8.compactMap { try reconnected.append($0) }.first
    #expect(eventOnNewConnection?.id == 4)
}

@Test(arguments: [": over limit\n", "data: 1234\ndata: 5678\ndata: 9\n"])
func parserBoundsSingleLinesAndAccumulatedData(input: String) throws {
    var parser = SSEParser(byteLimit: 10)
    do {
        for byte in input.utf8 { _ = try parser.append(byte) }
        Issue.record("Accepted an oversized stream frame")
    } catch ProntoClientError.streamLimitExceeded {}
}
