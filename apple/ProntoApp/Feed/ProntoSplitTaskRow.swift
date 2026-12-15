import ProntoModels
import ProntoState
import SwiftUI

/// Compact desktop/iPad/Unfolded-Duo task list row showing only essential session scan info
/// (status dot, title, time, branch · project, model, and +/- line counts), leaving all
/// rich details, screenshots, diffs, and approval controls for the right detail column.
struct ProntoSplitTaskRow: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.colorScheme) private var colorScheme
    @State private var isHovered = false

    let item: ProntoFeedItem
    let showsHostName: Bool
    let isSelected: Bool

    private var task: TaskSummary { item.task }

    private var statusColor: Color {
        if item.isFailed {
            RelayColors.danger
        } else if item.pendingPermission != nil || task.lane == .waiting {
            RelayColors.waiting
        } else if task.lane == .running || task.unread {
            Color.accentColor
        } else {
            RelayColors.inkSecondary.opacity(0.38)
        }
    }

    private var contextLine: String? {
        var parts: [String] = []
        if let branch = cleaned(task.workspaceName) {
            parts.append(branch)
        }
        if let project = cleaned(task.projectName) {
            parts.append(project)
        }
        if showsHostName {
            parts.append(item.hostName)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private var modelText: String? {
        cleaned(task.model) ?? cleaned(task.provider)
    }

    private var providerGlyph: String? {
        cleaned(task.provider).flatMap { RelayIdentity.provider($0).glyph }
    }

    private var providerTint: Color {
        cleaned(task.provider).map { RelayIdentity.provider($0).tint } ?? RelayColors.inkSecondary
    }

    private var timestampDate: Date? {
        switch task.lane {
        case .waiting:
            task.waitingSince ?? item.pendingPermission?.requestedAt
        case .running:
            task.turnStartedAt
        case .review, .done, .archived:
            task.turnEndedAt ?? task.turnStartedAt
        }
    }

    private var hasLineStats: Bool {
        (task.linesAdded ?? 0) > 0 || (task.linesRemoved ?? 0) > 0
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 8, height: 8)
                    .alignmentGuide(.firstTextBaseline) { $0[VerticalAlignment.center] + 1 }
                    .accessibilityHidden(true)

                Text(task.title)
                    .font(.subheadline.weight(task.unread || isSelected ? .semibold : .medium))
                    .foregroundStyle(RelayColors.inkPrimary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)

                Spacer(minLength: 6)

                if let date = timestampDate {
                    TimelineView(.periodic(from: .now, by: 30)) { context in
                        Text(HostReachabilityPresentation.compactRelative(from: date, to: context.date))
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(RelayColors.inkSecondary)
                            .lineLimit(1)
                    }
                }
            }

            if let contextLine {
                HStack(spacing: 4) {
                    if cleaned(task.workspaceName) != nil {
                        Image(systemName: "arrow.triangle.branch")
                            .font(.caption2)
                            .foregroundStyle(RelayColors.inkSecondary)
                            .accessibilityHidden(true)
                    }
                    Text(contextLine)
                        .font(.caption)
                        .foregroundStyle(RelayColors.inkSecondary)
                        .lineLimit(1)
                }
                .padding(.leading, 16)
            }

            HStack(spacing: 8) {
                if let modelText {
                    HStack(spacing: 4) {
                        if let glyph = providerGlyph {
                            Image(systemName: glyph)
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(providerTint)
                                .accessibilityHidden(true)
                        }
                        Text(modelText)
                            .font(.caption.monospaced())
                            .foregroundStyle(RelayColors.inkSecondary)
                            .lineLimit(1)
                    }
                }

                if hasLineStats {
                    HStack(spacing: 4) {
                        if let added = task.linesAdded, added > 0 {
                            Text("+\(added)")
                                .foregroundStyle(RelayColors.review)
                        }
                        if let removed = task.linesRemoved, removed > 0 {
                            Text("-\(removed)")
                                .foregroundStyle(RelayColors.danger)
                        }
                    }
                    .font(.caption.monospacedDigit().weight(.medium))
                }

                Spacer(minLength: 4)

                if item.isFailed {
                    Text("Failed")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RelayColors.danger)
                } else if item.pendingPermission != nil {
                    Text("Needs input")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(RelayColors.waiting)
                } else if services.areAllHostsOffline, item.isHostOffline {
                    Image(systemName: item.reachability.systemImage)
                        .font(.caption2)
                        .foregroundStyle(item.reachability.tint)
                }
            }
            .padding(.leading, 16)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            shape
                .fill(rowFill)
                .overlay {
                    if isSelected {
                        shape
                            .strokeBorder(
                                Color.accentColor.opacity(colorScheme == .dark ? 0.50 : 0.35),
                                lineWidth: 1
                            )
                    }
                }
        }
        .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .onHover { hovering in
            isHovered = hovering
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("pronto.feed.taskRow.\(item.key.hostId).\(item.key.taskId)")
    }

    private var rowFill: Color {
        if isSelected {
            return RelayColors.surface
        }
        if isHovered {
            return RelayColors.surface.opacity(colorScheme == .dark ? 0.45 : 0.60)
        }
        return Color.clear
    }

    private func cleaned(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }
}
