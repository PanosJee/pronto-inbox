import SwiftUI
import JSONRenderCore
import JSONRenderSwiftUI

struct ContentView: View {
    @EnvironmentObject private var store: SessionStore
    @EnvironmentObject private var bridge: PaseoBridgeClient
    @AppStorage("bridgeURL") private var bridgeURL = "http://127.0.0.1:6789"

    @State private var filter = SessionFilter()

    private var visibleSessions: [AgentSession] {
        if bridge.isUsingLiveData {
            return bridge.filteredSessions(for: filter)
        }
        return store.sessions.filter { filter.matches(session: $0) }
    }

    private var groupedSidebarSections: [(title: String, color: Color, sessions: [AgentSession])] {
        let waiting = visibleSessions.filter { $0.status == .needsApproval }
        let working = visibleSessions.filter { $0.status == .working }
        let review = visibleSessions.filter { $0.status == .paused || $0.status == .failed }
        let done = visibleSessions.filter { $0.status == .done }

        return [
            ("Waiting", .orange, waiting),
            ("Running", .blue, working),
            ("Review", .purple, review),
            ("Done", .green, done),
        ].filter { !$0.sessions.isEmpty }
    }

    var body: some View {
        NavigationSplitView {
            sidebar
        } detail: {
            if let selectedID = store.selectedSessionID {
                SessionDetailView(taskID: selectedID) {
                    store.selectedSessionID = nil
                }
            } else {
                VStack(spacing: 0) {
                    filterBar
                    Divider()
                    dashboardPane
                }
            }
        }
        .searchable(text: $filter.query, placement: .toolbar, prompt: "Search sessions…")
        .task {
            bridge.connect(baseURLString: bridgeURL, store: store)
        }
        .toolbar {
            ToolbarItem(placement: .automatic) {
                if store.approvalCount > 0 {
                    Button {
                        store.selectedSessionID = nil
                        filter.lane = .waiting
                    } label: {
                        Label("\(store.approvalCount) waiting", systemImage: "hand.raised.fill")
                            .foregroundStyle(.orange)
                    }
                    .help("Show sessions waiting for approval")
                }
            }
            ToolbarItem(placement: .automatic) {
                Button {
                    bridge.connect(baseURLString: bridgeURL, store: store)
                } label: {
                    HStack(spacing: 5) {
                        Circle()
                            .fill(bridge.state == .live ? .green : (bridge.state == .failed ? .red : .orange))
                            .frame(width: 7, height: 7)
                        Text(bridge.state == .live ? "Live" : bridge.state.rawValue)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.borderless)
                .help("\(bridgeURL) — click to reconnect (⌘, for debug logs)")
            }
        }
    }

    // MARK: - Sidebar

    private var sidebar: some View {
        List(selection: $store.selectedSessionID) {
            Section {
                Button {
                    store.selectedSessionID = nil
                } label: {
                    HStack {
                        Label("Overview", systemImage: "square.grid.2x2")
                            .font(.body.weight(store.selectedSessionID == nil ? .semibold : .regular))
                        Spacer()
                        Text("\(visibleSessions.count)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
                .listRowBackground(
                    store.selectedSessionID == nil
                        ? Color.accentColor.opacity(0.14)
                        : Color.clear
                )
            }

            if groupedSidebarSections.isEmpty {
                Section(filter.lane.rawValue) {
                    Text("No matching sessions")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(groupedSidebarSections, id: \.title) { group in
                    Section {
                        ForEach(group.sessions) { session in
                            HStack(spacing: 8) {
                                Image(systemName: session.status.symbolName)
                                    .font(.callout)
                                    .foregroundStyle(group.color)
                                    .frame(width: 16)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(session.title)
                                        .font(.body)
                                        .lineLimit(1)
                                    Text([session.worktree, session.agent].filter { !$0.isEmpty }.joined(separator: " · "))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                            }
                            .padding(.vertical, 2)
                            .tag(session.id)
                        }
                    } header: {
                        HStack {
                            Text(group.title)
                            Spacer()
                            Text("\(group.sessions.count)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.tertiary)
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("Paseo")
        .frame(minWidth: 250)
    }

    // MARK: - Compact filter bar

    private var filterBar: some View {
        HStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    ForEach(LaneFilter.allCases) { lane in
                        let count = bridge.isUsingLiveData
                            ? bridge.count(for: lane, project: filter.project, provider: filter.provider, query: filter.query)
                            : store.sessions.filter {
                                SessionFilter(lane: lane, project: filter.project, provider: filter.provider, query: filter.query).matches(session: $0)
                            }.count
                        let isSelected = filter.lane == lane
                        Button {
                            filter.lane = lane
                        } label: {
                            HStack(spacing: 4) {
                                Text(lane.rawValue)
                                Text("\(count)")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(isSelected ? .white.opacity(0.85) : .secondary)
                            }
                            .font(.caption.weight(isSelected ? .semibold : .regular))
                            .padding(.horizontal, 10)
                            .padding(.vertical, 4)
                            .background(
                                isSelected ? Color.accentColor : Color.primary.opacity(0.06),
                                in: Capsule()
                            )
                            .foregroundStyle(isSelected ? .white : .primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            Spacer(minLength: 8)

            if !bridge.availableProjects.isEmpty {
                Menu {
                    Button("All projects") { filter.project = nil }
                    Divider()
                    ForEach(bridge.availableProjects, id: \.self) { project in
                        Button {
                            filter.project = project
                        } label: {
                            if filter.project == project {
                                Label(project, systemImage: "checkmark")
                            } else {
                                Text(project)
                            }
                        }
                    }
                } label: {
                    Label(filter.project ?? "Project", systemImage: "folder")
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            filter.project != nil ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if !bridge.availableProviders.isEmpty {
                Menu {
                    Button("All providers") { filter.provider = nil }
                    Divider()
                    ForEach(bridge.availableProviders, id: \.self) { provider in
                        Button {
                            filter.provider = provider
                        } label: {
                            if filter.provider == provider {
                                Label(provider, systemImage: "checkmark")
                            } else {
                                Text(provider)
                            }
                        }
                    }
                } label: {
                    Label(filter.provider ?? "Provider", systemImage: "cpu")
                        .font(.caption)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background(
                            filter.provider != nil ? Color.accentColor.opacity(0.14) : Color.primary.opacity(0.05),
                            in: RoundedRectangle(cornerRadius: 6)
                        )
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
            }

            if filter.hasActiveSecondaryFilters || filter.lane != .active {
                Button("Reset") {
                    filter = SessionFilter()
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    // MARK: - Overview (filtered live json-render surface)

    private var dashboardPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if let renderedSpec = bridge.spec(for: filter) {
                    JSONRenderView(
                        spec: renderedSpec,
                        registry: bridge.makeRegistry(store: store)
                    )
                } else if let error = bridge.lastError {
                    VStack(spacing: 12) {
                        Image(systemName: "wifi.exclamationmark")
                            .font(.largeTitle)
                            .foregroundStyle(.secondary)
                        Text("Could not connect to bridge").font(.headline)
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Button("Retry") {
                            bridge.connect(baseURLString: bridgeURL, store: store)
                        }
                        .buttonStyle(.borderedProminent)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 64)
                } else {
                    ProgressView("Connecting…")
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 64)
                }
            }
            .frame(maxWidth: 860, alignment: .leading)
            .padding(20)
            .frame(maxWidth: .infinity)
        }
    }
}
