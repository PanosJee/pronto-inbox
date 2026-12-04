import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Multiplatform fleet overview and host-health view showing live and cached hosts,
/// non-blocking offline status banners, and route-preserving discovery actions.
///
/// Designed as a reusable surface for both T8 root navigation and T9 Adaptive Shell.
public struct ProntoHostsView: View {
    @Environment(ProntoAppServices.self) private var services

    private let onSelectHost: ((Host) -> Void)?
    private let onAddHost: (() -> Void)?

    @State private var navigationHostId: String?

    public init(
        onSelectHost: ((Host) -> Void)? = nil,
        onAddHost: (() -> Void)? = nil
    ) {
        self.onSelectHost = onSelectHost
        self.onAddHost = onAddHost
    }

    private var sortedHosts: [Host] {
        HostReachabilityPresentation.sortHosts(
            services.hosts,
            verifiedSeedHostId: services.verifiedSeedHost?.hostId,
            reachabilityByHost: services.reachabilityByHost
        )
    }

    private var connectedCount: Int {
        services.hosts.filter { host in
            HostReachabilityPresentation(host: host, reachability: services.reachabilityByHost[host.hostId]).status == .connected
        }.count
    }

    public var body: some View {
        List {
            Section {
                ProntoOfflineBanner()
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
            }

            Section {
                fleetSummaryCard
            }

            Section {
                ForEach(sortedHosts) { host in
                    hostListItem(host)
                }
            } header: {
                HStack {
                    Text("Tailnet Fleet")
                    Spacer()
                    Text("\(connectedCount)/\(services.hosts.count) connected")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .textCase(nil)
                }
            } footer: {
                Text("Pronto discovers other Paseo bridges on your tailnet. Hosts stay here when they go offline.")
            }
        }
        #if os(macOS)
        .listStyle(.inset)
        #else
        .listStyle(.insetGrouped)
        #endif
        .navigationTitle("Fleet")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.large)
        #endif
        .navigationDestination(item: $navigationHostId) { hostId in
            ProntoHostDetailView(hostId: hostId)
        }
        .refreshable {
            await services.refreshFleet()
        }
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button {
                    Task { await services.refreshFleet() }
                } label: {
                    if services.isRefreshing {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Label("Refresh Fleet", systemImage: "arrow.clockwise")
                    }
                }
                .disabled(services.isRefreshing)
                .accessibilityIdentifier("pronto.hosts.refreshButton")

                if let onAddHost {
                    Button(action: onAddHost) {
                        Label("Pair Bridge Host", systemImage: "plus")
                    }
                    .accessibilityIdentifier("pronto.hosts.pairButton")
                }
            }
        }
        .onChange(of: services.activeRoute, initial: true) { _, newRoute in
            if case let .host(hostId) = newRoute, onSelectHost == nil {
                navigationHostId = hostId
            }
        }
    }

    @ViewBuilder
    private func hostListItem(_ host: Host) -> some View {
        let reachability = services.reachabilityByHost[host.hostId]
        let isVerifiedSeed = services.verifiedSeedHost?.hostId == host.hostId
        let feedback = services.intentFeedbackByHost[host.hostId]
        let counts = services.feeds.first(where: { $0.hostId == host.hostId })?.counts

        if let onSelectHost {
            Button {
                onSelectHost(host)
            } label: {
                ProntoHostRowView(
                    host: host,
                    reachability: reachability,
                    isVerifiedSeed: isVerifiedSeed,
                    intentFeedback: feedback,
                    feedCounts: counts
                )
            }
            .buttonStyle(.plain)
        } else {
            NavigationLink {
                ProntoHostDetailView(hostId: host.hostId)
            } label: {
                ProntoHostRowView(
                    host: host,
                    reachability: reachability,
                    isVerifiedSeed: isVerifiedSeed,
                    intentFeedback: feedback,
                    feedCounts: counts
                )
            }
        }
    }

    private var fleetSummaryCard: some View {
        let counts = services.totalCounts
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(services.hosts.count) \(services.hosts.count == 1 ? "Host" : "Hosts")")
                        .font(.title3.weight(.semibold))

                    Text("\(connectedCount) connected")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }

                Spacer()

                fleetStatusBadge
            }

            Divider()

            HStack(spacing: 12) {
                laneMetric(label: "Waiting", count: counts.waiting, tint: counts.waiting > 0 ? .orange : .secondary)
                laneMetric(label: "Running", count: counts.running, tint: counts.running > 0 ? .blue : .secondary)
                laneMetric(label: "Review", count: counts.review, tint: counts.review > 0 ? .green : .secondary)
                laneMetric(label: "Done", count: counts.done, tint: .secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private var fleetStatusBadge: some View {
        let allConnected = connectedCount == services.hosts.count && connectedCount > 0
        let label = allConnected ? "Live" : (connectedCount > 0 ? "Partial" : "Snapshot")
        let tint: Color = allConnected ? .green : (connectedCount > 0 ? .orange : .secondary)

        return HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption.weight(.medium))
                .foregroundStyle(tint)
        }
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(tint.opacity(0.12), in: Capsule())
    }

    private func laneMetric(label: String, count: Int, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(count)")
                .font(.title3.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}
