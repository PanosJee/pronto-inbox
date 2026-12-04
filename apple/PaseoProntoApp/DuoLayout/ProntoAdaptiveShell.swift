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

        var id: String {
            switch self {
            case .hosts: "hosts"
            case .hostDetail(let hostId): "host-\(hostId)"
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
    @State private var didAutoFocusInitialLane = false
    #if os(iOS)
    @State private var foldGeometry = DuoFoldGeometry.flat
    @State private var containerWidth: CGFloat = 0
    #endif

    public init(
        detailProvider: DetailProvider,
        onAddHost: @escaping () -> Void
    ) {
        self.detailProvider = detailProvider
        self.onAddHost = onAddHost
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
        !isCompactWidth && containerWidth >= 880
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
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.width
            } action: { _, nextWidth in
                if abs(containerWidth - nextWidth) > 4 {
                    containerWidth = nextWidth
                }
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
            .sheet(item: $presentedSheet) { sheet in
                switch sheet {
                case .hosts:
                    NavigationStack {
                        ProntoHostsView(
                            onAddHost: {
                                presentedSheet = nil
                                onAddHost()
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
            }
            .onChange(of: services.selectedHostId) { _, _ in
                if !isCompactWidth {
                    ensureRegularSelectionIfAvailable()
                }
            }
            .onChange(of: services.feeds, initial: true) { _, _ in
                autoFocusInitialNonEmptyLaneIfNeeded()
                if !isCompactWidth {
                    ensureRegularSelectionIfAvailable()
                }
            }
    }

    @ViewBuilder
    private var shellContainer: some View {
        #if os(iOS)
        if let activeAxis = foldGeometry.activeDivisionAxis {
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
                    },
                    onShowHostsOverview: {
                        presentedSheet = .hosts
                    },
                    onAddHost: onAddHost
                )
                .navigationSplitViewColumnWidth(min: 220, ideal: 260)
            } content: {
                ProntoLaneFeedView(
                    actionController: actionController,
                    showsLaneTabs: false,
                    allowsHorizontalLaneSwipe: false,
                    showsSidebarFallbackChrome: false,
                    onSelectTask: { key in
                        selectTask(key)
                    },
                    onShowHosts: {
                        presentedSheet = .hosts
                    },
                    onAddHost: onAddHost
                )
                .navigationSplitViewColumnWidth(min: 300, ideal: 360)
            } detail: {
                NavigationStack {
                    detailColumnContent(presentation: .full)
                }
            }
            .navigationSplitViewStyle(.balanced)
        } else {
            NavigationSplitView(
                columnVisibility: $columnVisibility,
                preferredCompactColumn: $preferredCompactColumn
            ) {
                ProntoLaneFeedView(
                    actionController: actionController,
                    showsLaneTabs: true,
                    allowsHorizontalLaneSwipe: isCompactWidth,
                    showsSidebarFallbackChrome: true,
                    onSelectTask: { key in
                        selectTask(key)
                    },
                    onShowHosts: {
                        presentedSheet = .hosts
                    },
                    onAddHost: onAddHost
                )
                .navigationSplitViewColumnWidth(min: 280, ideal: 325)
                #if os(iOS)
                .toolbar(removing: .sidebarToggle)
                #endif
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
    @ViewBuilder
    private func foldedArrangementShell(divisionAxis: DuoDivisionAxis) -> some View {
        switch divisionAxis {
        case .vertical:
            // Book pose: feed on the leading side of the vertical fold, selected task detail on the trailing side.
            ArrangementView {
                NavigationStack {
                    ProntoLaneFeedView(
                        actionController: actionController,
                        showsLaneTabs: true,
                        allowsHorizontalLaneSwipe: false,
                        showsSidebarFallbackChrome: true,
                        onSelectTask: { key in
                            selectTask(key)
                        },
                        onShowHosts: {
                            presentedSheet = .hosts
                        },
                        onAddHost: onAddHost
                    )
                }
            } secondary: {
                NavigationStack {
                    detailColumnContent(presentation: .full)
                }
            }
            .arrangementViewStyle(.split.axes(.horizontal))

        case .horizontal:
            // Seated / standing pose: viewing surface above the horizontal crease, interactive touch controls below.
            if let selectedKey = services.selectedTaskKey {
                let primaryContext = makeSelectionContext(for: selectedKey, presentation: .foldedPrimary)
                let secondaryContext = makeSelectionContext(for: selectedKey, presentation: .foldedSecondary)
                ArrangementView {
                    NavigationStack {
                        detailProvider.makeFoldedPrimaryDetail(
                            context: primaryContext,
                            actionController: actionController
                        )
                    }
                    .accessibilitySortPriority(2)
                } secondary: {
                    detailProvider.makeFoldedSecondaryControls(
                        context: secondaryContext,
                        actionController: actionController
                    )
                    .accessibilitySortPriority(1)
                }
                .arrangementViewStyle(.split.axes(.vertical))
            } else {
                ArrangementView {
                    NavigationStack {
                        foldedOverviewPrimaryPane
                    }
                    .accessibilitySortPriority(2)
                } secondary: {
                    NavigationStack {
                        ProntoLaneFeedView(
                            actionController: actionController,
                            showsLaneTabs: true,
                            allowsHorizontalLaneSwipe: false,
                            showsSidebarFallbackChrome: true,
                            onSelectTask: { key in
                                selectTask(key)
                            },
                            onShowHosts: {
                                presentedSheet = .hosts
                            },
                            onAddHost: onAddHost
                        )
                    }
                    .accessibilitySortPriority(1)
                }
                .arrangementViewStyle(.split.axes(.vertical))
            }
        }
    }

    private var foldedOverviewPrimaryPane: some View {
        let counts = ProntoFeedQuery.counts(feeds: services.feeds, selectedHostId: services.selectedHostId)
        let activeLane = services.selectedLane
        let topItem = currentLaneItems.first

        return ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                ProntoOfflineBanner(
                    scopeHostId: services.selectedHostId,
                    onInspectHosts: { presentedSheet = .hosts }
                )

                HStack(spacing: 12) {
                    foldedMetric(label: "Waiting", count: counts.waiting, tint: counts.waiting > 0 ? .orange : .secondary)
                    foldedMetric(label: "Running", count: counts.running, tint: counts.running > 0 ? .blue : .secondary)
                    foldedMetric(label: "Review", count: counts.review, tint: counts.review > 0 ? .green : .secondary)
                    foldedMetric(label: "Done", count: counts.done, tint: .secondary)
                }
                .padding(12)
                .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 12))

                if let topItem {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Top in \(ProntoFeedLane.title(for: activeLane))")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                        RelayTaskRow(task: topItem.task)
                        if let permission = topItem.pendingPermission {
                            Label(permission.summary, systemImage: "hand.raised")
                                .font(.footnote)
                                .foregroundStyle(.orange)
                                .lineLimit(2)
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.3), in: RoundedRectangle(cornerRadius: 12))
                } else {
                    Text("Select a task below to inspect details above the fold and act on it in the lower pane.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .padding(16)
        }
        .navigationTitle("Fleet Status")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func foldedMetric(label: String, count: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(count)")
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
            Text(label)
                .font(.caption2)
                .foregroundStyle(.secondary)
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
            ContentUnavailableView {
                Label("Select a Task", systemImage: "sidebar.right")
            } description: {
                Text("Choose a task from the triage feed to inspect its prompt, reply, work summary, and pending approvals.")
            }
            .accessibilityIdentifier("pronto.detail.emptyState")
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
        let items = currentLaneItems
        if let current = services.selectedTaskKey {
            let existsInFleet = ProntoFeedQuery.resolveItem(
                for: current,
                feeds: services.feeds,
                hosts: services.hosts,
                reachabilityByHost: services.reachabilityByHost
            ) != nil
            if existsInFleet {
                return
            }
        }
        services.selectedTaskKey = items.first?.key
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

    /// Native keyboard shortcuts (`⌘R`, `⌘1–4`, `⌘N`, `⌘⇧H`) scoped to the shell so macOS
    /// and iPadOS hardware keyboard users get instant triage without editing `PaseoProntoApp.swift`.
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

            Button("Pair Bridge Host", action: onAddHost)
                .keyboardShortcut("n", modifiers: .command)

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

public extension ProntoAdaptiveShell where DetailProvider == ProntoInterimTaskDetailProvider {
    init(onAddHost: @escaping () -> Void) {
        self.init(
            detailProvider: ProntoInterimTaskDetailProvider(),
            onAddHost: onAddHost
        )
    }
}
