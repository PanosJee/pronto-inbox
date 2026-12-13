import Foundation
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// An inbox lane for every posture. The sidebar or compact lane strip owns navigation,
/// while the primary toolbar consistently exposes refresh and the inbox actions menu.
public struct ProntoLaneFeedView: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var lanePillNamespace

    private let actionController: ProntoTaskActionController
    private let showsLaneTabs: Bool
    private let allowsHorizontalLaneSwipe: Bool
    private let showsSidebarFallbackChrome: Bool
    private let showsToolbarActions: Bool
    private let usesCompactListRows: Bool
    private let onSelectTask: (ProntoTaskKey) -> Void
    private let onShowHosts: () -> Void
    private let onNewTask: () -> Void
    private let onSearch: () -> Void

    public init(
        actionController: ProntoTaskActionController,
        showsLaneTabs: Bool,
        allowsHorizontalLaneSwipe: Bool,
        showsSidebarFallbackChrome: Bool,
        showsToolbarActions: Bool = true,
        usesCompactListRows: Bool = false,
        onSelectTask: @escaping (ProntoTaskKey) -> Void,
        onShowHosts: @escaping () -> Void,
        onNewTask: @escaping () -> Void = {},
        onSearch: @escaping () -> Void = {}
    ) {
        self.actionController = actionController
        self.showsLaneTabs = showsLaneTabs
        self.allowsHorizontalLaneSwipe = allowsHorizontalLaneSwipe
        self.showsSidebarFallbackChrome = showsSidebarFallbackChrome
        self.showsToolbarActions = showsToolbarActions
        self.usesCompactListRows = usesCompactListRows
        self.onSelectTask = onSelectTask
        self.onShowHosts = onShowHosts
        self.onNewTask = onNewTask
        self.onSearch = onSearch
    }

    private var laneCounts: LaneCounts {
        ProntoFeedQuery.counts(feeds: services.feeds, selectedHostId: services.selectedHostId)
    }

    private var selectedHostName: String? {
        guard let selectedHostId = services.selectedHostId else { return nil }
        return services.hosts.first(where: { $0.hostId == selectedHostId })?.hostname ?? selectedHostId
    }

    private var showsHostNamesOnRows: Bool {
        services.selectedHostId == nil && services.hosts.count > 1
    }

    private var activeLane: TaskSummary.Lane {
        ProntoFeedLane.triageLanes.contains(services.selectedLane) ? services.selectedLane : .waiting
    }

    private var activeLaneCount: Int {
        ProntoFeedQuery.count(for: activeLane, in: laneCounts)
    }

    private var navigationTitleText: String {
        if showsLaneTabs {
            return selectedHostName ?? "Inbox"
        }
        let laneTitle = ProntoFeedLane.title(for: activeLane)
        if let selectedHostName {
            return "\(laneTitle) · \(selectedHostName)"
        }
        return laneTitle
    }

    public var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            if showsLaneTabs {
                compactInboxHeader
                    .padding(.horizontal, 16)
                    .padding(.top, 8)
                    .padding(.bottom, 4)
            }
            #endif

            if showsLaneTabs {
                laneTabsBar
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }

            laneList(for: activeLane)
        }
        .background(RelayColors.canvas.ignoresSafeArea())
        .navigationTitle(navigationTitleText)
        .navigationSubtitle(Text("^[\(activeLaneCount) task](inflect: true)"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(showsLaneTabs ? .hidden : .visible, for: .navigationBar)
        #endif
        .toolbar {
            if !showsLaneTabs && showsSidebarFallbackChrome && services.hosts.count > 1 {
                #if os(iOS)
                ToolbarItem(placement: .topBarLeading) {
                    hostFilterMenu
                }
                #else
                ToolbarItem(placement: .navigation) {
                    hostFilterMenu
                }
                #endif
            }

            if showsToolbarActions {
                #if os(iOS)
                ToolbarItemGroup(placement: .bottomBar) {
                    ProntoInboxActions(
                        scopedHostId: services.selectedHostId,
                        onNewTask: onNewTask,
                        onSearch: onSearch,
                        onShowHosts: onShowHosts
                    )

                    Button {
                        Task { await services.refreshFleet(hostId: services.selectedHostId) }
                    } label: {
                        Label("Refresh Fleet", systemImage: "arrow.clockwise")
                            .symbolEffect(.rotate, isActive: services.isRefreshing)
                    }
                    .disabled(services.isRefreshing)
                    .accessibilityIdentifier("pronto.feed.refreshButton")

                    Button("Search", systemImage: "magnifyingglass", action: onSearch)
                        .keyboardShortcut("f")
                        .accessibilityIdentifier("pronto.feed.searchButton")
                }

                ToolbarSpacer(.flexible, placement: .bottomBar)

                ToolbarItem(placement: .bottomBar) {
                    Button("New Task", systemImage: "plus", action: onNewTask)
                        .keyboardShortcut("n")
                        .buttonStyle(.glassProminent)
                        .tint(RelayColors.prominentActionFill)
                        .accessibilityIdentifier("pronto.inbox.newTaskButton")
                }
                #else
                ToolbarItemGroup(placement: .automatic) {
                    if laneCounts.waiting > 0 && activeLane != .waiting {
                        Button {
                            withAnimation(RelayMotion.spring(RelayMotion.laneSwitch, reduceMotion: reduceMotion)) {
                                services.selectedLane = .waiting
                            }
                        } label: {
                            Label("\(laneCounts.waiting) waiting", systemImage: RelayLaneKind.waiting.symbol)
                                .font(.caption.weight(.semibold).monospacedDigit())
                                .foregroundStyle(RelayLaneKind.waiting.tint)
                        }
                        .help("Show tasks waiting for approval")
                        .accessibilityIdentifier("pronto.toolbar.waitingPill")
                    }

                    macFleetStatusButton
                }

                ToolbarItemGroup(placement: .primaryAction) {
                    Button("New Task", systemImage: "plus", action: onNewTask)
                        .keyboardShortcut("n")
                        .accessibilityIdentifier("pronto.inbox.newTaskButton")

                    Button {
                        Task { await services.refreshFleet(hostId: services.selectedHostId) }
                    } label: {
                        Label("Refresh Fleet", systemImage: "arrow.clockwise")
                            .symbolEffect(.rotate, isActive: services.isRefreshing)
                    }
                    .disabled(services.isRefreshing)
                    .accessibilityIdentifier("pronto.feed.refreshButton")

                    ProntoInboxActions(
                        scopedHostId: services.selectedHostId,
                        onNewTask: onNewTask,
                        onSearch: onSearch,
                        onShowHosts: onShowHosts
                    )
                }
                #endif
            }
        }
    }

    #if os(macOS)
    private var macFleetStatusPresentation: (label: String, tint: Color, help: String) {
        let scopedHosts: [Host]
        if let selectedHostId = services.selectedHostId {
            scopedHosts = services.hosts.filter { $0.hostId == selectedHostId }
        } else {
            scopedHosts = services.hosts
        }
        guard !scopedHosts.isEmpty else {
            return ("No Hosts", RelayColors.inkSecondary, "Open Hosts to pair a bridge")
        }
        let presentations = scopedHosts.map {
            HostReachabilityPresentation(host: $0, reachability: services.reachabilityByHost[$0.hostId])
        }
        let connected = presentations.filter { $0.status == .connected }.count
        if services.areAllHostsOffline {
            if presentations.allSatisfy({ $0.status == .tailscaleOff }) {
                return ("Tailscale Off", RelayColors.waiting, "Tailscale appears disconnected — open Hosts")
            }
            return ("Offline", RelayColors.inkSecondary, "Showing cached offline snapshot — open Hosts")
        }
        if connected > 0 {
            let suffix = scopedHosts.count == 1 ? scopedHosts[0].hostname : "\(connected)/\(scopedHosts.count) hosts"
            return ("Live", RelayColors.review, "Connected to \(suffix) — open Hosts")
        }
        return ("Reconnecting", RelayColors.waiting, "Reconnecting to fleet — open Hosts")
    }

    private var macFleetStatusButton: some View {
        let state = macFleetStatusPresentation
        return Button(action: onShowHosts) {
            HStack(spacing: 5) {
                Circle()
                    .fill(state.tint)
                    .frame(width: 7, height: 7)
                Text(state.label)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RelayColors.inkSecondary)
            }
        }
        .buttonStyle(.borderless)
        .help(state.help)
        .accessibilityIdentifier("pronto.toolbar.fleetStatus")
    }
    #endif

    #if os(iOS)
    private var compactInboxHeader: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text(navigationTitleText)
                .font(.system(.largeTitle, design: .serif, weight: .semibold))
                .tracking(-0.5)
                .foregroundStyle(RelayColors.inkPrimary)
                .accessibilityAddTraits(.isHeader)

            Text("^[\(activeLaneCount) task](inflect: true)")
                .font(.subheadline.weight(.medium))
                .foregroundStyle(RelayColors.inkSecondary)
                .contentTransition(.numericText())

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
    #endif

    @ViewBuilder
    private var laneTabsBar: some View {
        let strip = HStack(spacing: 6) {
            if showsSidebarFallbackChrome && services.hosts.count > 1 {
                hostFilterMenu
            }
            ForEach(ProntoFeedLane.triageLanes, id: \.self) { lane in
                laneTabButton(for: lane)
            }
        }
        .padding(.horizontal, 0)

        ScrollView(.horizontal, showsIndicators: false) {
            if !reduceTransparency {
                GlassEffectContainer(spacing: 6) {
                    strip
                }
            } else {
                strip
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pronto.feed.laneTabs")
    }

    private func laneTabButton(for lane: TaskSummary.Lane) -> some View {
        let isSelected = activeLane == lane
        let count = ProntoFeedQuery.count(for: lane, in: laneCounts)
        let tint = ProntoFeedLane.tint(for: lane)
        let title = ProntoFeedLane.title(for: lane)

        return Button {
            withAnimation(RelayMotion.spring(RelayMotion.laneSwitch, reduceMotion: reduceMotion)) {
                if services.selectedLane != lane {
                    services.selectedLane = lane
                    actionController.emitSelectionHaptic()
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: ProntoFeedLane.systemImage(for: lane))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isSelected ? tint : RelayColors.inkSecondary)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.footnote.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? RelayColors.inkPrimary : RelayColors.inkSecondary)

                if count > 0 || isSelected {
                    Text("\(count)")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(count > 0 && lane != .done ? tint : RelayColors.inkSecondary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 8)
            .frame(minHeight: 38)
            .background {
                if isSelected {
                    Capsule()
                        .fill(RelayColors.surface)
                        .overlay {
                            Capsule()
                                .strokeBorder(tint.opacity(0.45), lineWidth: 1)
                        }
                        .matchedGeometryEffect(id: "activeLanePill", in: lanePillNamespace)
                } else {
                    Capsule()
                        .fill(RelayColors.surfaceSunken.opacity(0.75))
                        .overlay {
                            Capsule()
                                .strokeBorder(RelayColors.hairline, lineWidth: 1)
                        }
                }
            }
            .contentShape(Capsule())
            .frame(minHeight: 44)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(count) \(count == 1 ? "task" : "tasks")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("pronto.feed.laneTab.\(lane.rawValue)")
    }

    @ViewBuilder
    private func laneList(for lane: TaskSummary.Lane) -> some View {
        let items = ProntoFeedQuery.items(
            in: lane,
            feeds: services.feeds,
            hosts: services.hosts,
            reachabilityByHost: services.reachabilityByHost,
            selectedHostId: services.selectedHostId
        )

        let selectionBinding = Binding<ProntoTaskKey?>(
            get: { services.selectedTaskKey },
            set: { newKey in
                if let newKey {
                    onSelectTask(newKey)
                }
            }
        )

        VStack(spacing: 0) {
            ProntoOfflineBanner(scopeHostId: services.selectedHostId)
                .padding(.horizontal, 16)
                .padding(.top, 4)

            if items.isEmpty {
                emptyLaneView(for: lane)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: selectionBinding) {
                    ForEach(items) { item in
                        taskRow(for: item)
                            .tag(item.key)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                            .listRowInsets(
                                usesCompactListRows
                                    ? EdgeInsets(top: 2, leading: 10, bottom: 2, trailing: 10)
                                    : EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16)
                            )
                    }
                }
                .scrollContentBackground(.hidden)
                .background(RelayColors.canvas)
                #if os(macOS)
                .listStyle(.inset)
                #else
                .listStyle(.plain)
                #endif
                .refreshable {
                    await services.refreshFleet(hostId: services.selectedHostId)
                }
            }
        }
    }

    @ViewBuilder
    private func taskRow(for item: ProntoFeedItem) -> some View {
        let canMutate = actionController.canMutate(item.task)
        let isSelected = services.selectedTaskKey == item.key

        Group {
            if usesCompactListRows {
                ProntoSplitTaskRow(
                    item: item,
                    showsHostName: showsHostNamesOnRows,
                    isSelected: isSelected
                )
            } else {
                ProntoTaskCardView(
                    item: item,
                    actionController: actionController,
                    showsHostName: showsHostNamesOnRows,
                    isSelected: isSelected,
                    onSelectTask: onSelectTask
                )
                .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
        }
        .onTapGesture {
            onSelectTask(item.key)
        }
        .accessibilityAction(named: "Open Task") {
            onSelectTask(item.key)
        }
        .swipeActions(
            edge: .leading,
            allowsFullSwipe: item.pendingPermission?.binaryMode != nil && !item.isHostOffline
        ) {
            if canMutate {
                leadingSwipeActions(for: item)
            }
        }
        .swipeActions(
            edge: .trailing,
            allowsFullSwipe: item.pendingPermission?.binaryMode != nil && !item.isHostOffline
        ) {
            if canMutate {
                trailingSwipeActions(for: item)
            }
        }
        .contextMenu {
            rowContextMenu(for: item)
        }
    }

    @ViewBuilder
    private func leadingSwipeActions(for item: ProntoFeedItem) -> some View {
        if let permission = item.pendingPermission {
            if let mode = permission.binaryMode {
                Button {
                    Task {
                        await actionController.respondBinary(
                            taskKey: item.key,
                            task: item.task,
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
                .tint(RelayColors.review)
            } else if actionController.requiresStructuredAnswers(permission) {
                Button {
                    actionController.openQuestionSheet(
                        for: item.key,
                        task: item.task,
                        hostName: item.hostName,
                        isHostOffline: item.isHostOffline,
                        permission: permission
                    )
                } label: {
                    Label("Answer", systemImage: "list.bullet.clipboard")
                }
                .tint(.accentColor)
            }
        } else if item.task.lane == .review || item.task.lane == .done {
            Button {
                Task {
                    await actionController.performTaskAction(
                        item.task.unread ? .markRead : .keepUnread,
                        taskKey: item.key,
                        task: item.task,
                        services: services
                    )
                }
            } label: {
                Label(
                    item.task.unread ? "Mark Read" : "Keep Unread",
                    systemImage: item.task.unread ? "envelope.open" : "envelope.badge"
                )
            }
            .tint(.accentColor)
        }
    }

    @ViewBuilder
    private func trailingSwipeActions(for item: ProntoFeedItem) -> some View {
        if let permission = item.pendingPermission {
            if let mode = permission.binaryMode {
                Button(role: .destructive) {
                    Task {
                        await actionController.respondBinary(
                            taskKey: item.key,
                            task: item.task,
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
            } else {
                Button(role: .destructive) {
                    Task {
                        await actionController.denyPermission(
                            taskKey: item.key,
                            task: item.task,
                            permission: permission,
                            services: services
                        )
                    }
                } label: {
                    Label("Deny", systemImage: "xmark")
                }
            }
        } else if item.task.lane == .running || item.task.status == .running {
            Button(role: .destructive) {
                Task {
                    await actionController.performTaskAction(
                        .stop,
                        taskKey: item.key,
                        task: item.task,
                        services: services
                    )
                }
            } label: {
                Label("Stop", systemImage: "stop.fill")
            }
        } else if item.task.lane == .review || item.task.lane == .done {
            Button {
                Task {
                    await actionController.performTaskAction(
                        .archive,
                        taskKey: item.key,
                        task: item.task,
                        services: services
                    )
                }
            } label: {
                Label("Archive", systemImage: "archivebox")
            }
            .tint(RelayColors.waiting)
        }
    }

    @ViewBuilder
    private func rowContextMenu(for item: ProntoFeedItem) -> some View {
        Button {
            onSelectTask(item.key)
        } label: {
            Label("Inspect Task", systemImage: "sidebar.right")
        }

        if let parentId = item.task.parentId?.trimmingCharacters(in: .whitespacesAndNewlines), !parentId.isEmpty {
            Button {
                onSelectTask(ProntoTaskKey(hostId: item.task.hostId, taskId: parentId))
            } label: {
                Label("Open Parent Task", systemImage: "arrow.up.left.circle")
            }
        }

        if actionController.canMutate(item.task) {
            Divider()

            if let permission = item.pendingPermission {
                let needsAnswers = actionController.requiresStructuredAnswers(permission)
                Button {
                    if needsAnswers {
                        actionController.openQuestionSheet(
                            for: item.key,
                            task: item.task,
                            hostName: item.hostName,
                            isHostOffline: item.isHostOffline,
                            permission: permission
                        )
                    } else {
                        Task {
                            await actionController.approvePermission(
                                taskKey: item.key,
                                task: item.task,
                                hostName: item.hostName,
                                isHostOffline: item.isHostOffline,
                                permission: permission,
                                services: services
                            )
                        }
                    }
                } label: {
                    Label(needsAnswers ? "Answer & Approve…" : "Allow Permission", systemImage: "checkmark.circle")
                }

                Button(role: .destructive) {
                    Task {
                        await actionController.denyPermission(
                            taskKey: item.key,
                            task: item.task,
                            permission: permission,
                            services: services
                        )
                    }
                } label: {
                    Label("Deny Permission", systemImage: "xmark.circle")
                }
            }

            if item.task.lane == .running || item.task.status == .running {
                Button(role: .destructive) {
                    Task {
                        await actionController.performTaskAction(
                            .stop,
                            taskKey: item.key,
                            task: item.task,
                            services: services
                        )
                    }
                } label: {
                    Label("Stop Turn", systemImage: "stop.circle")
                }
            }

            Button {
                Task {
                    await actionController.performTaskAction(
                        item.task.unread ? .markRead : .keepUnread,
                        taskKey: item.key,
                        task: item.task,
                        services: services
                    )
                }
            } label: {
                Label(
                    item.task.unread ? "Mark as Read" : "Keep Unread",
                    systemImage: item.task.unread ? "envelope.open" : "envelope.badge"
                )
            }

            Button {
                Task {
                    await actionController.performTaskAction(
                        .archive,
                        taskKey: item.key,
                        task: item.task,
                        services: services
                    )
                }
            } label: {
                Label("Archive Task", systemImage: "archivebox")
            }
        }
    }

    private func emptyLaneView(for lane: TaskSummary.Lane) -> some View {
        let empty = ProntoFeedLane.emptyState(for: lane)
        return VStack(spacing: 10) {
            Image(systemName: empty.symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(ProntoFeedLane.tint(for: lane))
                .padding(12)
                .background(RelayColors.lavenderMist, in: Circle())
                .accessibilityHidden(true)

            Text(empty.title)
                .font(.system(.title3, design: .serif, weight: .semibold))
                .foregroundStyle(RelayColors.inkPrimary)

            Text(
                selectedHostName.map { "\(empty.description) Filtered to \($0)." } ?? empty.description
            )
            .font(.subheadline)
            .foregroundStyle(RelayColors.inkSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 300)

            if services.selectedHostId != nil {
                Button("Show All Hosts") {
                    services.selectedHostId = nil
                }
                .buttonStyle(RelaySecondaryButtonStyle(compact: true))
                .padding(.top, 4)
            }
        }
        .padding(.vertical, 32)
        .padding(.horizontal, 20)
    }

    private var hostFilterMenu: some View {
        let sortedHosts = HostReachabilityPresentation.sortHosts(
            services.hosts,
            verifiedSeedHostId: services.verifiedSeedHost?.hostId,
            reachabilityByHost: services.reachabilityByHost
        )

        return Menu {
            Button {
                services.selectedHostId = nil
            } label: {
                if services.selectedHostId == nil {
                    Label("All Hosts (\(services.hosts.count))", systemImage: "checkmark")
                } else {
                    Text("All Hosts (\(services.hosts.count))")
                }
            }

            Divider()

            ForEach(sortedHosts) { host in
                let presentation = HostReachabilityPresentation(
                    host: host,
                    reachability: services.reachabilityByHost[host.hostId]
                )
                Button {
                    services.selectedHostId = host.hostId
                } label: {
                    if services.selectedHostId == host.hostId {
                        Label("\(host.hostname) · \(presentation.shortLabel)", systemImage: "checkmark")
                    } else {
                        Label("\(host.hostname) · \(presentation.shortLabel)", systemImage: presentation.systemImage)
                    }
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: "desktopcomputer")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(RelayColors.inkSecondary)
                Text(selectedHostName ?? "All Hosts")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(RelayColors.inkPrimary)
                    .lineLimit(1)
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(RelayColors.inkSecondary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                Capsule()
                    .fill(RelayColors.surface)
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                selectedHostName == nil ? RelayColors.hairline : Color.accentColor.opacity(0.45),
                                lineWidth: 1
                            )
                    }
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Filter by host")
        .accessibilityValue(selectedHostName ?? "All Hosts")
        .accessibilityIdentifier("pronto.feed.hostFilterMenu")
    }
}
