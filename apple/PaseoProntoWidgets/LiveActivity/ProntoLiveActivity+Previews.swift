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
            state(.failed),
            state(.offline),
            state(.waitingPermission, permission: .command, feedback: "Host unreachable — check Tailscale or wake studio-mac"),
        ]
    }

    static func state(
        _ phase: ActivityPhase, permission: PermissionKind? = nil, feedback: String? = nil
    ) -> ActivityContentState {
        let now = Date.now
        return ActivityContentState(
            hostName: "studio-mac",
            title: "Update build settings",
            projectName: "Pronto",
            phase: phase,
            turnStartedAt: now.addingTimeInterval(-215).ISO8601Format(),
            lastSeenAt: now.addingTimeInterval(phase == .offline ? -280 : -12).ISO8601Format(),
            contextUsageRatio: phase == .running ? 0.63 : 0.86,
            permissionSummary: permission.map { PushPermissionSummary(id: "preview-permission", kind: $0) },
            intentFeedback: feedback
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
    .padding(14)
    .frame(maxHeight: .infinity)
    .background(.black)
    .preferredColorScheme(.dark)
}
#endif
