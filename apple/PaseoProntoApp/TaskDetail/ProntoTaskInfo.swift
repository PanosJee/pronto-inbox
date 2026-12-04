import Foundation
import ProntoModels
import ProntoState
import SwiftUI

struct ProntoTaskInfo: View {
    @Environment(\.colorScheme) private var colorScheme
    let context: ProntoTaskSelectionContext
    let detail: TaskDetail
    let isInteractive: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            workspace
            subtasks
            ProntoTaskUsage(usage: detail.usage, activity: detail.activity, fallbackRatio: detail.summary.contextUsageRatio)
        }
    }

    private var workspace: some View {
        let properties = detail.properties
        let summary = detail.summary
        let palette = ProntoDetailPalette(colorScheme)
        return VStack(alignment: .leading, spacing: 10) {
            ProntoDetailHeading(title: "Workspace & Git", icon: "folder")
            if let project = prontoDetailNonblank(summary.projectName) {
                LabeledContent("Project") {
                    Label {
                        Text(verbatim: project)
                    } icon: {
                        Image(systemName: prontoDetailNonblank(summary.projectIcon) ?? "folder")
                            .foregroundStyle(RelayIdentity.projectColor(summary.projectColor, name: project))
                    }
                }
            }
            if let name = prontoDetailNonblank(summary.workspaceName) {
                detailValue("Workspace", name)
            }
            if let kind = prontoDetailNonblank(properties.workspaceKind) { detailValue("Kind", kind) }
            if let branch = prontoDetailNonblank(properties.branch) {
                LabeledContent("Branch") { Text(verbatim: branch).monospaced() }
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
                    Text("Host Path").foregroundStyle(.secondary)
                    HStack {
                        Text(verbatim: path)
                            .monospaced()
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
                        else if let url = properties.linkedPrUrl { Text(verbatim: url.absoluteString).lineLimit(1).truncationMode(.middle) }
                    }
                    if isInteractive, let url = properties.linkedPrUrl {
                        ProntoDetailCopyButton(title: "Copy pull request URL", value: url.absoluteString)
                    }
                }
            }
            if !properties.labels.isEmpty {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { labels(properties.labels) }.fixedSize()
                    VStack(alignment: .leading, spacing: 6) { labels(properties.labels) }
                }
                .font(.footnote)
                .accessibilityElement(children: .combine)
                .accessibilityLabel("Labels: \(properties.labels.map(\.name).joined(separator: ", "))")
            }
            if let parent = summary.parentId {
                taskLink(ProntoTaskKey(hostId: summary.hostId, taskId: parent)) {
                    LabeledContent("Parent Task") {
                        VStack(alignment: .trailing, spacing: 4) {
                            Text(verbatim: prontoDetailNonblank(properties.parentTitle) ?? parent)
                            if properties.parentArchived == true {
                                Text("Archived").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            taskLink(nil) {
                LabeledContent("Host") { Text(verbatim: context.hostName) }
            }
        }
        .font(.subheadline)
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
                .foregroundStyle(dirty ? palette.waiting : .secondary)
        }
    }

    private func labels(_ labels: [TaskProperties.Label]) -> some View {
        ForEach(labels, id: \.name) { label in
            HStack(spacing: 4) {
                Circle()
                    .fill(RelayIdentity.projectColor(label.color, name: label.name))
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(verbatim: label.name)
            }
        }
    }

    @ViewBuilder
    private var subtasks: some View {
        let counts = detail.summary.subtaskCounts
        if !detail.subtasks.isEmpty || counts.waiting > 0 || counts.running > 0 || counts.failed > 0 || counts.done > 0 {
            VStack(alignment: .leading, spacing: 8) {
                ProntoDetailHeading(title: "Subtasks", icon: "point.topleft.down.to.point.bottomright.curvepath")
                Text("\(counts.waiting) waiting · \(counts.running) running · \(counts.failed) failed · \(counts.done) done")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                ForEach(detail.subtasks) { task in
                    Divider()
                    taskLink(ProntoTaskKey(hostId: task.hostId, taskId: task.id)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: prontoDetailNonblank(task.title) ?? task.id).font(.subheadline.weight(.medium))
                            ProntoDetailStatus(task: task)
                            ProntoDetailModelLine(task: task)
                            if let ratio = task.contextUsageRatio {
                                Text("\(ratio.formatted(.percent.precision(.fractionLength(0)))) context")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            if task.isSubagentReadOnly {
                                Label("Read-only", systemImage: "lock").font(.footnote).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
            .prontoDetailSurface()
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
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.secondary)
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

private struct ProntoTaskUsage: View {
    let usage: Usage
    let activity: TaskActivity
    let fallbackRatio: Double?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if usage.contextRatio != nil || fallbackRatio != nil || usage.inputTokens != nil || usage.cachedTokens != nil
                || usage.outputTokens != nil || usage.totalCostUsd != nil || usage.lastTurnDurationMs != nil {
                VStack(alignment: .leading, spacing: 9) {
                    ProntoDetailHeading(title: "Usage", icon: "gauge.with.dots.needle.67percent")
                    if let ratio = usage.contextRatio ?? fallbackRatio {
                        ProgressView(value: ratio, total: 1) {
                            Text("Context Used")
                        } currentValueLabel: {
                            Text(ratio, format: .percent.precision(.fractionLength(0)))
                                .monospacedDigit()
                        }
                        .tint(.accentColor)
                    }
                    if let count = usage.inputTokens { detailValue("Input Tokens", count.formatted()) }
                    if let count = usage.cachedTokens { detailValue("Cached Input Tokens", count.formatted()) }
                    if let count = usage.outputTokens { detailValue("Output Tokens", count.formatted()) }
                    if let cost = usage.totalCostUsd {
                        detailValue("Cost", cost.formatted(.currency(code: "USD").precision(.fractionLength(2...6))))
                    }
                    if let ms = usage.lastTurnDurationMs {
                        detailValue("Last Turn", Duration.milliseconds(ms).formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2)))
                    }
                }
                .prontoDetailSurface()
            }
            VStack(alignment: .leading, spacing: 9) {
                ProntoDetailHeading(title: "Activity", icon: "clock")
                date("Created", activity.createdAt)
                if let value = activity.lastMessageAt { date("Last Message", value) }
                if let value = activity.turnStartedAt { date("Turn Started", value) }
                if let value = activity.waitingSince { date("Waiting Since", value) }
                if let value = activity.lastErrorAt { date("Last Error", value) }
            }
            .prontoDetailSurface()
        }
        .font(.subheadline)
    }

    private func date(_ title: LocalizedStringKey, _ date: Date) -> some View {
        LabeledContent(title) { Text(date, format: .dateTime.month(.abbreviated).day().hour().minute()) }
    }
}

private func detailValue(_ title: LocalizedStringKey, _ value: String) -> some View {
    LabeledContent(title) { Text(verbatim: value) }
}
