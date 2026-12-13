import Foundation
import ProntoModels
import ProntoState
import SwiftUI

/// Relay-styled inbox triage card composed around `RelayTaskRow(task:)` and `RelayIdentity`.
/// Carries dense task metadata (project, title, model/effort, workspace/branch, plan, subtasks,
/// timers, permission/error context, and semantic action buttons) without duplicate labels.
public struct ProntoTaskCardView: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let item: ProntoFeedItem
    private let actionController: ProntoTaskActionController
    private let showsHostName: Bool
    private let isSelected: Bool
    private let onSelectTask: (ProntoTaskKey) -> Void

    public init(
        item: ProntoFeedItem,
        actionController: ProntoTaskActionController,
        showsHostName: Bool,
        isSelected: Bool = false,
        onSelectTask: @escaping (ProntoTaskKey) -> Void
    ) {
        self.item = item
        self.actionController = actionController
        self.showsHostName = showsHostName
        self.isSelected = isSelected
        self.onSelectTask = onSelectTask
    }

    private var task: TaskSummary { item.task }
    private var pendingAction: ProntoPendingTaskAction? { actionController.pendingAction(for: item.key) }
    private var feedback: ProntoTaskFeedback? { actionController.feedbackMessage(for: item.key, services: services) }
    private var canMutate: Bool { actionController.canMutate(task) }

    public var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if showsHostHeader {
                hostStatusHeaderRow
            }

            HStack(alignment: .top, spacing: 10) {
                RelayTaskRow(task: task, isUnread: task.unread, showsLaneBadge: false)
                    .frame(maxWidth: .infinity, alignment: .leading)

                if !showsHostHeader && showsTrailingTelemetry {
                    trailingTelemetryCluster
                        .padding(.top, 2)
                }
            }
            if showsMetadataChips {
                metadataChipsStrip
            }

            if let permission = item.pendingPermission {
                permissionSnippet(permission)
            }

            if let lastError = nonblank(task.lastError) {
                errorSnippet(lastError)
            } else if item.isFailed {
                errorSnippet("Turn failed — open to inspect details.")
            }

            if let feedback {
                feedbackRow(feedback)
            }

            if canMutate {
                contextualActionsRow
                    .animation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion), value: pendingAction)
            } else if let parentId = nonblank(task.parentId) {
                readOnlyParentButton(parentId: parentId)
            }
        }
        .relayCardSurface(cornerRadius: 14, padding: 14)
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(Color.accentColor.opacity(0.65), lineWidth: 1.5)
                    .allowsHitTesting(false)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pronto.feed.taskCard.\(item.key.hostId).\(item.key.taskId)")
    }

    private var showsOfflineMessage: Bool {
        services.areAllHostsOffline && item.isHostOffline
    }

    private var showsHostHeader: Bool {
        showsHostName || showsOfflineMessage
    }

    private var showsTrailingTelemetry: Bool {
        liveTimerStartDate != nil || endedAgeDate != nil || highContextRatio != nil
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

    private var endedAgeDate: Date? {
        switch task.lane {
        case .review, .done:
            task.turnEndedAt
        case .waiting, .running, .archived:
            nil
        }
    }

    private var highContextRatio: Double? {
        guard let ratio = task.contextUsageRatio, ratio >= 0.80 else { return nil }
        return min(max(ratio, 0), 1)
    }

    private var hostStatusHeaderRow: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 8) {
                if showsHostName {
                    Label(item.hostName, systemImage: "desktopcomputer")
                        .font(.caption.weight(.medium))
                        .foregroundStyle(RelayColors.inkSecondary)
                        .lineLimit(1)
                }

                if showsOfflineMessage {
                    let badge = item.reachability.badgeText(referenceDate: context.date)
                    Label(badge, systemImage: item.reachability.systemImage)
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(item.reachability.tint)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(item.reachability.tint.opacity(0.12), in: Capsule())
                        .lineLimit(1)
                }

                Spacer(minLength: 4)

                telemetryMetrics(at: context.date)
            }
        }
    }

    private var trailingTelemetryCluster: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            HStack(spacing: 6) {
                telemetryMetrics(at: context.date)
            }
        }
    }

    @ViewBuilder
    private func telemetryMetrics(at referenceDate: Date) -> some View {
        if let timerStart = liveTimerStartDate {
            let clampedStart = min(timerStart, referenceDate)
            HStack(spacing: 4) {
                Image(systemName: task.lane == .waiting ? "clock.badge.exclamationmark" : "timer")
                    .font(.caption2)
                    .foregroundStyle(ProntoFeedLane.tint(for: task.lane))
                    .accessibilityHidden(true)
                Text(clampedStart, style: .timer)
                    .font(.caption.monospacedDigit().weight(.medium))
                    .foregroundStyle(RelayColors.inkSecondary)
            }
            .accessibilityLabel(task.lane == .waiting ? "Waiting duration" : "Running duration")
        } else if let ended = endedAgeDate {
            Text(HostReachabilityPresentation.compactRelative(from: ended, to: referenceDate))
                .font(.caption.monospacedDigit())
                .foregroundStyle(RelayColors.inkSecondary)
        }

        if let ratio = highContextRatio {
            ProntoContextRingBadge(ratio: ratio)
        }
    }

    private var showsMetadataChips: Bool {
        modelLabel != nil || nonblank(task.workspaceName) != nil || task.planSummary != nil || totalSubtaskCount > 0
    }

    private var modelLabel: String? {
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
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var totalSubtaskCount: Int {
        task.subtaskCounts.running
            + task.subtaskCounts.waiting
            + task.subtaskCounts.failed
            + task.subtaskCounts.done
    }

    private var metadataChipsStrip: some View {
        RelayFlowLayout(spacing: 6, lineSpacing: 6) {
            metadataChips
        }
    }

    @ViewBuilder
    private var metadataChips: some View {
        if let label = modelLabel {
            let tint = nonblank(task.provider).map { RelayIdentity.provider($0).tint } ?? RelayColors.inkSecondary
            RelayTagChip(title: label, tint: tint, monospaced: true)
        }

        if let workspace = nonblank(task.workspaceName) {
            RelayTagChip(title: workspace, symbol: "arrow.triangle.branch", tint: .accentColor, monospaced: true)
        }

        if let plan = task.planSummary, plan.total > 0 {
            let text = if let label = nonblank(plan.label) {
                "\(plan.completed)/\(plan.total) · \(label)"
            } else {
                "\(plan.completed)/\(plan.total) steps"
            }
            RelayTagChip(title: text, symbol: "checklist", tint: RelayColors.review)
        }

        if totalSubtaskCount > 0 {
            subtaskCountsPill
        }
    }

    private var subtaskCountsPill: some View {
        let counts = task.subtaskCounts
        return HStack(spacing: 5) {
            Image(systemName: "point.3.connected.trianglepath.dotted")
                .font(.caption2)
                .foregroundStyle(RelayColors.inkSecondary)
                .accessibilityHidden(true)

            if counts.waiting > 0 {
                Text("\(counts.waiting)W")
                    .foregroundStyle(RelayColors.waiting)
            }
            if counts.running > 0 {
                Text("\(counts.running)R")
                    .foregroundStyle(Color.accentColor)
            }
            if counts.failed > 0 {
                Text("\(counts.failed)F")
                    .foregroundStyle(RelayColors.danger)
            }
            if counts.done > 0 {
                Text("\(counts.done)D")
                    .foregroundStyle(RelayColors.inkSecondary)
            }
        }
        .font(.caption.monospacedDigit().weight(.semibold))
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(RelayColors.surfaceSunken, in: Capsule())
        .accessibilityLabel(
            "Subtasks: \(counts.waiting) waiting, \(counts.running) running, \(counts.failed) failed, \(counts.done) done"
        )
    }

    private func permissionSnippet(_ permission: PendingPermission) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Image(systemName: permissionIcon(for: permission.kind))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RelayColors.waiting)
                    .accessibilityHidden(true)
                Text(permission.summary)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(RelayColors.inkPrimary)
                    .lineLimit(2)
            }

            if let command = nonblank(permission.command) {
                Text(command)
                    .font(.caption.monospaced())
                    .foregroundStyle(RelayColors.inkSecondary)
                    .lineLimit(2)
            } else if let diff = nonblank(permission.diff) {
                Text(diff)
                    .font(.caption.monospaced())
                    .foregroundStyle(RelayColors.inkSecondary)
                    .lineLimit(2)
            } else if let questions = permission.questions, !questions.isEmpty {
                Text(
                    questions.count == 1
                        ? "1 structured question requires an answer"
                        : "\(questions.count) structured questions require answers"
                )
                .font(.caption)
                .foregroundStyle(RelayColors.inkSecondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RelayColors.surfaceSunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func errorSnippet(_ message: String) -> some View {
        let dark = colorScheme == .dark
        return HStack(alignment: .top, spacing: 6) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption)
                .foregroundStyle(RelayColors.danger)
                .accessibilityHidden(true)
            Text(message)
                .font(.caption.weight(.medium))
                .foregroundStyle(RelayColors.danger)
                .lineLimit(2)
        }
        .padding(10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RelayColors.danger.opacity(dark ? 0.14 : 0.08), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private func feedbackRow(_ feedback: ProntoTaskFeedback) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Image(systemName: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(RelayColors.waiting)
                .accessibilityHidden(true)
            Text(feedback.message)
                .font(.caption)
                .foregroundStyle(RelayColors.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button {
                actionController.clearFeedback(for: item.key)
            } label: {
                Image(systemName: "xmark")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(RelayColors.inkSecondary)
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Dismiss action error")
        }
    }

    @ViewBuilder
    private var contextualActionsRow: some View {
        if let pendingAction {
            HStack(spacing: 8) {
                ProgressView()
                    .controlSize(.small)
                Text(pendingAction.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RelayColors.inkSecondary)
            }
            .contentTransition(.opacity)
            .padding(.top, 2)
        } else if showsContextualButtons {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    contextualActionButtons
                    Spacer(minLength: 0)
                    if showsOfflineMessage {
                        Text("Host offline")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(RelayColors.inkSecondary)
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    contextualActionButtons
                    if showsOfflineMessage {
                        Text("Host offline")
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(RelayColors.inkSecondary)
                    }
                }
            }
            .padding(.top, 2)
        }
    }

    @ViewBuilder
    private var contextualActionButtons: some View {
        if let permission = item.pendingPermission {
            permissionActionButtons(permission)
        } else if task.lane == .running || task.status == .running {
            stopButton
        } else if task.lane == .review || task.lane == .done {
            reviewDoneActionButtons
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
        if let mode = permission.binaryMode {
            Button {
                Task {
                    await actionController.respondBinary(
                        taskKey: item.key,
                        task: task,
                        hostName: item.hostName,
                        isHostOffline: item.isHostOffline,
                        permission: permission,
                        approve: true,
                        services: services
                    )
                }
            } label: {
                Label(mode.positiveLabel, systemImage: "checkmark")
            }
            .buttonStyle(RelayPrimaryButtonStyle(compact: true))
            .accessibilityHint(
                item.isHostOffline
                    ? "Host offline; tapping reports unreachable host."
                    : "Responds \(mode.positiveLabel) to this request."
            )
            .accessibilityIdentifier("pronto.feed.action.allow.\(item.key.taskId)")

            Button(role: .destructive) {
                Task {
                    await actionController.respondBinary(
                        taskKey: item.key,
                        task: task,
                        hostName: item.hostName,
                        isHostOffline: item.isHostOffline,
                        permission: permission,
                        approve: false,
                        services: services
                    )
                }
            } label: {
                Label(mode.negativeLabel, systemImage: "xmark")
            }
            .buttonStyle(RelayDestructiveButtonStyle(compact: true))
            .accessibilityHint(
                item.isHostOffline
                    ? "Host offline; tapping reports unreachable host."
                    : "Responds \(mode.negativeLabel) to this request."
            )
            .accessibilityIdentifier("pronto.feed.action.deny.\(item.key.taskId)")
        } else {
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
                Label(
                    needsAnswers ? "View Questions" : "Allow",
                    systemImage: needsAnswers ? "list.bullet.clipboard" : "checkmark"
                )
            }
            .buttonStyle(RelayPrimaryButtonStyle(compact: true))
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
                Label("Deny", systemImage: "xmark")
            }
            .buttonStyle(RelayDestructiveButtonStyle(compact: true))
            .accessibilityHint(
                item.isHostOffline
                    ? "Host offline; tapping reports unreachable host."
                    : "Denies this permission request."
            )
            .accessibilityIdentifier("pronto.feed.action.deny.\(item.key.taskId)")
        }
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
            Label("Stop", systemImage: "stop.fill")
        }
        .buttonStyle(RelayDestructiveButtonStyle(compact: true))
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
            Label(
                task.unread ? "Mark Read" : "Keep Unread",
                systemImage: task.unread ? "envelope.open" : "envelope.badge"
            )
        }
        .buttonStyle(RelayQuietButtonStyle(compact: true))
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
            Label("Archive", systemImage: "archivebox")
        }
        .buttonStyle(RelayQuietButtonStyle(compact: true))
        .accessibilityIdentifier("pronto.feed.action.archive.\(item.key.taskId)")
    }

    private func readOnlyParentButton(parentId: String) -> some View {
        Button {
            onSelectTask(ProntoTaskKey(hostId: task.hostId, taskId: parentId))
        } label: {
            Label("Open Parent Task", systemImage: "arrow.up.left")
        }
        .buttonStyle(RelayQuietButtonStyle(compact: true))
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
        if ratio >= 0.92 { return RelayColors.danger }
        if ratio >= 0.80 { return RelayColors.waiting }
        return RelayColors.inkSecondary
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
                .font(.caption2.monospacedDigit().weight(.semibold))
                .foregroundStyle(tint)
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Context usage \(percentage) percent")
    }
}
