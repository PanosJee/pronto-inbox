import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Detailed per-host health inspector showing cached route, DNS metadata, reachability state,
/// lane summary, and per-host refresh actions.
public struct ProntoHostDetailView: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.dismiss) private var dismiss

    private let hostId: String

    @State private var isRefreshingHost = false
    @State private var showsForgetConfirmation = false

    public init(hostId: String) {
        self.hostId = hostId
    }

    private var host: Host? {
        services.hosts.first(where: { $0.hostId == hostId })
    }

    private var feed: Feed? {
        services.feeds.first(where: { $0.hostId == hostId })
    }

    public var body: some View {
        Group {
            if let host {
                hostContent(host)
            } else {
                ContentUnavailableView {
                    Label("Host Not Cached", systemImage: "server.rack")
                } description: {
                    Text("This host is no longer in the local fleet snapshot.")
                }
            }
        }
        .navigationTitle(host?.hostname ?? "Host")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func hostContent(_ host: Host) -> some View {
        let reachability = services.reachabilityByHost[host.hostId]
        let presentation = HostReachabilityPresentation(host: host, reachability: reachability)
        let isVerifiedSeed = services.verifiedSeedHost?.hostId == host.hostId

        return List {
            Section {
                ProntoOfflineBanner(scopeHostId: host.hostId)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
            }

            Section("Status") {
                LabeledContent("Reachability") {
                    Label(presentation.badgeText(), systemImage: presentation.systemImage)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(presentation.tint)
                }

                LabeledContent("Role") {
                    Text(isVerifiedSeed ? "Verified Seed Host" : "Discovered Peer")
                        .foregroundStyle(RelayColors.inkSecondary)
                }

                if let syncedAt = feed?.generatedAt ?? presentation.lastSeenAt {
                    LabeledContent("Last Synced") {
                        Text(syncedAt, format: .relative(presentation: .named))
                            .foregroundStyle(RelayColors.inkSecondary)
                    }
                }

                if let version = host.paseoVersion, !version.isEmpty {
                    LabeledContent("Bridge Version") {
                        Text(version)
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(RelayColors.inkSecondary)
                    }
                }
            }
            .listRowBackground(RelayColors.surface)

            Section("Endpoint") {
                LabeledContent("Cached Route") {
                    Text(host.baseUrl.absoluteString)
                        .font(.caption.monospaced())
                        .foregroundStyle(RelayColors.inkSecondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }

                if !host.dnsName.isEmpty {
                    LabeledContent("MagicDNS") {
                        Text(host.dnsName)
                            .font(.caption.monospaced())
                            .foregroundStyle(RelayColors.inkSecondary)
                            .textSelection(.enabled)
                    }
                }

                LabeledContent("Muse / Browser URL") {
                    Text("\(host.baseUrl.absoluteString)/ui?readonly=1")
                        .font(.caption.monospaced())
                        .foregroundStyle(RelayColors.inkSecondary)
                        .textSelection(.enabled)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .listRowBackground(RelayColors.surface)

            Section("Cached Lanes") {
                let counts = feed?.counts
                LabeledContent("Waiting", value: "\(counts?.waiting ?? host.waitingCount)")
                LabeledContent("Running", value: "\(counts?.running ?? host.runningCount)")
                LabeledContent("Review", value: "\(counts?.review ?? host.reviewCount)")
                if let done = counts?.done {
                    LabeledContent("Done", value: "\(done)")
                }
            }
            .listRowBackground(RelayColors.surface)

            if let feedback = services.intentFeedbackByHost[host.hostId] {
                Section("Recent Action Feedback") {
                    VStack(alignment: .leading, spacing: 4) {
                        Label(feedback.message, systemImage: "exclamationmark.triangle")
                            .font(.subheadline)
                            .foregroundStyle(RelayColors.waiting)
                        Text(feedback.recordedAt, format: .relative(presentation: .named))
                            .font(.caption)
                            .foregroundStyle(RelayColors.inkSecondary)
                    }
                }
                .listRowBackground(RelayColors.surface)
            }

            Section {
                Button(role: .destructive) {
                    showsForgetConfirmation = true
                } label: {
                    Label("Forget Host", systemImage: "trash")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .accessibilityIdentifier("pronto.hostDetail.forgetButton")
            } footer: {
                Text("Removes \(host.hostname) and its cached snapshot from Pronto on this device.")
            }
            .listRowBackground(RelayColors.surface)
        }
        .confirmationDialog(
            "Forget \(host.hostname)?",
            isPresented: $showsForgetConfirmation,
            titleVisibility: .visible
        ) {
            Button("Forget Host", role: .destructive) {
                Task {
                    await services.forgetHost(hostId: host.hostId)
                    dismiss()
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("This stops syncing with \(host.hostname) and clears its cached tasks on this device.")
        }
        .scrollContentBackground(.hidden)
        .background(RelayColors.canvas.ignoresSafeArea())
        #if os(macOS)
        .listStyle(.inset)
        #else
        .listStyle(.insetGrouped)
        #endif
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    refreshHost(host.hostId)
                } label: {
                    Label("Refresh Host", systemImage: "arrow.clockwise")
                        .symbolEffect(.rotate, isActive: isRefreshingHost)
                }
                .disabled(isRefreshingHost || services.isRefreshing)
            }
        }
    }

    private func refreshHost(_ id: String) {
        guard !isRefreshingHost else { return }
        isRefreshingHost = true
        Task {
            defer { isRefreshingHost = false }
            await services.refreshFleet(hostId: id)
        }
    }
}
