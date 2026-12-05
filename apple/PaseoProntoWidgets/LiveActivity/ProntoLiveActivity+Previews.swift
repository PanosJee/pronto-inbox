#if DEBUG && os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
import Foundation
import ProntoModels
import SwiftUI
import WidgetKit

private nonisolated enum ActivityPreviewFixture {
    static let attributes = ProntoActivityAttributes(hostId: "preview-host", taskId: "preview-task")

    static var states: [ActivityContentState] {
        [
            state(.running),
            state(.waitingPermission, permission: .command),
            state(.waitingPermission, permission: .diff),
            state(.waitingPermission, permission: .question),
            state(.completed),
            state(.failed),
            state(.offline),
            state(.waitingPermission, permission: .command, feedback: "Host unreachable — check Tailscale or wake studio-mac"),
        ]
    }

    static func state(
        _ phase: ActivityPhase, permission: PermissionKind? = nil, feedback: String? = nil
    ) -> ActivityContentState {
        let now = Date.now
        let title: String = switch phase {
        case .running: "Indexing build symbols for widgets"
        case .waitingPermission where permission == .diff: "Update folded crease threshold"
        case .waitingPermission where permission == .question: "Ship TestFlight staging release"
        case .completed: "Verify widget timeline budget"
        default: "Update build settings"
        }
        return ActivityContentState(
            hostName: "studio-mac",
            title: title,
            projectName: phase == .waitingPermission && permission == .diff ? "Duo Shell" : "Paseo Pronto",
            phase: phase,
            turnStartedAt: now.addingTimeInterval(-215).ISO8601Format(),
            lastSeenAt: now.addingTimeInterval(phase == .offline ? -280 : -12).ISO8601Format(),
            contextUsageRatio: phase == .running ? 0.64 : (phase == .waitingPermission && permission == .question ? 0.42 : 0.86),
            permissionSummary: permission.map { PushPermissionSummary(id: "preview-permission", kind: $0) },
            intentFeedback: feedback,
            model: phase == .running ? "opus-4" : (permission == .question ? "sonnet-4.5" : "gpt-5.4"),
            branch: phase == .running ? "main" : (permission == .diff ? "duo/triage" : "release/beta"),
            planCompleted: phase == .running ? 3 : 2,
            planTotal: phase == .running ? 5 : 3,
            planLabel: phase == .running ? "Verify targets" : (permission == .diff ? "Review diff" : "Confirm upload"),
            linesAdded: phase == .running ? 33 : (permission == .question ? 248 : 120),
            linesRemoved: phase == .running ? 10 : (permission == .question ? 61 : 15),
            activeSubtasks: phase == .running ? 2 : nil
        )
    }
}

#Preview("Lock Screen", as: .content, using: ActivityPreviewFixture.attributes) {
    ProntoLiveActivity()
} contentStates: {
    for state in ActivityPreviewFixture.states { state }
}

#Preview("Island — Expanded", as: .dynamicIsland(.expanded), using: ActivityPreviewFixture.attributes) {
    ProntoLiveActivity()
} contentStates: {
    for state in ActivityPreviewFixture.states { state }
}

#Preview("Island — Compact", as: .dynamicIsland(.compact), using: ActivityPreviewFixture.attributes) {
    ProntoLiveActivity()
} contentStates: {
    for state in ActivityPreviewFixture.states { state }
}

#Preview("Island — Minimal", as: .dynamicIsland(.minimal), using: ActivityPreviewFixture.attributes) {
    ProntoLiveActivity()
} contentStates: {
    for state in ActivityPreviewFixture.states { state }
}

#Preview("StandBy layout — Preview fixture", traits: .fixedLayout(width: 426, height: 196)) {
    ProntoActivityDetail(
        activity: ProntoActivityPresentation(
            attributes: ActivityPreviewFixture.attributes,
            state: ActivityPreviewFixture.state(.waitingPermission, permission: .diff),
            isStale: false
        ),
        surface: .standBy
    )
    .padding(16)
    .frame(maxHeight: .infinity)
    .background(.black)
    .preferredColorScheme(.dark)
}
#endif
