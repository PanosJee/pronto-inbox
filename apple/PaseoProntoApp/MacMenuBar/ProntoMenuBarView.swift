#if os(macOS)
import AppKit
import ProntoModels
import ProntoState
import struct ProntoModels.Host
import SwiftUI
import UserNotifications

struct ProntoMenuBarLabel: View {
    let services: ProntoAppServices

    var body: some View {
        let counts = services.totalCounts
        let statuses = services.reachabilityByHost.values
        let disconnected = statuses.contains { $0.status == .offline || $0.status == .tailscaleOff }
        if services.feeds.isEmpty {
            Image(systemName: disconnected ? "network.slash" : "point.3.connected.trianglepath.dotted")
                .accessibilityLabel(disconnected ? "Pronto · offline" : "Pronto · no saved fleet")
        } else {
            // MenuBarExtra displays only the image of a Label. Use its native text title for the live counts.
            Text(disconnected ? "\(counts.waiting) · \(counts.running) · Offline" : "\(counts.waiting) · \(counts.running)")
                .monospacedDigit()
                .accessibilityLabel(Text("Pronto: \(counts.waiting) waiting, \(counts.running) running"))
                .accessibilityValue(disconnected ? Text("Offline snapshot") : Text("Fleet snapshot"))
        }
    }
}

struct ProntoMenuBarView: View {
    let triage: ProntoMacTriage
    let notifications: ProntoMacApprovalNotifications
    let windowID: String
    @Environment(\.openWindow) private var openWindow
    @Environment(\.dismiss) private var dismiss

    private var services: ProntoAppServices { triage.services }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header
            Divider()
            approvals
            if !services.hosts.isEmpty {
                Divider()
                hosts
            }
            if let feedback = triage.feedback ?? services.lastRefreshError {
                Text(feedback)
                    .font(.callout)
                    .foregroundStyle(RelayColors.inkSecondary)
            }
            Divider()
            footer
        }
        .padding(16)
        .frame(width: 350)
        .task { await notifications.updateAuthorization() }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                Image("RelayMark").renderingMode(.template).resizable().scaledToFit()
                    .foregroundStyle(Color.accentColor).frame(width: 20, height: 20)
                    .accessibilityHidden(true)
                Text("Pronto").font(.system(.title2, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
                Spacer()
                if !services.hosts.isEmpty {
                    Button("Refresh Hosts", systemImage: "arrow.clockwise") {
                        Task { await services.refreshFleet() }
                    }
                    .labelStyle(.iconOnly)
                    .buttonBorderShape(.circle)
                    .symbolEffect(.rotate, isActive: services.isRefreshing)
                    .disabled(services.isRefreshing)
                    .help("Refresh hosts")
                }
            }
            if let savedAt = services.snapshot?.savedAt, !services.feeds.isEmpty {
                let counts = services.totalCounts
                HStack(spacing: 14) {
                    Label {
                        Text("\(counts.waiting) waiting")
                    } icon: {
                        Image(systemName: RelayLaneKind.waiting.symbol)
                            .foregroundStyle(counts.waiting > 0 ? RelayLaneKind.waiting.tint : .secondary)
                    }
                    Label {
                        Text("\(counts.running) running")
                    } icon: {
                        Image(systemName: RelayLaneKind.running.symbol)
                            .foregroundStyle(counts.running > 0 ? RelayLaneKind.running.tint : .secondary)
                    }
                    Label {
                        Text("\(counts.review) review")
                    } icon: {
                        Image(systemName: RelayLaneKind.review.symbol)
                            .foregroundStyle(counts.review > 0 ? RelayLaneKind.review.tint : .secondary)
                    }
                }
                .font(.subheadline.monospacedDigit())
                .lineLimit(1)
                let age = Text(.currentDate, format: .reference(to: savedAt, maxFieldCount: 1))
                Text("Snapshot saved \(age)").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(services.hasLoadedInitialCache ? "No saved fleet yet" : "Opening fleet…")
                    .font(.subheadline).foregroundStyle(.secondary)
            }
        }
    }

    private var approvals: some View {
        VStack(alignment: .leading, spacing: 7) {
            let requests = triage.requests
            Text("Pending approvals").font(.headline).accessibilityAddTraits(.isHeader)
            if requests.isEmpty {
                Text(services.feeds.isEmpty ? "Sync a host to see its requests." : "No saved requests.")
                    .foregroundStyle(.secondary)
            } else {
                ForEach(requests.prefix(3)) { request in
                    approvalRow(request)
                }
                if requests.count > 3 {
                    Button("Open waiting lane…") { showWindow(route: .lane(.waiting)) }
                        .buttonStyle(.link)
                }
            }
        }
    }

    private func approvalRow(_ request: ProntoMacTriage.Request) -> some View {
        HStack(spacing: 7) {
            VStack(alignment: .leading, spacing: 2) {
                Button { showWindow(route: request.id.route) } label: {
                    Text(request.title).fontWeight(.medium).lineLimit(1)
                }
                .buttonStyle(.link)
                .help("Open permission request")
                if triage.isOffline(request.id.host) {
                    Text("Offline snapshot").font(.caption).foregroundStyle(.secondary)
                } else if request.readOnly {
                    Text("Review in Pronto").font(.caption).foregroundStyle(.secondary)
                } else if request.hasMultipleAnswers || (request.kind == .question && request.binaryMode == nil) {
                    Text(request.hasMultipleAnswers ? "Multiple answers required" : "Answer in Pronto")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
            if !triage.isOffline(request.id.host), !request.readOnly {
                HStack(spacing: 6) {
                    if case .binaryQuestion(_, let positive, let negative) = request.binaryMode {
                        Button(positive) { Task { await triage.respondBinaryFromMenu(request.id, approve: true) } }
                            .buttonStyle(.borderedProminent)
                            .buttonBorderShape(.capsule)
                            .tint(RelayColors.primaryButtonFill)
                        Button(negative, role: .destructive) { Task { await triage.respondBinaryFromMenu(request.id, approve: false) } }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .tint(RelayColors.danger)
                    } else {
                        if request.kind != .question {
                            Button("Allow") { Task { await triage.respondFromMenu(request.id, behavior: .allow) } }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                                .tint(RelayColors.primaryButtonFill)
                        }
                        Button("Deny", role: .destructive) { Task { await triage.respondFromMenu(request.id, behavior: .deny) } }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                            .tint(RelayColors.danger)
                    }
                }
                .disabled(triage.busy.contains(request.id))
            }
        }
        .controlSize(.regular)
    }

    private var hosts: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Hosts").font(.headline).accessibilityAddTraits(.isHeader)
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(services.hosts) { host in
                        hostRow(host)
                    }
                }
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 116)
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func hostRow(_ host: Host) -> some View {
        let state = HostReachabilityPresentation(host: host, reachability: services.reachabilityByHost[host.hostId])
        return HStack {
            Button { showWindow(route: .host(hostId: host.hostId)) } label: {
                Text(host.hostname).lineLimit(1)
            }
            .buttonStyle(.link)
            Spacer(minLength: 4)
            Label(state.badgeText(), systemImage: state.systemImage)
                .font(.caption.weight(.medium))
                .foregroundStyle(state.tint)
                .padding(.horizontal, 7)
                .padding(.vertical, 3)
                .background(state.tint.opacity(0.13), in: .capsule)
                .lineLimit(1)
        }
    }

    private var footer: some View {
        HStack {
            if notifications.permission == .notDetermined || notifications.authorizationFailed {
                Button("Enable Alerts", systemImage: "bell") {
                    Task { await notifications.requestAuthorization() }
                }
                .buttonBorderShape(.capsule)
                .help("Enable local notifications for permission requests")
            } else if notifications.permission == .denied {
                Text("Alerts disabled in System Settings").font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Button("Open Window", systemImage: "macwindow") { showWindow() }
                .buttonBorderShape(.capsule)
        }
    }

    private func showWindow(route: ProntoRoute? = nil) {
        if let route { services.handleOpenURL(route.url) }
        dismiss()
        openWindow(id: windowID)
        NSApp.activate()
    }
}
#endif
