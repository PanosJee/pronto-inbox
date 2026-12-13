import Foundation
import Observation
import ProntoIntents
import ProntoModels
import ProntoState
import SwiftUI

/// Describes an in-flight mutation for a single task so busy UI stays isolated per task.
public enum ProntoPendingTaskAction: Equatable, Sendable {
    case approving
    case denying
    case stopping
    case markingRead
    case keepingUnread
    case archiving
    case unarchiving
    case replying

    public var label: String {
        switch self {
        case .approving: "Approving…"
        case .denying: "Denying…"
        case .stopping: "Stopping…"
        case .markingRead: "Marking read…"
        case .keepingUnread: "Keeping unread…"
        case .archiving: "Archiving…"
        case .unarchiving: "Restoring…"
        case .replying: "Sending…"
        }
    }
}

/// Inline action error/status feedback scoped to a specific composite task key.
public struct ProntoTaskFeedback: Equatable, Sendable {
    public let message: String
    public let isError: Bool
    public let recordedAt: Date

    public init(message: String, isError: Bool = true, recordedAt: Date = .now) {
        self.message = message
        self.isError = isError
        self.recordedAt = recordedAt
    }
}

/// Sheet payload presented when approving a permission that requires structured answers.
public struct ProntoPermissionQuestionRequest: Identifiable, Equatable, Sendable {
    public let taskKey: ProntoTaskKey
    public let taskTitle: String
    public let hostName: String
    public let isHostOffline: Bool
    public let permission: PendingPermission

    public var id: String {
        "\(taskKey.hostId)/\(taskKey.taskId)/\(permission.id)"
    }
}

/// Haptic feedback cue consumed by views via SwiftUI `.sensoryFeedback`.
public struct ProntoHapticCue: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case success
        case warning
        case error
        case selection
    }

    public let id: UUID
    public let kind: Kind

    public init(kind: Kind, id: UUID = UUID()) {
        self.id = id
        self.kind = kind
    }
}

/// A submitted permission decision, for views that play a response animation
/// (e.g. the Relay approve/deny wave ring) anchored to the card that sent it.
public struct ProntoDecisionCue: Equatable, Sendable {
    public let taskKey: ProntoTaskKey
    public let approved: Bool
    public let id: UUID

    public init(taskKey: ProntoTaskKey, approved: Bool, id: UUID = UUID()) {
        self.taskKey = taskKey
        self.approved = approved
        self.id = id
    }
}

/// Coordinates all feed and detail mutations through `ProntoAppServices` (`IntentExecutor`),
/// enforcing read-only subtask guards, structured-answer validation, per-task pending state,
/// and honest offline error surfacing.
@MainActor
@Observable
public final class ProntoTaskActionController {
    public private(set) var pendingActionByTask: [ProntoTaskKey: ProntoPendingTaskAction] = [:]
    public private(set) var feedbackByTask: [ProntoTaskKey: ProntoTaskFeedback] = [:]
    public private(set) var lastHapticCue: ProntoHapticCue?
    /// Set after a permission decision is accepted by the host; consumed by
    /// views that play the Relay decision wave anchored to the card.
    public private(set) var lastDecision: ProntoDecisionCue?
    public var activeQuestionRequest: ProntoPermissionQuestionRequest?

    public init() {}

    public func canMutate(_ task: TaskSummary) -> Bool {
        !task.isSubagentReadOnly
    }

    public func requiresStructuredAnswers(_ permission: PendingPermission) -> Bool {
        if permission.kind == .question {
            return true
        }
        if let questions = permission.questions, !questions.isEmpty {
            return true
        }
        return false
    }

    public func pendingAction(for key: ProntoTaskKey) -> ProntoPendingTaskAction? {
        pendingActionByTask[key]
    }

    public func isPending(for key: ProntoTaskKey) -> Bool {
        pendingActionByTask[key] != nil
    }

    public func feedbackMessage(for key: ProntoTaskKey, services: ProntoAppServices) -> ProntoTaskFeedback? {
        if let local = feedbackByTask[key] {
            return local
        }
        if let persisted = services.intentFeedbackByHost[key.hostId], persisted.taskId == key.taskId {
            return ProntoTaskFeedback(message: persisted.message, isError: true, recordedAt: persisted.recordedAt)
        }
        return nil
    }

    public func clearFeedback(for key: ProntoTaskKey) {
        feedbackByTask.removeValue(forKey: key)
    }

    public func emitSelectionHaptic() {
        lastHapticCue = ProntoHapticCue(kind: .selection)
    }

    public func openQuestionSheet(
        for taskKey: ProntoTaskKey,
        task: TaskSummary,
        hostName: String,
        isHostOffline: Bool,
        permission: PendingPermission
    ) {
        guard canMutate(task) else {
            feedbackByTask[taskKey] = ProntoTaskFeedback(
                message: IntentActionError.readOnlyTask.localizedDescription
            )
            lastHapticCue = ProntoHapticCue(kind: .warning)
            return
        }
        activeQuestionRequest = ProntoPermissionQuestionRequest(
            taskKey: taskKey,
            taskTitle: task.title.isEmpty ? task.id : task.title,
            hostName: hostName,
            isHostOffline: isHostOffline,
            permission: permission
        )
    }

    @discardableResult
    public func respondBinary(
        taskKey: ProntoTaskKey,
        task: TaskSummary,
        hostName: String,
        isHostOffline: Bool,
        permission: PendingPermission,
        approve: Bool,
        services: ProntoAppServices
    ) async -> Bool {
        guard let mode = permission.binaryMode else {
            openQuestionSheet(
                for: taskKey,
                task: task,
                hostName: hostName,
                isHostOffline: isHostOffline,
                permission: permission
            )
            return false
        }

        guard canMutate(task) else {
            feedbackByTask[taskKey] = ProntoTaskFeedback(
                message: IntentActionError.readOnlyTask.localizedDescription
            )
            lastHapticCue = ProntoHapticCue(kind: .warning)
            return false
        }
        guard pendingActionByTask[taskKey] == nil else { return false }

        pendingActionByTask[taskKey] = approve ? .approving : .denying
        feedbackByTask.removeValue(forKey: taskKey)
        defer { pendingActionByTask.removeValue(forKey: taskKey) }

        do {
            let response = mode.response(agentId: task.id, approve: approve)
            try await services.respondToPermission(
                hostId: taskKey.hostId,
                taskId: taskKey.taskId,
                permissionId: permission.id,
                response: response
            )
            feedbackByTask.removeValue(forKey: taskKey)
            lastHapticCue = ProntoHapticCue(kind: approve ? .success : .warning)
            lastDecision = ProntoDecisionCue(taskKey: taskKey, approved: approve)
            return true
        } catch {
            feedbackByTask[taskKey] = ProntoTaskFeedback(message: error.localizedDescription)
            lastHapticCue = ProntoHapticCue(kind: .error)
            return false
        }
    }

    @discardableResult
    public func approvePermission(
        taskKey: ProntoTaskKey,
        task: TaskSummary,
        hostName: String,
        isHostOffline: Bool,
        permission: PendingPermission,
        answers: [String: [String]]? = nil,
        services: ProntoAppServices
    ) async -> Bool {
        guard canMutate(task) else {
            feedbackByTask[taskKey] = ProntoTaskFeedback(
                message: IntentActionError.readOnlyTask.localizedDescription
            )
            lastHapticCue = ProntoHapticCue(kind: .warning)
            return false
        }

        if requiresStructuredAnswers(permission) {
            let validAnswers = Self.validateAnswers(answers, for: permission)
            guard validAnswers else {
                openQuestionSheet(
                    for: taskKey,
                    task: task,
                    hostName: hostName,
                    isHostOffline: isHostOffline,
                    permission: permission
                )
                return false
            }
        }

        guard pendingActionByTask[taskKey] == nil else { return false }
        pendingActionByTask[taskKey] = .approving
        feedbackByTask.removeValue(forKey: taskKey)
        defer { pendingActionByTask.removeValue(forKey: taskKey) }

        do {
            let response = PermissionResponse(
                agentId: task.id,
                behavior: .allow,
                answers: answers
            )
            try await services.respondToPermission(
                hostId: taskKey.hostId,
                taskId: taskKey.taskId,
                permissionId: permission.id,
                response: response
            )
            feedbackByTask.removeValue(forKey: taskKey)
            lastHapticCue = ProntoHapticCue(kind: .success)
            lastDecision = ProntoDecisionCue(taskKey: taskKey, approved: true)
            return true
        } catch {
            feedbackByTask[taskKey] = ProntoTaskFeedback(message: error.localizedDescription)
            lastHapticCue = ProntoHapticCue(kind: .error)
            return false
        }
    }

    @discardableResult
    public func denyPermission(
        taskKey: ProntoTaskKey,
        task: TaskSummary,
        permission: PendingPermission,
        message: String? = nil,
        services: ProntoAppServices
    ) async -> Bool {
        guard canMutate(task) else {
            feedbackByTask[taskKey] = ProntoTaskFeedback(
                message: IntentActionError.readOnlyTask.localizedDescription
            )
            lastHapticCue = ProntoHapticCue(kind: .warning)
            return false
        }
        guard pendingActionByTask[taskKey] == nil else { return false }

        pendingActionByTask[taskKey] = .denying
        feedbackByTask.removeValue(forKey: taskKey)
        defer { pendingActionByTask.removeValue(forKey: taskKey) }

        do {
            let trimmedMessage = message?.trimmingCharacters(in: .whitespacesAndNewlines)
            let response = PermissionResponse(
                agentId: task.id,
                behavior: .deny,
                message: trimmedMessage?.isEmpty == false ? trimmedMessage : nil
            )
            try await services.respondToPermission(
                hostId: taskKey.hostId,
                taskId: taskKey.taskId,
                permissionId: permission.id,
                response: response
            )
            feedbackByTask.removeValue(forKey: taskKey)
            lastHapticCue = ProntoHapticCue(kind: .warning)
            return true
        } catch {
            feedbackByTask[taskKey] = ProntoTaskFeedback(message: error.localizedDescription)
            lastHapticCue = ProntoHapticCue(kind: .error)
            return false
        }
    }

    @discardableResult
    public func performTaskAction(
        _ action: TaskAction,
        taskKey: ProntoTaskKey,
        task: TaskSummary,
        services: ProntoAppServices
    ) async -> Bool {
        guard canMutate(task) else {
            feedbackByTask[taskKey] = ProntoTaskFeedback(
                message: IntentActionError.readOnlyTask.localizedDescription
            )
            lastHapticCue = ProntoHapticCue(kind: .warning)
            return false
        }
        guard pendingActionByTask[taskKey] == nil else { return false }

        pendingActionByTask[taskKey] = Self.pendingKind(for: action)
        feedbackByTask.removeValue(forKey: taskKey)
        defer { pendingActionByTask.removeValue(forKey: taskKey) }

        do {
            try await services.performTaskAction(
                hostId: taskKey.hostId,
                taskId: taskKey.taskId,
                action: action
            )
            feedbackByTask.removeValue(forKey: taskKey)
            lastHapticCue = ProntoHapticCue(kind: .success)
            return true
        } catch {
            feedbackByTask[taskKey] = ProntoTaskFeedback(message: error.localizedDescription)
            lastHapticCue = ProntoHapticCue(kind: .error)
            return false
        }
    }

    public static func validateAnswers(
        _ answers: [String: [String]]?,
        for permission: PendingPermission
    ) -> Bool {
        guard let answers, !answers.isEmpty else { return false }
        let questions = permission.questions ?? []
        if questions.isEmpty {
            return answers.values.contains(where: { !$0.isEmpty })
        }
        for question in questions {
            guard let selected = answers[question.id], !selected.isEmpty else {
                return false
            }
            if !question.multiple && selected.count > 1 {
                return false
            }
        }
        return true
    }

    private static func pendingKind(for action: TaskAction) -> ProntoPendingTaskAction {
        switch action {
        case .stop: .stopping
        case .markRead: .markingRead
        case .keepUnread: .keepingUnread
        case .archive: .archiving
        case .unarchive: .unarchiving
        case .reply: .replying
        }
    }
}
