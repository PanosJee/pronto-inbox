import Foundation
import ProntoModels
import SwiftUI

/// Identity belongs to the project, harness or subagent; status uses unified Relay lane tokens.
struct RelayTaskRow: View {
    let task: TaskSummary
    var isUnread = false
    var showsLaneBadge = true

    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .caption) private var pipSize: CGFloat = 16

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                if isUnread {
                    Circle()
                        .fill(Color.accentColor)
                        .frame(width: 7, height: 7)
                        .alignmentGuide(.firstTextBaseline) { $0.height * 0.65 }
                        .accessibilityLabel("Unread")
                }

                Text(verbatim: task.title.isEmpty ? task.id : task.title)
                    .font(.headline)
                    .foregroundStyle(RelayColors.inkPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if hasAnyIdentity {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 12) { identities }.fixedSize()
                    VStack(alignment: .leading, spacing: 4) { identities }
                }
                .fixedSize(horizontal: false, vertical: true)
                .font(.footnote.weight(.medium))
                .foregroundStyle(RelayColors.inkSecondary)
            }

            if showsLaneBadge {
                HStack(spacing: 10) {
                    HStack(spacing: 5) {
                        Image(systemName: lane.symbol)
                            .foregroundStyle(lane.tint)
                            .accessibilityHidden(true)
                        Text(laneTitle)
                    }

                    if task.failed || task.status == .failed {
                        HStack(spacing: 4) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .accessibilityHidden(true)
                            Text("Failed")
                        }
                        .foregroundStyle(RelayColors.danger)
                    }
                }
                .font(.caption.weight(.medium))
                .foregroundStyle(RelayColors.inkSecondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var hasAnyIdentity: Bool {
        Self.nonblank(task.projectName) != nil
            || Self.nonblank(task.provider) != nil
            || task.isSubagentReadOnly
            || task.parentId != nil
    }

    @ViewBuilder private var identities: some View {
        if let name = Self.nonblank(task.projectName) {
            let tint = RelayIdentity.projectColor(task.projectColor, name: name, colorScheme: colorScheme)
            HStack(spacing: 5) {
                Image(systemName: "folder.fill")
                    .foregroundStyle(tint)
                Text(verbatim: name)
                    .foregroundStyle(RelayColors.inkPrimary)
            }
            .accessibilityLabel(Text("Project: \(name)"))
        }
        if let name = Self.nonblank(task.provider) {
            let provider = RelayIdentity.provider(name)
            HStack(spacing: 5) {
                if let glyph = provider.glyph {
                    Image(systemName: glyph)
                        .foregroundStyle(provider.tint)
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
                    .resizable()
                    .scaledToFit()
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

    private var lane: RelayLaneKind {
        switch task.lane {
        case .waiting: .waiting
        case .running: .running
        case .review: .review
        case .done: .done
        case .archived: .archived
        }
    }

    private var laneTitle: LocalizedStringKey {
        switch task.lane {
        case .waiting: "Waiting"
        case .running: "Running"
        case .review: "Review"
        case .done: "Done"
        case .archived: "Archived"
        }
    }
}
