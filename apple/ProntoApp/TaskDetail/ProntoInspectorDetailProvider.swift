import Foundation
import ProntoModels
import ProntoState
import SwiftUI

struct ProntoInspectorDetailProvider: ProntoTaskDetailProvider {
    let coordinator: ProntoTaskDetailCoordinator

    func makeFullDetail(context: ProntoTaskSelectionContext, actionController: ProntoTaskActionController) -> some View {
        pane(context: context, controller: actionController)
    }

    func makeFoldedPrimaryDetail(context: ProntoTaskSelectionContext, actionController: ProntoTaskActionController) -> some View {
        pane(context: context, controller: actionController)
    }

    func makeFoldedSecondaryControls(context: ProntoTaskSelectionContext, actionController: ProntoTaskActionController) -> some View {
        pane(context: context, controller: actionController)
    }

    @ViewBuilder private func pane(context: ProntoTaskSelectionContext, controller: ProntoTaskActionController) -> some View {
        if let state = coordinator.session, state.key == context.taskKey {
            ProntoTaskInspector(state: state, context: context, controller: controller)
                .id(state.key)
        } else {
            ProgressView("Opening Task…")
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RelayColors.canvas.ignoresSafeArea())
        }
    }
}

private struct ProntoTaskInspector: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var sectionNamespace
    @State private var detailWidth: CGFloat = 0

    let state: ProntoTaskDetailState
    let context: ProntoTaskSelectionContext
    let controller: ProntoTaskActionController

    private var isFull: Bool { context.presentation == .full }
    private var task: TaskSummary? { state.summary(in: context) }
    private var permission: PendingPermission? { state.permission(in: context) }
    private var palette: ProntoDetailPalette { ProntoDetailPalette(colorScheme) }
    private var usesExecutiveTwoColumn: Bool { isFull && detailWidth >= 600 && state.detail != nil }

    private var navigationTitleText: String {
        prontoDetailNonblank(task?.projectName) ?? "Task"
    }

    var body: some View {
        Group {
            switch context.presentation {
            case .full:
                readingPane
                    .safeAreaInset(edge: .bottom, spacing: 0) { feedbackDock }
                    .navigationTitle(navigationTitleText)
                    .navigationSubtitle(context.hostName)
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
                    .toolbar {
                        if let appActions = context.appToolbarActions {
                            #if os(iOS)
                            ToolbarItemGroup(placement: .primaryAction) {
                                Button {
                                    Task { await services.refreshFleet(hostId: services.selectedHostId) }
                                } label: {
                                    Label("Refresh Fleet", systemImage: "arrow.clockwise")
                                        .symbolEffect(.rotate, isActive: services.isRefreshing)
                                }
                                .keyboardShortcut("r")
                                .disabled(services.isRefreshing)
                                .accessibilityIdentifier("pronto.feed.refreshButton")

                                taskMenu
                            }

                            ToolbarSpacer(.flexible, placement: .bottomBar)

                            ToolbarItem(placement: .bottomBar) {
                                Button("New Task", systemImage: "plus", action: appActions.onNewTask)
                                    .keyboardShortcut("n")
                                    .buttonStyle(.glassProminent)
                                    .tint(RelayColors.prominentActionFill)
                                    .accessibilityIdentifier("pronto.inbox.newTaskButton")
                            }
                            #else
                            ToolbarItemGroup(placement: .primaryAction) {
                                Button("New Task", systemImage: "plus", action: appActions.onNewTask)
                                    .keyboardShortcut("n")
                                    .accessibilityIdentifier("pronto.inbox.newTaskButton")

                                Button {
                                    Task { await services.refreshFleet(hostId: services.selectedHostId) }
                                } label: {
                                    Label("Refresh Fleet", systemImage: "arrow.clockwise")
                                        .symbolEffect(.rotate, isActive: services.isRefreshing)
                                }
                                .keyboardShortcut("r")
                                .disabled(services.isRefreshing)
                                .accessibilityIdentifier("pronto.feed.refreshButton")

                                taskMenu
                            }
                            #endif
                        } else {
                            ToolbarItem(placement: .primaryAction) {
                                taskMenu
                            }
                        }
                    }
            case .foldedPrimary:
                readingPane
            case .foldedSecondary:
                controlsPane
                    .safeAreaInset(edge: .bottom, spacing: 0) { feedbackDock }
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.width
        } action: { _, nextWidth in
            if abs(detailWidth - nextWidth) > 8 {
                detailWidth = nextWidth
            }
        }
        .background { RelayColors.canvas.ignoresSafeArea() }
    }

    private var readingPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if usesExecutiveTwoColumn, let detail = state.detail {
                    executiveTwoColumnBody(detail)
                } else {
                    singleColumnBody
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .frame(maxWidth: usesExecutiveTwoColumn ? 980 : 700)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("pronto.detail.inspector")
    }

    @ViewBuilder
    private var singleColumnBody: some View {
        let visibleStaleReason = services.areAllHostsOffline ? state.staleReason(in: context) : nil
        sessionHeader
        ProntoTaskHeroStatsCard(
            task: task,
            detail: state.detail,
            staleReason: visibleStaleReason,
            syncedAt: state.syncedAt
        )
        if let reason = visibleStaleReason {
            syncNotice(reason)
        }
        attention
        if isFull, state.detail != nil { sectionPicker }
        detailContent
    }

    @ViewBuilder
    private func executiveTwoColumnBody(_ detail: TaskDetail) -> some View {
        HStack(alignment: .top, spacing: 16) {
            VStack(alignment: .leading, spacing: 14) {
                let visibleStaleReason = services.areAllHostsOffline ? state.staleReason(in: context) : nil
                sessionHeader
                ProntoTaskHeroStatsCard(
                    task: task,
                    detail: detail,
                    staleReason: visibleStaleReason,
                    syncedAt: state.syncedAt
                )
                ProntoTaskPropertiesCard(context: context, detail: detail, isInteractive: true)
                ProntoTaskSubtasksCard(context: context, detail: detail, isInteractive: true)
            }
            .frame(minWidth: 260, idealWidth: 300, maxWidth: 340, alignment: .topLeading)

            VStack(alignment: .leading, spacing: 14) {
                if let reason = services.areAllHostsOffline ? state.staleReason(in: context) : nil {
                    syncNotice(reason)
                }
                attention
                sectionPicker
                switch state.visibleSection {
                case .messages:
                    ProntoTaskConversation(
                        state: state,
                        context: context,
                        controller: controller,
                        detail: detail,
                        isInteractive: true
                    )
                    ProntoTaskUsageCard(usage: detail.usage, fallbackRatio: detail.summary.contextUsageRatio)
                    ProntoTaskActivityCard(activity: detail.activity)
                case .files:
                    ProntoTaskFiles(detail: detail, hostName: context.hostName, isInteractive: true)
                case .info:
                    ProntoTaskUsageCard(usage: detail.usage, fallbackRatio: detail.summary.contextUsageRatio)
                    ProntoTaskActivityCard(activity: detail.activity)
                }
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
        }
    }

    private var foldedQueueLane: TaskSummary.Lane {
        ProntoFeedLane.triageLanes.contains(services.selectedLane) ? services.selectedLane : .waiting
    }

    private var foldedQueueCount: Int {
        ProntoFeedQuery.items(
            in: foldedQueueLane,
            feeds: services.feeds,
            hosts: services.hosts,
            reachabilityByHost: services.reachabilityByHost,
            selectedHostId: services.selectedHostId
        ).count
    }

    private var controlsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(
                        foldedQueueCount <= 1
                            ? "1 remaining · \(ProntoFeedLane.title(for: foldedQueueLane))"
                            : "1 of \(foldedQueueCount) · \(ProntoFeedLane.title(for: foldedQueueLane))"
                    )
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(RelayColors.inkSecondary)
                    .accessibilityIdentifier("pronto.folded.queueProgress")

                    Menu {
                        ForEach(ProntoFeedLane.triageLanes, id: \.self) { lane in
                            Button {
                                services.selectedLane = lane
                            } label: {
                                Label(ProntoFeedLane.title(for: lane), systemImage: ProntoFeedLane.systemImage(for: lane))
                            }
                        }
                    } label: {
                        Label(ProntoFeedLane.title(for: foldedQueueLane), systemImage: "line.3.horizontal.decrease.circle")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RelayColors.surfaceSunken, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 4)
                    if context.host != nil, state.staleReason(in: context) != nil { retryButton }
                    taskMenu
                }
                if let permission {
                    let binaryMode = permission.binaryMode
                    let canSwipe = binaryMode != nil && state.canSend(in: context, services: services) && !controller.isPending(for: state.key)
                    VStack(alignment: .leading, spacing: 8) {
                        ProntoSwipeDecisionContainer(
                            mode: binaryMode,
                            isEnabled: canSwipe,
                            onDecision: { approve in
                                guard let task = state.summary(in: context) else { return }
                                Task {
                                    if await controller.respondBinary(
                                        taskKey: state.key,
                                        task: task,
                                        hostName: context.hostName,
                                        isHostOffline: !state.canSend(in: context, services: services),
                                        permission: permission,
                                        approve: approve,
                                        services: services
                                    ) {
                                        state.selectQuestion(nil)
                                        state.recordResolution(permission.id, services: services)
                                    }
                                }
                            }
                        ) {
                            ProntoTaskPermissionControls(state: state, context: context, permission: permission, controller: controller)
                                .prontoDetailSurface()
                        }

                        if case .directApproval = binaryMode, let binaryMode, canSwipe {
                            Text("← Swipe left: \(binaryMode.negativeLabel)  ·  Swipe right: \(binaryMode.positiveLabel) →")
                                .font(.caption2.weight(.medium))
                                .foregroundStyle(RelayColors.inkSecondary)
                                .frame(maxWidth: .infinity, alignment: .center)
                                .accessibilityHidden(true)
                        }
                    }
                }
                if state.detail != nil { sectionPicker }
                if state.visibleSection == .messages, let detail = state.detail {
                    foldedDisclosures(detail)
                }
                ProntoTaskComposer(state: state, context: context, controller: controller)
                    .prontoDetailSurface()
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("pronto.detail.foldedControls")
    }

    private var sessionHeader: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let task {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { sessionStatus(task) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 4) { sessionStatus(task) }
                }
            }
            Text(verbatim: prontoDetailNonblank(task?.title) ?? context.taskKey.taskId)
                .font(.title2.weight(.semibold))
                .foregroundStyle(RelayColors.inkPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("pronto.detail.title")

            if let task {
                HStack(spacing: 8) {
                    ProntoDetailModelLine(task: task)
                    if let branch = prontoDetailNonblank(state.detail?.properties.branch ?? task.workspaceName) {
                        RelayTagChip(title: branch, symbol: "arrow.triangle.branch", tint: .accentColor, monospaced: true)
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private func sessionStatus(_ task: TaskSummary) -> some View {
        ProntoDetailStatus(task: task)
        if let start = task.turnStartedAt ?? state.detail?.activity.turnStartedAt {
            let active = task.status == .running || task.status == .waitingPermission
            let frozenAt = state.staleReason(in: context) != nil ? state.syncedAt ?? context.feedGeneratedAt : nil
            if active, frozenAt == nil, state.staleReason(in: context) == nil {
                Text(timerInterval: min(start, .now)...Date.distantFuture, countsDown: false, showsHours: true)
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(RelayColors.inkSecondary)
                    .accessibilityLabel("Elapsed turn time")
            } else if let end = active ? frozenAt : task.turnEndedAt, end >= start {
                turnDuration(.seconds(end.timeIntervalSince(start)))
            } else if !active, let milliseconds = state.detail?.usage.lastTurnDurationMs {
                turnDuration(.milliseconds(milliseconds))
            }
        } else if task.status != .running, task.status != .waitingPermission,
                  let milliseconds = state.detail?.usage.lastTurnDurationMs {
            turnDuration(.milliseconds(milliseconds))
        }
    }

    private func turnDuration(_ duration: Duration) -> some View {
        Text(duration.formatted(.units(allowed: [.hours, .minutes, .seconds], maximumUnitCount: 2)))
            .font(.footnote.monospacedDigit())
            .foregroundStyle(RelayColors.inkSecondary)
    }

    @ViewBuilder private var attention: some View {
        if let permission {
            let binaryMode = permission.binaryMode
            let canSwipe = isFull && binaryMode != nil && state.canSend(in: context, services: services) && !controller.isPending(for: state.key)
            ProntoSwipeDecisionContainer(
                mode: binaryMode,
                isEnabled: canSwipe,
                onDecision: { approve in
                    guard let task = state.summary(in: context) else { return }
                    Task {
                        if await controller.respondBinary(
                            taskKey: state.key,
                            task: task,
                            hostName: context.hostName,
                            isHostOffline: !state.canSend(in: context, services: services),
                            permission: permission,
                            approve: approve,
                            services: services
                        ) {
                            state.selectQuestion(nil)
                            state.recordResolution(permission.id, services: services)
                        }
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 10) {
                    ProntoTaskPermissionPreview(permission: permission, isSelectable: isFull)
                    if isFull {
                        ProntoTaskPermissionControls(state: state, context: context, permission: permission, controller: controller)
                    }
                }
                .prontoDetailSurface()
                .overlay {
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .strokeBorder(RelayColors.waiting.opacity(0.35), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
        } else if let task, task.failed || task.status == .failed {
            VStack(alignment: .leading, spacing: 8) {
                ProntoDetailHeading(title: "Turn Failed", icon: "exclamationmark.triangle.fill")
                    .foregroundStyle(palette.destructive)
                if let error = prontoDetailNonblank(task.lastError) {
                    ProntoDetailMarkdown(source: error, isSelectable: isFull)
                }
            }
            .prontoDetailSurface()
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(RelayColors.danger.opacity(0.35), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        } else if let task, task.status == .running || task.lane == .running {
            ProntoDetailHeading(title: "Turn in Progress", icon: RelayLaneKind.running.symbol)
                .foregroundStyle(Color.accentColor)
                .frame(maxWidth: .infinity, alignment: .leading)
                .prontoDetailSurface()
        }
    }

    private func syncNotice(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .center) {
                ProntoDetailHeading(title: state.detail == nil ? "Task Not Synced" : "Offline Snapshot", icon: "wifi.slash")
                    .foregroundStyle(RelayColors.waiting)
                Spacer(minLength: 0)
                if isFull, context.host != nil { retryButton }
            }
            if let syncedAt = state.syncedAt {
                TimelineView(.periodic(from: .now, by: 30)) { tick in
                    let age = HostReachabilityPresentation.compactRelative(from: syncedAt, to: tick.date)
                    Text("Last synced \(age)").fontWeight(.medium)
                }
            }
            Text(verbatim: reason)
            if let error = state.loadError { Text(verbatim: error) }
        }
        .font(.footnote)
        .foregroundStyle(RelayColors.inkSecondary)
        .prontoDetailSurface()
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(RelayColors.waiting.opacity(0.38), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityIdentifier("pronto.detail.staleNotice")
    }

    private var retryButton: some View {
        Button { state.retry(services: services) } label: {
            Label("Retry", systemImage: "arrow.clockwise")
        }
        .buttonStyle(RelaySecondaryButtonStyle(compact: true))
        .disabled(state.isRetrying || state.isLoading)
        .accessibilityIdentifier("pronto.detail.retry")
    }

    private var sectionPicker: some View {
        HStack(spacing: 4) {
            ForEach(ProntoTaskDetailState.Section.allCases, id: \.self) { section in
                if section != .files || state.hasFiles {
                    let selected = state.visibleSection == section
                    Button {
                        withAnimation(RelayMotion.spring(RelayMotion.laneSwitch, reduceMotion: reduceMotion)) {
                            state.section = section
                        }
                    } label: {
                        Text(LocalizedStringKey(section.rawValue))
                            .font(.subheadline.weight(selected ? .semibold : .medium))
                            .foregroundStyle(selected ? RelayColors.inkPrimary : RelayColors.inkSecondary)
                            .frame(maxWidth: .infinity, minHeight: 38)
                            .background {
                                if selected {
                                    Capsule()
                                        .fill(RelayColors.surface)
                                        .overlay {
                                            Capsule()
                                                .strokeBorder(RelayColors.hairline, lineWidth: 1)
                                        }
                                        .matchedGeometryEffect(id: "detailSectionPill", in: sectionNamespace)
                                }
                            }
                            .contentShape(Capsule())
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityAddTraits(selected ? .isSelected : [])
                    .accessibilityIdentifier("pronto.detail.section.\(section == .messages ? "messages" : section.rawValue.lowercased())")
                }
            }
        }
        .padding(4)
        .background(RelayColors.surfaceSunken, in: Capsule())
        .sensoryFeedback(.selection, trigger: state.visibleSection)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Task Inspector Sections")
    }

    @ViewBuilder private var detailContent: some View {
        if let detail = state.detail {
            switch state.visibleSection {
            case .info: ProntoTaskInfo(context: context, detail: detail, isInteractive: isFull)
            case .messages:
                ProntoTaskConversation(
                    state: state,
                    context: context,
                    controller: controller,
                    detail: detail,
                    isInteractive: isFull
                )
            case .files: ProntoTaskFiles(detail: detail, hostName: context.hostName, isInteractive: isFull)
            }
        } else if state.isLoading && state.staleReason(in: context) == nil {
            ProgressView("Loading Task Details…")
                .foregroundStyle(RelayColors.inkSecondary)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 24)
        } else if !state.isLoading {
            Text("No full task snapshot is saved on this device yet.")
                .font(.footnote)
                .foregroundStyle(RelayColors.inkSecondary)
        }
    }

    @ViewBuilder private var feedbackDock: some View {
        let feedback = controller.feedbackMessage(for: state.key, services: services)
        let pending = controller.pendingAction(for: state.key)
        if task != nil, feedback != nil || (pending != nil && pending != .replying) {
            VStack(spacing: 6) {
                if let feedback {
                    Label(feedback.message, systemImage: feedback.isError ? "exclamationmark.circle" : "info.circle")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(feedback.isError ? palette.destructive : RelayColors.inkSecondary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .frame(maxWidth: 720, alignment: .leading)
                        .background(RelayColors.surface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .strokeBorder(RelayColors.hairline, lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        .accessibilityIdentifier("pronto.detail.actionFeedback")
                }
                if let pending, pending != .replying {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(pending.label)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(RelayColors.inkSecondary)
                    }
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(RelayColors.surface, in: Capsule())
                }
            }
            .padding(.horizontal, 14)
            .padding(.bottom, 8)
            .padding(.top, 10)
            .animation(RelayMotion.spring(RelayMotion.banner, reduceMotion: reduceMotion), value: feedback?.message)
        }
    }

    private var taskMenu: some View {
        Menu {
            if let task {
                let archived = task.status == .archived || task.lane == .archived
                Section("Task") {
                    Group {
                        if archived {
                            Button("Unarchive", systemImage: "archivebox") { perform(.unarchive, allowsArchived: true) }
                        } else {
                            if task.status == .running || task.lane == .running {
                                Button("Stop Turn", systemImage: "stop.fill", role: .destructive) { perform(.stop) }
                            }
                            if task.unread {
                                Button("Mark Read", systemImage: "envelope.open") { perform(.markRead) }
                            } else {
                                Button("Keep Unread", systemImage: "envelope.badge") { perform(.keepUnread) }
                            }
                            Button("Archive", systemImage: "archivebox") { perform(.archive) }
                        }
                    }
                    .disabled(state.mutationBlock(in: context, allowsArchived: archived) != nil || controller.isPending(for: state.key))
                }
            }
            if let detail = state.detail {
                Section("Copy") {
                    if let summary = detail.sessionSummary, !summary.bullets.isEmpty {
                        Button("AI Summary", systemImage: "sparkles") {
                            let lines = ([summary.headline].compactMap { $0 } + summary.bullets.map { "• \($0)" }).joined(separator: "\n")
                            prontoCopyDetailText(lines)
                        }
                    }
                    if let prompt = prontoDetailNonblank(detail.firstPrompt) {
                        Button("First Prompt", systemImage: "text.alignleft") { prontoCopyDetailText(prompt) }
                    }
                    if let reply = prontoDetailNonblank(detail.lastReply) {
                        Button("Latest Reply", systemImage: "bubble.left") { prontoCopyDetailText(reply) }
                    }
                    if let path = prontoDetailNonblank(detail.properties.directory) {
                        Button("Host Path", systemImage: "folder") { prontoCopyDetailText(path) }
                    }
                    if let url = detail.properties.linkedPrUrl {
                        Button("Pull Request URL", systemImage: "link") { prontoCopyDetailText(url.absoluteString) }
                    }
                }
                if !isFull {
                    Section("Inspect") {
                        if let parent = detail.summary.parentId {
                            Button("Parent Task", systemImage: "arrow.up.left.circle") {
                                context.onSelectTask(ProntoTaskKey(hostId: state.key.hostId, taskId: parent))
                            }
                        }
                        ForEach(detail.subtasks) { subtask in
                            Button(prontoDetailNonblank(subtask.title) ?? subtask.id) {
                                context.onSelectTask(ProntoTaskKey(hostId: subtask.hostId, taskId: subtask.id))
                            }
                        }
                        if context.host != nil {
                            Button("Host Details", systemImage: "desktopcomputer") { context.onInspectHost(state.key.hostId) }
                        }
                    }
                }
            }
            if let appActions = context.appToolbarActions {
                ProntoInboxMenuSections(
                    scopedHostId: services.selectedHostId,
                    onNewTask: appActions.onNewTask,
                    onSearch: appActions.onSearch,
                    onShowHosts: appActions.onShowHosts
                )
            }
        } label: {
            Label("Task Actions", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
        }
        .accessibilityIdentifier("pronto.detail.actionsMenu")
    }

    private func foldedDisclosures(_ detail: TaskDetail) -> some View {
        @Bindable var state = state
        return VStack(alignment: .leading, spacing: 0) {
            if !detail.workSummary.files.isEmpty {
                detailDisclosure("Changed Files", icon: "doc.on.doc", isExpanded: $state.showsChangedFiles)
            }
        }
    }

    private func perform(_ action: TaskAction, allowsArchived: Bool = false) {
        Task {
            guard state.canSend(in: context, services: services, allowsArchived: allowsArchived),
                  let task = state.summary(in: context) else { return }
            if await controller.performTaskAction(action, taskKey: state.key, task: task, services: services) {
                state.refreshAfterAction(services: services)
            }
        }
    }
}
