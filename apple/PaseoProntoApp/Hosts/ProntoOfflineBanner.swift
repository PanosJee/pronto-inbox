import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Feed and task detail can show this without changing or hiding their cached content.
/// Pass a host ID for a host-scoped snapshot age and retry, or omit it for the fleet.
public struct ProntoOfflineBanner: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var networkSignals = ProntoNetworkSignalMonitor()

    private let scopeHostId: String?
    private let onInspectHosts: (() -> Void)?

    public init(scopeHostId: String? = nil, onInspectHosts: (() -> Void)? = nil) {
        self.scopeHostId = scopeHostId
        self.onInspectHosts = onInspectHosts
    }

    public var body: some View {
        Group {
            if let notice {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        Text(notice.title)
                            .foregroundStyle(RelayColors.inkPrimary)
                    } icon: {
                        Image(systemName: notice.icon)
                            .foregroundStyle(RelayColors.waiting)
                    }
                    .font(.subheadline.weight(.semibold))

                    if let date = notice.syncedAt {
                        TimelineView(.periodic(from: .now, by: 30)) { context in
                            let age = HostReachabilityPresentation.compactRelative(from: date, to: context.date)
                            Text(notice.multiple ? "Oldest offline snapshot · last synced \(age)" : "Offline snapshot · last synced \(age)")
                        }
                        .font(.footnote)
                        .foregroundStyle(RelayColors.inkSecondary)
                    }

                    if let guidance = notice.guidance {
                        Text(guidance)
                            .font(.footnote)
                            .foregroundStyle(RelayColors.inkSecondary)
                    }

                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 8) { actions(notice) }
                        VStack(alignment: .leading, spacing: 8) { actions(notice) }
                    }

                    if notice.suggestsTailscale, networkSignals.tailscaleOpenFailed {
                        Text("Couldn’t open Tailscale. Open it manually, then retry.")
                            .font(.footnote)
                            .foregroundStyle(RelayColors.inkSecondary)
                    }
                }
                .relayCardSurface(cornerRadius: 12, padding: 12)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(RelayColors.waiting.opacity(0.38), lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .transition(reduceMotion ? .opacity : .move(edge: .top).combined(with: .opacity))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("pronto.offlineBanner")
            }
        }
        .animation(RelayMotion.spring(RelayMotion.banner, reduceMotion: reduceMotion), value: notice?.title)
        .task { networkSignals.start() }
        .onDisappear { networkSignals.stop() }
    }

    @ViewBuilder
    private func actions(_ notice: Notice) -> some View {
        if notice.canRetry {
            Button("Retry", systemImage: "arrow.clockwise") {
                Task { await services.refreshFleet(hostId: scopeHostId) }
            }
            .buttonStyle(RelaySecondaryButtonStyle(compact: true))
            .disabled(services.isRefreshing)
        }
        if notice.suggestsTailscale, networkSignals.canOpenTailscaleApp {
            Button("Open Tailscale", systemImage: "arrow.up.forward.app") {
                Task { await networkSignals.openTailscaleApp() }
            }
            .buttonStyle(RelaySecondaryButtonStyle(compact: true))
        }
        if let onInspectHosts {
            Button("Hosts", action: onInspectHosts)
                .buttonStyle(RelayQuietButtonStyle(compact: true))
        }
    }

    private var notice: Notice? {
        let hosts = scopeHostId.map { id in services.hosts.filter { $0.hostId == id } } ?? services.hosts
        guard !hosts.isEmpty else { return nil }
        let state = hosts.map { host in
            (host, HostReachabilityPresentation(host: host, reachability: services.reachabilityByHost[host.hostId]))
        }
        let noNetwork = networkSignals.pathStatus == .unsatisfied
        let offline = noNetwork ? state : state.filter { $0.1.status == .offline || $0.1.status == .tailscaleOff }
        let affected = offline.isEmpty ? state.filter { $0.1.status == .reconnecting } : offline
        guard !affected.isEmpty else { return nil }
        if offline.isEmpty && affected.count != state.count { return nil }

        let multiple = affected.count > 1
        let syncedAt = affected.compactMap { host, presentation in
            services.feeds.first(where: { $0.hostId == host.hostId })?.generatedAt ?? presentation.lastSeenAt
        }.min()
        let hostName = affected[0].0.hostname

        if noNetwork {
            return Notice(title: "No network connection", icon: "wifi.slash", syncedAt: syncedAt,
                          multiple: multiple, guidance: "Check Wi‑Fi or cellular, then retry.", canRetry: true)
        }
        if affected.allSatisfy({ $0.1.status == .tailscaleOff }) {
            return Notice(title: "Tailscale disconnected", icon: "network.slash", syncedAt: syncedAt,
                          multiple: multiple, guidance: "Connect Tailscale, then retry.", canRetry: true, suggestsTailscale: true)
        }
        if !offline.isEmpty {
            let title = multiple ? "\(affected.count) hosts offline" : "\(hostName) offline"
            return Notice(title: title, icon: "icloud.slash", syncedAt: syncedAt, multiple: multiple,
                          guidance: "Check Tailscale or wake the host, then retry.", canRetry: true, suggestsTailscale: true)
        }
        return Notice(title: multiple ? "Reconnecting to fleet…" : "Reconnecting to \(hostName)…",
                      icon: "arrow.triangle.2.circlepath", syncedAt: syncedAt, multiple: multiple)
    }

    private struct Notice {
        let title: String
        let icon: String
        let syncedAt: Date?
        let multiple: Bool
        var guidance: String? = nil
        var canRetry = false
        var suggestsTailscale = false
    }
}
