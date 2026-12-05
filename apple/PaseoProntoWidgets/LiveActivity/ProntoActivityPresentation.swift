#if os(iOS) && !targetEnvironment(macCatalyst)
import Foundation
import ProntoModels
import SwiftUI

nonisolated struct ProntoActivityPresentation {
    let attributes: ProntoActivityAttributes
    let state: ActivityContentState
    let phase: ActivityPhase

    init(attributes: ProntoActivityAttributes, state: ActivityContentState, isStale: Bool) {
        self.attributes = attributes
        self.state = state
        phase = isStale ? .offline : state.phase
    }

    var permission: PushPermissionSummary? {
        state.phase == .waitingPermission ? state.permissionSummary : nil
    }

    var destination: URL? {
        let root = permission == nil ? "pronto://task" : "pronto://permission"
        let task = URL(string: root)?
            .appending(component: attributes.hostId)
            .appending(component: attributes.taskId)
        if let permission { return task?.appending(component: permission.id) }
        return task
    }

    var runningSince: Date? {
        guard phase == .running, let timestamp = state.turnStartedAt else { return nil }
        return Self.date(from: timestamp)
    }

    var lastSeen: Date? { Self.date(from: state.lastSeenAt) }

    var contextUsed: Double? {
        guard let ratio = state.contextUsageRatio, ratio.isFinite, phase != .offline else { return nil }
        return min(max(ratio, 0), 1)
    }

    var nonblankProject: String? {
        Self.nonblank(state.projectName)
    }

    var nonblankModel: String? {
        Self.nonblank(state.model)
    }

    var nonblankBranch: String? {
        Self.nonblank(state.branch)
    }

    var planProgress: (completed: Int, total: Int, label: String?)? {
        guard let total = state.planTotal, total > 0 else { return nil }
        let completed = min(max(state.planCompleted ?? 0, 0), total)
        return (completed, total, Self.nonblank(state.planLabel))
    }

    var diffCounts: (added: Int, removed: Int)? {
        let added = max(state.linesAdded ?? 0, 0)
        let removed = max(state.linesRemoved ?? 0, 0)
        guard added > 0 || removed > 0 else { return nil }
        return (added, removed)
    }

    var activeSubtasksCount: Int? {
        guard let count = state.activeSubtasks, count > 0 else { return nil }
        return count
    }

    var hasTelemetryStrip: Bool {
        nonblankBranch != nil || nonblankModel != nil || activeSubtasksCount != nil || diffCounts != nil
    }

    var status: LocalizedStringKey {
        switch phase {
        case .running: "Running"
        case .waitingPermission: permission?.kind == .question ? "Question pending" : "Permission pending"
        case .completed: "Completed"
        case .failed: "Failed"
        case .canceled: "Canceled"
        case .offline: "Host unreachable"
        }
    }

    var badgeLabel: LocalizedStringKey {
        switch phase {
        case .running: "Running"
        case .waitingPermission:
            switch permission?.kind {
            case .command: "Run command"
            case .diff: "Code edit"
            case .question: "Input needed"
            case .other: "Approval"
            case nil: "Waiting"
            }
        case .completed: "Done"
        case .failed: "Failed"
        case .canceled: "Canceled"
        case .offline: "Offline"
        }
    }

    var badgeSymbol: String {
        switch phase {
        case .running: RelayLaneKind.running.symbol
        case .waitingPermission:
            switch permission?.kind {
            case .command: "terminal.fill"
            case .diff: "doc.badge.plus"
            case .question: "exclamationmark.bubble.fill"
            case .other, nil: "hand.raised.fill"
            }
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .canceled: "stop.circle.fill"
        case .offline: "wifi.slash"
        }
    }

    var actionSubtitle: LocalizedStringKey? {
        switch phase {
        case .waitingPermission:
            switch permission?.kind {
            case .command: "Paused — approve or deny shell command"
            case .diff: "Paused — approve or deny workspace edit"
            case .question: "Agent asked a question — tap to answer"
            case .other, nil: "Paused — review permission request"
            }
        case .failed: "Turn failed — open in Pronto to inspect"
        case .completed: "Ready to review or steer next step"
        case .running, .canceled, .offline: nil
        }
    }

    var islandStatus: LocalizedStringKey {
        switch phase {
        case .waitingPermission:
            switch permission?.kind {
            case .question: "Input"
            case nil: "Waiting"
            default: "Approve"
            }
        case .completed: "Done"
        case .offline: "Offline"
        default: status
        }
    }

    var symbol: String {
        switch phase {
        case .running: RelayLaneKind.running.symbol
        case .waitingPermission: permission?.kind == .question ? "exclamationmark.bubble.fill" : "hand.raised.fill"
        case .completed: "checkmark.circle.fill"
        case .failed: "exclamationmark.triangle.fill"
        case .canceled: "stop.circle.fill"
        case .offline: "wifi.slash"
        }
    }

    var tint: Color {
        switch phase {
        case .running: RelayLaneKind.running.tint
        case .waitingPermission, .offline: RelayLaneKind.waiting.tint
        case .completed: RelayLaneKind.review.tint
        case .failed: RelayColors.danger
        case .canceled: RelayColors.inkSecondary
        }
    }

    private static let wholeSeconds = Date.ISO8601FormatStyle()
    private static let fractionalSeconds = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private static func date(from timestamp: String) -> Date? {
        let format = timestamp.contains(".") ? fractionalSeconds : wholeSeconds
        return try? format.parse(timestamp)
    }

    private static func nonblank(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
#endif
