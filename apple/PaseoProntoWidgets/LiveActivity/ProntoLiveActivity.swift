#if os(iOS) && !targetEnvironment(macCatalyst)
import ActivityKit
import ProntoModels
import SwiftUI
import WidgetKit

struct ProntoLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: ProntoActivityAttributes.self) { context in
            ProntoActivityBanner(activity: presentation(for: context))
        } dynamicIsland: { context in
            let activity = presentation(for: context)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        RelayActivityMark()
                        Text(verbatim: activity.state.hostName)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .privacySensitive()
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    ProntoIslandStatus(activity: activity)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    ProntoActivityDetail(activity: activity, surface: .expandedIsland)
                }
            } compactLeading: {
                RelayActivityMark()
            } compactTrailing: {
                ProntoIslandStatus(activity: activity)
            } minimal: {
                Image(systemName: activity.symbol)
                    .foregroundStyle(activity.tint)
                    .overlay(alignment: .topTrailing) {
                        if activity.phase == .waitingPermission {
                            Circle()
                                .fill(activity.tint)
                                .frame(width: 4, height: 4)
                                .offset(x: 2, y: -2)
                                .accessibilityHidden(true)
                        }
                    }
                    .accessibilityLabel(Text(activity.status))
            }
            .widgetURL(activity.destination)
            .keylineTint(activity.tint.opacity(0.65))
        }
        .supplementalActivityFamilies([.medium])
    }

    private func presentation(for context: ActivityViewContext<ProntoActivityAttributes>) -> ProntoActivityPresentation {
        ProntoActivityPresentation(attributes: context.attributes, state: context.state, isStale: context.isStale)
    }
}

private struct ProntoActivityBanner: View {
    @Environment(\.isActivityFullscreen) private var isFullscreen
    let activity: ProntoActivityPresentation

    var body: some View {
        ProntoActivityDetail(activity: activity, surface: isFullscreen ? .standBy : .banner)
            .padding(.horizontal, 14)
            .padding(.vertical, isFullscreen ? 14 : 10)
            .widgetURL(activity.destination)
    }
}

private struct ProntoIslandStatus: View {
    @Environment(\.isDynamicIslandLimitedInWidth) private var isLimited
    let activity: ProntoActivityPresentation

    var body: some View {
        Group {
            if isLimited {
                Image(systemName: activity.symbol)
                    .foregroundStyle(activity.tint)
                    .accessibilityLabel(Text(activity.status))
            } else if let since = activity.runningSince {
                ProntoActivityClock(since: since)
            } else {
                Text(activity.islandStatus)
                    .lineLimit(1)
                    .accessibilityLabel(Text(activity.status))
            }
        }
        .font(.subheadline.weight(.semibold))
    }
}
#endif
