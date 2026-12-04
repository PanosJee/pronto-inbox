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
            ProgressView("Opening Task…").frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct ProntoTaskInspector: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme
    let state: ProntoTaskDetailState
    let context: ProntoTaskSelectionContext
    let controller: ProntoTaskActionController

    private var isFull: Bool { context.presentation == .full }
    private var task: TaskSummary? { state.summary(in: context) }
    private var permission: PendingPermission? { state.permission(in: context) }
    private var palette: ProntoDetailPalette { ProntoDetailPalette(colorScheme) }

    var body: some View {
        Group {
            switch context.presentation {
            case .full:
                readingPane
                    .safeAreaInset(edge: .bottom, spacing: 0) { dock }
                    .navigationTitle("Task")
                    #if os(iOS)
                    .navigationBarTitleDisplayMode(.inline)
                    #endif
            case .foldedPrimary:
                readingPane
            case .foldedSecondary:
                controlsPane
                    .safeAreaInset(edge: .bottom, spacing: 0) { dock }
            }
        }
        .background { palette.canvas.ignoresSafeArea() }
    }

    private var readingPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                sessionHeader
                if let reason = state.staleReason(in: context) {
                    syncNotice(reason)
                }
                attention
                if isFull, state.detail != nil { sectionPicker }
                detailContent
            }
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 20)
            .frame(maxWidth: 700)
            .frame(maxWidth: .infinity)
        }
        .scrollDismissesKeyboard(.interactively)
        .accessibilityIdentifier("pronto.detail.inspector")
    }

    private var controlsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Button(action: context.onClearSelection) {
                        Label("Feed", systemImage: "chevron.left")
                            .frame(minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    Spacer(minLength: 4)
                    if context.host != nil, state.staleReason(in: context) != nil { retryButton }
                    taskMenu
                }
                if let permission {
                    ProntoTaskPermissionControls(state: state, context: context, permission: permission, controller: controller)
                }
                if state.detail != nil { sectionPicker }
                if state.visibleSection == .messages, let detail = state.detail {
                    foldedDisclosures(detail)
                }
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
        VStack(alignment: .leading, spacing: 6) {
            if let task {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) { sessionStatus(task) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 4) { sessionStatus(task) }
                }
            }
            Text(verbatim: prontoDetailNonblank(task?.title) ?? context.taskKey.taskId)
                .font(.title2.weight(.semibold))
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
                .accessibilityIdentifier("pronto.detail.title")
            if let task {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { sessionModel(task) }.fixedSize(horizontal: true, vertical: false)
                    VStack(alignment: .leading, spacing: 4) { sessionModel(task) }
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
                    .foregroundStyle(.secondary)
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
            .foregroundStyle(.secondary)
    }

    @ViewBuilder private func sessionModel(_ task: TaskSummary) -> some View {
        ProntoDetailModelLine(task: task)
        if let ratio = state.detail?.usage.contextRatio ?? task.contextUsageRatio {
            Label("\(ratio.formatted(.percent.precision(.fractionLength(0)))) context", systemImage: "circle.dotted")
                .font(.footnote.monospacedDigit())
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var attention: some View {
        if let permission {
            VStack(alignment: .leading, spacing: 8) {
                ProntoTaskPermissionPreview(permission: permission, isSelectable: isFull)
                if isFull {
                    ProntoTaskPermissionControls(state: state, context: context, permission: permission, controller: controller)
                }
            }
            .prontoDetailSurface()
        } else if let task, task.failed || task.status == .failed {
            VStack(alignment: .leading, spacing: 8) {
                ProntoDetailHeading(title: "Turn Failed", icon: "exclamationmark.triangle")
                    .foregroundStyle(palette.destructive)
                if let error = prontoDetailNonblank(task.lastError) {
                    ProntoDetailMarkdown(source: error, isSelectable: isFull)
                }
            }
            .prontoDetailSurface()
        } else if let task, task.status == .running || task.lane == .running {
            VStack(alignment: .leading, spacing: 7) {
                ProntoDetailHeading(title: "Turn in Progress", icon: "bolt.horizontal.circle")
                    .foregroundStyle(Color.accentColor)
                if let plan = task.planSummary ?? state.detail?.summary.planSummary, plan.total > 0 {
                    ProgressView(value: Double(plan.completed), total: Double(plan.total)) {
                        Text(verbatim: prontoDetailNonblank(plan.label) ?? String(localized: "Plan"))
                    } currentValueLabel: {
                        Text("\(plan.completed) of \(plan.total) steps")
                    }
                    .font(.footnote)
                }
            }
            .prontoDetailSurface()
        }
    }

    private func syncNotice(_ reason: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center) {
                ProntoDetailHeading(title: state.detail == nil ? "Task Not Synced" : "Offline Snapshot", icon: "wifi.slash")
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
        .foregroundStyle(.secondary)
        .prontoDetailSurface()
        .accessibilityIdentifier("pronto.detail.staleNotice")
    }

    private var retryButton: some View {
        Button { state.retry(services: services) } label: {
            Label("Retry", systemImage: "arrow.clockwise")
                .font(.footnote.weight(.medium))
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .foregroundStyle(Color.accentColor)
        .disabled(state.isRetrying || state.isLoading)
        .accessibilityIdentifier("pronto.detail.retry")
    }

    private var sectionPicker: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) { sectionButtons }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: 4) { sectionButtons }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Task Inspector Sections")
    }

    @ViewBuilder private var sectionButtons: some View {
        ForEach(ProntoTaskDetailState.Section.allCases, id: \.self) { section in
            if section != .files || state.hasFiles {
                let selected = state.visibleSection == section
                Button {
                    state.section = section
                } label: {
                    Text(LocalizedStringKey(section.rawValue))
                        .font(.subheadline.weight(selected ? .semibold : .regular))
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 44, minHeight: 44)
                        .contentShape(.rect)
                        .overlay(alignment: .bottom) {
                            if selected { Rectangle().fill(Color.accentColor).frame(height: 2) }
                        }
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(selected ? .isSelected : [])
                .accessibilityIdentifier("pronto.detail.section.\(section.rawValue.lowercased())")
            }
        }
    }

    @ViewBuilder private var detailContent: some View {
        if let detail = state.detail {
            switch state.visibleSection {
            case .info: ProntoTaskInfo(context: context, detail: detail, isInteractive: isFull)
            case .messages: ProntoTaskConversation(state: state, detail: detail, isInteractive: isFull)
            case .files: ProntoTaskFiles(detail: detail, hostName: context.hostName, isInteractive: isFull)
            }
        } else if state.isLoading && state.staleReason(in: context) == nil {
            ProgressView("Loading Task Details…").frame(maxWidth: .infinity)
        } else if !state.isLoading {
            Text("No full task snapshot is saved on this device yet.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private var dock: some View {
        if task != nil {
            VStack(spacing: 0) {
                if let feedback = controller.feedbackMessage(for: state.key, services: services) {
                    Label(feedback.message, systemImage: feedback.isError ? "exclamationmark.circle" : "info.circle")
                        .font(.footnote)
                        .foregroundStyle(feedback.isError ? palette.destructive : .secondary)
                        .padding(.horizontal, 16)
                        .padding(.top, 8)
                        .padding(.bottom, 6)
                        .frame(maxWidth: 700, alignment: .leading)
                        .frame(maxWidth: .infinity)
                        .accessibilityIdentifier("pronto.detail.actionFeedback")
                }
                if let pending = controller.pendingAction(for: state.key), pending != .replying {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(pending.label).font(.footnote).foregroundStyle(.secondary)
                    }
                    .padding(8)
                }
                HStack(spacing: 0) {
                    ProntoTaskComposer(state: state, context: context, controller: controller)
                    if isFull { taskMenu.padding(.trailing, 10) }
                }
            }
            .background(palette.surface)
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
            if !isFull, let detail = state.detail {
                Section("Copy") {
                    if let prompt = prontoDetailNonblank(detail.firstPrompt) {
                        Button("First Prompt") { prontoCopyDetailText(prompt) }
                    }
                    if let reply = prontoDetailNonblank(detail.lastReply) {
                        Button("Latest Reply") { prontoCopyDetailText(reply) }
                    }
                    if let path = prontoDetailNonblank(detail.properties.directory) {
                        Button("Host Path") { prontoCopyDetailText(path) }
                    }
                    if let url = detail.properties.linkedPrUrl {
                        Button("Pull Request URL") { prontoCopyDetailText(url.absoluteString) }
                    }
                }
                Section("Inspect") {
                    if let parent = detail.summary.parentId {
                        Button("Parent Task") {
                            context.onSelectTask(ProntoTaskKey(hostId: state.key.hostId, taskId: parent))
                        }
                    }
                    ForEach(detail.subtasks) { task in
                        Button(prontoDetailNonblank(task.title) ?? task.id) {
                            context.onSelectTask(ProntoTaskKey(hostId: task.hostId, taskId: task.id))
                        }
                    }
                    if context.host != nil {
                        Button("Host Details") { context.onInspectHost(state.key.hostId) }
                    }
                }
            }
        } label: {
            Label("Task Actions", systemImage: "ellipsis.circle")
                .labelStyle(.iconOnly)
                .font(.title3)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .foregroundStyle(.secondary)
        .menuStyle(.borderlessButton)
        #if os(macOS)
        .menuIndicator(.hidden)
        #endif
        .fixedSize()
    }

    private func foldedDisclosures(_ detail: TaskDetail) -> some View {
        @Bindable var state = state
        return VStack(alignment: .leading, spacing: 0) {
            if !detail.workSummary.files.isEmpty {
                detailDisclosure("Changed Files", icon: "doc.on.doc", isExpanded: $state.showsChangedFiles)
            }
            if prontoDetailNonblank(detail.firstPrompt) != nil {
                detailDisclosure("First Prompt", icon: "text.alignleft", isExpanded: $state.showsFirstPrompt)
            }
            if !detail.timeline.isEmpty {
                detailDisclosure("Timeline", icon: "clock", isExpanded: $state.showsTimeline)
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
