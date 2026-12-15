import Foundation
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Sidebar column for `NavigationSplitView` on iPhone Duo Open, iPad, and macOS.
/// Combines lane selectors with reusable `ProntoHostRowView(density: .compact)` fleet rows.
public struct ProntoFleetSidebarView: View {
    private enum HoverTarget: Hashable {
        case lane(TaskSummary.Lane)
        case allHosts
        case host(String)
    }

    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme
    @State private var hoveredTarget: HoverTarget?

    private let onSelectLane: (TaskSummary.Lane) -> Void
    private let onSelectHostScope: (String?) -> Void
    private let onInspectHost: (String) -> Void

    public init(
        onSelectLane: @escaping (TaskSummary.Lane) -> Void,
        onSelectHostScope: @escaping (String?) -> Void,
        onInspectHost: @escaping (String) -> Void
    ) {
        self.onSelectLane = onSelectLane
        self.onSelectHostScope = onSelectHostScope
        self.onInspectHost = onInspectHost
    }

    private var sortedHosts: [Host] {
        HostReachabilityPresentation.sortHosts(
            services.hosts,
            verifiedSeedHostId: services.verifiedSeedHost?.hostId,
            reachabilityByHost: services.reachabilityByHost
        )
    }

    private var scopedCounts: LaneCounts {
        ProntoFeedQuery.counts(feeds: services.feeds, selectedHostId: services.selectedHostId)
    }

    public var body: some View {
        List {
            Section {
                ForEach(ProntoFeedLane.triageLanes, id: \.self) { lane in
                    laneRow(lane)
                }
            } header: {
                Text("Lanes")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(RelayColors.inkSecondary)
            }

            Section {
                allHostsRow

                ForEach(sortedHosts) { host in
                    hostRow(host)
                }
            } header: {
                Text("Hosts")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(RelayColors.inkSecondary)
            }
        }
        #if os(macOS)
        .listStyle(.sidebar)
        #else
        .scrollContentBackground(.hidden)
        .background(RelayColors.canvas.ignoresSafeArea())
        .listStyle(.insetGrouped)
        #endif
        .navigationTitle("Pronto")
    }

    private func laneRow(_ lane: TaskSummary.Lane) -> some View {
        let isSelected = services.selectedLane == lane
        let count = ProntoFeedQuery.count(for: lane, in: scopedCounts)
        let tint = ProntoFeedLane.tint(for: lane)
        let title = ProntoFeedLane.title(for: lane)

        return Button {
            onSelectLane(lane)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: ProntoFeedLane.systemImage(for: lane))
                    .foregroundStyle(isSelected ? tint : RelayColors.inkSecondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(RelayColors.inkPrimary)

                Spacer()

                Text("\(count)")
                    .font(.footnote.monospacedDigit().weight(count > 0 ? .semibold : .regular))
                    .foregroundStyle(count > 0 && lane != .done ? tint : RelayColors.inkSecondary)
                    .contentTransition(.numericText())
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredTarget = hovering ? .lane(lane) : (hoveredTarget == .lane(lane) ? nil : hoveredTarget)
        }
        .listRowBackground(
            sidebarRowBackground(
                isSelected: isSelected,
                isHovered: hoveredTarget == .lane(lane)
            )
        )
        .accessibilityLabel("\(title), \(count) \(count == 1 ? "task" : "tasks")")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("pronto.sidebar.lane.\(lane.rawValue)")
    }

    private var allHostsRow: some View {
        let isSelected = services.selectedHostId == nil
        let counts = services.totalCounts

        return Button {
            onSelectHostScope(nil)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "square.stack.3d.up")
                    .foregroundStyle(isSelected ? Color.accentColor : RelayColors.inkSecondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("All Hosts")
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(RelayColors.inkPrimary)
                    Text(allHostsSubtitle(counts: counts))
                        .font(.caption)
                        .foregroundStyle(RelayColors.inkSecondary)
                }

                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredTarget = hovering ? .allHosts : (hoveredTarget == .allHosts ? nil : hoveredTarget)
        }
        .listRowBackground(
            sidebarRowBackground(
                isSelected: isSelected,
                isHovered: hoveredTarget == .allHosts
            )
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("pronto.sidebar.allHosts")
    }

    private func allHostsSubtitle(counts: LaneCounts) -> String {
        let hostCountLabel = "\(services.hosts.count) \(services.hosts.count == 1 ? "host" : "hosts")"
        if counts.waiting > 0 {
            return "\(hostCountLabel) · \(counts.waiting) waiting"
        }
        if counts.running > 0 {
            return "\(hostCountLabel) · \(counts.running) running"
        }
        return hostCountLabel
    }

    private func hostRow(_ host: Host) -> some View {
        let isSelected = services.selectedHostId == host.hostId
        let reachability = services.reachabilityByHost[host.hostId]
        let isVerifiedSeed = services.verifiedSeedHost?.hostId == host.hostId
        let feedback = services.intentFeedbackByHost[host.hostId]
        let counts = services.feeds.first(where: { $0.hostId == host.hostId })?.counts

        return Button {
            onSelectHostScope(host.hostId)
        } label: {
            ProntoHostRowView(
                host: host,
                reachability: reachability,
                isVerifiedSeed: isVerifiedSeed,
                intentFeedback: feedback,
                density: .compact,
                feedCounts: counts
            )
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            hoveredTarget = hovering ? .host(host.hostId) : (hoveredTarget == .host(host.hostId) ? nil : hoveredTarget)
        }
        .listRowBackground(
            sidebarRowBackground(
                isSelected: isSelected,
                isHovered: hoveredTarget == .host(host.hostId)
            )
        )
        .contextMenu {
            Button {
                onSelectHostScope(host.hostId)
            } label: {
                Label("Filter Feed to \(host.hostname)", systemImage: "line.3.horizontal.decrease.circle")
            }

            Button {
                onInspectHost(host.hostId)
            } label: {
                Label("Inspect Host Details", systemImage: "info.circle")
            }

            Button {
                Task { await services.refreshFleet(hostId: host.hostId) }
            } label: {
                Label("Refresh \(host.hostname)", systemImage: "arrow.clockwise")
            }

            Divider()
            Button(role: .destructive) {
                Task { await services.forgetHost(hostId: host.hostId) }
            } label: {
                Label("Forget Host", systemImage: "trash")
            }
        }
        #if os(iOS)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button(role: .destructive) {
                Task { await services.forgetHost(hostId: host.hostId) }
            } label: {
                Label("Forget", systemImage: "trash")
            }
        }
        #endif
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("pronto.sidebar.host.\(host.hostId)")
    }

    private func sidebarRowBackground(isSelected: Bool, isHovered: Bool) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return shape
            .fill(
                isSelected
                    ? RelayColors.lavenderMist
                    : (isHovered ? RelayColors.inkPrimary.opacity(colorScheme == .dark ? 0.08 : 0.05) : Color.clear)
            )
            .overlay {
                if isSelected {
                    shape
                        .strokeBorder(
                            Color.accentColor.opacity(colorScheme == .dark ? 0.28 : 0.16),
                            lineWidth: 1
                        )
                }
            }
    }
}
