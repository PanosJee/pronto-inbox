import Foundation

public enum PermissionKind: String, Codable, Hashable, Sendable {
    case command, diff, question, other
}

public struct PendingPermission: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let agentId: String
    public let hostId: String
    public let requestedAt: Date
    public let kind: PermissionKind
    public let summary: String
    public let command: String?
    public let diff: String?
    public let questions: [Question]?

    public init(
        id: String, agentId: String, hostId: String, requestedAt: Date, kind: PermissionKind,
        summary: String, command: String? = nil, diff: String? = nil, questions: [Question]? = nil
    ) {
        self.id = id
        self.agentId = agentId
        self.hostId = hostId
        self.requestedAt = requestedAt
        self.kind = kind
        self.summary = summary
        self.command = command
        self.diff = diff
        self.questions = questions
    }
}

public struct Question: Codable, Equatable, Identifiable, Sendable {
    public let id: String
    public let prompt: String
    public let options: [String]
    public let multiple: Bool

    public init(id: String, prompt: String, options: [String], multiple: Bool) {
        self.id = id
        self.prompt = prompt
        self.options = options
        self.multiple = multiple
    }
}

public struct PermissionResponse: Codable, Equatable, Sendable {
    public enum Behavior: String, Codable, Sendable {
        case allow, deny
    }

    public let agentId: String
    public let behavior: Behavior
    public let message: String?
    public let answers: [String: [String]]?

    /// Answers are only sent with an allowance; denials may include a message.
    public init(agentId: String, behavior: Behavior, message: String? = nil, answers: [String: [String]]? = nil) {
        self.agentId = agentId
        self.behavior = behavior
        self.message = message
        self.answers = behavior == .allow ? answers : nil
    }

    public init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        agentId = try values.decode(String.self, forKey: .agentId)
        behavior = try values.decode(Behavior.self, forKey: .behavior)
        message = try values.decodeIfPresent(String.self, forKey: .message)
        if behavior == .deny && values.contains(.answers) {
            throw DecodingError.dataCorruptedError(forKey: .answers, in: values, debugDescription: "A denial cannot carry answers.")
        }
        answers = try values.decodeIfPresent([String: [String]].self, forKey: .answers)
    }
}

public enum TaskAction: Codable, Equatable, Sendable {
    case stop, markRead, keepUnread, archive, unarchive
    case reply(text: String)

    private enum Name: String, Codable {
        case stop, archive, unarchive, reply
        case markRead = "mark_read"
        case keepUnread = "keep_unread"
    }

    private enum CodingKeys: String, CodingKey {
        case action, text
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        switch try container.decode(Name.self, forKey: .action) {
        case .stop: self = .stop
        case .markRead: self = .markRead
        case .keepUnread: self = .keepUnread
        case .archive: self = .archive
        case .unarchive: self = .unarchive
        case .reply: self = try .reply(text: container.decode(String.self, forKey: .text))
        }
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        let name: Name
        switch self {
        case .stop: name = .stop
        case .markRead: name = .markRead
        case .keepUnread: name = .keepUnread
        case .archive: name = .archive
        case .unarchive: name = .unarchive
        case .reply(let text):
            name = .reply
            try container.encode(text, forKey: .text)
        }
        try container.encode(name, forKey: .action)
    }
}

public struct MutationResult: Codable, Equatable, Sendable {
    public let ok: Bool

    public init() {
        ok = true
    }
}

public struct APIError: Error, Codable, Equatable, Sendable {
    public let error: String
    public let message: String

    public init(error: String, message: String) {
        self.error = error
        self.message = message
    }
}

public struct DeviceRegistration: Codable, Equatable, Sendable {
    public enum Environment: String, Codable, Sendable {
        case production, sandbox
    }

    public let deviceId: String
    public let bundleId: String
    public let environment: Environment
    public let alertToken: String?
    public let liveActivityStartToken: String?
    public let activityTokens: [String: String]?

    public init(
        deviceId: String, bundleId: String, environment: Environment, alertToken: String? = nil,
        liveActivityStartToken: String? = nil, activityTokens: [String: String]? = nil
    ) {
        self.deviceId = deviceId
        self.bundleId = bundleId
        self.environment = environment
        self.alertToken = alertToken
        self.liveActivityStartToken = liveActivityStartToken
        self.activityTokens = activityTokens
    }
}
