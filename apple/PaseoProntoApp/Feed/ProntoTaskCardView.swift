import Foundation
import ProntoModels
import ProntoState
import SwiftUI

/// Quiet, Relay-styled triage row composed around `RelayTaskRow(task:)` and `RelayIdentity`.
/// Keeps Better Paseo lane semantics, inline contextual actions, per-task pending state,
/// read-only subtask guards, and offline labels without heavy card boxes or pill clutter.
public struct ProntoTaskCardView: View {
    @Environment(ProntoAppServices.self) private var services

    private let item: ProntoFeedItem
    private let actionController: ProntoTaskActionController
    private let showsHostName: Bool
    private let onSelectTask: (ProntoTaskKey) -> Void

    public init(
        item: ProntoFeedItem,
        actionController: ProntoTaskActionController,
        showsHostName: Bool,
        onSelectTask: @escaping (ProntoTaskKey) -> Void
    ) {
        self.item = item
        self.actionController = actionController
        self.showsHostName = showsHostName
        self.onSelectTask = onSelectTask
    }

    private var task: TaskSummary { item.task }
    private var pendingAction: ProntoPendingTaskAction? { actionController.pendingAction(for: item.key) }
    private var feedback: ProntoTaskFeedback? { actionController.feedbackMessage(for: item.key, services: services) }
    private var canMutate: Bool { actionController.canMutate(task) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if showsStatusHeader {
                statusHeaderRow
            }

            RelayTaskRow(task: task)

            if let metadataLine {
                Text(metadataLine)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if let permission = item.pendingPermission {
                permissionSnippet(permission)
            }

            if let lastError = nonblank(task.lastError) {
                errorSnippet(lastError)
            }

            if let feedback {
                feedbackRow(feedback)
            }

            if canMutate {
                contextualActionsRow
            } else if let parentId = nonblank(task.parentId) {
                readOnlyParentButton(parentId: parentId)
            }
        }
        .padding(.vertical, 6)
        .padding(.leading, item.isFailed ? 8 : 0)
        .overlay(alignment: .leading) {
            if item.isFailed {
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(Color.red.opacity(0.75))
                    .frame(width: 3)
                    .padding(.vertical, 4)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pronto.feed.taskCard.\(item.key.hostId).\(item.key.taskId)")
    }

    private var showsStatusHeader: Bool {
        task.unread || showsHostName || item.isHostOffline || liveTimerStartDate != nil || highContextRatio != nil
    }

    private var liveTimerStartDate: Date? {
        switch task.lane {
        case .waiting:
            task.waitingSince ?? item.pendingPermission?.requestedAt
        case .running:
            task.turnStartedAt
        case .review, .done, .archived:
            nil
        }
    }

    private var highContextRatio: Double? {
        guard let ratio = task.contextUsageRatio, ratio >= 0.80 else { return nil }
        return min(max(ratio, 0), 1)
    }

    private var statusHeaderRow: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 6) {
                if task.unread {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 7, height: 7)
                        .accessibilityLabel("Unread")
                }

                if showsHostName {
                    Text(item.hostName)
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                if item.isHostOffline {
                    let badge = item.reachability.badgeText(referenceDate: context.date)
                    HStack(spacing: 3) {
                        Image(systemName: item.reachability.systemImage)
                            .accessibilityHidden(true)
                        Text(badge)
                    }
                    .font(.caption.weight(.medium))
                    .foregroundStyle(item.reachability.tint)
                    .lineLimit(1)
                }

                Spacer(minLength: 4)

                if let timerStart = liveTimerStartDate {
                    let clampedStart = min(timerStart, context.date)
                    HStack(spacing: 4) {
                        Image(systemName: task.lane == .waiting ? "clock" : "timer")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(clampedStart, style: .timer)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(task.lane == .waiting ? "Waiting duration" : "Running duration")
                }

                if let ratio = highContextRatio {
                    ProntoContextRingBadge(ratio: ratio)
                }
            }
        }
    }

    private var metadataLine: String? {
        var parts: [String] = []

        if let model = nonblank(task.model) {
            parts.append(model)
        }
        if let thinking = nonblank(task.thinkingLevel) {
            parts.append(thinking)
        }
        if let mode = nonblank(task.mode), mode.lowercased() != "default" {
            parts.append(mode)
        }
        if let plan = task.planSummary, plan.total > 0 {
            if let label = nonblank(plan.label) {
                parts.append("Plan \(plan.completed)/\(plan.total) · \(label)")
            } else {
                parts.append("Plan \(plan.completed)/\(plan.total)")
            }
        }

        let counts = task.subtaskCounts
        let totalSubtasks = counts.waiting + counts.running + counts.failed + counts.done
        if totalSubtasks > 0 {
            var subParts: [String] = []
            if counts.waiting > 0 { subParts.append("\(counts.waiting) waiting") }
            if counts.running > 0 { subParts.append("\(counts.running) running") }
            if counts.failed > 0 { subParts.append("\(counts.failed) failed") }
            if counts.done > 0 { subParts.append("\(counts.done) done") }
            let noun = totalSubtasks == 1 ? "subtask" : "subtasks"
            parts.append("\(totalSubtasks) \(noun) (\(subParts.joined(separator: ", ")))")
        }

        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func permissionSnippet(_ permission: PendingPermission) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 5) {
                Image(systemName: permissionIcon(for: permission.kind))
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .accessibilityHidden(true)
                Text(permission.summary)
                    .font(.footnote.weight(.medium))
                    .lineLimit(2)
            }

            if let command = nonblank(permission.command) {
                Text(command)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if let diff = nonblank(permission.diff) {
                Text(diff)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            } else if let questions = permission.questions, !questions.isEmpty {
                Text(
                    questions.count == 1
                        ? "1 structured question requires an answer"
                        : "\(questions.count) structured questions require answers"
                )
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.leading, 8)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.orange.opacity(0.65))
                .frame(width: 2)
        }
    }

    private func errorSnippet(_ message: String) -> some View {
        Text(message)
            .font(.caption)
            .foregroundStyle(.red)
            .lineLimit(2)
            .padding(.leading, 8)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 1)
                    .fill(Color.red.opacity(0.65))
                    .frame(width: 2)
            }
    }

    private func feedbackRow(_ feedback: ProntoTaskFeedback) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
                .accessibilityHidden(true)
            Text(feedback.message)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                actionController.clearFeedback(for: item.key)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss action error")
        }
    }

    @ViewBuilder
    private var contextualActionsRow: some View {
        if let pendingAction {
            HStack(spacing: 6) {
                ProgressView()
                    .controlSize(.small)
                Text(pendingAction.label)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 2)
        } else if showsContextualButtons {
            HStack(spacing: 8) {
                if let permission = item.pendingPermission {
                    permissionActionButtons(permission)
                } else if task.lane == .running || task.status == .running {
                    stopButton
                } else if task.lane == .review || task.lane == .done {
                    reviewDoneActionButtons
                }

                Spacer(minLength: 0)

                if item.isHostOffline {
                    Text("Host offline")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }
            }
            .controlSize(.small)
            .padding(.top, 2)
        }
    }

    private var showsContextualButtons: Bool {
        item.pendingPermission != nil
            || task.lane == .running
            || task.status == .running
            || task.lane == .review
            || task.lane == .done
    }

    @ViewBuilder
    private func permissionActionButtons(_ permission: PendingPermission) -> some View {
        let needsAnswers = actionController.requiresStructuredAnswers(permission)

        Button {
            if needsAnswers {
                actionController.openQuestionSheet(
                    for: item.key,
                    task: task,
                    hostName: item.hostName,
                    isHostOffline: item.isHostOffline,
                    permission: permission
                )
            } else {
                Task {
                    await actionController.approvePermission(
                        taskKey: item.key,
                        task: task,
                        hostName: item.hostName,
                        isHostOffline: item.isHostOffline,
                        permission: permission,
                        services: services
                    )
                }
            }
        } label: {
            Text(needsAnswers ? "Answer…" : "Allow")
        }
        .buttonStyle(.borderedProminent)
        .tint(item.isHostOffline ? .secondary : .accentColor)
        .accessibilityHint(
            item.isHostOffline
                ? "Host offline; tapping reports unreachable host."
                : (needsAnswers ? "Opens structured questions required before approving." : "Approves this permission request.")
        )
        .accessibilityIdentifier("pronto.feed.action.allow.\(item.key.taskId)")

        Button(role: .destructive) {
            Task {
                await actionController.denyPermission(
                    taskKey: item.key,
                    task: task,
                    permission: permission,
                    services: services
                )
            }
        } label: {
            Text("Deny")
        }
        .buttonStyle(.bordered)
        .accessibilityHint(
            item.isHostOffline
                ? "Host offline; tapping reports unreachable host."
                : "Denies this permission request."
        )
        .accessibilityIdentifier("pronto.feed.action.deny.\(item.key.taskId)")
    }

    private var stopButton: some View {
        Button(role: .destructive) {
            Task {
                await actionController.performTaskAction(
                    .stop,
                    taskKey: item.key,
                    task: task,
                    services: services
                )
            }
        } label: {
            Text("Stop")
        }
        .buttonStyle(.bordered)
        .accessibilityHint(
            item.isHostOffline
                ? "Host offline; tapping reports unreachable host."
                : "Stops the active turn."
        )
        .accessibilityIdentifier("pronto.feed.action.stop.\(item.key.taskId)")
    }

    @ViewBuilder
    private var reviewDoneActionButtons: some View {
        Button {
            Task {
                await actionController.performTaskAction(
                    task.unread ? .markRead : .keepUnread,
                    taskKey: item.key,
                    task: task,
                    services: services
                )
            }
        } label: {
            Text(task.unread ? "Mark Read" : "Keep Unread")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("pronto.feed.action.readToggle.\(item.key.taskId)")

        Button {
            Task {
                await actionController.performTaskAction(
                    .archive,
                    taskKey: item.key,
                    task: task,
                    services: services
                )
            }
        } label: {
            Text("Archive")
        }
        .buttonStyle(.bordered)
        .accessibilityIdentifier("pronto.feed.action.archive.\(item.key.taskId)")
    }

    private func readOnlyParentButton(parentId: String) -> some View {
        Button {
            onSelectTask(ProntoTaskKey(hostId: task.hostId, taskId: parentId))
        } label: {
            Label("Open Parent Task", systemImage: "arrow.up.left")
                .font(.caption)
        }
        .buttonStyle(.borderless)
        .accessibilityHint("Navigates to the parent task that owns this read-only subagent.")
    }

    private func permissionIcon(for kind: PermissionKind) -> String {
        switch kind {
        case .command: "terminal"
        case .diff: "doc.badge.gearshape"
        case .question: "questionmark.circle"
        case .other: "hand.raised"
        }
    }

    private func nonblank(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}

/// Compact circular context-window ring displayed when usage is >= 80%.
public struct ProntoContextRingBadge: View {
    private let ratio: Double

    public init(ratio: Double) {
        self.ratio = min(max(ratio, 0), 1)
    }

    private var percentage: Int {
        Int((ratio * 100).rounded())
    }

    private var tint: Color {
        if ratio >= 0.92 { return .red }
        if ratio >= 0.80 { return .orange }
        return .secondary
    }

    public var body: some View {
        HStack(spacing: 4) {
            ZStack {
                Circle()
                    .stroke(tint.opacity(0.22), lineWidth: 2)
                Circle()
                    .trim(from: 0, to: ratio)
                    .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .frame(width: 12, height: 12)
            .accessibilityHidden(true)

            Text("\(percentage)%")
                .font(.caption2.monospacedDigit().weight(.medium))
                .foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Context usage \(percentage) percent")
    }
}
