import ProntoModels
import SwiftUI

/// Shared native menu sections for inbox and fleet actions, usable either standalone or inside the detail toolbar menu.
struct ProntoInboxMenuSections: View {
    @Environment(ProntoAppServices.self) private var services

    let scopedHostId: String?
    let onNewTask: () -> Void
    let onSearch: () -> Void
    let onShowHosts: () -> Void

    var body: some View {
        Section {
            Button("New Task", systemImage: "plus", action: onNewTask)
                .keyboardShortcut("n")
                .accessibilityIdentifier("pronto.inbox.newTask")
            Button("Search", systemImage: "magnifyingglass", action: onSearch)
                .keyboardShortcut("f")
                .accessibilityIdentifier("pronto.inbox.search")
        }

        if services.hosts.count > 1 {
            Section {
                hostFilterSubmenu
            }
        }

        Section {
            Button("Hosts & Pairing", systemImage: "desktopcomputer", action: onShowHosts)
                .accessibilityIdentifier("pronto.inbox.hosts")
            Button("Refresh Fleet", systemImage: "arrow.clockwise") {
                Task { await services.refreshFleet(hostId: scopedHostId) }
            }
            .keyboardShortcut("r")
            .disabled(services.isRefreshing)
            .accessibilityIdentifier("pronto.inbox.refresh")
        }
    }

    private var selectedHostName: String? {
        guard let selected = services.selectedHostId else { return nil }
        return services.hosts.first(where: { $0.hostId == selected })?.hostname
    }

    private var hostFilterSubmenu: some View {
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
            Label(selectedHostName ?? "All Hosts", systemImage: "line.3.horizontal.decrease.circle")
        }
        .accessibilityIdentifier("pronto.inbox.hostFilterSubmenu")
    }
}

/// The inbox toolbar's app-wide menu. The shell owns task navigation, sheets, and the Hosts destination.
struct ProntoInboxActions: View {
    private let scopedHostId: String?
    private let onNewTask: () -> Void
    private let onSearch: () -> Void
    private let onShowHosts: () -> Void

    init(
        scopedHostId: String?,
        onNewTask: @escaping () -> Void,
        onSearch: @escaping () -> Void,
        onShowHosts: @escaping () -> Void
    ) {
        self.scopedHostId = scopedHostId
        self.onNewTask = onNewTask
        self.onSearch = onSearch
        self.onShowHosts = onShowHosts
    }

    var body: some View {
        Menu {
            ProntoInboxMenuSections(
                scopedHostId: scopedHostId,
                onNewTask: onNewTask,
                onSearch: onSearch,
                onShowHosts: onShowHosts
            )
        } label: {
            Label("App Actions", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
        }
        .menuOrder(.fixed)
        .accessibilityIdentifier("pronto.inbox.actionsMenu")
    }
}
