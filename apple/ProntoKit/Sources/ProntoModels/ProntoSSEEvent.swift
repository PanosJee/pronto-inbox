import Foundation

public enum TurnOutcome: String, Codable, Sendable {
    case completed, failed, canceled
}

/// The v1 event envelope. Its ID is scoped to the source bridge process, not the payload host.
public struct ProntoSSEEvent: Codable, Equatable, Identifiable, Sendable {
    public enum Name: String, Codable, Sendable {
        case heartbeat
        case feedPatch = "feed_patch"
        case permissionRequested = "permission_requested"
        case permissionResolved = "permission_resolved"
        case turnStarted = "turn_started"
        case turnFinished = "turn_finished"
        case hostChanged = "host_changed"
    }

    public struct Heartbeat: Codable, Equatable, Sendable {
        public let hostId: String
        public let serverTime: Date

        public init(hostId: String, serverTime: Date) {
            self.hostId = hostId
            self.serverTime = serverTime
        }
    }

    public struct PermissionResolved: Codable, Equatable, Sendable {
        public let hostId: String
        public let agentId: String
        public let permissionId: String

        public init(hostId: String, agentId: String, permissionId: String) {
            self.hostId = hostId
            self.agentId = agentId
            self.permissionId = permissionId
        }
    }

    public struct TurnStarted: Codable, Equatable, Sendable {
        public let hostId: String
        public let taskId: String
        public let turnStartedAt: Date

        public init(hostId: String, taskId: String, turnStartedAt: Date) {
            self.hostId = hostId
            self.taskId = taskId
            self.turnStartedAt = turnStartedAt
        }
    }

    public struct TurnFinished: Codable, Equatable, Sendable {
        public let hostId: String
        public let taskId: String
        public let turnEndedAt: Date
        public let outcome: TurnOutcome

        public init(hostId: String, taskId: String, turnEndedAt: Date, outcome: TurnOutcome) {
            self.hostId = hostId
            self.taskId = taskId
            self.turnEndedAt = turnEndedAt
            self.outcome = outcome
        }
    }

    public enum Payload: Equatable, Sendable {
        case heartbeat(Heartbeat)
        case feedPatch(Feed)
        case permissionRequested(PendingPermission)
        case permissionResolved(PermissionResolved)
        case turnStarted(TurnStarted)
        case turnFinished(TurnFinished)
        case hostChanged(Host)
    }

    public let id: UInt64
    public let payload: Payload

    /// For `host_changed`, this is the changed host, not necessarily the source bridge.
    public var hostId: String {
        switch payload {
        case .heartbeat(let value): value.hostId
        case .feedPatch(let value): value.hostId
        case .permissionRequested(let value): value.hostId
        case .permissionResolved(let value): value.hostId
        case .turnStarted(let value): value.hostId
        case .turnFinished(let value): value.hostId
        case .hostChanged(let value): value.hostId
        }
    }

    public init(id: UInt64, payload: Payload) {
        self.id = id
        self.payload = payload
    }

    /// Decode the JSON `data:` field of an SSE frame using its separately parsed name and ID.
    public init(id: UInt64, name: Name, data: Data, decoder: JSONDecoder = ProntoJSON.decoder()) throws {
        self.id = id
        payload = try Self.decodePayload(named: name, from: .json(data, decoder))
    }

    private enum CodingKeys: String, CodingKey {
        case id, event, data
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        id = try values.decode(UInt64.self, forKey: .id)
        let name = try values.decode(Name.self, forKey: .event)
        payload = try Self.decodePayload(named: name, from: .field(values))
    }

    public func encode(to encoder: any Encoder) throws {
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(id, forKey: .id)
        let name: Name
        switch payload {
        case .heartbeat(let value):
            name = .heartbeat
            try values.encode(value, forKey: .data)
        case .feedPatch(let value):
            name = .feedPatch
            try values.encode(value, forKey: .data)
        case .permissionRequested(let value):
            name = .permissionRequested
            try values.encode(value, forKey: .data)
        case .permissionResolved(let value):
            name = .permissionResolved
            try values.encode(value, forKey: .data)
        case .turnStarted(let value):
            name = .turnStarted
            try values.encode(value, forKey: .data)
        case .turnFinished(let value):
            name = .turnFinished
            try values.encode(value, forKey: .data)
        case .hostChanged(let value):
            name = .hostChanged
            try values.encode(value, forKey: .data)
        }
        try values.encode(name, forKey: .event)
    }

    private enum DataSource {
        case field(KeyedDecodingContainer<CodingKeys>)
        case json(Data, JSONDecoder)

        func decode<T: Decodable>(_ type: T.Type) throws -> T {
            switch self {
            case .field(let values): try values.decode(type, forKey: .data)
            case .json(let data, let decoder): try decoder.decode(type, from: data)
            }
        }
    }

    private static func decodePayload(named name: Name, from source: DataSource) throws -> Payload {
        switch name {
        case .heartbeat: try .heartbeat(source.decode(Heartbeat.self))
        case .feedPatch: try .feedPatch(source.decode(Feed.self))
        case .permissionRequested: try .permissionRequested(source.decode(PendingPermission.self))
        case .permissionResolved: try .permissionResolved(source.decode(PermissionResolved.self))
        case .turnStarted: try .turnStarted(source.decode(TurnStarted.self))
        case .turnFinished: try .turnFinished(source.decode(TurnFinished.self))
        case .hostChanged: try .hostChanged(source.decode(Host.self))
        }
    }
}
