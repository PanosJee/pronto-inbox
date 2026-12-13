import Foundation
import ProntoModels
import ProntoState
import SwiftUI

/// One-task-per-screen triage queue for iPhone Duo folded postures (cover screen and active
/// `.division` book pose). Automatically advances to the next task only once the current head
/// task has been addressed and leaves the active lane.
public struct ProntoFoldedTriageDeck: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Namespace private var lanePillNamespace

    /// One in-flight decision wave anchored to the focused card.
    private struct DecisionRing: Equatable {
        let approved: Bool
        let id: UUID
    }

    @State private var activeRing: DecisionRing?
    @State private var cardSize: CGSize = .zero

    private let item: ProntoFeedItem?
    private let queueCount: Int
    private let actionController: ProntoTaskActionController
    private let showsLaneTabs: Bool
    private let showsInspectButton: Bool
    private let showsDetailInlineHint: Bool
    private let showsToolbarActions: Bool
    private let onSelectTask: (ProntoTaskKey) -> Void
    private let onShowHosts: () -> Void
    private let onNewTask: () -> Void
    private let onSearch: () -> Void

    public init(
        item: ProntoFeedItem?,
        queueCount: Int,
        actionController: ProntoTaskActionController,
        showsLaneTabs: Bool = true,
        showsInspectButton: Bool = true,
        showsDetailInlineHint: Bool = true,
        showsToolbarActions: Bool = true,
        onSelectTask: @escaping (ProntoTaskKey) -> Void,
        onShowHosts: @escaping () -> Void,
        onNewTask: @escaping () -> Void = {},
        onSearch: @escaping () -> Void = {}
    ) {
        self.item = item
        self.queueCount = queueCount
        self.actionController = actionController
        self.showsLaneTabs = showsLaneTabs
        self.showsInspectButton = showsInspectButton
        self.showsDetailInlineHint = showsDetailInlineHint
        self.showsToolbarActions = showsToolbarActions
        self.onSelectTask = onSelectTask
        self.onShowHosts = onShowHosts
        self.onNewTask = onNewTask
        self.onSearch = onSearch
    }

    private var laneCounts: LaneCounts {
        ProntoFeedQuery.counts(feeds: services.feeds, selectedHostId: services.selectedHostId)
    }

    private var activeLane: TaskSummary.Lane {
        ProntoFeedLane.triageLanes.contains(services.selectedLane) ? services.selectedLane : .waiting
    }

    private var selectedHostName: String? {
        guard let selectedHostId = services.selectedHostId else { return nil }
        return services.hosts.first(where: { $0.hostId == selectedHostId })?.hostname ?? selectedHostId
    }

    public var body: some View {
        VStack(spacing: 0) {
            #if os(iOS)
            if !showsToolbarActions {
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(selectedHostName ?? "Inbox")
                        .font(.system(.title, design: .serif, weight: .semibold))
                        .tracking(-0.4)
                        .foregroundStyle(RelayColors.inkPrimary)
                        .accessibilityAddTraits(.isHeader)

                    Text(queueCount == 0 ? "All caught up" : "^[\(queueCount) task](inflect: true)")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(RelayColors.inkSecondary)
                        .contentTransition(.numericText())

                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 16)
                .padding(.top, 8)
                .padding(.bottom, 2)
            }
            #endif

            if showsLaneTabs {
                laneTabsBar
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
            }

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    ProntoOfflineBanner(scopeHostId: services.selectedHostId)

                    if let item {
                        queueProgressHeader(for: item)

                        focusedCard(for: item)
                            .id(item.key)
                            .transition(
                                reduceMotion
                                    ? .opacity
                                    : .asymmetric(
                                        insertion: .move(edge: .trailing).combined(with: .opacity),
                                        removal: .move(edge: .leading).combined(with: .opacity)
                                    )
                            )
                    } else {
                        allCaughtUpCard
                    }
                }
                .padding(.horizontal, 16)
                .padding(.top, 4)
                .padding(.bottom, 16)
                .animation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion), value: item?.key)
                .onGeometryChange(for: CGSize.self) { proxy in
                    proxy.size
                } action: { _, newSize in
                    cardSize = newSize
                }
            }
            .accessibilityIdentifier("pronto.folded.triageDeck")
        }
        .background(RelayColors.canvas.ignoresSafeArea())
        .overlay {
            if let ring = activeRing {
                RelayWaveRing(
                    style: ring.approved ? .approve : .deny,
                    source: CGRect(
                        x: cardSize.width / 2 - 40,
                        y: cardSize.height / 2 - 40,
                        width: 80,
                        height: 80
                    ),
                    onFinish: { activeRing = nil }
                )
                .id(ring.id)
            }
        }
        .modifier(
            ProntoFoldedBinaryAccessibilityActions(
                item: item,
                actionController: actionController,
                services: services
            )
        )
        .onChange(of: actionController.lastDecision) { _, decision in
            guard
                let decision,
                reduceMotion == false,
                RelayWave.isSupported,
                let item,
                item.key == decision.taskKey
            else { return }
            activeRing = DecisionRing(approved: decision.approved, id: decision.id)
        }
        .navigationTitle(selectedHostName ?? "Inbox")
        .navigationSubtitle(Text(queueCount == 0 ? "All caught up" : "^[\(queueCount) task](inflect: true)"))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarVisibility(showsToolbarActions ? .visible : .hidden, for: .navigationBar)
        #endif
        .toolbar {
            if showsToolbarActions {
                #if os(iOS)
                ToolbarItemGroup(placement: .primaryAction) {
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

                ToolbarSpacer(.flexible, placement: .bottomBar)

                ToolbarItem(placement: .bottomBar) {
                    Button("New Task", systemImage: "plus", action: onNewTask)
                        .keyboardShortcut("n")
                        .buttonStyle(.glassProminent)
                        .tint(RelayColors.prominentActionFill)
                        .accessibilityIdentifier("pronto.inbox.newTaskButton")
                }
                #else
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

    private func queueProgressHeader(for item: ProntoFeedItem) -> some View {
        HStack(spacing: 8) {
            Text(queueCount <= 1 ? "1 remaining · \(ProntoFeedLane.title(for: activeLane))" : "1 of \(queueCount) · \(ProntoFeedLane.title(for: activeLane))")
                .font(.caption.monospacedDigit().weight(.semibold))
                .foregroundStyle(RelayColors.inkSecondary)
                .accessibilityIdentifier("pronto.folded.queueProgress")

            Spacer(minLength: 4)

            if showsInspectButton {
                Button {
                    onSelectTask(item.key)
                } label: {
                    Label("Details", systemImage: "arrow.up.left.and.arrow.down.right")
                        .labelStyle(RelayButtonLabelStyle(spacing: 5))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RelayColors.inkPrimary)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 6)
                        .background {
                            Capsule()
                                .fill(RelayColors.surface)
                                .overlay {
                                    Capsule()
                                        .strokeBorder(RelayColors.hairline, lineWidth: 1)
                                }
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("pronto.folded.openDetailButton")
            }
        }
        .padding(.horizontal, 2)
    }

    @ViewBuilder
    private func focusedCard(for item: ProntoFeedItem) -> some View {
        let permission = item.pendingPermission
        let binaryMode = permission?.binaryMode
        let canMutate = actionController.canMutate(item.task)
        let pendingAction = actionController.pendingAction(for: item.key)
        let canSwipe = binaryMode != nil && canMutate && !item.isHostOffline && pendingAction == nil

        VStack(alignment: .leading, spacing: 10) {
            ProntoSwipeDecisionContainer(
                mode: binaryMode,
                isEnabled: canSwipe,
                onDecision: { approve in
                    guard let permission else { return }
                    Task {
                        await actionController.respondBinary(
                            taskKey: item.key,
                            task: item.task,
                            hostName: item.hostName,
                            isHostOffline: item.isHostOffline,
                            permission: permission,
                            approve: approve,
                            services: services
                        )
                    }
                }
            ) {
                if let permission, binaryMode == nil, canMutate {
                    VStack(alignment: .leading, spacing: 10) {
                        cardHeader(for: item, permission: permission)

                        ProntoFoldedQuestionPanel(
                            item: item,
                            permission: permission,
                            actionController: actionController
                        )
                    }
                    .relayCardSurface(cornerRadius: 14, padding: 14)
                } else {
                    ProntoTaskCardView(
                        item: item,
                        actionController: actionController,
                        showsHostName: services.selectedHostId == nil && services.hosts.count > 1,
                        isSelected: false,
                        onSelectTask: onSelectTask
                    )
                    .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .onTapGesture {
                        if showsInspectButton {
                            onSelectTask(item.key)
                        }
                    }
                    .accessibilityAction(named: "Open Task") {
                        if showsInspectButton {
                            onSelectTask(item.key)
                        }
                    }
                }
            }

            if let mode = binaryMode, canSwipe {
                Text("← Swipe left: \(mode.negativeLabel)  ·  Swipe right: \(mode.positiveLabel) →")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(RelayColors.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .accessibilityHidden(true)
                    .accessibilityIdentifier("pronto.folded.swipeHint")
            } else if showsDetailInlineHint, let permission, permission.hasMultipleAnswers {
                Text("Multiple answers required — choose below before advancing.")
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(RelayColors.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .center)
            }
        }
    }

    private func cardHeader(for item: ProntoFeedItem, permission: PendingPermission) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            RelayTaskRow(task: item.task, isUnread: item.task.unread, showsLaneBadge: false)
            Text(verbatim: permission.summary)
                .font(.footnote.weight(.medium))
                .foregroundStyle(RelayColors.inkSecondary)
                .lineLimit(2)
        }
    }

    private var allCaughtUpCard: some View {
        VStack(spacing: 12) {
            Image(systemName: "checkmark.circle")
                .font(.title2.weight(.medium))
                .foregroundStyle(RelayColors.review)
                .accessibilityHidden(true)

            Text("All caught up")
                .font(.headline)
                .foregroundStyle(RelayColors.inkPrimary)

            Text(
                activeLane == .waiting
                    ? "Every pending decision in Waiting has been addressed."
                    : "No remaining items in \(ProntoFeedLane.title(for: activeLane))."
            )
            .font(.subheadline)
            .foregroundStyle(RelayColors.inkSecondary)
            .multilineTextAlignment(.center)
            .frame(maxWidth: 280)

            Button {
                Task { await services.refreshFleet(hostId: services.selectedHostId) }
            } label: {
                Label("Refresh Fleet", systemImage: "arrow.clockwise")
            }
            .buttonStyle(RelaySecondaryButtonStyle(compact: true))
            .disabled(services.isRefreshing)
        }
        .padding(24)
        .frame(maxWidth: .infinity)
        .relayCardSurface(cornerRadius: 14, padding: 14)
        .accessibilityIdentifier("pronto.folded.allCaughtUp")
    }

    @ViewBuilder
    private var laneTabsBar: some View {
        let strip = HStack(spacing: 6) {
            if services.hosts.count > 1 {
                hostFilterMenu
            }
            ForEach(ProntoFeedLane.triageLanes, id: \.self) { lane in
                laneTabButton(for: lane)
            }
        }
        .padding(.horizontal, 2)

        ScrollView(.horizontal, showsIndicators: false) {
            if !reduceTransparency {
                GlassEffectContainer(spacing: 6) {
                    strip
                }
            } else {
                strip
            }
        }
        .accessibilityIdentifier("pronto.feed.laneTabs")
    }

    private func laneTabButton(for lane: TaskSummary.Lane) -> some View {
        let isSelected = activeLane == lane
        let count = ProntoFeedQuery.count(for: lane, in: laneCounts)
        let tint = ProntoFeedLane.tint(for: lane)

        return Button {
            services.selectedLane = lane
            actionController.emitSelectionHaptic()
        } label: {
            HStack(spacing: 5) {
                Image(systemName: ProntoFeedLane.systemImage(for: lane))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(isSelected ? tint : RelayColors.inkSecondary)
                    .accessibilityHidden(true)

                Text(ProntoFeedLane.title(for: lane))
                    .font(.footnote.weight(isSelected ? .semibold : .medium))
                    .foregroundStyle(RelayColors.inkPrimary)

                if count > 0 {
                    Text("\(count)")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(isSelected ? tint : RelayColors.inkSecondary)
                        .contentTransition(.numericText())
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            .background {
                if isSelected {
                    Capsule()
                        .fill(RelayColors.surface)
                        .overlay {
                            Capsule()
                                .strokeBorder(tint.opacity(0.45), lineWidth: 1)
                        }
                        .matchedGeometryEffect(id: "foldedLaneSelection", in: lanePillNamespace)
                } else {
                    Capsule()
                        .fill(RelayColors.surfaceSunken.opacity(0.82))
                        .overlay {
                            Capsule()
                                .strokeBorder(RelayColors.hairline, lineWidth: 1)
                        }
                }
            }
        }
        .buttonStyle(.plain)
        .frame(minHeight: 40)
        .animation(RelayMotion.spring(RelayMotion.laneSwitch, reduceMotion: reduceMotion), value: activeLane)
        .accessibilityIdentifier("pronto.feed.laneTab.\(lane.rawValue)")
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

/// Empty state for the lower Duo tabletop control pane when the active lane has no tasks left.
struct ProntoFoldedEmptySecondaryPane: View {
    @Environment(ProntoAppServices.self) private var services

    let onShowHosts: () -> Void

    private var activeLane: TaskSummary.Lane {
        ProntoFeedLane.triageLanes.contains(services.selectedLane) ? services.selectedLane : .waiting
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ProntoOfflineBanner(scopeHostId: services.selectedHostId, onInspectHosts: onShowHosts)

                HStack(spacing: 8) {
                    Text("All caught up · \(ProntoFeedLane.title(for: activeLane))")
                        .font(.caption.monospacedDigit().weight(.semibold))
                        .foregroundStyle(RelayColors.inkSecondary)

                    Spacer(minLength: 4)

                    Menu {
                        ForEach(ProntoFeedLane.triageLanes, id: \.self) { lane in
                            Button {
                                services.selectedLane = lane
                            } label: {
                                Label(ProntoFeedLane.title(for: lane), systemImage: ProntoFeedLane.systemImage(for: lane))
                            }
                        }
                        Divider()
                        Button("Refresh Fleet", systemImage: "arrow.clockwise") {
                            Task { await services.refreshFleet(hostId: services.selectedHostId) }
                        }
                        Button("Hosts", systemImage: "desktopcomputer", action: onShowHosts)
                    } label: {
                        Label(ProntoFeedLane.title(for: activeLane), systemImage: "line.3.horizontal.decrease.circle")
                            .font(.caption.weight(.semibold))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 5)
                            .background(RelayColors.surfaceSunken, in: Capsule())
                            .frame(minHeight: 44)
                            .contentShape(Capsule())
                    }
                    .buttonStyle(.plain)
                }

                Text("Every task in \(ProntoFeedLane.title(for: activeLane)) has been addressed.")
                    .font(.subheadline)
                    .foregroundStyle(RelayColors.inkSecondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .relayCardSurface(cornerRadius: 14, padding: 14)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
        }
        .background(RelayColors.canvas.ignoresSafeArea())
        .accessibilityIdentifier("pronto.detail.foldedControls")
    }
}

/// Horizontal left/right swipe-to-decide container used only for binary approvals and Yes/No questions.
/// Multi-answer and free-text questions never attach this gesture so users cannot accidentally dismiss or guess.
struct ProntoSwipeDecisionContainer<Content: View>: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let mode: PendingPermission.BinaryPermissionMode?
    let isEnabled: Bool
    let onDecision: (Bool) -> Void
    @ViewBuilder let content: () -> Content

    @State private var dragOffset: CGFloat = 0
    @State private var horizontalAxisLock: Bool?
    @State private var didCrossThreshold = false
    @State private var hapticSuccessCue = false
    @State private var hapticWarningCue = false

    private let triggerThreshold: CGFloat = 96

    var body: some View {
        let active = isEnabled && mode != nil
        let progress = min(abs(dragOffset) / triggerThreshold, 1)
        let isPositive = dragOffset > 0
        let dark = colorScheme == .dark

        ZStack {
            if let mode, active, abs(dragOffset) > 6 {
                let tint = isPositive ? RelayColors.primaryButtonFill : RelayColors.danger
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(tint.opacity(dark ? 0.24 * progress + 0.08 : 0.16 * progress + 0.04))
                    .overlay(alignment: isPositive ? .leading : .trailing) {
                        HStack(spacing: 6) {
                            Image(systemName: isPositive ? "checkmark.circle.fill" : "xmark.circle.fill")
                                .font(.headline)
                            Text(isPositive ? mode.positiveLabel : mode.negativeLabel)
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(tint)
                        .padding(.horizontal, 18)
                        .opacity(max(0.35, progress))
                    }
            }

            content()
                .offset(x: active ? dragOffset : 0)
                .rotationEffect(
                    .degrees(active && !reduceMotion ? Double(dragOffset / 32) : 0),
                    anchor: .bottom
                )
        }
        .simultaneousGesture(
            DragGesture(minimumDistance: 18, coordinateSpace: .local)
                .onChanged { value in
                    guard active else { return }
                    let dx = value.translation.width
                    let dy = value.translation.height
                    if horizontalAxisLock == nil {
                        if abs(dx) > abs(dy) * 1.35 {
                            horizontalAxisLock = true
                        } else if abs(dy) > abs(dx) {
                            horizontalAxisLock = false
                        }
                    }
                    guard horizontalAxisLock == true else { return }
                    let clamped = min(max(dx, -150), 150)
                    dragOffset = clamped
                    let crossed = abs(clamped) >= triggerThreshold
                    if crossed && !didCrossThreshold {
                        didCrossThreshold = true
                    } else if !crossed && didCrossThreshold {
                        didCrossThreshold = false
                    }
                }
                .onEnded { value in
                    defer {
                        horizontalAxisLock = nil
                        didCrossThreshold = false
                    }
                    guard active, horizontalAxisLock == true else {
                        withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                            dragOffset = 0
                        }
                        return
                    }
                    let finalOffset = value.translation.width
                    if finalOffset >= triggerThreshold {
                        hapticSuccessCue.toggle()
                        withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                            dragOffset = 0
                        }
                        onDecision(true)
                    } else if finalOffset <= -triggerThreshold {
                        hapticWarningCue.toggle()
                        withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                            dragOffset = 0
                        }
                        onDecision(false)
                    } else {
                        withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                            dragOffset = 0
                        }
                    }
                },
            including: active ? .all : .none
        )
        .sensoryFeedback(.success, trigger: hapticSuccessCue)
        .sensoryFeedback(.warning, trigger: hapticWarningCue)
    }
}

/// Inline multi-answer / non-binary question composer for folded Duo cards so questions with
/// multiple answers (`multiple == true`) or multiple choices can be answered cleanly on-screen.
private struct ProntoFoldedBinaryAccessibilityActions: ViewModifier {
    let item: ProntoFeedItem?
    let actionController: ProntoTaskActionController
    let services: ProntoAppServices

    func body(content: Content) -> some View {
        if let item, let permission = item.pendingPermission, let mode = permission.binaryMode {
            content
                .accessibilityAction(named: Text(mode.positiveLabel)) {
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
                }
                .accessibilityAction(named: Text(mode.negativeLabel)) {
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
                }
        } else {
            content
        }
    }
}

struct ProntoFoldedQuestionPanel: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    let item: ProntoFeedItem
    let permission: PendingPermission
    let actionController: ProntoTaskActionController

    @State private var selectedByQuestionId: [String: [String]] = [:]
    @State private var freeformByQuestionId: [String: String] = [:]
    @State private var fallbackAnswer = ""
    private enum FocusField: Hashable {
        case fallback
        case question(String)
    }

    @FocusState private var focusedField: FocusField?

    private var questions: [Question] { permission.questions ?? [] }
    private var isBusy: Bool { actionController.isPending(for: item.key) }

    private var assembledAnswers: [String: [String]] {
        if questions.isEmpty {
            let trimmed = fallbackAnswer.trimmingCharacters(in: .whitespacesAndNewlines)
            return trimmed.isEmpty ? [:] : ["answer": [trimmed]]
        }
        var result: [String: [String]] = [:]
        for question in questions {
            if question.options.isEmpty {
                let trimmed = (freeformByQuestionId[question.id] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty { result[question.id] = [trimmed] }
            } else if let selected = selectedByQuestionId[question.id], !selected.isEmpty {
                result[question.id] = selected
            }
        }
        return result
    }

    private var canSubmit: Bool {
        !isBusy && ProntoTaskActionController.validateAnswers(assembledAnswers, for: permission)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if questions.isEmpty {
                Text("Answer Required")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RelayColors.inkPrimary)

                TextField("Enter your response", text: $fallbackAnswer, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.body)
                    .foregroundStyle(RelayColors.inkPrimary)
                    .lineLimit(2...4)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .frame(minHeight: 44)
                    .relayInputSurface(isFocused: focusedField == .fallback, cornerRadius: 11)
                    .focused($focusedField, equals: .fallback)
                    .disabled(isBusy)
            } else {
                ForEach(questions) { question in
                    VStack(alignment: .leading, spacing: 8) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(question.prompt)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(RelayColors.inkPrimary)

                            if !question.options.isEmpty {
                                Text(question.multiple ? "Select one or more" : "Select one")
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(RelayColors.inkSecondary)
                            }
                        }

                        if question.options.isEmpty {
                            TextField("Enter answer", text: freeformBinding(for: question.id), axis: .vertical)
                                .textFieldStyle(.plain)
                                .font(.body)
                                .foregroundStyle(RelayColors.inkPrimary)
                                .lineLimit(2...4)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 10)
                                .frame(minHeight: 44)
                                .relayInputSurface(isFocused: focusedField == .question(question.id), cornerRadius: 11)
                                .focused($focusedField, equals: .question(question.id))
                                .disabled(isBusy)
                        } else {
                            VStack(spacing: 6) {
                                ForEach(question.options, id: \.self) { option in
                                    optionRow(option, for: question)
                                }
                            }
                        }
                    }
                }
            }

            HStack(spacing: 10) {
                Button {
                    submit()
                } label: {
                    Label("Submit Answers", systemImage: "checkmark")
                }
                .buttonStyle(RelayPrimaryButtonStyle(compact: true))
                .disabled(!canSubmit)
                .accessibilityIdentifier("pronto.folded.submitAnswers")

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
                .buttonStyle(RelayDestructiveButtonStyle(compact: true))
                .disabled(isBusy)
                .accessibilityIdentifier("pronto.folded.denyQuestion")
            }
        }
        .onChange(of: permission.id) { _, _ in
            selectedByQuestionId = [:]
            freeformByQuestionId = [:]
            fallbackAnswer = ""
        }
    }

    private func optionRow(_ option: String, for question: Question) -> some View {
        let isSelected = selectedByQuestionId[question.id, default: []].contains(option)
        return Button {
            withAnimation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion)) {
                actionController.emitSelectionHaptic()
                if question.multiple {
                    var current = selectedByQuestionId[question.id, default: []]
                    if let idx = current.firstIndex(of: option) {
                        current.remove(at: idx)
                    } else {
                        current.append(option)
                    }
                    selectedByQuestionId[question.id] = current
                } else {
                    selectedByQuestionId[question.id] = [option]
                }
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: question.multiple
                      ? (isSelected ? "checkmark.square.fill" : "square")
                      : (isSelected ? "largecircle.fill.circle" : "circle"))
                    .foregroundStyle(isSelected ? Color.accentColor : RelayColors.inkSecondary)
                    .accessibilityHidden(true)

                Text(verbatim: option)
                    .font(.subheadline.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(RelayColors.inkPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 8)
            .frame(minHeight: 42)
            .background(
                isSelected ? Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.10) : RelayColors.surfaceSunken,
                in: Capsule()
            )
            .overlay {
                Capsule()
                    .strokeBorder(isSelected ? Color.accentColor.opacity(0.65) : RelayColors.hairline, lineWidth: isSelected ? 1.5 : 1)
                    .allowsHitTesting(false)
            }
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .disabled(isBusy)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    private func freeformBinding(for questionId: String) -> Binding<String> {
        Binding(
            get: { freeformByQuestionId[questionId] ?? "" },
            set: { freeformByQuestionId[questionId] = $0 }
        )
    }

    private func submit() {
        Task {
            await actionController.approvePermission(
                taskKey: item.key,
                task: item.task,
                hostName: item.hostName,
                isHostOffline: item.isHostOffline,
                permission: permission,
                answers: assembledAnswers,
                services: services
            )
        }
    }
}
