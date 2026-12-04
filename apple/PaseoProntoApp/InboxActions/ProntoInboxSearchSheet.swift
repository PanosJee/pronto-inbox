import SwiftUI

struct ProntoInboxSearchSheet: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme
    @State private var query = ""
    #if os(macOS)
    @FocusState private var searchFocused: Bool
    #endif

    let onSelectTask: (ProntoTaskKey) -> Void

    var body: some View {
        InboxActionSheet(title: "Search", closeTitle: "Done") {
            #if os(macOS)
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(RelayColors.inkSecondary)
                        .accessibilityHidden(true)
                    TextField("Search Tasks", text: $query, prompt: Text("Title, project, model, or host"))
                        .textFieldStyle(.plain)
                        .focused($searchFocused)
                        .accessibilityIdentifier("pronto.inbox.searchField")
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(RelayColors.surfaceSunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(RelayColors.hairline, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .padding([.horizontal, .top])
                resultsList
            }
            .background(RelayColors.canvas)
            .defaultFocus($searchFocused, true)
            #else
            resultsList
                .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Title, project, model, or host")
            #endif
        }
    }

    private var resultsList: some View {
        let results = InboxTaskSearchResult.matching(query, in: services.snapshot)
        return List(results) { result in
            Button {
                onSelectTask(result.id)
            } label: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(verbatim: result.title)
                        .font(.headline)
                        .foregroundStyle(RelayColors.inkPrimary)

                    HStack(spacing: 8) {
                        if let project = result.project, !project.isEmpty {
                            let tint = RelayIdentity.projectColor(nil, name: project, colorScheme: colorScheme)
                            RelayTagChip(title: project, symbol: "folder.fill", tint: tint)
                                .accessibilityLabel(Text("Project: \(project)"))
                        }
                        if let model = result.model, !model.isEmpty {
                            RelayTagChip(title: model, symbol: "cpu", monospaced: true)
                                .accessibilityLabel(Text("Model: \(model)"))
                        }
                        RelayTagChip(title: result.host, symbol: "desktopcomputer")
                            .accessibilityLabel(Text("Host: \(result.host)"))
                    }
                }
                .relayCardSurface(cornerRadius: 12, padding: 12)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14))
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the task")
        }
        .scrollContentBackground(.hidden)
        .background(RelayColors.canvas)
        .listStyle(.plain)
        .overlay {
            if results.isEmpty {
                if query.allSatisfy(\.isWhitespace) {
                    ContentUnavailableView(
                        "No Cached Tasks", systemImage: "tray",
                        description: Text("Tasks appear here after they sync from a host.")
                    )
                } else {
                    ContentUnavailableView.search(text: query)
                }
            }
        }
        .accessibilityIdentifier("pronto.inbox.searchResults")
    }
}
