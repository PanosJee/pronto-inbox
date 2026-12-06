import Foundation

#if os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
#endif

public enum ActivityPhase: String, Codable, Hashable, Sendable {
    case running, waitingPermission, completed, failed, canceled, offline
}

/// The push payload never includes permission text, commands, or diffs.
public struct PushPermissionSummary: Codable, Hashable, Identifiable, Sendable {
    public let id: String
    public let kind: PermissionKind

    public init(id: String, kind: PermissionKind) {
        self.id = id
        self.kind = kind
    }
}

public struct PushHostEvent: Codable, Equatable, Sendable {
    public enum EventType: String, Codable, Sendable {
        case turnStarted = "turn_started"
        case permissionRequested = "permission_requested"
        case permissionResolved = "permission_resolved"
        case turnFinished = "turn_finished"
        case taskClosed = "task_closed"
        case hostHeartbeat = "host_heartbeat"
    }

    public let hostId: String
    public let hostName: String
    public let eventType: EventType
    /// Present on task events; a host heartbeat has no task payload.
    public let taskId: String?
    public let title: String?
    public let projectName: String?
    public let phase: ActivityPhase?
    public let turnStartedAt: Date?
    public let contextUsageRatio: Double?
    public let permissionSummary: PushPermissionSummary?
    public let outcome: TurnOutcome?
    public let model: String?
    public let branch: String?
    public let planCompleted: Int?
    public let planTotal: Int?
    public let planLabel: String?
    public let linesAdded: Int?
    public let linesRemoved: Int?
    public let activeSubtasks: Int?
    public let staleAfterSeconds: Int
    public let sentAt: Date
}

/// ActivityKit decodes APNs content state with default Codable settings. Keep its UTC
/// RFC 3339 timestamps as strings; `Date` would expect numeric Foundation timestamps there.
public struct ActivityContentState: Codable, Hashable, Sendable {
    public var hostName: String
    public var title: String?
    public var projectName: String?
    public var phase: ActivityPhase
    public var turnStartedAt: String?
    public var lastSeenAt: String
    public var contextUsageRatio: Double?
    public var permissionSummary: PushPermissionSummary?
    public var intentFeedback: String?
    public var model: String?
    public var branch: String?
    public var planCompleted: Int?
    public var planTotal: Int?
    public var planLabel: String?
    public var linesAdded: Int?
    public var linesRemoved: Int?
    public var activeSubtasks: Int?

    public init(
        hostName: String, title: String? = nil, projectName: String? = nil, phase: ActivityPhase,
        turnStartedAt: String? = nil, lastSeenAt: String, contextUsageRatio: Double? = nil,
        permissionSummary: PushPermissionSummary? = nil, intentFeedback: String? = nil,
        model: String? = nil, branch: String? = nil,
        planCompleted: Int? = nil, planTotal: Int? = nil, planLabel: String? = nil,
        linesAdded: Int? = nil, linesRemoved: Int? = nil, activeSubtasks: Int? = nil
    ) {
        self.hostName = hostName
        self.title = title
        self.projectName = projectName
        self.phase = phase
        self.turnStartedAt = turnStartedAt
        self.lastSeenAt = lastSeenAt
        self.contextUsageRatio = contextUsageRatio
        self.permissionSummary = permissionSummary
        self.intentFeedback = intentFeedback
        self.model = model
        self.branch = branch
        self.planCompleted = planCompleted
        self.planTotal = planTotal
        self.planLabel = planLabel
        self.linesAdded = linesAdded
        self.linesRemoved = linesRemoved
        self.activeSubtasks = activeSubtasks
    }
}

#if os(iOS) && !targetEnvironment(macCatalyst)
public struct ProntoActivityAttributes: ActivityAttributes, Equatable, Sendable {
    public typealias ContentState = ActivityContentState

    public let hostId: String
    public let taskId: String

    public init(hostId: String, taskId: String) {
        self.hostId = hostId
        self.taskId = taskId
    }
}
#endif
