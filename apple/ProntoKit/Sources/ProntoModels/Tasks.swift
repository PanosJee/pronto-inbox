import Foundation

public struct TaskSummary: Codable, Equatable, Identifiable, Sendable {
    public enum Lane: String, Codable, Sendable {
        case waiting, running, review, done, archived
    }

    public enum Status: String, Codable, Sendable {
        case idle, running, waitingPermission, completed, failed, canceled, archived
    }

    public struct SubtaskCounts: Codable, Equatable, Sendable {
        public let running: Int
        public let waiting: Int
        public let failed: Int
        public let done: Int

        public init(running: Int, waiting: Int, failed: Int, done: Int) {
            self.running = running
            self.waiting = waiting
            self.failed = failed
            self.done = done
        }
    }

    public let id: String
    public let hostId: String
    public let lane: Lane
    public let status: Status
    public let failed: Bool
    public let title: String
    public let projectName: String?
    public let projectColor: String?
    public let projectIcon: String?
    public let workspaceName: String?
    public let provider: String?
    public let model: String?
    public let thinkingLevel: String?
    public let mode: String?
    public let turnStartedAt: Date?
    public let turnEndedAt: Date?
    public let waitingSince: Date?
    public let contextUsageRatio: Double?
    public let planSummary: PlanSummary?
    public let subtaskCounts: SubtaskCounts
    public let parentId: String?
    public let isSubagentReadOnly: Bool
    public let unread: Bool
    public var topPermission: PendingPermission?
    public let lastError: String?
    public let linesAdded: Int?
    public let linesRemoved: Int?

    public init(
        id: String, hostId: String, lane: Lane, status: Status, failed: Bool, title: String,
        projectName: String? = nil, projectColor: String? = nil, projectIcon: String? = nil,
        workspaceName: String? = nil, provider: String? = nil, model: String? = nil,
        thinkingLevel: String? = nil, mode: String? = nil, turnStartedAt: Date? = nil,
        turnEndedAt: Date? = nil, waitingSince: Date? = nil, contextUsageRatio: Double? = nil,
        planSummary: PlanSummary? = nil, subtaskCounts: SubtaskCounts, parentId: String? = nil,
        isSubagentReadOnly: Bool, unread: Bool, topPermission: PendingPermission? = nil, lastError: String? = nil,
        linesAdded: Int? = nil, linesRemoved: Int? = nil
    ) {
        self.id = id
        self.hostId = hostId
        self.lane = lane
        self.status = status
        self.failed = failed
        self.title = title
        self.projectName = projectName
        self.projectColor = projectColor
        self.projectIcon = projectIcon
        self.workspaceName = workspaceName
        self.provider = provider
        self.model = model
        self.thinkingLevel = thinkingLevel
        self.mode = mode
        self.turnStartedAt = turnStartedAt
        self.turnEndedAt = turnEndedAt
        self.waitingSince = waitingSince
        self.contextUsageRatio = contextUsageRatio
        self.planSummary = planSummary
        self.subtaskCounts = subtaskCounts
        self.parentId = parentId
        self.isSubagentReadOnly = isSubagentReadOnly
        self.unread = unread
        self.topPermission = topPermission
        self.lastError = lastError
        self.linesAdded = linesAdded
        self.linesRemoved = linesRemoved
    }
}

public struct PlanSummary: Codable, Equatable, Sendable {
    public let completed: Int
    public let total: Int
    public let label: String?
}

public struct SessionSummary: Codable, Equatable, Sendable {
    public enum Status: String, Codable, Sendable {
        case ready, pending, unavailable, failed
    }

    public enum Source: String, Codable, Sendable {
        case localModel = "local_model"
        case runningAgent = "running_agent"
        case fallback
    }

    public let status: Status
    public let headline: String?
    public let bullets: [String]
    public let nextStep: String?
    public let source: Source?
    public let provider: String?
    public let model: String?
    public let generatedAt: Date?
    public let fingerprint: String?
    public let error: String?

    public init(
        status: Status,
        headline: String? = nil,
        bullets: [String],
        nextStep: String? = nil,
        source: Source? = nil,
        provider: String? = nil,
        model: String? = nil,
        generatedAt: Date? = nil,
        fingerprint: String? = nil,
        error: String? = nil
    ) {
        self.status = status
        self.headline = headline
        self.bullets = bullets
        self.nextStep = nextStep
        self.source = source
        self.provider = provider
        self.model = model
        self.generatedAt = generatedAt
        self.fingerprint = fingerprint
        self.error = error
    }
}

public struct TaskDetail: Codable, Equatable, Identifiable, Sendable {
    public var summary: TaskSummary
    public let properties: TaskProperties
    public let usage: Usage
    public let activity: TaskActivity
    public let workSummary: WorkSummary
    public let firstPrompt: String?
    public let lastReply: String?
    public let subtasks: [TaskSummary]
    public let timeline: [TimelineEntry]
    public var sessionSummary: SessionSummary?

    public var id: String { summary.id }
    public var hostId: String { summary.hostId }

    public init(
        summary: TaskSummary, properties: TaskProperties, usage: Usage,
        activity: TaskActivity, workSummary: WorkSummary, firstPrompt: String? = nil,
        lastReply: String? = nil, subtasks: [TaskSummary], timeline: [TimelineEntry],
        sessionSummary: SessionSummary? = nil
    ) {
        self.summary = summary
        self.properties = properties
        self.usage = usage
        self.activity = activity
        self.workSummary = workSummary
        self.firstPrompt = firstPrompt
        self.lastReply = lastReply
        self.subtasks = subtasks
        self.timeline = timeline
        self.sessionSummary = sessionSummary
    }

    private enum CodingKeys: String, CodingKey {
        case properties, usage, activity, workSummary, firstPrompt, lastReply, subtasks, timeline, sessionSummary
    }

    // Both keyed containers address the same object. The v1 schema has no `summary` key.
    public init(from decoder: any Decoder) throws {
        summary = try TaskSummary(from: decoder)
        let values = try decoder.container(keyedBy: CodingKeys.self)
        properties = try values.decode(TaskProperties.self, forKey: .properties)
        usage = try values.decode(Usage.self, forKey: .usage)
        activity = try values.decode(TaskActivity.self, forKey: .activity)
        workSummary = try values.decode(WorkSummary.self, forKey: .workSummary)
        firstPrompt = try values.decodeIfPresent(String.self, forKey: .firstPrompt)
        lastReply = try values.decodeIfPresent(String.self, forKey: .lastReply)
        subtasks = try values.decode([TaskSummary].self, forKey: .subtasks)
        timeline = try values.decode([TimelineEntry].self, forKey: .timeline)
        sessionSummary = try values.decodeIfPresent(SessionSummary.self, forKey: .sessionSummary)
    }

    public func encode(to encoder: any Encoder) throws {
        try summary.encode(to: encoder)
        var values = encoder.container(keyedBy: CodingKeys.self)
        try values.encode(properties, forKey: .properties)
        try values.encode(usage, forKey: .usage)
        try values.encode(activity, forKey: .activity)
        try values.encode(workSummary, forKey: .workSummary)
        try values.encodeIfPresent(firstPrompt, forKey: .firstPrompt)
        try values.encodeIfPresent(lastReply, forKey: .lastReply)
        try values.encode(subtasks, forKey: .subtasks)
        try values.encode(timeline, forKey: .timeline)
        try values.encodeIfPresent(sessionSummary, forKey: .sessionSummary)
    }
}

public struct TaskProperties: Codable, Equatable, Sendable {
    public struct Label: Codable, Equatable, Sendable {
        public let name: String
        public let color: String?
    }

    public let workspaceKind: String?
    public let directory: String?
    public let branch: String?
    public let gitAhead: Int?
    public let gitBehind: Int?
    public let gitDirty: Bool?
    public let linkedPrUrl: URL?
    public let linkedPrNumber: Int?
    public let labels: [Label]
    public let parentTitle: String?
    public let parentArchived: Bool?
}

public struct Usage: Codable, Equatable, Sendable {
    public let contextRatio: Double?
    public let inputTokens: Int?
    public let cachedTokens: Int?
    public let outputTokens: Int?
    public let totalCostUsd: Double?
    public let lastTurnDurationMs: Int?
}

public struct TaskActivity: Codable, Equatable, Sendable {
    public let createdAt: Date
    public let lastMessageAt: Date?
    public let turnStartedAt: Date?
    public let waitingSince: Date?
    public let lastErrorAt: Date?
}

public struct WorkSummary: Codable, Equatable, Sendable {
    public struct FileChange: Codable, Equatable, Identifiable, Sendable {
        public let path: String
        public let linesAdded: Int
        public let linesRemoved: Int

        public var id: String { path }
    }

    public let stepCount: Int
    public let toolCallCount: Int
    public let editedFileCount: Int
    public let linesAdded: Int
    public let linesRemoved: Int
    public let files: [FileChange]
}

public struct TimelineImage: Codable, Equatable, Hashable, Identifiable, Sendable {
    public let id: String
    public let mediaPath: String
    public let mimeType: String
    public let alt: String?
    public let filename: String?

    public init(id: String, mediaPath: String, mimeType: String, alt: String? = nil, filename: String? = nil) {
        self.id = id
        self.mediaPath = mediaPath
        self.mimeType = mimeType
        self.alt = alt
        self.filename = filename
    }
}

public struct TimelineEntry: Codable, Equatable, Identifiable, Sendable {
    public enum Kind: String, Codable, Sendable {
        case user, assistant, tool, plan, checklist, error
    }

    public let id: String
    public let at: Date
    public let kind: Kind
    public let title: String?
    public let text: String?
    public let diff: String?
    public let status: String?
    public let images: [TimelineImage]?

    public init(
        id: String, at: Date, kind: Kind, title: String? = nil,
        text: String? = nil, diff: String? = nil, status: String? = nil, images: [TimelineImage]? = nil
    ) {
        self.id = id
        self.at = at
        self.kind = kind
        self.title = title
        self.text = text
        self.diff = diff
        self.status = status
        self.images = images
    }
}
