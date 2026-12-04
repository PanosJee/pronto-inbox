import Foundation
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Multiplatform lane triage feed with strictly non-duplicative chrome:
/// - When a sidebar is visible (`showsLaneTabs == false`), the sidebar is the sole lane selector,
///   host filter, and Add Host / Fleet Health surface; this column shows only the quiet native
///   row list, non-blocking offline banner, and a single Refresh action.
/// - When no sidebar is visible (`showsLaneTabs == true`, e.g. compact iPhone or Duo outer/folded),
///   this view owns the compact lane selector strip, Host Filter menu (with Fleet Health entry),
///   Refresh, and Pair Bridge Host toolbar actions.
public struct ProntoLaneFeedView: View {
    @Environment(ProntoAppServices.self) private var services

    private let actionController: ProntoTaskActionController
    private let showsLaneTabs: Bool
    private let allowsHorizontalLaneSwipe: Bool
    private let showsSidebarFallbackChrome: Bool
    private let onSelectTask: (ProntoTaskKey) -> Void
    private let onShowHosts: () -> Void
    private let onAddHost: () -> Void

    public init(
        actionController: ProntoTaskActionController,
        showsLaneTabs: Bool,
        allowsHorizontalLaneSwipe: Bool,
        showsSidebarFallbackChrome: Bool,
        onSelectTask: @escaping (ProntoTaskKey) -> Void,
        onShowHosts: @escaping () -> Void,
        onAddHost: @escaping () -> Void
    ) {
        self.actionController = actionController
        self.showsLaneTabs = showsLaneTabs
        self.allowsHorizontalLaneSwipe = allowsHorizontalLaneSwipe
        self.showsSidebarFallbackChrome = showsSidebarFallbackChrome
        self.onSelectTask = onSelectTask
        self.onShowHosts = onShowHosts
        self.onAddHost = onAddHost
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

    private var activeLaneBinding: Binding<TaskSummary.Lane> {
        Binding(
            get: { activeLane },
            set: { newLane in
                if services.selectedLane != newLane {
                    services.selectedLane = newLane
                    actionController.emitSelectionHaptic()
                }
            }
        )
    }

    private var navigationTitleText: String {
        if showsLaneTabs {
            return selectedHostName ?? "Triage"
        }
        let laneTitle = ProntoFeedLane.title(for: activeLane)
        if let selectedHostName {
            return "\(laneTitle) · \(selectedHostName)"
        }
        return laneTitle
    }

    public var body: some View {
        VStack(spacing: 0) {
            if showsLaneTabs {
                laneTabsBar
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)

                Divider()
            }

            #if os(iOS)
            if allowsHorizontalLaneSwipe && showsLaneTabs {
                TabView(selection: activeLaneBinding) {
                    ForEach(ProntoFeedLane.triageLanes, id: \.self) { lane in
                        laneList(for: lane)
                            .tag(lane)
                    }
                }
                .tabViewStyle(.page(indexDisplayMode: .never))
            } else {
                laneList(for: activeLane)
            }
            #else
            laneList(for: activeLane)
            #endif
        }
        .navigationTitle(navigationTitleText)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if showsSidebarFallbackChrome {
                ToolbarItem(placement: .navigation) {
                    hostFilterMenu
                }
            }

            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await services.refreshFleet(hostId: services.selectedHostId) }
                } label: {
                    if services.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Refresh Fleet", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(services.isRefreshing)
                .accessibilityIdentifier("pronto.feed.refreshButton")

                if showsSidebarFallbackChrome {
                    Button(action: onAddHost) {
                        Label("Pair Bridge Host", systemImage: "plus")
                    }
                    .accessibilityIdentifier("pronto.feed.pairButton")
                }
            }
        }
    }

    private var laneTabsBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(ProntoFeedLane.triageLanes, id: \.self) { lane in
                    laneTabButton(for: lane)
                }
            }
            .padding(.horizontal, 2)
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
            withAnimation(.snappy(duration: 0.2)) {
                activeLaneBinding.wrappedValue = lane
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: ProntoFeedLane.systemImage(for: lane))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isSelected ? tint : .secondary)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.footnote.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(isSelected ? .primary : .secondary)

                Text("\(count)")
                    .font(.caption2.monospacedDigit().weight(.semibold))
                    .foregroundStyle(count > 0 && (isSelected || lane != .done) ? tint : .secondary)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(minHeight: 34)
            .background {
                Capsule()
                    .fill(isSelected ? tint.opacity(0.14) : Color.secondary.opacity(0.08))
                    .overlay {
                        Capsule()
                            .strokeBorder(isSelected ? tint.opacity(0.4) : Color.clear, lineWidth: 1)
                    }
            }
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
            ProntoOfflineBanner(
                scopeHostId: services.selectedHostId,
                onInspectHosts: onShowHosts
            )
            .padding(.horizontal, 12)

            if items.isEmpty {
                emptyLaneView(for: lane)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(selection: selectionBinding) {
                    ForEach(items) { item in
                        taskRow(for: item)
                            .tag(item.key)
                            .listRowSeparator(.visible)
                    }
                }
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

        ProntoTaskCardView(
            item: item,
            actionController: actionController,
            showsHostName: showsHostNamesOnRows,
            onSelectTask: onSelectTask
        )
        .contentShape(Rectangle())
        .onTapGesture {
            onSelectTask(item.key)
        }
        .swipeActions(edge: .leading, allowsFullSwipe: false) {
            if canMutate {
                leadingSwipeActions(for: item)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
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
            if actionController.requiresStructuredAnswers(permission) {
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
            } else {
                Button {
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
                } label: {
                    Label("Allow", systemImage: "checkmark")
                }
                .tint(.green)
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
            .tint(.blue)
        }
    }

    @ViewBuilder
    private func trailingSwipeActions(for item: ProntoFeedItem) -> some View {
        if let permission = item.pendingPermission {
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
            .tint(.orange)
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
        return ContentUnavailableView {
            Label(empty.title, systemImage: empty.symbol)
        } description: {
            if let selectedHostName {
                Text("\(empty.description) Filtered to \(selectedHostName).")
            } else {
                Text(empty.description)
            }
        } actions: {
            if services.selectedHostId != nil {
                Button("Show All Hosts") {
                    services.selectedHostId = nil
                }
                .buttonStyle(.bordered)
            }
        }
        .padding(.vertical, 28)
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

            Divider()

            Button(action: onShowHosts) {
                Label("Fleet Health…", systemImage: "server.rack")
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "desktopcomputer")
                Text(selectedHostName ?? "All Hosts")
                    .lineLimit(1)
            }
            .font(.subheadline.weight(.medium))
        }
        .accessibilityLabel("Filter by host")
        .accessibilityValue(selectedHostName ?? "All Hosts")
        .accessibilityIdentifier("pronto.feed.hostFilterMenu")
    }
}
