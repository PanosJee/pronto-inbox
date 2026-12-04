import Foundation
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Presentation surface requested from the T10 detail seam across adaptive poses.
public enum ProntoTaskDetailPresentation: Equatable, Sendable {
    /// Standard full detail column (`NavigationSplitView` detail, iPhone push, or Duo vertical book split).
    case full
    /// Upper viewing pane in a horizontally folded Duo pose (seated / standing).
    case foldedPrimary
    /// Lower touch-control pane in a horizontally folded Duo pose (attention actions + composer).
    case foldedSecondary
}

/// Typed context handed from T9 `ProntoAdaptiveShell` into the T10 selected-task detail seam.
@MainActor
public struct ProntoTaskSelectionContext {
    public let taskKey: ProntoTaskKey
    public let summary: TaskSummary?
    public let host: Host?
    public let reachability: HostReachabilityPresentation?
    public let feedGeneratedAt: Date?
    public let pendingPermission: PendingPermission?
    public let presentation: ProntoTaskDetailPresentation
    public let onSelectTask: @MainActor (ProntoTaskKey) -> Void
    public let onClearSelection: @MainActor () -> Void
    public let onInspectHost: @MainActor (String) -> Void

    public var hostName: String {
        host?.hostname ?? taskKey.hostId
    }

    public var isHostOffline: Bool {
        guard let status = reachability?.status else { return true }
        return status == .offline || status == .tailscaleOff
    }

    public init(
        taskKey: ProntoTaskKey,
        summary: TaskSummary?,
        host: Host?,
        reachability: HostReachabilityPresentation?,
        feedGeneratedAt: Date?,
        pendingPermission: PendingPermission?,
        presentation: ProntoTaskDetailPresentation,
        onSelectTask: @escaping @MainActor (ProntoTaskKey) -> Void,
        onClearSelection: @escaping @MainActor () -> Void,
        onInspectHost: @escaping @MainActor (String) -> Void
    ) {
        self.taskKey = taskKey
        self.summary = summary
        self.host = host
        self.reachability = reachability
        self.feedGeneratedAt = feedGeneratedAt
        self.pendingPermission = pendingPermission
        self.presentation = presentation
        self.onSelectTask = onSelectTask
        self.onClearSelection = onClearSelection
        self.onInspectHost = onInspectHost
    }
}

/// SwiftUI composition seam allowing T10 (`TaskDetail/`) to plug full unfolded task details,
/// folded upper reading view, and folded lower attention+composer controls into `ProntoAdaptiveShell`
/// without altering Duo layout or feed state ownership.
@MainActor
public protocol ProntoTaskDetailProvider {
    associatedtype FullDetailView: View
    associatedtype FoldedPrimaryView: View
    associatedtype FoldedSecondaryView: View

    @ViewBuilder
    func makeFullDetail(
        context: ProntoTaskSelectionContext,
        actionController: ProntoTaskActionController
    ) -> FullDetailView

    @ViewBuilder
    func makeFoldedPrimaryDetail(
        context: ProntoTaskSelectionContext,
        actionController: ProntoTaskActionController
    ) -> FoldedPrimaryView

    @ViewBuilder
    func makeFoldedSecondaryControls(
        context: ProntoTaskSelectionContext,
        actionController: ProntoTaskActionController
    ) -> FoldedSecondaryView
}

/// Default T9 interim provider backed strictly by real cached/live `TaskSummary` and
/// `services.taskDetail(host:taskId:)` data plus real `IntentExecutor` actions and navigation.
@MainActor
public struct ProntoInterimTaskDetailProvider: ProntoTaskDetailProvider {
    public init() {}

    public func makeFullDetail(
        context: ProntoTaskSelectionContext,
        actionController: ProntoTaskActionController
    ) -> some View {
        ProntoInterimTaskDetailView(
            context: context,
            actionController: actionController,
            showsInlineActions: true
        )
    }

    public func makeFoldedPrimaryDetail(
        context: ProntoTaskSelectionContext,
        actionController: ProntoTaskActionController
    ) -> some View {
        ProntoInterimTaskDetailView(
            context: context,
            actionController: actionController,
            showsInlineActions: false
        )
    }

    public func makeFoldedSecondaryControls(
        context: ProntoTaskSelectionContext,
        actionController: ProntoTaskActionController
    ) -> some View {
        ProntoInterimFoldedControlsView(
            context: context,
            actionController: actionController
        )
    }
}

/// Interim read-only & attention view used until T10 lands, displaying real summary/detail data
/// from live bridges or `OfflineSnapshotStore` and real parent/subtask/host navigation.
struct ProntoInterimTaskDetailView: View {
    @Environment(ProntoAppServices.self) private var services

    let context: ProntoTaskSelectionContext
    let actionController: ProntoTaskActionController
    let showsInlineActions: Bool

    @State private var detailSnapshot: TaskDetailSnapshot?
    @State private var isLoadingDetail = false
    @State private var detailLoadError: String?

    private var resolvedSummary: TaskSummary? {
        detailSnapshot?.detail.summary ?? context.summary
    }

    private var resolvedPermission: PendingPermission? {
        context.pendingPermission ?? detailSnapshot?.detail.summary.topPermission
    }

    private var navigationTitleText: String {
        if let title = resolvedSummary?.title, !title.isEmpty {
            return title
        }
        return context.taskKey.taskId
    }

    var body: some View {
        VStack(spacing: 0) {
            ProntoOfflineBanner(
                scopeHostId: context.taskKey.hostId,
                onInspectHosts: { context.onInspectHost(context.taskKey.hostId) }
            )
            .padding(.horizontal, 12)

            List {
                if let detailSnapshot, detailSnapshot.isOffline {
                Section {
                    TimelineView(.periodic(from: .now, by: 30)) { tick in
                        let age = HostReachabilityPresentation.compactRelative(
                            from: detailSnapshot.syncedAt,
                            to: tick.date
                        )
                        Label(
                            "Offline Snapshot · \(context.hostName) last synced \(age)",
                            systemImage: "clock.arrow.trianglehead.counterclockwise.rotate.90"
                        )
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.secondary)
                    }
                }
            }

            if let summary = resolvedSummary {
                Section("Summary") {
                    VStack(alignment: .leading, spacing: 10) {
                        RelayTaskRow(task: summary)

                        if let host = context.host {
                            Button {
                                context.onInspectHost(host.hostId)
                            } label: {
                                HStack(spacing: 6) {
                                    Image(systemName: "desktopcomputer")
                                    Text(host.hostname)
                                    if let reachability = context.reachability {
                                        Text("· \(reachability.shortLabel)")
                                            .foregroundStyle(reachability.tint)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption2)
                                        .foregroundStyle(.tertiary)
                                }
                                .font(.footnote)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 2)
                }

                if showsInlineActions {
                    attentionAndActionsSection(summary: summary)
                }

                if let detail = detailSnapshot?.detail {
                    propertiesSection(detail.properties, summary: summary)
                    workSummarySection(detail.workSummary)

                    if let prompt = nonblank(detail.firstPrompt) {
                        Section("First Prompt") {
                            Text(prompt)
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                    }

                    if let reply = nonblank(detail.lastReply) {
                        Section("Last Reply") {
                            Text(reply)
                                .font(.callout)
                                .textSelection(.enabled)
                        }
                    }

                    if !detail.subtasks.isEmpty {
                        Section("Subtasks (\(detail.subtasks.count))") {
                            ForEach(detail.subtasks) { subtask in
                                Button {
                                    context.onSelectTask(
                                        ProntoTaskKey(hostId: subtask.hostId, taskId: subtask.id)
                                    )
                                } label: {
                                    HStack {
                                        RelayTaskRow(task: subtask)
                                        Spacer(minLength: 8)
                                        Image(systemName: "chevron.right")
                                            .font(.caption2)
                                            .foregroundStyle(.tertiary)
                                    }
                                }
                                .buttonStyle(.plain)
                            }
                        }
                    }
                } else if isLoadingDetail {
                    Section {
                        HStack(spacing: 10) {
                            ProgressView()
                                .controlSize(.small)
                            Text("Loading task details…")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        }
                    }
                } else if let detailLoadError {
                    Section("Task Details") {
                        Label(detailLoadError, systemImage: "icloud.slash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                }
            } else {
                Section {
                    ContentUnavailableView {
                        Label("Task Not in Snapshot", systemImage: "doc.questionmark")
                    } description: {
                        Text("Task \(context.taskKey.taskId) on \(context.hostName) is not cached locally yet.")
                    } actions: {
                        Button("Refresh Host") {
                            Task { await services.refreshFleet(hostId: context.taskKey.hostId) }
                        }
                        .buttonStyle(.bordered)
                    }
                }
                .listRowBackground(Color.clear)
            }
        }
            #if os(macOS)
            .listStyle(.inset)
            #else
            .listStyle(.insetGrouped)
            #endif
        }
        .navigationTitle(navigationTitleText)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if context.presentation == .foldedPrimary {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        context.onClearSelection()
                    } label: {
                        Label("Feed", systemImage: "chevron.left")
                    }
                }
            }

            ToolbarItem(placement: .primaryAction) {
                Button {
                    Task { await loadDetail() }
                } label: {
                    if isLoadingDetail {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Reload Task", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(isLoadingDetail)
            }
        }
        .task(id: context.taskKey) {
            detailSnapshot = nil
            detailLoadError = nil
            await loadDetail()
        }
    }

    @ViewBuilder
    private func attentionAndActionsSection(summary: TaskSummary) -> some View {
        let canMutate = actionController.canMutate(summary)
        let pendingAction = actionController.pendingAction(for: context.taskKey)
        let feedback = actionController.feedbackMessage(for: context.taskKey, services: services)

        if resolvedPermission != nil || !canMutate || feedback != nil || summary.lane != .archived {
            Section("Attention & Actions") {
                if let permission = resolvedPermission {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(permission.summary, systemImage: "hand.raised.fill")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.orange)

                        if let command = nonblank(permission.command) {
                            Text(command)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                        }

                        if let diff = nonblank(permission.diff) {
                            Text(diff)
                                .font(.caption.monospaced())
                                .textSelection(.enabled)
                                .lineLimit(8)
                                .padding(8)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                    .padding(.vertical, 2)
                }

                if let feedback {
                    Label(feedback.message, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                }

                if !canMutate {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("This subagent is read-only.", systemImage: "lock")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        if let parentId = nonblank(summary.parentId) {
                            Button {
                                context.onSelectTask(
                                    ProntoTaskKey(hostId: summary.hostId, taskId: parentId)
                                )
                            } label: {
                                Label("Open Parent Task", systemImage: "arrow.up.left.circle")
                            }
                            .buttonStyle(.bordered)
                        }
                    }
                } else if let pendingAction {
                    HStack(spacing: 8) {
                        ProgressView()
                            .controlSize(.small)
                        Text(pendingAction.label)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    ProntoTaskDetailActionStrip(
                        context: context,
                        summary: summary,
                        permission: resolvedPermission,
                        actionController: actionController
                    )
                }
            }
        }
    }

    @ViewBuilder
    private func propertiesSection(_ properties: TaskProperties, summary: TaskSummary) -> some View {
        Section("Workspace & Git") {
            if let branch = nonblank(properties.branch) {
                LabeledContent("Branch") {
                    HStack(spacing: 6) {
                        Text(branch)
                            .font(.callout.monospaced())
                        if let ahead = properties.gitAhead, ahead > 0 {
                            Text("+\(ahead)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.green)
                        }
                        if let behind = properties.gitBehind, behind > 0 {
                            Text("-\(behind)")
                                .font(.caption.monospacedDigit().weight(.semibold))
                                .foregroundStyle(.orange)
                        }
                        if properties.gitDirty == true {
                            Circle()
                                .fill(.orange)
                                .frame(width: 7, height: 7)
                                .accessibilityLabel("Dirty working tree")
                        }
                    }
                }
            }

            if let directory = nonblank(properties.directory) {
                LabeledContent("Directory") {
                    Text(directory)
                        .font(.caption.monospaced())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }

            if let prURL = properties.linkedPrUrl {
                LabeledContent("Pull Request") {
                    Link(
                        properties.linkedPrNumber.map { "#\($0)" } ?? prURL.absoluteString,
                        destination: prURL
                    )
                }
            }

            if let parentId = nonblank(summary.parentId) {
                Button {
                    context.onSelectTask(ProntoTaskKey(hostId: summary.hostId, taskId: parentId))
                } label: {
                    LabeledContent("Parent Task") {
                        HStack(spacing: 4) {
                            Text(nonblank(properties.parentTitle) ?? parentId)
                            Image(systemName: "chevron.right")
                                .font(.caption2)
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    private func workSummarySection(_ work: WorkSummary) -> some View {
        Section("Work Summary") {
            HStack(spacing: 14) {
                Label("\(work.stepCount) steps", systemImage: "list.number")
                Label("\(work.toolCallCount) tools", systemImage: "wrench.and.screwdriver")
                Label("\(work.editedFileCount) files", systemImage: "doc.text")
            }
            .font(.footnote)
            .foregroundStyle(.secondary)

            if work.linesAdded > 0 || work.linesRemoved > 0 {
                HStack(spacing: 10) {
                    Text("+\(work.linesAdded)")
                        .foregroundStyle(.green)
                    Text("-\(work.linesRemoved)")
                        .foregroundStyle(.red)
                }
                .font(.caption.monospacedDigit().weight(.semibold))
            }
        }
    }

    private func loadDetail() async {
        guard let host = context.host else { return }
        isLoadingDetail = true
        defer { isLoadingDetail = false }
        do {
            detailSnapshot = try await services.taskDetail(host: host, taskId: context.taskKey.taskId)
            detailLoadError = nil
        } catch {
            detailLoadError = error.localizedDescription
        }
    }

    private func nonblank(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }
}

/// Lower touch-control pane used in horizontally folded iPhone Duo poses (seated / standing),
/// keeping permission approvals, task actions, and sibling task switching below the hinge.
struct ProntoInterimFoldedControlsView: View {
    @Environment(ProntoAppServices.self) private var services

    let context: ProntoTaskSelectionContext
    let actionController: ProntoTaskActionController

    private var laneItems: [ProntoFeedItem] {
        ProntoFeedQuery.items(
            in: services.selectedLane,
            feeds: services.feeds,
            hosts: services.hosts,
            reachabilityByHost: services.reachabilityByHost,
            selectedHostId: services.selectedHostId
        )
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack {
                    Text("Triage Controls")
                        .font(.subheadline.weight(.semibold))
                    Spacer()
                    if context.isHostOffline {
                        Label("Host offline", systemImage: "icloud.slash")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.orange)
                    }
                }

                if let summary = context.summary {
                    if let feedback = actionController.feedbackMessage(for: context.taskKey, services: services) {
                        Label(feedback.message, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    }

                    if let pending = actionController.pendingAction(for: context.taskKey) {
                        HStack(spacing: 8) {
                            ProgressView()
                                .controlSize(.small)
                            Text(pending.label)
                                .font(.subheadline.weight(.medium))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(12)
                        .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 12))
                    } else if !actionController.canMutate(summary) {
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Read-only subagent — actions disabled.", systemImage: "lock")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                            if let parentId = summary.parentId, !parentId.isEmpty {
                                Button {
                                    context.onSelectTask(
                                        ProntoTaskKey(hostId: summary.hostId, taskId: parentId)
                                    )
                                } label: {
                                    Label("Open Parent Task", systemImage: "arrow.up.left.circle")
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                    } else {
                        if let permission = context.pendingPermission {
                            Text(permission.summary)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }

                        ProntoTaskDetailActionStrip(
                            context: context,
                            summary: summary,
                            permission: context.pendingPermission,
                            actionController: actionController
                        )
                    }
                }

                if !laneItems.isEmpty {
                    Divider()

                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(ProntoFeedLane.title(for: services.selectedLane)) Queue (\(laneItems.count))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(laneItems) { item in
                                    let selected = item.key == context.taskKey
                                    Button {
                                        context.onSelectTask(item.key)
                                    } label: {
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(item.task.title.isEmpty ? item.task.id : item.task.title)
                                                .font(.caption.weight(.semibold))
                                                .lineLimit(1)
                                            Text(item.hostName)
                                                .font(.caption2)
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                        }
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 8)
                                        .frame(minWidth: 120, maxWidth: 180, alignment: .leading)
                                        .background(
                                            selected ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.1),
                                            in: RoundedRectangle(cornerRadius: 10)
                                        )
                                        .overlay {
                                            RoundedRectangle(cornerRadius: 10)
                                                .strokeBorder(
                                                    selected ? Color.accentColor.opacity(0.5) : Color.clear,
                                                    lineWidth: 1
                                                )
                                        }
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }
            }
            .padding(16)
        }
        .background(Color("Canvas").opacity(0.5))
    }
}

/// Shared wired action bar used by both full interim detail and folded lower control pane.
private struct ProntoTaskDetailActionStrip: View {
    @Environment(ProntoAppServices.self) private var services

    let context: ProntoTaskSelectionContext
    let summary: TaskSummary
    let permission: PendingPermission?
    let actionController: ProntoTaskActionController

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { buttons }
            VStack(alignment: .leading, spacing: 8) { buttons }
        }
        .labelStyle(.titleAndIcon)
    }

    @ViewBuilder
    private var buttons: some View {
        if let permission {
            let needsAnswers = actionController.requiresStructuredAnswers(permission)
            Button {
                if needsAnswers {
                    actionController.openQuestionSheet(
                        for: context.taskKey,
                        task: summary,
                        hostName: context.hostName,
                        isHostOffline: context.isHostOffline,
                        permission: permission
                    )
                } else {
                    Task {
                        await actionController.approvePermission(
                            taskKey: context.taskKey,
                            task: summary,
                            hostName: context.hostName,
                            isHostOffline: context.isHostOffline,
                            permission: permission,
                            services: services
                        )
                    }
                }
            } label: {
                actionButtonLabel(
                    needsAnswers ? "Answer…" : "Allow",
                    systemImage: needsAnswers ? "list.bullet.clipboard" : "checkmark"
                )
            }
            .buttonStyle(.borderedProminent)
            .tint(context.isHostOffline ? .secondary : .accentColor)

            Button(role: .destructive) {
                Task {
                    await actionController.denyPermission(
                        taskKey: context.taskKey,
                        task: summary,
                        permission: permission,
                        services: services
                    )
                }
            } label: {
                actionButtonLabel("Deny", systemImage: "xmark")
            }
            .buttonStyle(.bordered)
        }

        if summary.lane == .running || summary.status == .running {
            Button(role: .destructive) {
                Task {
                    await actionController.performTaskAction(
                        .stop,
                        taskKey: context.taskKey,
                        task: summary,
                        services: services
                    )
                }
            } label: {
                actionButtonLabel("Stop", systemImage: "stop.fill")
            }
            .buttonStyle(.bordered)
        }

        Button {
            Task {
                await actionController.performTaskAction(
                    summary.unread ? .markRead : .keepUnread,
                    taskKey: context.taskKey,
                    task: summary,
                    services: services
                )
            }
        } label: {
            actionButtonLabel(
                summary.unread ? "Mark Read" : "Keep Unread",
                systemImage: summary.unread ? "envelope.open" : "envelope.badge"
            )
        }
        .buttonStyle(.bordered)

        if summary.lane != .archived {
            Button {
                Task {
                    await actionController.performTaskAction(
                        .archive,
                        taskKey: context.taskKey,
                        task: summary,
                        services: services
                    )
                }
            } label: {
                actionButtonLabel("Archive", systemImage: "archivebox")
            }
            .buttonStyle(.bordered)
        }
    }

    private func actionButtonLabel(_ title: String, systemImage: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: systemImage)
                .accessibilityHidden(true)
            Text(title)
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
        }
        .font(.subheadline.weight(.medium))
        .frame(minHeight: 32)
    }
}
