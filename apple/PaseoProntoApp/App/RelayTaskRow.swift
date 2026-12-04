import Foundation
import ProntoModels
import SwiftUI

/// Identity belongs to the project, harness or subagent; the lane uses system status colors.
struct RelayTaskRow: View {
    let task: TaskSummary
    @ScaledMetric(relativeTo: .subheadline) private var pipSize = 24

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(verbatim: task.title.isEmpty ? task.id : task.title)
                .font(.headline)

            ViewThatFits(in: .horizontal) {
                HStack(spacing: 14) { identities }.fixedSize()
                VStack(alignment: .leading, spacing: 4) { identities }
            }
            .fixedSize(horizontal: false, vertical: true)
            .font(.subheadline)

            HStack(spacing: 12) {
                Label {
                    Text(lane.title)
                } icon: {
                    Image(systemName: lane.glyph).foregroundStyle(lane.tint)
                }
                if task.failed || task.status == .failed {
                    Label("Failed", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.red)
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var identities: some View {
        if let name = Self.nonblank(task.projectName) {
            let tint = RelayIdentity.projectColor(task.projectColor, name: name)
            HStack(spacing: 5) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(tint)
                    .overlay { Image(systemName: "folder").foregroundStyle(.secondary) }
                Text(verbatim: name)
            }
            .accessibilityLabel(Text("Project: \(name)"))
        }
        if let name = Self.nonblank(task.provider) {
            let provider = RelayIdentity.provider(name)
            HStack(spacing: 5) {
                if let glyph = provider.glyph {
                    Image(systemName: glyph).foregroundStyle(provider.tint)
                } else {
                    Text(verbatim: String(name.prefix(2)).uppercased())
                        .font(.caption.monospaced().weight(.bold))
                        .foregroundStyle(provider.tint)
                }
                Text(verbatim: name)
            }
            .accessibilityLabel(Text("Harness: \(name)"))
        }
        if task.isSubagentReadOnly || task.parentId != nil {
            HStack(spacing: 4) {
                Image("Pip")
                    .renderingMode(.template)
                    .resizable().scaledToFit()
                    .frame(width: pipSize, height: pipSize)
                    .foregroundStyle(RelayIdentity.tint(for: "\(task.hostId)/\(task.id)"))
                    .accessibilityHidden(true)
                Text(task.isSubagentReadOnly ? "Read-only subagent" : "Subagent")
            }
        }
    }

    private static func nonblank(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private var lane: (title: LocalizedStringKey, glyph: String, tint: Color) {
        switch task.lane {
        case .waiting: ("Waiting", "hourglass", .orange)
        case .running: ("Running", "play.circle", .blue)
        case .review: ("Review", "eye", .green)
        case .done: ("Done", "checkmark.circle", .secondary)
        case .archived: ("Archived", "archivebox", .secondary)
        }
    }
}
