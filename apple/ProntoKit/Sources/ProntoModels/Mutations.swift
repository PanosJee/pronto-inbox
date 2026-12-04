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

    public enum BinaryPermissionMode: Equatable, Sendable {
        case directApproval
        case binaryQuestion(questionId: String, positiveOption: String, negativeOption: String)

        public var positiveLabel: String {
            switch self {
            case .directApproval: "Allow"
            case .binaryQuestion(_, let positiveOption, _): positiveOption
            }
        }

        public var negativeLabel: String {
            switch self {
            case .directApproval: "Deny"
            case .binaryQuestion(_, _, let negativeOption): negativeOption
            }
        }

        public func response(agentId: String, approve: Bool) -> PermissionResponse {
            switch self {
            case .directApproval:
                PermissionResponse(agentId: agentId, behavior: approve ? .allow : .deny)
            case .binaryQuestion(let questionId, let positiveOption, let negativeOption):
                PermissionResponse(
                    agentId: agentId,
                    behavior: .allow,
                    answers: [questionId: [approve ? positiveOption : negativeOption]]
                )
            }
        }
    }

    public var hasMultipleAnswers: Bool {
        guard let questions, !questions.isEmpty else { return false }
        return questions.count > 1 || questions.contains(where: \.multiple)
    }

    public var binaryMode: BinaryPermissionMode? {
        guard let questions, !questions.isEmpty else {
            return kind == .question ? nil : .directApproval
        }
        guard questions.count == 1,
              let question = questions.first,
              !question.multiple,
              question.options.count == 2 else {
            return nil
        }

        var positive: String?
        var negative: String?
        for option in question.options {
            switch Self.classifyBinaryOption(option) {
            case true?:
                guard positive == nil else { return nil }
                positive = option
            case false?:
                guard negative == nil else { return nil }
                negative = option
            case nil:
                return nil
            }
        }
        guard let positive, let negative else { return nil }
        return .binaryQuestion(questionId: question.id, positiveOption: positive, negativeOption: negative)
    }

    private static func classifyBinaryOption(_ option: String) -> Bool? {
        let normalized = option
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased()
            .replacingOccurrences(of: #"[.!?:;]+$"#, with: "", options: .regularExpression)
        guard !normalized.isEmpty else { return nil }

        let positives = ["yes", "y", "allow", "approve", "accept", "confirm", "continue", "proceed", "ok", "true"]
        let negatives = ["no", "n", "deny", "reject", "decline", "cancel", "stop", "false"]
        let leadingPositive = ["yes", "allow", "approve", "accept", "confirm", "continue", "proceed"]
        let leadingNegative = ["no", "deny", "reject", "decline", "cancel", "stop"]

        if positives.contains(normalized) { return true }
        if negatives.contains(normalized) { return false }
        if leadingPositive.contains(where: { normalized.hasPrefix("\($0) ") || normalized.hasPrefix("\($0),") }) {
            return true
        }
        if leadingNegative.contains(where: { normalized.hasPrefix("\($0) ") || normalized.hasPrefix("\($0),") }) {
            return false
        }
        return nil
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
