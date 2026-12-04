import SwiftUI

struct ProntoInboxSearchSheet: View {
    @Environment(ProntoAppServices.self) private var services
    @State private var query = ""
    #if os(macOS)
    @FocusState private var searchFocused: Bool
    #endif

    let onSelectTask: (ProntoTaskKey) -> Void

    var body: some View {
        InboxActionSheet(title: "Search", closeTitle: "Done") {
            #if os(macOS)
            VStack(spacing: 0) {
                HStack {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                    TextField("Search Tasks", text: $query, prompt: Text("Title, project, model, or host"))
                        .textFieldStyle(.roundedBorder)
                        .focused($searchFocused)
                        .accessibilityIdentifier("pronto.inbox.searchField")
                }
                .padding([.horizontal, .top])
                resultsList
            }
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
                VStack(alignment: .leading, spacing: 4) {
                    Text(verbatim: result.title)
                        .font(.headline)
                    if let project = result.project, !project.isEmpty {
                        detail(project, symbol: "folder", tint: RelayIdentity.tint(for: project.lowercased()))
                            .accessibilityLabel(Text("Project: \(project)"))
                    }
                    if let model = result.model, !model.isEmpty {
                        detail(model, symbol: "cpu")
                            .accessibilityLabel(Text("Model: \(model)"))
                    }
                    detail(result.host, symbol: "desktopcomputer")
                        .accessibilityLabel(Text("Host: \(result.host)"))
                }
                .foregroundStyle(.primary)
                .padding(.vertical, 4)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityElement(children: .combine)
            .accessibilityHint("Opens the task")
        }
        .listStyle(.inset)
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

    private func detail(_ title: String, symbol: String, tint: Color? = nil) -> some View {
        Label {
            Text(verbatim: title)
        } icon: {
            Image(systemName: symbol)
                .foregroundStyle(tint ?? .secondary)
                .accessibilityHidden(true)
        }
        .font(.subheadline)
        .foregroundStyle(.secondary)
    }
}
