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
        guard let ratio = state.contextUsageRatio, ratio.isFinite,
              phase != .offline, phase == .running || phase == .waitingPermission || ratio > 0.8 else { return nil }
        return min(max(ratio, 0), 1)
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

    var islandStatus: LocalizedStringKey {
        switch phase {
        case .waitingPermission:
            switch permission?.kind {
            case .question: "Question"
            case nil: "Waiting"
            default: "Needs OK"
            }
        case .completed: "Done"
        case .offline: "Offline"
        default: status
        }
    }

    var symbol: String {
        switch phase {
        case .running: RelayLaneKind.running.symbol
        case .waitingPermission: permission?.kind == .question ? "questionmark.bubble.fill" : "hand.raised.fill"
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
}
#endif
