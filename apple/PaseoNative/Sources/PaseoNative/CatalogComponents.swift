import SwiftUI
import JSONRenderCore
import JSONRenderSwiftUI

/// The component catalog for this app, registered on top of json-render's
/// built-in components (Text, Stack, Row, Column, Button, Image, List,
/// Input). Every component type a spec may use must be registered here —
/// that constraint is the whole point of json-render: an LLM (or code)
/// generates JSON, never arbitrary UI.
///
/// Note on props: all sample-spec props are strings, read via
/// `context.props.string(_:)` (the documented accessor) and parsed here.
/// That keeps this file correct without assuming numeric/bool accessors
/// that the README does not document.
enum CatalogComponents {
    @MainActor
    static func registry(store: SessionStore) -> RendererRegistry<AnyView> {
        BuiltInComponents.registry(
            extraComponents: [
                "VStack": ComponentDefinition { context in
                    AnyView(
                        VStack(
                            alignment: .leading,
                            spacing: CGFloat(Double(context.props.string("spacing") ?? "") ?? 12)
                        ) {
                            ChildViews(children: context.identifiedChildren)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    )
                },
                "HeadingText": ComponentDefinition { context in
                    AnyView(
                        Text(context.props.string("text") ?? "")
                            .font(context.props.string("level") == "1" ? .title2.bold() : .headline)
                    )
                },
                "StatusBadge": ComponentDefinition { context in
                    AnyView(
                        StatusBadgeView(statusRaw: context.props.string("status") ?? "")
                    )
                },
                "DiffSummary": ComponentDefinition { context in
                    AnyView(
                        HStack(spacing: 10) {
                            Label("\(context.props.string("files") ?? "0") files", systemImage: "doc.on.doc")
                            Text("+\(context.props.string("additions") ?? "0")")
                                .foregroundStyle(.green)
                            Text("−\(context.props.string("deletions") ?? "0")")
                                .foregroundStyle(.red)
                        }
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    )
                },
                "ApprovalPrompt": ComponentDefinition { context in
                    let sessionID = context.props.string("sessionId") ?? ""
                    return AnyView(
                        VStack(alignment: .leading, spacing: 8) {
                            Label("Approval needed", systemImage: "hand.raised.fill")
                                .font(.subheadline.bold())
                                .foregroundStyle(.orange)
                            Text(context.props.string("command") ?? "")
                                .font(.body.monospaced())
                                .textSelection(.enabled)
                            if let reason = context.props.string("reason"), !reason.isEmpty {
                                Text(reason)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            HStack {
                                Button("Approve") { store.approve(sessionID: sessionID) }
                                    .buttonStyle(.borderedProminent)
                                Button("Reject") { store.reject(sessionID: sessionID) }
                                    .buttonStyle(.bordered)
                            }
                        }
                        .padding(10)
                        .background(.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 10))
                    )
                },
                "SessionCard": ComponentDefinition { context in
                    let sessionID = context.props.string("sessionId") ?? ""
                    let status = SessionStatus(rawValue: context.props.string("status") ?? "") ?? .working
                    let progress = Double(context.props.string("progress") ?? "") ?? 0
                    return AnyView(
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Text(context.props.string("title") ?? sessionID)
                                    .font(.headline)
                                Text(context.props.string("agent") ?? "")
                                    .font(.caption.bold())
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(.quaternary, in: Capsule())
                                Spacer()
                                StatusBadgeView(statusRaw: status.rawValue)
                            }
                            if let summary = context.props.string("summary"), !summary.isEmpty {
                                Text(summary)
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                            }
                            if let branch = context.props.string("branch"), !branch.isEmpty {
                                Label(branch, systemImage: "arrow.triangle.branch")
                                    .font(.caption.monospaced())
                                    .foregroundStyle(.secondary)
                            }
                            ProgressView(value: min(max(progress, 0), 1))
                            ChildViews(children: context.identifiedChildren)
                            HStack {
                                if status == .working || status == .needsApproval {
                                    Button("Pause") { store.pause(sessionID: sessionID) }
                                }
                                if status == .paused {
                                    Button("Resume") { store.resume(sessionID: sessionID) }
                                }
                                Button("Steer…") { store.steer(sessionID: sessionID) }
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                        }
                        .padding(14)
                        .background(Color.primary.opacity(0.04), in: RoundedRectangle(cornerRadius: 14))
                        .overlay(
                            RoundedRectangle(cornerRadius: 14)
                                .strokeBorder(.quaternary)
                        )
                    )
                }
            ],
            actions: [
                // Spec elements bind events to these names via
                // "on": { "press": { "action": "steer", "params": {...} } }.
                "approve": { params in
                    Task { @MainActor in
                        store.handleAction("approve", paramsDescription: String(describing: params))
                    }
                },
                "reject": { params in
                    Task { @MainActor in
                        store.handleAction("reject", paramsDescription: String(describing: params))
                    }
                },
                "steer": { params in
                    Task { @MainActor in
                        store.handleAction("steer", paramsDescription: String(describing: params))
                    }
                },
                "pause": { params in
                    Task { @MainActor in
                        store.handleAction("pause", paramsDescription: String(describing: params))
                    }
                },
                "resume": { params in
                    Task { @MainActor in
                        store.handleAction("resume", paramsDescription: String(describing: params))
                    }
                }
            ]
        )
    }
}

/// Coloured status capsule, shared by the spec component and native views.
struct StatusBadgeView: View {
    var statusRaw: String

    private var status: SessionStatus {
        SessionStatus(rawValue: statusRaw) ?? .working
    }

    private var color: Color {
        switch status {
        case .working: return .blue
        case .needsApproval: return .orange
        case .paused: return .gray
        case .done: return .green
        case .failed: return .red
        }
    }

    var body: some View {
        Label(status.label, systemImage: status.symbolName)
            .font(.caption.bold())
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(color.opacity(0.15), in: Capsule())
            .foregroundStyle(color)
    }
}
