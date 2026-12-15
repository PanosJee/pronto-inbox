import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Multiplatform fleet overview and host-health view showing live and cached hosts,
/// non-blocking offline status banners, and route-preserving discovery actions.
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
                    .listRowSeparator(.hidden)
            }

            if services.hosts.count > 1 {
                Section {
                    fleetSummaryCard
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            Section {
                ForEach(sortedHosts) { host in
                    hostListItem(host)
                        .modifier(HostForgetSwipe(hostId: host.hostId, services: services))
                        .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } header: {
                Text("Tailnet Fleet")
                    .font(.caption.monospaced().weight(.semibold))
                    .foregroundStyle(RelayColors.inkSecondary)
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text("Pronto discovers sibling bridges on your tailnet and keeps hosts inspectable when offline.")
                        .font(.footnote)
                        .foregroundStyle(RelayColors.inkSecondary)

                    #if os(macOS)
                    if let onAddHost {
                        Button(action: onAddHost) {
                            Label("Pair Bridge Host", systemImage: "plus")
                        }
                        .buttonStyle(RelayPrimaryButtonStyle(compact: true))
                        .accessibilityIdentifier("pronto.hosts.pairButton")
                    }
                    #endif
                }
                .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 10, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
            }
        }
        .scrollContentBackground(.hidden)
        .background(RelayColors.canvas.ignoresSafeArea())
        #if os(macOS)
        .listStyle(.inset)
        #else
        .listStyle(.plain)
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
                    Label("Refresh Fleet", systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate, isActive: services.isRefreshing)
                }
                .disabled(services.isRefreshing)
                .accessibilityIdentifier("pronto.hosts.refreshButton")

                #if !os(macOS)
                if let onAddHost {
                    Button(action: onAddHost) {
                        Label("Pair Bridge Host", systemImage: "plus")
                    }
                    .accessibilityIdentifier("pronto.hosts.pairButton")
                }
                #endif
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
                .relayCardSurface(cornerRadius: 14, padding: 14)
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
            .relayCardSurface(cornerRadius: 14, padding: 14)
        }
    }

    private var fleetSummaryCard: some View {
        let counts = services.totalCounts
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 3) {
                    Text("\(services.hosts.count) \(services.hosts.count == 1 ? "Host" : "Hosts")")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(RelayColors.inkPrimary)

                    Text("\(connectedCount) connected")
                        .font(.footnote)
                        .foregroundStyle(RelayColors.inkSecondary)
                }

                Spacer()

                fleetStatusBadge
            }

            Divider()
                .overlay(RelayColors.hairline)

            HStack(spacing: 12) {
                laneMetric(label: "Waiting", count: counts.waiting, tint: counts.waiting > 0 ? RelayColors.waiting : RelayColors.inkSecondary)
                laneMetric(label: "Running", count: counts.running, tint: counts.running > 0 ? .accentColor : RelayColors.inkSecondary)
                laneMetric(label: "Review", count: counts.review, tint: counts.review > 0 ? RelayColors.review : RelayColors.inkSecondary)
                laneMetric(label: "Done", count: counts.done, tint: RelayColors.inkSecondary)
            }
        }
        .relayCardSurface(cornerRadius: 14, padding: 14)
    }

    private var fleetStatusBadge: some View {
        let allConnected = connectedCount == services.hosts.count && connectedCount > 0
        let label = allConnected ? "Live" : (connectedCount > 0 ? "Partial" : "Snapshot")
        let tint: Color = allConnected ? RelayColors.review : (connectedCount > 0 ? RelayColors.waiting : RelayColors.inkSecondary)

        return HStack(spacing: 5) {
            Circle()
                .fill(tint)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption.weight(.semibold))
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
                .contentTransition(.numericText())
            Text(label)
                .font(.caption)
                .foregroundStyle(RelayColors.inkSecondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Swipe-to-forget exists only where lists swipe; macOS exposes the same action on context menu.
private struct HostForgetSwipe: ViewModifier {
    let hostId: String
    let services: ProntoAppServices

    func body(content: Content) -> some View {
        #if os(iOS)
        content
            .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                Button(role: .destructive) {
                    Task { await services.forgetHost(hostId: hostId) }
                } label: {
                    Label("Forget", systemImage: "trash")
                }
            }
        #else
        content
            .contextMenu {
                Button(role: .destructive) {
                    Task { await services.forgetHost(hostId: hostId) }
                } label: {
                    Label("Forget Host", systemImage: "trash")
                }
            }
        #endif
    }
}
