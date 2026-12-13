import Foundation
import ProntoModels
import ProntoState
import SwiftUI

struct ProntoTaskHeroStatsCard: View {
    let task: TaskSummary?
    let detail: TaskDetail?
    let staleReason: String?
    let syncedAt: Date?

    private var active: Bool {
        task?.status == .running || task?.status == .waitingPermission
    }

    private var turnStart: Date? {
        task?.turnStartedAt ?? detail?.activity.turnStartedAt
    }

    private var contextRatio: Double? {
        detail?.usage.contextRatio ?? task?.contextUsageRatio
    }

    private var contextPercent: Int? {
        guard let ratio = contextRatio else { return nil }
        return Int((min(max(ratio, 0), 1) * 100).rounded())
    }

    var body: some View {
        if turnStart != nil || detail?.usage.lastTurnDurationMs != nil || contextRatio != nil {
            HStack(spacing: 10) {
                turnTile
                contextTile
            }
        }
    }

    private var turnTile: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label("This turn", systemImage: "timer")
                .font(.caption.weight(.medium))
                .foregroundStyle(RelayColors.inkSecondary)

            Group {
                if let start = turnStart {
                    if active, staleReason == nil {
                        Text(timerInterval: min(start, .now)...Date.distantFuture, countsDown: false, showsHours: true)
                    } else if let end = active ? syncedAt : task?.turnEndedAt, end >= start {
                        Text(Duration.seconds(end.timeIntervalSince(start))
                            .formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2)))
                    } else if let ms = detail?.usage.lastTurnDurationMs {
                        Text(Duration.milliseconds(ms)
                            .formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2)))
                    } else {
                        Text("—")
                    }
                } else if let ms = detail?.usage.lastTurnDurationMs {
                    Text(Duration.milliseconds(ms)
                        .formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2)))
                } else {
                    Text("—")
                }
            }
            .font(.title2.weight(.semibold).monospacedDigit())
            .foregroundStyle(RelayColors.inkPrimary)
            .lineLimit(1)

            if let ms = detail?.usage.lastTurnDurationMs {
                let dur = Duration.milliseconds(ms)
                    .formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2))
                Text("Last turn \(dur)")
                    .font(.caption)
                    .foregroundStyle(RelayColors.inkSecondary)
                    .lineLimit(1)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .relayCardSurface(cornerRadius: 12, padding: 12)
    }

    @ViewBuilder
    private var contextTile: some View {
        if let ratio = contextRatio, let percent = contextPercent {
            let clamped = min(max(ratio, 0), 1)
            let ringTint: Color = clamped >= 0.92 ? RelayColors.danger : (clamped >= 0.80 ? RelayColors.waiting : .accentColor)

            HStack(spacing: 10) {
                ZStack {
                    Circle()
                        .stroke(ringTint.opacity(0.20), lineWidth: 4.5)
                    Circle()
                        .trim(from: 0, to: clamped)
                        .stroke(ringTint, style: StrokeStyle(lineWidth: 4.5, lineCap: .round))
                        .rotationEffect(.degrees(-90))
                }
                .frame(width: 34, height: 34)
                .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("Context")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RelayColors.inkSecondary)
                    Text("\(percent)%")
                        .font(.title2.weight(.semibold).monospacedDigit())
                        .foregroundStyle(RelayColors.inkPrimary)
                    if let input = detail?.usage.inputTokens, let output = detail?.usage.outputTokens {
                        Text(compactTokenTotal(input + output + (detail?.usage.cachedTokens ?? 0)))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(RelayColors.inkSecondary)
                            .lineLimit(1)
                    }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .relayCardSurface(cornerRadius: 12, padding: 12)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Context used \(percent) percent")
        }
    }

    private func compactTokenTotal(_ total: Int) -> String {
        if total >= 1_000_000 {
            return String(format: "%.2fM tokens", Double(total) / 1_000_000)
        }
        if total >= 1_000 {
            return "\(total / 1_000)k tokens"
        }
        return "\(total) tokens"
    }
}

struct ProntoTaskInfo: View {
    let context: ProntoTaskSelectionContext
    let detail: TaskDetail
    let isInteractive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            ProntoTaskPropertiesCard(context: context, detail: detail, isInteractive: isInteractive)
            ProntoTaskSubtasksCard(context: context, detail: detail, isInteractive: isInteractive)
            ProntoTaskUsageCard(usage: detail.usage, fallbackRatio: detail.summary.contextUsageRatio)
            ProntoTaskActivityCard(activity: detail.activity)
        }
    }
}

struct ProntoTaskPropertiesCard: View {
    @Environment(\.colorScheme) private var colorScheme
    let context: ProntoTaskSelectionContext
    let detail: TaskDetail
    let isInteractive: Bool

    var body: some View {
        let properties = detail.properties
        let summary = detail.summary
        let palette = ProntoDetailPalette(colorScheme)
        VStack(alignment: .leading, spacing: 10) {
            ProntoDetailHeading(title: "Properties", icon: "folder")
            if let project = prontoDetailNonblank(summary.projectName) {
                LabeledContent("Project") {
                    Label {
                        Text(verbatim: project)
                            .foregroundStyle(RelayColors.inkPrimary)
                    } icon: {
                        Image(systemName: prontoDetailNonblank(summary.projectIcon) ?? "folder.fill")
                            .foregroundStyle(RelayIdentity.projectColor(summary.projectColor, name: project, colorScheme: colorScheme))
                    }
                }
            }
            if let name = prontoDetailNonblank(summary.workspaceName) {
                detailValue("Workspace", name)
            }
            if let kind = prontoDetailNonblank(properties.workspaceKind) {
                detailValue("Kind", kind)
            }
            if let branch = prontoDetailNonblank(properties.branch) {
                LabeledContent("Branch") {
                    HStack(spacing: 6) {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.caption)
                            .foregroundStyle(RelayColors.inkSecondary)
                            .accessibilityHidden(true)
                        Text(verbatim: branch)
                            .monospaced()
                            .foregroundStyle(RelayColors.inkPrimary)
                    }
                }
            }
            if properties.gitAhead != nil || properties.gitBehind != nil || properties.gitDirty != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { gitStatus(properties, palette: palette) }.fixedSize()
                    VStack(alignment: .leading, spacing: 6) { gitStatus(properties, palette: palette) }
                }
                .font(.footnote)
            }
            if let path = prontoDetailNonblank(properties.directory) {
                VStack(alignment: .leading, spacing: 0) {
                    Text("Host Path").foregroundStyle(RelayColors.inkSecondary)
                    HStack {
                        Text(verbatim: path)
                            .monospaced()
                            .foregroundStyle(RelayColors.inkPrimary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer(minLength: 0)
                        if isInteractive { ProntoDetailCopyButton(title: "Copy host path", value: path) }
                    }
                }
            }
            if properties.linkedPrNumber != nil || properties.linkedPrUrl != nil {
                HStack {
                    LabeledContent("Pull Request") {
                        if let number = properties.linkedPrNumber { Text("#\(number)") }
                        else if let url = properties.linkedPrUrl {
                            Text(verbatim: url.absoluteString)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    if isInteractive, let url = properties.linkedPrUrl {
                        ProntoDetailCopyButton(title: "Copy pull request URL", value: url.absoluteString)
                    }
                }
            }
            if !properties.labels.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { labels(properties.labels) }.fixedSize()
                    VStack(alignment: .leading, spacing: 6) { labels(properties.labels) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Labels: \(properties.labels.map(\.name).joined(separator: ", "))")
            }
            if let parent = summary.parentId {
                taskLink(ProntoTaskKey(hostId: summary.hostId, taskId: parent)) {
                    LabeledContent("Parent Task") {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(verbatim: prontoDetailNonblank(properties.parentTitle) ?? parent)
                            if properties.parentArchived == true {
                                Text("Archived").font(.caption).foregroundStyle(RelayColors.inkSecondary)
                            }
                        }
                    }
                }
            }
            taskLink(nil) {
                LabeledContent("Host") {
                    Text(verbatim: context.hostName)
                        .foregroundStyle(RelayColors.inkPrimary)
                }
            }
        }
        .font(.subheadline)
        .foregroundStyle(RelayColors.inkSecondary)
        .prontoDetailSurface()
    }

    @ViewBuilder
    private func gitStatus(_ properties: TaskProperties, palette: ProntoDetailPalette) -> some View {
        if let ahead = properties.gitAhead {
            Label("\(ahead) ahead", systemImage: "arrow.up").foregroundStyle(palette.added)
        }
        if let behind = properties.gitBehind {
            Label("\(behind) behind", systemImage: "arrow.down").foregroundStyle(palette.waiting)
        }
        if let dirty = properties.gitDirty {
            Label(dirty ? "Uncommitted changes" : "Clean", systemImage: dirty ? "circle.fill" : "checkmark")
                .foregroundStyle(dirty ? palette.waiting : RelayColors.inkSecondary)
        }
    }

    private func labels(_ labels: [TaskProperties.Label]) -> some View {
        ForEach(labels, id: \.name) { label in
            let tint = RelayIdentity.projectColor(label.color, name: label.name, colorScheme: colorScheme)
            RelayTagChip(title: label.name, tint: tint)
        }
    }

    @ViewBuilder
    private func taskLink<Content: View>(_ key: ProntoTaskKey?, @ViewBuilder label: () -> Content) -> some View {
        if isInteractive && (key != nil || context.host != nil) {
            Button {
                if let key { context.onSelectTask(key) }
                else { context.onInspectHost(context.taskKey.hostId) }
            } label: {
                HStack {
                    label()
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(RelayColors.inkSecondary)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            label()
        }
    }
}

struct ProntoTaskSubtasksCard: View {
    let context: ProntoTaskSelectionContext
    let detail: TaskDetail
    let isInteractive: Bool

    @ScaledMetric(relativeTo: .caption) private var pipSize: CGFloat = 16

    var body: some View {
        let counts = detail.summary.subtaskCounts
        if !detail.subtasks.isEmpty || counts.waiting > 0 || counts.running > 0 || counts.failed > 0 || counts.done > 0 {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    ProntoDetailHeading(title: "Subtasks", icon: "point.topleft.down.to.point.bottomright.curvepath")
                    Spacer(minLength: 4)
                    Text(subtaskSummary(counts))
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(RelayColors.inkSecondary)
                }

                ForEach(detail.subtasks) { subtask in
                    Divider()
                        .overlay(RelayColors.hairline)
                    subtaskRow(subtask)
                }
            }
            .prontoDetailSurface()
        }
    }

    private func subtaskSummary(_ counts: TaskSummary.SubtaskCounts) -> String {
        var parts: [String] = []
        if counts.waiting > 0 { parts.append("\(counts.waiting) waiting") }
        if counts.running > 0 { parts.append("\(counts.running) running") }
        if counts.failed > 0 { parts.append("\(counts.failed) failed") }
        if counts.done > 0 { parts.append("\(counts.done) done") }
        return parts.isEmpty ? "\(detail.subtasks.count) total" : parts.joined(separator: " · ")
    }

    @ViewBuilder
    private func subtaskRow(_ subtask: TaskSummary) -> some View {
        let content = VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image("Pip")
                    .renderingMode(.template)
                    .resizable()
                    .scaledToFit()
                    .frame(width: pipSize, height: pipSize)
                    .foregroundStyle(RelayIdentity.tint(for: "\(subtask.hostId)/\(subtask.id)"))
                    .accessibilityHidden(true)

                Text(verbatim: prontoDetailNonblank(subtask.title) ?? subtask.id)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(RelayColors.inkPrimary)
                    .lineLimit(1)
            }
            HStack(spacing: 8) {
                ProntoDetailStatus(task: subtask)
                ProntoDetailModelLine(task: subtask)
            }
            if subtask.isSubagentReadOnly {
                Label("Read-only", systemImage: "lock")
                    .font(.caption)
                    .foregroundStyle(RelayColors.inkSecondary)
            }
        }

        if isInteractive {
            Button {
                context.onSelectTask(ProntoTaskKey(hostId: subtask.hostId, taskId: subtask.id))
            } label: {
                HStack {
                    content
                    Spacer(minLength: 4)
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RelayColors.inkSecondary)
                }
                .frame(minHeight: 44)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
        } else {
            content
        }
    }
}

struct ProntoTaskUsageCard: View {
    let usage: Usage
    let fallbackRatio: Double?

    private var totalTokens: Int {
        (usage.cachedTokens ?? 0) + (usage.inputTokens ?? 0) + (usage.outputTokens ?? 0)
    }

    var body: some View {
        if usage.contextRatio != nil || fallbackRatio != nil || usage.inputTokens != nil || usage.cachedTokens != nil
            || usage.outputTokens != nil || usage.totalCostUsd != nil || usage.lastTurnDurationMs != nil {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    ProntoDetailHeading(title: "Usage", icon: "gauge.with.dots.needle.67percent")
                    Spacer(minLength: 4)
                    if let cost = usage.totalCostUsd {
                        Text(cost.formatted(.currency(code: "USD").precision(.fractionLength(2...4))))
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(RelayColors.inkPrimary)
                    }
                }

                if totalTokens > 0 {
                    tokenMixBar
                } else if let ratio = usage.contextRatio ?? fallbackRatio {
                    ProgressView(value: ratio, total: 1) {
                        Text("Context Used")
                    } currentValueLabel: {
                        Text(ratio, format: .percent.precision(.fractionLength(0)))
                            .monospacedDigit()
                    }
                    .tint(.accentColor)
                }

                if let count = usage.cachedTokens {
                    detailValue("Cached input", count.formatted())
                }
                if let count = usage.inputTokens {
                    detailValue("New input", count.formatted())
                }
                if let count = usage.outputTokens {
                    detailValue("Output", count.formatted())
                }
                if let ms = usage.lastTurnDurationMs {
                    detailValue("Last turn", Duration.milliseconds(ms).formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2)))
                }
            }
            .font(.subheadline)
            .foregroundStyle(RelayColors.inkSecondary)
            .prontoDetailSurface()
        }
    }

    private var tokenMixBar: some View {
        let cached = Double(usage.cachedTokens ?? 0)
        let fresh = Double(usage.inputTokens ?? 0)
        let output = Double(usage.outputTokens ?? 0)
        let sum = max(cached + fresh + output, 1)

        return VStack(alignment: .leading, spacing: 6) {
            GeometryReader { geo in
                let width = max(geo.size.width, 1)
                HStack(spacing: 2) {
                    if cached > 0 {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color.accentColor)
                            .frame(width: max(4, width * (cached / sum)))
                    }
                    if fresh > 0 {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color("Iris"))
                            .frame(width: max(4, width * (fresh / sum)))
                    }
                    if output > 0 {
                        RoundedRectangle(cornerRadius: 3, style: .continuous)
                            .fill(Color("Lagoon"))
                            .frame(width: max(4, width * (output / sum)))
                    }
                }
            }
            .frame(height: 8)
            .clipShape(Capsule())
            .accessibilityHidden(true)

            HStack(spacing: 12) {
                if usage.cachedTokens != nil { legendDot("Cached", color: .accentColor) }
                if usage.inputTokens != nil { legendDot("Input", color: Color("Iris")) }
                if usage.outputTokens != nil { legendDot("Output", color: Color("Lagoon")) }
            }
            .font(.caption2)
            .foregroundStyle(RelayColors.inkSecondary)
        }
    }

    private func legendDot(_ label: String, color: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(color)
                .frame(width: 6, height: 6)
            Text(label)
        }
    }
}

struct ProntoTaskActivityCard: View {
    let activity: TaskActivity

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                ProntoDetailHeading(title: "Activity", icon: "clock")
                Spacer(minLength: 4)
                Text("Created \(activity.createdAt, format: .relative(presentation: .named))")
                    .font(.caption)
                    .foregroundStyle(RelayColors.inkSecondary)
            }

            HStack(spacing: 6) {
                Circle()
                    .strokeBorder(Color.accentColor, lineWidth: 2)
                    .frame(width: 8, height: 8)
                Rectangle()
                    .fill(Color.accentColor.opacity(0.65))
                    .frame(height: 2)
                Circle()
                    .fill(Color.accentColor)
                    .frame(width: 8, height: 8)
            }
            .accessibilityHidden(true)

            if let value = activity.lastMessageAt {
                date("Last Message", value)
            }
            if let value = activity.turnStartedAt {
                date("Turn Started", value)
            }
            if let value = activity.waitingSince {
                date("Waiting Since", value)
            }
            if let value = activity.lastErrorAt {
                date("Last Error", value)
            }
        }
        .font(.subheadline)
        .foregroundStyle(RelayColors.inkSecondary)
        .prontoDetailSurface()
    }

    private func date(_ title: LocalizedStringKey, _ date: Date) -> some View {
        LabeledContent(title) {
            Text(date, format: .dateTime.month(.abbreviated).day().hour().minute())
                .foregroundStyle(RelayColors.inkPrimary)
        }
    }
}

private func detailValue(_ title: LocalizedStringKey, _ value: String) -> some View {
    LabeledContent(title) {
        Text(verbatim: value)
            .foregroundStyle(RelayColors.inkPrimary)
    }
}
