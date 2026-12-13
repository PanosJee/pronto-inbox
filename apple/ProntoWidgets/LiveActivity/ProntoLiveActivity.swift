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
                        RelayActivityMark(size: 18)
                        Text(verbatim: activity.nonblankProject ?? activity.state.hostName)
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
                RelayActivityMark(size: 20)
            } compactTrailing: {
                ProntoIslandStatus(activity: activity)
            } minimal: {
                Image(systemName: activity.badgeSymbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(activity.tint)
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
            .padding(.horizontal, 16)
            .padding(.vertical, isFullscreen ? 18 : 14)
            .activityBackgroundTint(isFullscreen ? nil : Color("Surface").opacity(0.45))
            .activitySystemActionForegroundColor(.primary)
            .widgetURL(activity.destination)
    }
}

private struct ProntoIslandStatus: View {
    @Environment(\.isDynamicIslandLimitedInWidth) private var isLimited
    let activity: ProntoActivityPresentation

    var body: some View {
        Group {
            if isLimited {
                Image(systemName: activity.badgeSymbol)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(activity.tint)
                    .accessibilityLabel(Text(activity.status))
            } else if let since = activity.runningSince {
                ProntoActivityClock(since: since)
                    .foregroundStyle(activity.tint)
            } else {
                Text(activity.islandStatus)
                    .foregroundStyle(activity.phase == .running ? .primary : activity.tint)
                    .lineLimit(1)
                    .accessibilityLabel(Text(activity.status))
            }
        }
        .font(.subheadline.weight(.semibold))
    }
}
#endif
