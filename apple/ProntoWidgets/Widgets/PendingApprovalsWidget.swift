import AppIntents
import ProntoIntents
import ProntoModels
import SwiftUI
import WidgetKit

struct PendingApprovalsWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.pronto.client.widget.pending-approvals", provider: ProntoWidgetProvider(includesApprovals: true)) { entry in
            PendingApprovalsView(entry: entry)
                .containerBackground(Color("Canvas"), for: .widget)
        }
        .configurationDisplayName("Pending Approvals")
        .description("Review permission requests and securely approve or deny them.")
        .supportedFamilies([.systemMedium, .systemLarge])
    }
}

private struct PendingApprovalsView: View {
    let entry: ProntoFleetStatusEntry
    @Environment(\.widgetFamily) private var family

    private var maximumRows: Int { family == .systemLarge ? 3 : 1 }

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                ProntoWidgetMasthead(title: "Pending Approvals")
                Spacer(minLength: 4)
                if entry.availability == .ready, entry.approvalCount > 0 {
                    Text("^[\(entry.approvalCount) request](inflect: true)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(RelayColors.inkSecondary)
                        .lineLimit(1)
                        .privacySensitive()
                }
            }
            if entry.availability != .ready {
                Spacer(minLength: 0)
                ProntoWidgetUnavailable(entry: entry)
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                if entry.approvals.isEmpty {
                    Text("No saved requests")
                        .font(.system(.title3, design: .serif, weight: .semibold))
                        .foregroundStyle(RelayColors.inkPrimary)
                        .privacySensitive()
                } else {
                    VStack(spacing: 4) {
                        ForEach(entry.approvals.prefix(maximumRows)) { request in
                            ApprovalRow(request: request, isPreview: entry.isPreview, noteLineLimit: family == .systemMedium ? 2 : 1)
                                .privacySensitive()
                        }
                    }
                    .invalidatableContent()
                }
                Spacer(minLength: 0)
                Divider()
                    .overlay(RelayColors.hairline)
                HStack(spacing: 4) {
                    if entry.connection != nil || entry.isPreview {
                        Label(entry.statusTitle, systemImage: entry.statusSymbol)
                        Text("·")
                    }
                    entry.timestamp
                }
                .font(.caption2)
                .foregroundStyle(RelayColors.inkSecondary)
                .lineLimit(1)
            }
        }
        .minimumScaleFactor(0.85)
        .widgetURL(entry.isPreview ? nil : URL(string: entry.availability == .ready ? "pronto://lane/waiting" : "pronto://home"))
    }
}

private struct ApprovalRow: View {
    let request: ProntoFleetStatusEntry.Approval
    let isPreview: Bool
    let noteLineLimit: Int

    private var kindSymbol: String {
        if request.offline { return "icloud.slash" }
        if request.failed { return "exclamationmark.triangle" }
        switch request.kind {
        case .command: return "terminal"
        case .diff: return "doc.badge.gearshape"
        case .question: return "questionmark.circle"
        case .other: return "hand.raised"
        }
    }

    private var fallbackNote: String {
        switch request.kind {
        case .command: "Command approval"
        case .diff: "Workspace edit"
        case .question: "Answer in Pronto"
        case .other: "Permission request"
        }
    }

    private var statusPrefix: String? {
        if request.offline { return "Offline" }
        if request.failed { return "Not confirmed" }
        if request.readOnly { return "Read-only" }
        return nil
    }

    private var noteText: String {
        let detail = request.note ?? fallbackNote
        if let statusPrefix {
            return "\(statusPrefix) · \(detail)"
        }
        return detail
    }

    private var noteTint: Color {
        if request.failed { return RelayColors.danger }
        if request.offline { return RelayColors.waiting }
        return RelayColors.inkSecondary
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 3) {
                if isPreview {
                    titleView
                    noteView
                } else {
                    Link(destination: request.taskURL) {
                        titleView
                    }
                    .accessibilityHint("Opens the task in Pronto")
                    Link(destination: request.permissionURL) {
                        noteView
                    }
                    .accessibilityHint("Opens the permission request in Pronto")
                }
            }
            Spacer(minLength: 4)
            if !request.offline, !request.readOnly {
                if request.kind == .question {
                    optionsPill
                } else {
                    decision(
                        "Approve",
                        icon: "checkmark",
                        prominent: true,
                        tint: RelayColors.prominentActionFill,
                        intent: ApprovePermissionIntent(
                            hostId: request.id.host, taskId: request.id.task, permissionId: request.id.permission
                        )
                    )
                    decision(
                        "Deny",
                        icon: "xmark",
                        prominent: false,
                        tint: RelayColors.danger,
                        intent: DenyPermissionIntent(
                            hostId: request.id.host, taskId: request.id.task, permissionId: request.id.permission
                        )
                    )
                }
            } else if !isPreview {
                Link(destination: request.permissionURL) {
                    Image(systemName: "arrow.up.right").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Open permission request")
            }
        }
        .frame(minHeight: 56)
    }

    private var titleView: some View {
        Text(request.title)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(RelayColors.inkPrimary)
            .lineLimit(1)
    }

    private var noteView: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: kindSymbol)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(request.failed ? RelayColors.danger : RelayColors.waiting)
                .accessibilityHidden(true)
            Text(verbatim: noteText)
                .font(request.isCommandNote ? .caption.monospaced() : .caption)
                .foregroundStyle(noteTint)
                .lineLimit(noteLineLimit)
                .multilineTextAlignment(.leading)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    @ViewBuilder
    private var optionsPill: some View {
        let label = HStack(spacing: 5) {
            Text("Options")
            Image(systemName: "chevron.right")
                .font(.caption.weight(.bold))
                .accessibilityHidden(true)
        }
        .font(.footnote.weight(.semibold))
        .foregroundStyle(RelayColors.primaryButtonInk)
        .padding(.horizontal, 14)
        .frame(minWidth: 96, minHeight: 44)
        .background(RelayColors.primaryButtonFill, in: Capsule())

        if isPreview {
            label
                .accessibilityLabel("Choose options")
        } else {
            Link(destination: request.permissionURL) {
                label
            }
            .accessibilityLabel("Choose options")
            .accessibilityHint("Opens Pronto to select an answer for \(request.title)")
        }
    }

    @ViewBuilder
    private func decision(
        _ title: LocalizedStringKey,
        icon: String,
        prominent: Bool,
        tint: Color,
        intent: some AppIntent
    ) -> some View {
        Group {
            if isPreview {
                Image(systemName: icon)
                    .foregroundStyle(prominent ? Color.white : tint)
                    .frame(width: 44, height: 44)
                    .background(prominent ? tint : tint.opacity(0.14), in: .circle)
                    .accessibilityLabel(Text(title))
            } else if prominent {
                Button(intent: intent) {
                    Image(systemName: icon)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonBorderShape(.circle)
                .buttonStyle(.borderedProminent)
                .tint(tint)
                .accessibilityLabel(Text(title))
                .accessibilityHint(Text(request.title))
            } else {
                Button(intent: intent) {
                    Image(systemName: icon)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonBorderShape(.circle)
                .buttonStyle(.bordered)
                .tint(tint)
                .accessibilityLabel(Text(title))
                .accessibilityHint(Text(request.title))
            }
        }
        .font(.subheadline.weight(.semibold))
    }
}
