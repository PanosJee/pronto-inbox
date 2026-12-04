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
                        .foregroundStyle(.secondary)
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
                        .privacySensitive()
                } else {
                    VStack(spacing: 4) {
                        ForEach(entry.approvals.prefix(maximumRows)) { request in
                            ApprovalRow(request: request, isPreview: entry.isPreview)
                                .privacySensitive()
                        }
                    }
                    .invalidatableContent()
                }
                Spacer(minLength: 0)
                Divider()
                HStack(spacing: 4) {
                    if entry.connection != nil || entry.isPreview {
                        Label(entry.statusTitle, systemImage: entry.statusSymbol)
                        Text("·")
                    }
                    entry.timestamp
                }
                .font(.caption2)
                .foregroundStyle(.secondary)
            }
        }
        .lineLimit(1)
        .minimumScaleFactor(0.8)
        .widgetURL(entry.isPreview ? nil : URL(string: entry.availability == .ready ? "pronto://lane/waiting" : "pronto://home"))
    }
}

private struct ApprovalRow: View {
    let request: ProntoFleetStatusEntry.Approval
    let isPreview: Bool

    private var subtitle: LocalizedStringKey {
        if request.offline { return "Offline · open to review" }
        if request.failed { return "Action not confirmed" }
        if request.readOnly { return "Review in Pronto" }
        switch request.kind {
        case .command: return "Command approval"
        case .diff: return "Workspace edit"
        case .question: return "Answer in Pronto"
        case .other: return "Permission request"
        }
    }

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 2) {
                if isPreview {
                    Text(request.title).font(.subheadline.weight(.semibold))
                    Text(subtitle).font(.caption).foregroundStyle(.secondary)
                } else {
                    Link(destination: request.taskURL) {
                        Text(request.title).font(.subheadline.weight(.semibold))
                    }
                    .accessibilityHint("Opens the task in Pronto")
                    Link(destination: request.permissionURL) {
                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                    }
                    .accessibilityHint("Opens the permission request in Pronto")
                }
            }
            Spacer(minLength: 0)
            if !request.offline, !request.readOnly {
                if request.kind != .question {
                    decision("Approve", icon: "checkmark", intent: ApprovePermissionIntent(
                        hostId: request.id.host, taskId: request.id.task, permissionId: request.id.permission))
                }
                decision("Deny", icon: "xmark", intent: DenyPermissionIntent(
                    hostId: request.id.host, taskId: request.id.task, permissionId: request.id.permission))
            } else if !isPreview {
                Link(destination: request.permissionURL) {
                    Image(systemName: "arrow.up.right").frame(minWidth: 44, minHeight: 44)
                }
                .accessibilityLabel("Open permission request")
            }
        }
        .frame(minHeight: 56)
    }

    private func decision(_ title: LocalizedStringKey, icon: String, intent: some AppIntent) -> some View {
        Group {
            if isPreview {
                Image(systemName: icon)
                    .frame(width: 44, height: 44)
                    .background(.quaternary, in: .circle)
                    .accessibilityLabel(Text(title))
            } else {
                Button(intent: intent) {
                    Image(systemName: icon)
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonBorderShape(.circle)
                .buttonStyle(.bordered)
                .accessibilityLabel(Text(title))
                .accessibilityHint(Text(request.title))
            }
        }
        .font(.subheadline.weight(.semibold))
    }
}

#if DEBUG
#Preview("Pending approvals", as: .systemMedium) {
    PendingApprovalsWidget()
} timeline: {
    ProntoFleetStatusEntry.preview(approvals: true)
    ProntoFleetStatusEntry.preview(approvals: true, offline: true)
}

#Preview("Approval queue", as: .systemLarge) {
    PendingApprovalsWidget()
} timeline: {
    ProntoFleetStatusEntry.preview(approvals: true)
    ProntoFleetStatusEntry.unavailable(.sharedStorageUnavailable)
}
#endif
