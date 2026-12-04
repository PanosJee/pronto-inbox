import ProntoClient
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Initial multiplatform root view presenting the honest on-disk cache state and seed-normalization
/// bridge entry. T8 (Onboarding & Hosts) and T9 (DuoLayout & Feed) extend or replace this shell
/// while continuing to read `@Environment(ProntoAppServices.self)`.
struct ProntoRootView: View {
    @Environment(ProntoAppServices.self) private var services

    @State private var seedInput = ""
    @State private var tailnetInput = ""
    @State private var seedActionError: String?

    var body: some View {
        NavigationStack {
            Group {
                if let storeError = services.storeInitializationError {
                    ContentUnavailableView {
                        Label("Offline Store Unavailable", systemImage: "externaldrive.badge.exclamationmark")
                    } description: {
                        Text(storeError)
                    } actions: {
                        Button("Retry Cache Load") {
                            Task { await services.reloadFromCache() }
                        }
                        .buttonStyle(.borderedProminent)
                    }
                } else {
                    mainContent
                }
            }
            .navigationTitle("Paseo Pronto")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.large)
            #endif
            .toolbar {
                ToolbarItem(placement: .primaryAction) {
                    Button {
                        Task { await services.reloadFromCache() }
                    } label: {
                        Label("Reload Cache", systemImage: "arrow.clockwise")
                    }
                    .disabled(services.isRefreshing)
                }
            }
        }
    }

    private var mainContent: some View {
        List {
            Section {
                fleetSummaryHeader
            }

            if services.hosts.isEmpty {
                Section("Fleet Cache") {
                    VStack(alignment: .leading, spacing: 8) {
                        Label("No Hosts Cached Yet", systemImage: "network.slash")
                            .font(.headline)
                        Text(
                            "Pronto starts with zero accounts and shows only live or previously synced bridge snapshots. Pair a Tailscale Paseo bridge host to populate your lanes."
                        )
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                }
            } else {
                Section("Cached Hosts") {
                    ForEach(services.hosts) { host in
                        hostRow(host)
                    }
                }
            }

            Section {
                seedHostPreviewSection
            } header: {
                Text("Seed Host Address")
            } footer: {
                Text("Enter a MagicDNS short name (such as mac-mini) or a full bridge URL. Addresses normalize locally via ProntoClient before any request is sent.")
            }

            Section("Runtime Status") {
                LabeledContent("Offline Cache") {
                    Text(storageLocationLabel)
                        .foregroundStyle(.secondary)
                }
                LabeledContent("Cached Snapshot") {
                    if let savedAt = services.snapshot?.savedAt {
                        Text(savedAt, style: .relative)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Empty")
                            .foregroundStyle(.secondary)
                    }
                }
                LabeledContent("Deep Link Route") {
                    Text(activeRouteLabel)
                        .font(.callout.monospaced())
                        .foregroundStyle(.secondary)
                }
            }
        }
        #if os(macOS)
        .listStyle(.inset)
        #else
        .listStyle(.insetGrouped)
        #endif
    }

    private var fleetSummaryHeader: some View {
        let counts = services.totalCounts
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(services.hosts.isEmpty ? "Standby" : "\(services.hosts.count) Host\(services.hosts.count == 1 ? "" : "s")")
                        .font(.title3.weight(.semibold))
                    Text(cacheSubtitle)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                Spacer()
                statusPill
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

    private var statusPill: some View {
        let label = services.hosts.isEmpty ? "Unpaired" : "Cache Loaded"
        let color: Color = services.hosts.isEmpty ? .secondary : .green
        return HStack(spacing: 6) {
            Circle()
                .fill(color)
                .frame(width: 7, height: 7)
            Text(label)
                .font(.caption.weight(.medium))
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(.quaternary.opacity(0.6), in: Capsule())
    }

    private func hostRow(_ host: Host) -> some View {
        let reachability = services.reachabilityByHost[host.hostId]
        return HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(host.hostname)
                    .font(.headline)
                Text(host.baseUrl.absoluteString)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 2) {
                Text(reachabilityLabel(for: reachability))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(reachabilityTint(for: reachability))
                Text("\(host.waitingCount)W · \(host.runningCount)R · \(host.reviewCount)V")
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    @ViewBuilder
    private var seedHostPreviewSection: some View {
        TextField("Host or URL (e.g. mac-mini)", text: $seedInput)
            .textContentType(.URL)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            .keyboardType(.URL)
            #endif
            .autocorrectionDisabled()

        TextField("Optional Tailnet (e.g. tail1234)", text: $tailnetInput)
            #if os(iOS)
            .textInputAutocapitalization(.never)
            #endif
            .autocorrectionDisabled()

        let normalizedResult = normalizedSeedResult
        switch normalizedResult {
        case .empty:
            EmptyView()
        case .valid(let url):
            LabeledContent("Normalized URL") {
                Text(url.absoluteString)
                    .font(.caption.monospaced())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }
        case .invalid(let message):
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.footnote)
                .foregroundStyle(.orange)
        }

        if let seedActionError {
            Label(seedActionError, systemImage: "xmark.octagon")
                .font(.footnote)
                .foregroundStyle(.red)
        }

        Button {
            Task {
                seedActionError = nil
                do {
                    _ = try await services.connectSeed(
                        seedInput,
                        tailnet: tailnetInput.isEmpty ? nil : tailnetInput
                    )
                } catch {
                    seedActionError = error.localizedDescription
                }
            }
        } label: {
            if services.isRefreshing {
                ProgressView()
                    .controlSize(.small)
            } else {
                Text("Connect Seed Host")
            }
        }
        .disabled(services.isRefreshing || !normalizedResult.isValid)
    }

    private enum SeedPreviewResult {
        case empty
        case valid(URL)
        case invalid(String)

        var isValid: Bool {
            if case .valid = self { return true }
            return false
        }
    }

    private var normalizedSeedResult: SeedPreviewResult {
        let trimmed = seedInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .empty }
        let tailnet = tailnetInput.trimmingCharacters(in: .whitespacesAndNewlines)
        do {
            let url = try ProntoAppServices.normalizeSeed(trimmed, tailnet: tailnet.isEmpty ? nil : tailnet)
            return .valid(url)
        } catch {
            return .invalid(error.localizedDescription)
        }
    }

    private var cacheSubtitle: String {
        if let savedAt = services.snapshot?.savedAt {
            return "Offline snapshot synced \(savedAt.formatted(date: .abbreviated, time: .shortened))"
        }
        return services.hasLoadedInitialCache
            ? "No offline snapshot on disk"
            : "Checking local offline store…"
    }

    private var storageLocationLabel: String {
        switch services.storageLocation {
        case .appGroup:
            return "App Group (group.app.pronto.client)"
        case .applicationSupport:
            return "Local Application Support"
        case .explicit:
            return "Custom Store"
        case nil:
            return "Unavailable"
        }
    }

    private var activeRouteLabel: String {
        services.activeRoute?.url.absoluteString ?? "pronto://home"
    }

    private func reachabilityLabel(for reachability: HostReachability?) -> String {
        switch reachability?.status {
        case .connected: "Connected"
        case .reconnecting: "Reconnecting…"
        case .offline: "Offline"
        case .tailscaleOff: "Tailscale Off"
        case nil: "Cached"
        }
    }

    private func reachabilityTint(for reachability: HostReachability?) -> Color {
        switch reachability?.status {
        case .connected: .green
        case .reconnecting: .orange
        case .offline: .secondary
        case .tailscaleOff: .orange
        case nil: .secondary
        }
    }
}
