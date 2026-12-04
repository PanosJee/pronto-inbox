import SwiftUI

/// The inbox toolbar's app-wide menu. The shell owns task navigation and the Hosts destination.
struct ProntoInboxActions: View {
    enum Sheet: String, Identifiable {
        case newTask, search
        var id: Self { self }
    }

    private let scopedHostId: String?
    private let onSelectTask: (ProntoTaskKey) -> Void
    private let onShowHosts: () -> Void

    @State private var sheet: Sheet?
    @State private var pendingTask: ProntoTaskKey?

    init(scopedHostId: String?, onSelectTask: @escaping (ProntoTaskKey) -> Void, onShowHosts: @escaping () -> Void) {
        self.scopedHostId = scopedHostId
        self.onSelectTask = onSelectTask
        self.onShowHosts = onShowHosts
    }

    var body: some View {
        Menu {
            Button("New Task", systemImage: "square.and.pencil") { sheet = .newTask }
                .keyboardShortcut("n")
                .accessibilityIdentifier("pronto.inbox.newTask")
            Button("Search", systemImage: "magnifyingglass") { sheet = .search }
                .keyboardShortcut("f")
                .accessibilityIdentifier("pronto.inbox.search")
            Button("Hosts", systemImage: "desktopcomputer", action: onShowHosts)
                .accessibilityIdentifier("pronto.inbox.hosts")
        } label: {
            Label("App Actions", systemImage: "ellipsis")
                .labelStyle(.iconOnly)
        }
        .menuOrder(.fixed)
        .accessibilityIdentifier("pronto.inbox.actionsMenu")
        .sheet(item: $sheet, onDismiss: openPendingTask) { action in
            switch action {
            case .newTask:
                ProntoNewTaskSheet(scopedHostId: scopedHostId, onSelectTask: finishWithTask)
            case .search:
                ProntoInboxSearchSheet(onSelectTask: finishWithTask)
            }
        }
    }

    private func finishWithTask(_ key: ProntoTaskKey) {
        pendingTask = key
        sheet = nil
    }

    private func openPendingTask() {
        guard let key = pendingTask else { return }
        pendingTask = nil
        onSelectTask(key)
    }
}
