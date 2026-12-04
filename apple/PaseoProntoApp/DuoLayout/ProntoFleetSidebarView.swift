import Foundation
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Sidebar column for `NavigationSplitView` on iPhone Duo Open, iPad, and macOS.
/// Combines lane selectors with reusable T8 `ProntoHostRowView(density: .compact)` fleet rows.
public struct ProntoFleetSidebarView: View {
    @Environment(ProntoAppServices.self) private var services

    private let onSelectLane: (TaskSummary.Lane) -> Void
    private let onSelectHostScope: (String?) -> Void
    private let onInspectHost: (String) -> Void
    private let onShowHostsOverview: () -> Void
    private let onAddHost: () -> Void

    public init(
        onSelectLane: @escaping (TaskSummary.Lane) -> Void,
        onSelectHostScope: @escaping (String?) -> Void,
        onInspectHost: @escaping (String) -> Void,
        onShowHostsOverview: @escaping () -> Void,
        onAddHost: @escaping () -> Void
    ) {
        self.onSelectLane = onSelectLane
        self.onSelectHostScope = onSelectHostScope
        self.onInspectHost = onInspectHost
        self.onShowHostsOverview = onShowHostsOverview
        self.onAddHost = onAddHost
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
            Section("Lanes") {
                ForEach(ProntoFeedLane.triageLanes, id: \.self) { lane in
                    laneRow(lane)
                }
            }

            Section {
                allHostsRow

                ForEach(sortedHosts) { host in
                    hostRow(host)
                }
            } header: {
                HStack {
                    Text("Hosts")
                    Spacer()
                    Button("Health", action: onShowHostsOverview)
                        .font(.caption.weight(.medium))
                        .textCase(nil)
                }
            }
        }
        #if os(macOS)
        .listStyle(.sidebar)
        #else
        .listStyle(.insetGrouped)
        #endif
        .navigationTitle("Pronto")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button(action: onAddHost) {
                    Label("Pair Bridge Host", systemImage: "plus")
                }
                .accessibilityIdentifier("pronto.sidebar.pairButton")
            }
        }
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
                    .foregroundStyle(isSelected ? tint : .secondary)
                    .frame(width: 18)
                    .accessibilityHidden(true)

                Text(title)
                    .font(.body.weight(isSelected ? .semibold : .regular))
                    .foregroundStyle(.primary)

                Spacer()

                Text("\(count)")
                    .font(.footnote.monospacedDigit().weight(count > 0 ? .semibold : .regular))
                    .foregroundStyle(count > 0 && lane != .done ? tint : .secondary)
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .listRowBackground(
            isSelected
                ? RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08))
                : RoundedRectangle(cornerRadius: 6).fill(Color.clear)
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
                    .foregroundStyle(isSelected ? Color.accentColor : .secondary)
                    .frame(width: 20)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 2) {
                    Text("All Hosts")
                        .font(.subheadline.weight(isSelected ? .semibold : .medium))
                        .foregroundStyle(.primary)
                    Text("\(services.hosts.count) \(services.hosts.count == 1 ? "host" : "hosts") · \(counts.waiting)W \(counts.running)R \(counts.review)V")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Spacer()
            }
            .contentShape(Rectangle())
            .padding(.vertical, 2)
        }
        .buttonStyle(.plain)
        .listRowBackground(
            isSelected
                ? RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08))
                : RoundedRectangle(cornerRadius: 6).fill(Color.clear)
        )
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("pronto.sidebar.allHosts")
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
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(
            isSelected
                ? RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.08))
                : RoundedRectangle(cornerRadius: 6).fill(Color.clear)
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
        }
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .accessibilityIdentifier("pronto.sidebar.host.\(host.hostId)")
    }
}
