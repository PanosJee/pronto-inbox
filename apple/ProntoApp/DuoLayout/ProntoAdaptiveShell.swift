import Foundation
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Continuous adaptive shell spanning iPhone / outer iPhone Duo, unfolded iPhone Duo,
/// partially folded (book / seated / standing) iPhone Duo, iPad, and macOS.
///
/// Ownership and pose guarantees:
/// - Owns a single `ProntoTaskActionController` and binds directly to `services.selectedTaskKey`,
///   `services.selectedLane`, and `services.selectedHostId` above every layout branch so selection
///   and per-task pending states survive pose, rotation, and resize transitions.
/// - On iOS 27.1+ with an active `.division` reserved region, renders `ArrangementView` with
///   `.arrangementViewStyle(.split)` as an independent top-level sibling to `NavigationSplitView`
///   (never nested inside `NavigationSplitView`, `List`, or `ScrollView`).
public struct ProntoAdaptiveShell<DetailProvider: ProntoTaskDetailProvider>: View {
    private enum ShellSheet: Identifiable {
        case hosts
        case hostDetail(String)
        case newTask
        case search

        var id: String {
            switch self {
            case .hosts: "hosts"
            case .hostDetail(let hostId): "host-\(hostId)"
            case .newTask: "newTask"
            case .search: "search"
            }
        }
    }

    @Environment(ProntoAppServices.self) private var services
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass

    private let detailProvider: DetailProvider
    private let onAddHost: () -> Void

    @State private var actionController = ProntoTaskActionController()
    @State private var columnVisibility: NavigationSplitViewVisibility = .all
    @State private var preferredCompactColumn: NavigationSplitViewColumn = .sidebar
    @State private var presentedSheet: ShellSheet?
    @State private var pendingAddHostAfterSheet = false
    @State private var pendingCreatedTask: ProntoTaskKey?
    @State private var didAutoFocusInitialLane = false
    #if os(iOS)
    @State private var foldGeometry = DuoFoldGeometry.flat
    @State private var containerWidth: CGFloat = 0
    @State private var containerHeight: CGFloat = 0
    #endif

    public init(
        detailProvider: DetailProvider,
        onAddHost: @escaping () -> Void
    ) {
        self.detailProvider = detailProvider
        self.onAddHost = onAddHost
    }

    private var isDuoCoverFormFactor: Bool {
        #if os(iOS)
        return !foldGeometry.isFoldedActive
            && isCompactWidth
            && containerWidth > 0
            && containerHeight > 0
            && containerWidth < containerHeight
            && containerWidth <= 520
            && (containerWidth / containerHeight) >= 0.57
            && containerHeight <= 740
        #else
        return false
        #endif
    }

    private var isFoldedQueueExperience: Bool {
        #if os(iOS)
        return foldGeometry.isFoldedActive || isDuoCoverFormFactor
        #else
        return false
        #endif
    }

    private var focusedFoldedItem: ProntoFeedItem? {
        if let selectedKey = services.selectedTaskKey,
           let matched = currentLaneItems.first(where: { $0.key == selectedKey }) {
            return matched
        }
        return currentLaneItems.first
    }

    private var isCompactWidth: Bool {
        #if os(macOS)
        false
        #else
        horizontalSizeClass == .compact
        #endif
    }

    private var usesThreeColumnSplit: Bool {
        #if os(macOS)
        true
        #else
        !isCompactWidth && containerWidth >= 1120
        #endif
    }

    private var feedCompactColumn: NavigationSplitViewColumn {
        usesThreeColumnSplit ? .content : .sidebar
    }

    private var currentLaneItems: [ProntoFeedItem] {
        ProntoFeedQuery.items(
            in: services.selectedLane,
            feeds: services.feeds,
            hosts: services.hosts,
            reachabilityByHost: services.reachabilityByHost,
            selectedHostId: services.selectedHostId
        )
    }

    public var body: some View {
        shellContainer
            #if os(iOS)
            .onGeometryChange(for: DuoFoldGeometry.self) { proxy in
                DuoFoldGeometry.extract(from: proxy)
            } action: { _, next in
                if foldGeometry != next {
                    foldGeometry = next
                }
            }
            .onChange(of: foldGeometry) { _, _ in
                syncActiveFoldSelectionIfNeeded()
            }
            .onGeometryChange(for: CGSize.self) { proxy in
                CGSize(
                    width: proxy.size.width + proxy.safeAreaInsets.leading + proxy.safeAreaInsets.trailing,
                    height: proxy.size.height + proxy.safeAreaInsets.top + proxy.safeAreaInsets.bottom
                )
            } action: { _, nextSize in
                if abs(containerWidth - nextSize.width) > 4 {
                    containerWidth = nextSize.width
                }
                if abs(containerHeight - nextSize.height) > 4 {
                    containerHeight = nextSize.height
                }
            }
            .onChange(of: currentLaneItems.map(\.key)) { oldKeys, newKeys in
                if isFoldedQueueExperience,
                   let selectedKey = services.selectedTaskKey,
                   oldKeys.contains(selectedKey),
                   !newKeys.contains(selectedKey) {
                    services.selectedTaskKey = isDuoCoverFormFactor ? nil : newKeys.first
                }
                syncActiveFoldSelectionIfNeeded()
            }
            .sensoryFeedback(trigger: actionController.lastHapticCue) { _, cue in
                switch cue?.kind {
                case .success: .success
                case .warning: .warning
                case .error: .error
                case .selection: .selection
                case nil: nil
                }
            }
            #endif
            .background {
                keyboardShortcutButtons
            }
            .onKeyPress(.upArrow) {
                stepSelection(delta: -1) ? .handled : .ignored
            }
            .onKeyPress(.downArrow) {
                stepSelection(delta: 1) ? .handled : .ignored
            }
            .sheet(item: $presentedSheet, onDismiss: handleSheetDismissed) { sheet in
                switch sheet {
                case .hosts:
                    NavigationStack {
                        ProntoHostsView(
                            onAddHost: {
                                pendingAddHostAfterSheet = true
                                presentedSheet = nil
                            }
                        )
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Done") { presentedSheet = nil }
                            }
                        }
                    }
                    #if os(macOS)
                    .frame(minWidth: 540, idealWidth: 620, minHeight: 460, idealHeight: 560)
                    #endif
                case .hostDetail(let hostId):
                    NavigationStack {
                        ProntoHostDetailView(hostId: hostId)
                            .toolbar {
                                ToolbarItem(placement: .cancellationAction) {
                                    Button("Done") { presentedSheet = nil }
                                }
                            }
                    }
                    #if os(macOS)
                    .frame(minWidth: 480, idealWidth: 560, minHeight: 420, idealHeight: 520)
                    #endif
                case .newTask:
                    ProntoNewTaskSheet(scopedHostId: services.selectedHostId, onSelectTask: finishSheetWithTask)
                case .search:
                    ProntoInboxSearchSheet(onSelectTask: finishSheetWithTask)
                }
            }
            .sheet(item: $actionController.activeQuestionRequest) { request in
                ProntoPermissionQuestionSheet(
                    request: request,
                    actionController: actionController
                )
            }
            .onChange(of: services.activeRoute, initial: true) { _, route in
                applyRoute(route)
            }
            .onChange(of: isCompactWidth, initial: true) { _, compact in
                if !compact {
                    ensureRegularSelectionIfAvailable()
                }
            }
            .onChange(of: services.selectedLane) { _, _ in
                if !isCompactWidth {
                    ensureRegularSelectionIfAvailable()
                }
                #if os(iOS)
                syncActiveFoldSelectionIfNeeded()
                #endif
            }
            .onChange(of: services.selectedHostId) { _, _ in
                if !isCompactWidth {
                    ensureRegularSelectionIfAvailable()
                }
                #if os(iOS)
                syncActiveFoldSelectionIfNeeded()
                #endif
            }
            .onChange(of: services.feeds, initial: true) { _, _ in
                autoFocusInitialNonEmptyLaneIfNeeded()
                if !isCompactWidth {
                    ensureRegularSelectionIfAvailable()
                }
            }
    }

    private func handleSheetDismissed() {
        if let key = pendingCreatedTask {
            pendingCreatedTask = nil
            selectTask(key)
        } else if pendingAddHostAfterSheet {
            pendingAddHostAfterSheet = false
            onAddHost()
        }
    }

    private func finishSheetWithTask(_ key: ProntoTaskKey) {
        pendingCreatedTask = key
        presentedSheet = nil
    }

    private var appToolbarActions: ProntoAppToolbarActions {
        ProntoAppToolbarActions(
            onNewTask: { presentedSheet = .newTask },
            onSearch: { presentedSheet = .search },
            onShowHosts: { presentedSheet = .hosts }
        )
    }

    @ToolbarContentBuilder
    private var appPrimaryToolbarItems: some ToolbarContent {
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

            ProntoInboxActions(
                scopedHostId: services.selectedHostId,
                onNewTask: appToolbarActions.onNewTask,
                onSearch: appToolbarActions.onSearch,
                onShowHosts: appToolbarActions.onShowHosts
            )
        }

        ToolbarSpacer(.flexible, placement: .bottomBar)

        ToolbarItem(placement: .bottomBar) {
            Button("New Task", systemImage: "plus", action: appToolbarActions.onNewTask)
                .keyboardShortcut("n")
                .buttonStyle(.glassProminent)
                .tint(RelayColors.prominentActionFill)
                .accessibilityIdentifier("pronto.inbox.newTaskButton")
        }
        #else
        ToolbarItemGroup(placement: .primaryAction) {
            Button("New Task", systemImage: "plus", action: appToolbarActions.onNewTask)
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

            ProntoInboxActions(
                scopedHostId: services.selectedHostId,
                onNewTask: appToolbarActions.onNewTask,
                onSearch: appToolbarActions.onSearch,
                onShowHosts: appToolbarActions.onShowHosts
            )
        }
        #endif
    }

    @ViewBuilder
    private var shellContainer: some View {
        #if os(iOS)
        if #available(iOS 27.1, *), let activeAxis = foldGeometry.activeDivisionAxis {
            foldedArrangementShell(divisionAxis: activeAxis)
        } else {
            standardSplitShell
        }
        #else
        standardSplitShell
        #endif
    }

    @ViewBuilder
    private var standardSplitShell: some View {
        if usesThreeColumnSplit {
            NavigationSplitView(
                columnVisibility: $columnVisibility,
                preferredCompactColumn: $preferredCompactColumn
            ) {
                ProntoFleetSidebarView(
                    onSelectLane: { lane in
                        selectLane(lane)
                    },
                    onSelectHostScope: { hostId in
                        services.selectedHostId = hostId
                        if isCompactWidth {
                            preferredCompactColumn = .content
                        }
                    },
                    onInspectHost: { hostId in
                        presentedSheet = .hostDetail(hostId)
                    }
                )
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            } content: {
                ProntoLaneFeedView(
                    actionController: actionController,
                    showsLaneTabs: false,
                    allowsHorizontalLaneSwipe: false,
                    showsSidebarFallbackChrome: false,
                    showsToolbarActions: false,
                    usesCompactListRows: true,
                    onSelectTask: { key in
                        selectTask(key)
                    },
                    onShowHosts: {
                        presentedSheet = .hosts
                    },
                    onNewTask: {
                        presentedSheet = .newTask
                    },
                    onSearch: {
                        presentedSheet = .search
                    }
                )
                .navigationSplitViewColumnWidth(min: 300, ideal: 360)
            } detail: {
                NavigationStack {
                    detailColumnContent(presentation: .full)
                }
            }
            .navigationSplitViewStyle(.balanced)
        } else if isDuoCoverFormFactor {
            NavigationStack {
                ProntoFoldedTriageDeck(
                    item: focusedFoldedItem,
                    queueCount: currentLaneItems.count,
                    actionController: actionController,
                    showsLaneTabs: true,
                    showsInspectButton: true,
                    showsToolbarActions: true,
                    onSelectTask: { key in
                        selectTask(key)
                    },
                    onShowHosts: {
                        presentedSheet = .hosts
                    },
                    onNewTask: {
                        presentedSheet = .newTask
                    },
                    onSearch: {
                        presentedSheet = .search
                    }
                )
                .navigationDestination(item: Binding(
                    get: { services.selectedTaskKey },
                    set: { services.selectedTaskKey = $0 }
                )) { selectedKey in
                    detailColumnContent(presentation: .full)
                }
            }
        } else {
            NavigationSplitView(
                columnVisibility: $columnVisibility,
                preferredCompactColumn: $preferredCompactColumn
            ) {
                ProntoLaneFeedView(
                    actionController: actionController,
                    showsLaneTabs: true,
                    allowsHorizontalLaneSwipe: false,
                    showsSidebarFallbackChrome: true,
                    showsToolbarActions: isCompactWidth,
                    usesCompactListRows: !isCompactWidth,
                    onSelectTask: { key in
                        selectTask(key)
                    },
                    onShowHosts: {
                        presentedSheet = .hosts
                    },
                    onNewTask: {
                        presentedSheet = .newTask
                    },
                    onSearch: {
                        presentedSheet = .search
                    }
                )
                .navigationSplitViewColumnWidth(min: 280, ideal: 325)
            } detail: {
                NavigationStack {
                    detailColumnContent(presentation: .full)
                }
            }
            .navigationSplitViewStyle(.balanced)
        }
    }

    #if os(iOS)
    /// Independent top-level `ArrangementView` sibling used exclusively when an active `.division`
    /// fold region is present on iPhone Duo (never nested inside `NavigationSplitView`, `List`, or `ScrollView`).
    @available(iOS 27.1, *)
    @ViewBuilder
    private func foldedArrangementShell(divisionAxis: DuoDivisionAxis) -> some View {
        let focusedItem = focusedFoldedItem
        let focusedKey = focusedItem?.key

        switch divisionAxis {
        case .vertical:
            ArrangementView {
                NavigationStack {
                    ProntoFoldedTriageDeck(
                        item: focusedItem,
                        queueCount: currentLaneItems.count,
                        actionController: actionController,
                        showsLaneTabs: true,
                        showsInspectButton: false,
                        showsDetailInlineHint: false,
                        showsToolbarActions: false,
                        onSelectTask: { key in
                            selectTask(key)
                        },
                        onShowHosts: {
                            presentedSheet = .hosts
                        },
                        onNewTask: {
                            presentedSheet = .newTask
                        },
                        onSearch: {
                            presentedSheet = .search
                        }
                    )
                }
            } secondary: {
                NavigationStack {
                    if let focusedKey {
                        detailProvider.makeFullDetail(
                            context: makeSelectionContext(for: focusedKey, presentation: .full),
                            actionController: actionController
                        )
                    } else {
                        detailColumnContent(presentation: .full)
                    }
                }
            }
            .arrangementViewStyle(.split.axes(.horizontal))

        case .horizontal:
            ArrangementView {
                NavigationStack {
                    if let focusedKey {
                        detailProvider.makeFoldedPrimaryDetail(
                            context: makeSelectionContext(for: focusedKey, presentation: .foldedPrimary),
                            actionController: actionController
                        )
                    } else {
                        foldedOverviewPrimaryPane
                    }
                }
                .accessibilitySortPriority(2)
            } secondary: {
                if let focusedKey {
                    detailProvider.makeFoldedSecondaryControls(
                        context: makeSelectionContext(for: focusedKey, presentation: .foldedSecondary),
                        actionController: actionController
                    )
                    .accessibilitySortPriority(1)
                } else {
                    ProntoFoldedEmptySecondaryPane(
                        onShowHosts: {
                            presentedSheet = .hosts
                        }
                    )
                    .accessibilitySortPriority(1)
                }
            }
            .arrangementViewStyle(.split.axes(.vertical))
        }
    }

    private func syncActiveFoldSelectionIfNeeded() {
        guard foldGeometry.isFoldedActive else { return }
        let items = currentLaneItems
        if let selectedKey = services.selectedTaskKey,
           items.contains(where: { $0.key == selectedKey }) {
            return
        }
        services.selectedTaskKey = items.first?.key
    }

    private var foldedOverviewPrimaryPane: some View {
        let counts = ProntoFeedQuery.counts(feeds: services.feeds, selectedHostId: services.selectedHostId)
        let activeLane = services.selectedLane
        let topItem = currentLaneItems.first

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ProntoOfflineBanner(scopeHostId: services.selectedHostId)

                HStack(spacing: 12) {
                    foldedMetric(label: "Waiting", count: counts.waiting, tint: counts.waiting > 0 ? RelayColors.waiting : RelayColors.inkSecondary)
                    foldedMetric(label: "Running", count: counts.running, tint: counts.running > 0 ? .accentColor : RelayColors.inkSecondary)
                    foldedMetric(label: "Review", count: counts.review, tint: counts.review > 0 ? RelayColors.review : RelayColors.inkSecondary)
                    foldedMetric(label: "Done", count: counts.done, tint: RelayColors.inkSecondary)
                }
                .relayCardSurface(cornerRadius: 14, padding: 14)

                if let topItem {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Top in \(ProntoFeedLane.title(for: activeLane))")
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(RelayColors.inkSecondary)
                        RelayTaskRow(task: topItem.task, isUnread: topItem.task.unread, showsLaneBadge: false)
                        if let permission = topItem.pendingPermission {
                            Label(permission.summary, systemImage: "hand.raised")
                                .font(.footnote)
                                .foregroundStyle(RelayColors.waiting)
                                .lineLimit(2)
                        }
                    }
                    .relayCardSurface(cornerRadius: 14, padding: 14)
                } else {
                    Text("Select a task below to inspect details above the fold and act on it in the lower pane.")
                        .font(.footnote)
                        .foregroundStyle(RelayColors.inkSecondary)
                }
            }
            .padding(16)
        }
        .background(RelayColors.canvas.ignoresSafeArea())
        .navigationTitle("Fleet Status")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func foldedMetric(label: String, count: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(count)")
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption2)
                .foregroundStyle(RelayColors.inkSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif

    @ViewBuilder
    private func detailColumnContent(presentation: ProntoTaskDetailPresentation) -> some View {
        if let selectedKey = services.selectedTaskKey {
            let context = makeSelectionContext(for: selectedKey, presentation: presentation)
            detailProvider.makeFullDetail(
                context: context,
                actionController: actionController
            )
        } else {
            emptyDetailState
        }
    }

    @ViewBuilder
    private var emptyDetailState: some View {
        VStack(spacing: 12) {
            Image("RelayMark")
                .resizable()
                .scaledToFit()
                .frame(width: 34, height: 34)
                .foregroundStyle(Color.accentColor.opacity(0.85))
                .accessibilityHidden(true)

            Text("Select a Task")
                .font(.system(.title3, design: .serif, weight: .semibold))
                .foregroundStyle(RelayColors.inkPrimary)

            Text("Choose a task from your inbox to inspect its prompt, latest reply, files, and steer the agent.")
                .font(.subheadline)
                .foregroundStyle(RelayColors.inkSecondary)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(RelayColors.canvas.ignoresSafeArea())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pronto.detail.emptyState")
        .toolbar {
            if !isCompactWidth {
                appPrimaryToolbarItems
            }
        }
    }

    private func makeSelectionContext(
        for key: ProntoTaskKey,
        presentation: ProntoTaskDetailPresentation
    ) -> ProntoTaskSelectionContext {
        let resolvedItem = ProntoFeedQuery.resolveItem(
            for: key,
            feeds: services.feeds,
            hosts: services.hosts,
            reachabilityByHost: services.reachabilityByHost
        )
        let host = resolvedItem?.host ?? services.hosts.first(where: { $0.hostId == key.hostId })
        let reachability: HostReachabilityPresentation? = if let resolvedItem {
            resolvedItem.reachability
        } else if let host {
            HostReachabilityPresentation(host: host, reachability: services.reachabilityByHost[host.hostId])
        } else {
            nil
        }

        return ProntoTaskSelectionContext(
            taskKey: key,
            summary: resolvedItem?.task,
            host: host,
            reachability: reachability,
            feedGeneratedAt: resolvedItem?.feedGeneratedAt,
            pendingPermission: resolvedItem?.pendingPermission,
            presentation: presentation,
            appToolbarActions: isCompactWidth ? nil : appToolbarActions,
            onSelectTask: { nextKey in
                selectTask(nextKey)
            },
            onClearSelection: {
                services.selectedTaskKey = nil
                if isCompactWidth {
                    preferredCompactColumn = feedCompactColumn
                }
            },
            onInspectHost: { hostId in
                presentedSheet = .hostDetail(hostId)
            }
        )
    }

    private func selectLane(_ lane: TaskSummary.Lane) {
        guard ProntoFeedLane.triageLanes.contains(lane) else { return }
        services.selectedLane = lane
        actionController.emitSelectionHaptic()
        if isCompactWidth {
            preferredCompactColumn = feedCompactColumn
        }
    }

    private func selectTask(_ key: ProntoTaskKey) {
        services.selectedTaskKey = key
        if let item = ProntoFeedQuery.resolveItem(
            for: key,
            feeds: services.feeds,
            hosts: services.hosts,
            reachabilityByHost: services.reachabilityByHost
        ), ProntoFeedLane.triageLanes.contains(item.task.lane) {
            services.selectedLane = item.task.lane
        }
        actionController.emitSelectionHaptic()
        if isCompactWidth {
            preferredCompactColumn = .detail
        }
    }

    private func autoFocusInitialNonEmptyLaneIfNeeded() {
        guard !didAutoFocusInitialLane, !services.feeds.isEmpty else { return }
        if case .lane = services.activeRoute {
            didAutoFocusInitialLane = true
            return
        }
        if case .permission = services.activeRoute {
            didAutoFocusInitialLane = true
            return
        }
        didAutoFocusInitialLane = true
        guard currentLaneItems.isEmpty else { return }
        let counts = ProntoFeedQuery.counts(feeds: services.feeds, selectedHostId: services.selectedHostId)
        for lane in ProntoFeedLane.triageLanes {
            if ProntoFeedQuery.count(for: lane, in: counts) > 0 {
                services.selectedLane = lane
                return
            }
        }
    }

    private func ensureRegularSelectionIfAvailable() {
        guard services.selectedTaskKey == nil else { return }
        services.selectedTaskKey = currentLaneItems.first?.key
    }

    @discardableResult
    private func stepSelection(delta: Int) -> Bool {
        let items = currentLaneItems
        guard !items.isEmpty else { return false }
        if let currentKey = services.selectedTaskKey,
           let currentIndex = items.firstIndex(where: { $0.key == currentKey }) {
            let nextIndex = min(max(currentIndex + delta, 0), items.count - 1)
            guard nextIndex != currentIndex else { return true }
            selectTask(items[nextIndex].key)
            return true
        }
        let target = delta >= 0 ? items.first : items.last
        if let target {
            selectTask(target.key)
            return true
        }
        return false
    }

    private func applyRoute(_ route: ProntoRoute?) {
        guard let route else { return }
        switch route {
        case .home:
            if isCompactWidth {
                preferredCompactColumn = feedCompactColumn
            }
        case .onboarding:
            break
        case .host(let hostId):
            services.selectedHostId = hostId
            presentedSheet = .hostDetail(hostId)
        case .lane(let lane):
            selectLane(lane)
        case .task(let hostId, let taskId):
            let key = ProntoTaskKey(hostId: hostId, taskId: taskId)
            selectTask(key)
        case .permission(let hostId, let taskId, _):
            services.selectedLane = .waiting
            let key = ProntoTaskKey(hostId: hostId, taskId: taskId)
            selectTask(key)
        }
    }

    /// Native keyboard shortcuts for refreshing, switching lanes, and opening Hosts.
    private var keyboardShortcutButtons: some View {
        Group {
            Button("Refresh Fleet") {
                Task { await services.refreshFleet(hostId: services.selectedHostId) }
            }
            .keyboardShortcut("r", modifiers: .command)

            Button("Waiting Lane") {
                selectLane(.waiting)
            }
            .keyboardShortcut("1", modifiers: .command)

            Button("Running Lane") {
                selectLane(.running)
            }
            .keyboardShortcut("2", modifiers: .command)

            Button("Review Lane") {
                selectLane(.review)
            }
            .keyboardShortcut("3", modifiers: .command)

            Button("Done Lane") {
                selectLane(.done)
            }
            .keyboardShortcut("4", modifiers: .command)

            Button("Fleet Health") {
                presentedSheet = .hosts
            }
            .keyboardShortcut("h", modifiers: [.command, .shift])
        }
        .labelsHidden()
        .opacity(0.001)
        .frame(width: 1, height: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}
