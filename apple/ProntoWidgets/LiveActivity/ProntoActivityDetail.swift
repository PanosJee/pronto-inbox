#if os(iOS) && !targetEnvironment(macCatalyst)
import AppIntents
import Foundation
import ProntoIntents
import ProntoModels
import SwiftUI
import WidgetKit

struct ProntoActivityDetail: View {
    enum Surface: Equatable {
        case banner, standBy, expandedIsland
    }

    let activity: ProntoActivityPresentation
    let surface: Surface

    var body: some View {
        VStack(alignment: .leading, spacing: surface == .standBy ? 10 : 8) {
            if surface != .expandedIsland {
                topIdentityRow
            }

            contentBody
                .invalidatableContent()

            actions
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var topIdentityRow: some View {
        HStack(alignment: .center, spacing: 8) {
            RelayActivityIdentity(host: activity.state.hostName)
                .frame(maxWidth: .infinity, alignment: .leading)

            statusBadge
        }
    }

    @ViewBuilder
    private var statusBadge: some View {
        let tint = activity.tint
        HStack(spacing: 5) {
            if activity.phase == .running, let since = activity.runningSince {
                Circle()
                    .fill(tint)
                    .frame(width: 6, height: 6)
                    .accessibilityHidden(true)
                ProntoActivityClock(since: since)
                    .font(.caption.weight(.semibold))
            } else {
                Image(systemName: activity.badgeSymbol)
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
                Text(activity.badgeLabel)
                    .font(.caption.weight(.semibold))
            }
        }
        .foregroundStyle(tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(tint.opacity(0.16), in: Capsule())
        .lineLimit(1)
        .fixedSize(horizontal: true, vertical: false)
    }

    @ViewBuilder
    private var contentBody: some View {
        switch activity.phase {
        case .running:
            runningBody
        case .waitingPermission:
            waitingBody
        case .offline:
            offlineBody
        case .failed, .completed, .canceled:
            terminalOutcomeBody
        }
    }

    private var runningBody: some View {
        VStack(alignment: .leading, spacing: surface == .standBy ? 9 : 7) {
            taskTitleView(lines: surface == .expandedIsland ? 1 : 2)

            if activity.hasTelemetryStrip {
                telemetryStrip(includeSubtasks: true, compact: false)
            } else {
                Text("Working on \(activity.state.hostName)")
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .privacySensitive()
            }

            if let plan = activity.planProgress {
                journeyTrack(
                    completed: plan.completed,
                    total: plan.total,
                    label: plan.label,
                    trackTint: Color.accentColor,
                    showSteerLink: true
                )
            } else {
                contextRunwayBar
            }

            feedbackRow
        }
    }

    private var waitingBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    taskTitleView(lines: 1)

                    if let subtitle = activity.actionSubtitle {
                        Text(subtitle)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(activity.tint)
                            .lineLimit(1)
                    }

                    if activity.hasTelemetryStrip {
                        telemetryStrip(includeSubtasks: true, compact: true)
                    }

                    if let plan = activity.planProgress {
                        stepCaption(completed: plan.completed, total: plan.total, label: plan.label)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                if let ratio = activity.contextUsed {
                    contextRing(ratio)
                }
            }

            feedbackRow
        }
    }

    private var offlineBody: some View {
        VStack(alignment: .leading, spacing: 4) {
            taskTitleView(lines: 1)

            Label {
                if let lastSeen = activity.lastSeen {
                    Text("Host unreachable · last seen \(lastSeen, style: .relative) ago")
                } else {
                    Text(activity.status)
                }
            } icon: {
                Image(systemName: activity.badgeSymbol)
                    .foregroundStyle(activity.tint)
            }
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .lineLimit(2)

            feedbackRow
        }
    }

    private var terminalOutcomeBody: some View {
        VStack(alignment: .leading, spacing: 6) {
            taskTitleView(lines: 1)

            if activity.hasTelemetryStrip {
                telemetryStrip(includeSubtasks: false, compact: false)
            } else if let subtitle = activity.actionSubtitle {
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            if activity.phase == .completed, let plan = activity.planProgress {
                journeyTrack(
                    completed: plan.total,
                    total: plan.total,
                    label: plan.label,
                    trackTint: RelayColors.review,
                    showSteerLink: true
                )
            } else if let subtitle = activity.actionSubtitle, activity.hasTelemetryStrip {
                Text(subtitle)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }

            feedbackRow
        }
    }

    @ViewBuilder
    private var feedbackRow: some View {
        if let feedback = activity.state.intentFeedback?.trimmingCharacters(in: .whitespacesAndNewlines),
           !feedback.isEmpty {
            Text(feedback)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
        }
    }

    private func taskTitleView(lines: Int) -> some View {
        Group {
            if let title = activity.state.title?.trimmingCharacters(in: .whitespacesAndNewlines), !title.isEmpty {
                Text(title).privacySensitive()
            } else {
                Text("Pronto task")
            }
        }
        .font(surface == .standBy ? .title3.weight(.semibold) : .headline.weight(.semibold))
        .foregroundStyle(.primary)
        .lineLimit(lines)
    }

    private func telemetryStrip(includeSubtasks: Bool, compact: Bool) -> some View {
        HStack(alignment: .center, spacing: 8) {
            HStack(alignment: .center, spacing: 5) {
                if let branch = activity.nonblankBranch {
                    HStack(spacing: 3) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(verbatim: branch)
                            .font(.caption.monospaced().weight(.medium))
                            .foregroundStyle(.secondary)
                            .truncationMode(.tail)
                            .privacySensitive()
                    }
                }

                if activity.nonblankBranch != nil, activity.nonblankModel != nil {
                    dotSeparator
                }

                if let model = activity.nonblankModel {
                    Text(verbatim: model)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .truncationMode(.tail)
                }

                if includeSubtasks, !compact, let subtasks = activity.activeSubtasksCount {
                    if activity.nonblankBranch != nil || activity.nonblankModel != nil {
                        dotSeparator
                    }
                    HStack(spacing: 3) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                        Text("^[\(subtasks) subagent](inflect: true)")
                            .font(.caption.weight(.medium).monospacedDigit())
                    }
                    .foregroundStyle(Color.accentColor)
                }
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)

            if let diff = activity.diffCounts {
                diffCounters(added: diff.added, removed: diff.removed)
            }
        }
    }

    private func diffCounters(added: Int, removed: Int) -> some View {
        HStack(spacing: 4) {
            if added > 0 {
                Text("+\(added)")
                    .foregroundStyle(RelayColors.review)
            }
            if removed > 0 {
                Text("-\(removed)")
                    .foregroundStyle(RelayColors.danger)
            }
        }
        .font(.caption.monospacedDigit().weight(.semibold))
        .fixedSize(horizontal: true, vertical: false)
    }

    private func stepCaption(completed: Int, total: Int, label: String?) -> some View {
        HStack(spacing: 4) {
            Text("Step \(completed)/\(total)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(.primary.opacity(0.82))
            if let label {
                Text("· \(label)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        .lineLimit(1)
    }

    private func journeyTrack(
        completed: Int,
        total: Int,
        label: String?,
        trackTint: Color,
        showSteerLink: Bool
    ) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                stepCaption(completed: completed, total: total, label: label)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if let ratio = activity.contextUsed {
                    Text(ratio, format: .percent.precision(.fractionLength(0)))
                        .font(.caption2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(contextTint(ratio))
                }

                if showSteerLink, let destination = activity.destination {
                    steerChip(destination: destination)
                }
            }

            if total <= 8 {
                HStack(spacing: 4) {
                    ForEach(0..<total, id: \.self) { index in
                        Capsule()
                            .fill(segmentColor(index: index, completed: completed, tint: trackTint))
                            .frame(height: 5)
                    }
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Step \(completed) of \(total)")
            } else {
                continuousBar(ratio: Double(completed) / Double(total), tint: trackTint)
            }
        }
    }

    @ViewBuilder
    private var contextRunwayBar: some View {
        if let ratio = activity.contextUsed {
            let tint = contextTint(ratio)
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    HStack(spacing: 5) {
                        Text("Context window")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Text(ratio, format: .percent.precision(.fractionLength(0)))
                            .font(.caption.weight(.semibold).monospacedDigit())
                            .foregroundStyle(tint)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)

                    if let destination = activity.destination {
                        steerChip(destination: destination)
                    }
                }

                continuousBar(ratio: ratio, tint: tint)
            }
        } else if let destination = activity.destination {
            HStack {
                Spacer(minLength: 0)
                steerChip(destination: destination)
            }
        }
    }

    private func continuousBar(ratio: Double, tint: Color) -> some View {
        ProgressView(value: min(max(ratio, 0.04), 1))
            .progressViewStyle(.linear)
            .tint(tint)
    }

    private func segmentColor(index: Int, completed: Int, tint: Color) -> Color {
        if index < completed {
            return tint
        } else if index == completed {
            return tint.opacity(0.45)
        }
        return Color.primary.opacity(0.14)
    }

    private func steerChip(destination: URL) -> some View {
        Link(destination: destination) {
            HStack(spacing: 3) {
                Text("Steer")
                Image(systemName: "arrow.up.forward")
                    .font(.caption2.weight(.bold))
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(Color.accentColor)
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private var dotSeparator: some View {
        Text("·")
            .font(.caption.weight(.semibold))
            .foregroundStyle(.tertiary)
            .accessibilityHidden(true)
    }

    private func contextTint(_ ratio: Double) -> Color {
        if ratio >= 0.92 { return RelayColors.danger }
        if ratio >= 0.80 { return RelayColors.waiting }
        return Color.accentColor
    }

    private func contextRing(_ ratio: Double) -> some View {
        Gauge(value: ratio) {
            Text("Context used")
        } currentValueLabel: {
            Text(ratio, format: .percent.precision(.fractionLength(0)))
                .font(.caption2.weight(.semibold).monospacedDigit())
        }
        .gaugeStyle(.accessoryCircularCapacity)
        .tint(contextTint(ratio))
        .frame(width: 38, height: 38)
    }

    @ViewBuilder
    private var actions: some View {
        let buttonHeight: CGFloat = surface == .expandedIsland ? 36 : 40
        if activity.phase == .offline {
            Button(intent: RefreshFleetIntent(hostId: activity.attributes.hostId)) {
                Label("Retry Connection", systemImage: "arrow.clockwise")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: buttonHeight)
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .accessibilityHint("Checks for a connection and refreshes the task status.")
        } else if let permission = activity.permission, permission.kind != .question {
            HStack(spacing: 10) {
                Button(intent: DenyPermissionIntent(hostId: activity.attributes.hostId,
                                                    taskId: activity.attributes.taskId, permissionId: permission.id)) {
                    Label("Deny", systemImage: "xmark")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RelayColors.danger)
                        .frame(maxWidth: .infinity, minHeight: buttonHeight)
                }
                .buttonStyle(.bordered)
                .tint(RelayColors.danger)
                .accessibilityHint("Rejects this permission request.")

                Button(intent: ApprovePermissionIntent(hostId: activity.attributes.hostId,
                                                       taskId: activity.attributes.taskId, permissionId: permission.id)) {
                    Label("Approve", systemImage: "checkmark")
                        .font(.subheadline.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: buttonHeight)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.accentColor)
                .accessibilityHint("Allows this permission request.")
            }
            .buttonBorderShape(.capsule)
        } else if activity.phase == .waitingPermission, let destination = activity.destination {
            Link(destination: destination) {
                Label(activity.permission?.kind == .question ? "Answer in Pronto" : "Review in Pronto",
                      systemImage: "arrow.up.forward")
                    .font(.subheadline.weight(.semibold))
                    .frame(maxWidth: .infinity, minHeight: buttonHeight)
            }
            .buttonStyle(.borderedProminent)
            .tint(Color.accentColor)
            .buttonBorderShape(.capsule)
        }
    }
}

struct ProntoActivityClock: View {
    let since: Date

    private var placeholder: String {
        let elapsed = max(Date.now.timeIntervalSince(since), 0)
        return elapsed >= 3_000 ? "0:00:00" : "00:00"
    }

    var body: some View {
        // Dynamic `.timer` Text has no finite ideal width on iOS 27: measuring it under
        // `fixedSize` returns NaN and crashes or blanks the Lock Screen Live Activity banner.
        // Size from a static monospaced placeholder and render the live timer in an overlay.
        Text(placeholder)
            .hidden()
            .accessibilityHidden(true)
            .overlay(alignment: .trailing) {
                Text(min(since, .now), style: .timer)
                    .multilineTextAlignment(.trailing)
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .accessibilityHint("Time since the turn started.")
            }
            .monospacedDigit()
    }
}
#endif
