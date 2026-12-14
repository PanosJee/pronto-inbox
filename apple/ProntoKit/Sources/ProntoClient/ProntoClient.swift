import Foundation
import ProntoModels

public nonisolated enum ProntoClientError: LocalizedError, Sendable {
    case tailscaleUnavailable
    case hostUnreachable(hostId: String, underlying: any Error)
    case paseoSetupRequired
    case paseoOffline
    case httpError(status: Int, body: Data)
    case decodingError(underlying: any Error)
    case permissionAlreadyResolved
    case invalidSeed
    case invalidIdentifier
    case invalidResponse
    case invalidEventStreamContentType
    case streamLimitExceeded
    case backgroundSessionUnsupported

    public var errorDescription: String? {
        switch self {
        case .tailscaleUnavailable: "Network unavailable — check Tailscale."
        case let .hostUnreachable(hostId, _): "Host unreachable — check Tailscale or wake \(hostId)."
        case .paseoSetupRequired: "Open Paseo on the host to connect the bridge."
        case .paseoOffline: "The local Paseo daemon is unavailable."
        case let .httpError(status, _): "The bridge returned HTTP \(status)."
        case .decodingError: "The bridge returned invalid data."
        case .permissionAlreadyResolved: "This permission has already been resolved."
        case .invalidSeed: "Enter a MagicDNS hostname or HTTPS bridge URL."
        case .invalidIdentifier: "The bridge resource ID is invalid."
        case .invalidResponse: "The bridge did not return an HTTP response."
        case .invalidEventStreamContentType: "The bridge did not return an event stream."
        case .streamLimitExceeded: "The event stream exceeded the client’s buffer limit."
        case .backgroundSessionUnsupported: "Pronto requires a foreground network session."
        }
    }
}

public nonisolated struct ProntoClient: Sendable {
    public let baseURL: URL
    public let hostId: String?

    private let session: URLSession
    private let timeout: TimeInterval
    private let isBackgroundSession: Bool

    @usableFromInline
    internal static let privateSession: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        return URLSession(configuration: configuration)
    }()

    public init(baseURL: URL, hostId: String? = nil, session: URLSession = ProntoClient.privateSession, timeout: TimeInterval = 6) {
        self.baseURL = baseURL
        self.hostId = hostId
        self.session = session
        self.timeout = timeout
        self.isBackgroundSession = self.session.configuration.identifier != nil
    }

    /// Expands a short MagicDNS name and supplies the Pronto port when omitted.
    /// A complete hostname or URL is not suffixed with the tailnet name.
    public static func normalizeSeed(_ seed: String, tailnet: String? = nil) throws -> URL {
        let input = seed.trimmingCharacters(in: .whitespacesAndNewlines)
        let isFullURL = input.contains("://")
        guard !input.isEmpty,
              input.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil,
              var components = URLComponents(string: isFullURL ? input : "https://\(input)"),
              isBridgeURL(components), let host = components.host,
              isFullURL || components.path.isEmpty || components.path == "/"
        else { throw ProntoClientError.invalidSeed }

        if !isFullURL, let tailnet, !host.contains("."), !host.contains(":"), host.lowercased() != "localhost" {
            let name = tailnet.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !name.isEmpty {
                let suffix = name.hasSuffix(".ts.net") ? name : "\(name).ts.net"
                guard suffix.split(separator: ".", omittingEmptySubsequences: false).allSatisfy(isDNSLabel),
                      isDNSLabel(host[...]) else { throw ProntoClientError.invalidSeed }
                components.host = "\(host).\(suffix)"
            }
        }
        components.scheme = components.scheme?.lowercased()
        components.port = components.port ?? 6789
        if components.path == "/" { components.path = "" }
        guard let url = components.url else { throw ProntoClientError.invalidSeed }
        return url
    }

    public func health() async throws -> Health { try await get("health") }
    public func hosts() async throws -> Hosts { try await get("hosts") }
    public func feed() async throws -> Feed { try await get("feed") }

    public func taskDetail(taskId: String, summary: TaskDetailSummaryMode? = nil) async throws -> TaskDetail {
        let query = summary.map { [URLQueryItem(name: "summary", value: $0.rawValue)] } ?? []
        return try await get("tasks", Self.identifier(taskId), query: query)
    }

    public func taskSummary(taskId: String, refresh: Bool = false) async throws -> SessionSummary {
        var req = try request(["tasks", Self.identifier(taskId), "summary"], timeout: max(timeout, 35))
        if refresh {
            req.httpMethod = "POST"
        }
        return try await execute(req)
    }

    public func taskMedia(taskId: String, mediaId: String) async throws -> Data {
        let request = try request(
            ["tasks", Self.identifier(taskId), "media", Self.identifier(mediaId)],
            accept: "image/*",
            timeout: max(timeout, 15)
        )
        return try await executeRaw(request, maxBytes: 15 * 1024 * 1024)
    }

    public func respond(permissionId: String, response: PermissionResponse) async throws -> MutationResult {
        try await post("permissions", Self.identifier(permissionId), "respond", body: response, isPermissionResponse: true)
    }

    public func action(taskId: String, action: TaskAction) async throws -> MutationResult {
        try await post("tasks", Self.identifier(taskId), "action", body: action)
    }

    public func registerDevice(_ registration: DeviceRegistration) async throws -> MutationResult {
        try await post("devices", body: registration)
    }

    /// Opens a fresh stream. Reconnect and refresh the current feed after it terminates;
    /// bridge event IDs are not a replay cursor and may reset on restart.
    public func events() -> AsyncThrowingStream<ProntoSSEEvent, Error> {
        AsyncThrowingStream(bufferingPolicy: .bufferingOldest(8)) { continuation in
            let producer = Task {
                do {
                    try await consumeEvents(continuation)
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: transportError(error))
                }
            }
            continuation.onTermination = { _ in producer.cancel() }
        }
    }

    private func consumeEvents(_ continuation: AsyncThrowingStream<ProntoSSEEvent, Error>.Continuation) async throws {
        // Let the state layer's 20s/45s heartbeat watchdog decide host liveness first.
        let request = try request(["events"], accept: "text/event-stream", timeout: max(timeout, 55))
        let (bytes, response) = try await session.bytes(for: request, delegate: NoRedirects.shared)
        let task = bytes.task
        defer { task.cancel() }
        try await withTaskCancellationHandler {
            guard let http = response as? HTTPURLResponse else { throw ProntoClientError.invalidResponse }
            guard http.statusCode == 200 else {
                var body = Data()
                for try await byte in bytes {
                    body.append(byte)
                    if body.count == 64 * 1024 { break }
                }
                throw ProntoClientError.httpError(status: http.statusCode, body: body)
            }
            guard http.mimeType?.lowercased() == "text/event-stream" else {
                throw ProntoClientError.invalidEventStreamContentType
            }
            var parser = SSEParser()
            for try await byte in bytes {
                guard let event = try parser.append(byte) else { continue }
                switch continuation.yield(event) {
                case .enqueued: break
                case .dropped: throw ProntoClientError.streamLimitExceeded
                case .terminated: return
                @unknown default: return
                }
            }
        } onCancel: {
            task.cancel()
        }
    }

    func get<Value: Decodable>(_ path: String..., query: [URLQueryItem] = []) async throws -> Value {
        try await execute(request(path, query: query, timeout: timeout))
    }

    func post<Value: Decodable>(
        _ path: String..., body: some Encodable, isPermissionResponse: Bool = false
    ) async throws -> Value {
        var request = try request(path, timeout: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try ProntoJSON.encoder().encode(body)
        return try await execute(request, isPermissionResponse: isPermissionResponse)
    }

    private func execute<Value: Decodable>(_ request: URLRequest, isPermissionResponse: Bool = false) async throws -> Value {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request, delegate: NoRedirects.shared)
        } catch { throw transportError(error) }
        guard let http = response as? HTTPURLResponse else { throw ProntoClientError.invalidResponse }
        let decoder = ProntoJSON.decoder()
        guard (200..<300).contains(http.statusCode) else {
            if isPermissionResponse, http.statusCode == 409,
               (try? decoder.decode(APIError.self, from: data))?.error == "permission_already_resolved" {
                throw ProntoClientError.permissionAlreadyResolved
            }
            throw ProntoClientError.httpError(status: http.statusCode, body: data)
        }
        do { return try decoder.decode(Value.self, from: data) }
        catch { throw ProntoClientError.decodingError(underlying: error) }
    }

    private func executeRaw(_ request: URLRequest, maxBytes: Int) async throws -> Data {
        let (data, response): (Data, URLResponse)
        do {
            (data, response) = try await session.data(for: request, delegate: NoRedirects.shared)
        } catch { throw transportError(error) }
        guard let http = response as? HTTPURLResponse else { throw ProntoClientError.invalidResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw ProntoClientError.httpError(status: http.statusCode, body: data)
        }
        guard !data.isEmpty, data.count <= maxBytes else {
            throw ProntoClientError.invalidResponse
        }
        return data
    }

    private func request(
        _ path: [String], query: [URLQueryItem] = [], accept: String = "application/json", timeout: TimeInterval
    ) throws -> URLRequest {
        // URLSession background tasks follow redirects regardless of their delegate.
        guard !isBackgroundSession else { throw ProntoClientError.backgroundSessionUnsupported }
        guard let components = URLComponents(url: baseURL, resolvingAgainstBaseURL: true), Self.isBridgeURL(components)
        else { throw ProntoClientError.invalidSeed }
        var url = path.reduce(baseURL.absoluteURL.appendingPathComponent("v1")) { $0.appendingPathComponent($1) }
        if !query.isEmpty {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
                throw ProntoClientError.invalidSeed
            }
            components.queryItems = query
            // The bridge parses form-style queries, where a bare plus means a space.
            components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            guard let queryURL = components.url else { throw ProntoClientError.invalidSeed }
            url = queryURL
        }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        request.httpShouldHandleCookies = false
        request.setValue(accept, forHTTPHeaderField: "Accept")
        return request
    }

    private func transportError(_ error: any Error) -> any Error {
        if Task.isCancelled || error is CancellationError { return CancellationError() }
        if error is ProntoClientError { return error }
        if let error = error as? URLError {
            switch error.code {
            case .cancelled: return CancellationError()
            case .notConnectedToInternet, .dataNotAllowed: return ProntoClientError.tailscaleUnavailable
            default: break
            }
        }
        return ProntoClientError.hostUnreachable(hostId: hostId ?? baseURL.host() ?? "bridge", underlying: error)
    }

    private static func isBridgeURL(_ components: URLComponents) -> Bool {
        guard let scheme = components.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil
        else { return false }
        if scheme == "http" && !["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()) {
            return false
        }
        return components.port.map { (1...65535).contains($0) } ?? true
    }

    private static func isDNSLabel(_ label: Substring) -> Bool {
        (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
            label.utf8.allSatisfy { isASCIIAlphanumeric($0) || $0 == 45 }
    }

    private static func identifier(_ id: String) throws -> String {
        func isInitial(_ byte: UInt8) -> Bool { isASCIIAlphanumeric(byte) || byte == 45 || byte == 95 }
        let bytes = id.utf8
        guard let first = bytes.first, isInitial(first), bytes.count <= 128,
              bytes.dropFirst().allSatisfy({ isInitial($0) || $0 == 46 })
        else { throw ProntoClientError.invalidIdentifier }
        return id
    }

    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }
}

public nonisolated enum TaskDetailSummaryMode: String, Sendable {
    case sync, async, cached, none
}

private nonisolated final class NoRedirects: NSObject, URLSessionTaskDelegate {
    static let shared = NoRedirects()

    func urlSession(
        _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) {
        // A 307/308 could forward a permission decision, reply or APNs token.
        completionHandler(nil)
    }
}
