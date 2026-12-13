import SwiftUI
import JSONRenderCore
import JSONRenderSwiftUI

struct SessionDetailView: View {
    let taskID: String
    let onClose: () -> Void

    @EnvironmentObject private var bridge: PaseoBridgeClient
    @EnvironmentObject private var store: SessionStore

    @State private var promptText = ""
    @State private var showAllTimeline = false
    @State private var showFiles = false
    @State private var renderMode = RenderMode.inspector
    @State private var isSending = false

    enum RenderMode: String, CaseIterable, Identifiable {
        case inspector = "Inspector"
        case jsonRender = "Spec"
        var id: String { rawValue }
    }

    var body: some View {
        VStack(spacing: 0) {
            topBar
            Divider()

            if bridge.isLoadingDetail && bridge.selectedDetail?.id != taskID {
                ProgressView("Loading session…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if renderMode == .jsonRender, let spec = bridge.selectedDetailSpec {
                ScrollView {
                    JSONRenderView(spec: spec, registry: bridge.makeRegistry(store: store))
                        .frame(maxWidth: 860, alignment: .leading)
                        .padding(20)
                        .frame(maxWidth: .infinity)
                }
            } else if let detail = bridge.selectedDetail, detail.id == taskID {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        headerSection(detail)
                        metricsStrip(detail)
                        workspaceSection(detail)
                        if !detail.workSummary.files.isEmpty {
                            filesSection(detail)
                        }
                        timelineSection(detail)
                    }
                    .frame(maxWidth: 860, alignment: .leading)
                    .padding(20)
                    .frame(maxWidth: .infinity)
                }
                Divider()
                composerBar(detail)
            } else if let error = bridge.detailError {
                VStack(spacing: 10) {
                    Image(systemName: "exclamationmark.triangle")
                        .font(.largeTitle)
                        .foregroundStyle(.secondary)
                    Text("Unable to load session").font(.headline)
                    Text(error).font(.caption).foregroundStyle(.secondary)
                    Button("Retry") {
                        Task { await bridge.loadTaskDetail(taskID: taskID) }
                    }
                    .buttonStyle(.borderedProminent)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ProgressView("Loading…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .task(id: taskID) {
            await bridge.loadTaskDetail(taskID: taskID)
        }
    }

    private var topBar: some View {
        HStack(spacing: 10) {
            Button {
                onClose()
            } label: {
                Label("Overview", systemImage: "chevron.left")
                    .font(.callout.weight(.medium))
            }
            .buttonStyle(.borderless)
            .keyboardShortcut(.escape, modifiers: [])

            Spacer()

            if bridge.selectedDetailSpec != nil {
                Picker("View", selection: $renderMode) {
                    ForEach(RenderMode.allCases) { mode in
                        Text(mode.rawValue).tag(mode)
                    }
                }
                .pickerStyle(.segmented)
                .frame(width: 160)
            }

            Button {
                Task { await bridge.loadTaskDetail(taskID: taskID) }
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh session")
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func headerSection(_ detail: BridgeTaskDetail) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 12) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(detail.title)
                        .font(.title2.bold())
                        .textSelection(.enabled)
                    HStack(spacing: 6) {
                        badge(detail.lane.capitalized, color: laneColor(detail.lane))
                        badge(detail.status, color: detail.failed ? .red : .secondary)
                        if let provider = detail.provider, !provider.isEmpty {
                            badge(provider, color: .secondary)
                        }
                        if let model = detail.model, !model.isEmpty {
                            Text(model)
                                .font(.caption.monospaced())
                                .foregroundStyle(.secondary)
                        }
                        if let thinking = detail.thinkingLevel, !thinking.isEmpty {
                            Text("· \(thinking)")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                Spacer()
                HStack(spacing: 6) {
                    if detail.lane == "running" || detail.status == "running" {
                        Button {
                            Task { await bridge.sendTaskAction(taskID: detail.id, type: "stop", store: store) }
                        } label: {
                            Label("Stop", systemImage: "stop.fill")
                        }
                        .buttonStyle(.bordered)
                        .tint(.red)
                    }
                    if detail.lane == "review" {
                        Button {
                            Task { await bridge.sendTaskAction(taskID: detail.id, type: "mark_read", store: store) }
                        } label: {
                            Label("Mark Read", systemImage: "checkmark")
                        }
                        .buttonStyle(.bordered)
                    }
                    Button {
                        Task { await bridge.sendTaskAction(taskID: detail.id, type: "archive", store: store) }
                    } label: {
                        Label("Archive", systemImage: "archivebox")
                    }
                    .buttonStyle(.bordered)
                }
                .controlSize(.small)
            }

            if let err = detail.lastError, !err.isEmpty {
                Label(err, systemImage: "xmark.octagon.fill")
                    .font(.caption)
                    .foregroundStyle(.red)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 8))
            }
        }
    }

    private func metricsStrip(_ detail: BridgeTaskDetail) -> some View {
        HStack(spacing: 10) {
            metricCard(
                label: "Context",
                value: detail.usage.contextRatio.map { "\(Int(($0 * 100).rounded()))%" } ?? "—",
                icon: "gauge.medium"
            )
            metricCard(
                label: "Cost",
                value: detail.usage.totalCostUsd.map { String(format: "$%.2f", $0) } ?? "—",
                icon: "dollarsign.circle"
            )
            metricCard(
                label: "Tools / Steps",
                value: "\(detail.workSummary.toolCallCount) / \(detail.workSummary.stepCount)",
                icon: "wrench.and.screwdriver"
            )
            metricCard(
                label: "Diff",
                value: "+\(detail.workSummary.linesAdded) −\(detail.workSummary.linesRemoved)",
                icon: "doc.text"
            )
        }
    }

    private func metricCard(label: String, value: String, icon: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(label, systemImage: icon)
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.headline.monospacedDigit())
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.035), in: RoundedRectangle(cornerRadius: 10))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .strokeBorder(Color.primary.opacity(0.06))
        )
    }

    private func workspaceSection(_ detail: BridgeTaskDetail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 14) {
                if let project = detail.projectName, !project.isEmpty {
                    Label(project, systemImage: "folder")
                }
                if let workspace = detail.workspaceName, !workspace.isEmpty {
                    Label(workspace, systemImage: "square.stack.3d.up")
                }
                if let branch = detail.properties.branch, !branch.isEmpty {
                    Label(branch + (detail.properties.gitDirty == true ? " *" : ""), systemImage: "arrow.triangle.branch")
                        .font(.caption.monospaced())
                }
                if let prURL = detail.properties.linkedPrUrl, let url = URL(string: prURL) {
                    Link(destination: url) {
                        Label(detail.properties.linkedPrNumber.map { "PR #\($0)" } ?? "Linked PR", systemImage: "link")
                    }
                }
            }
            .font(.caption)
            .foregroundStyle(.secondary)

            if let dir = detail.properties.directory, !dir.isEmpty {
                Text(dir)
                    .font(.caption2.monospaced())
                    .foregroundStyle(.tertiary)
                    .textSelection(.enabled)
            }
        }
    }

    private func filesSection(_ detail: BridgeTaskDetail) -> some View {
        DisclosureGroup(
            "Edited files (\(detail.workSummary.editedFileCount))",
            isExpanded: $showFiles
        ) {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(detail.workSummary.files) { file in
                    HStack {
                        Text(file.path)
                            .font(.caption.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .textSelection(.enabled)
                        Spacer()
                        if file.linesAdded > 0 {
                            Text("+\(file.linesAdded)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.green)
                        }
                        if file.linesRemoved > 0 {
                            Text("−\(file.linesRemoved)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.red)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.top, 6)
        }
        .font(.subheadline.weight(.medium))
        .padding(12)
        .background(Color.primary.opacity(0.03), in: RoundedRectangle(cornerRadius: 10))
    }

    private func timelineSection(_ detail: BridgeTaskDetail) -> some View {
        let filtered = detail.timeline.filter { entry in
            showAllTimeline || entry.kind == "user" || entry.kind == "assistant" || entry.kind == "error"
        }
        let recent = Array(filtered.suffix(30))

        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Conversation (\(filtered.count))")
                    .font(.headline)
                Spacer()
                Toggle("Tool calls", isOn: $showAllTimeline)
                    .toggleStyle(.switch)
                    .controlSize(.mini)
                    .font(.caption)
            }

            if recent.isEmpty {
                Text("No messages yet.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 8)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(recent) { entry in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(entry.kind == "user" ? "You" : (entry.kind == "assistant" ? "Agent" : entry.kind.capitalized))
                                    .font(.caption2.bold())
                                    .foregroundStyle(entryColor(entry.kind))
                                if let title = entry.title, !title.isEmpty {
                                    Text(title)
                                        .font(.caption.bold())
                                        .lineLimit(1)
                                }
                                Spacer()
                                if let at = entry.at {
                                    Text(shortTime(at))
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.tertiary)
                                }
                            }
                            if let text = entry.text, !text.isEmpty {
                                Text(text)
                                    .font(.callout)
                                    .textSelection(.enabled)
                                    .lineLimit(entry.kind == "tool" ? 4 : nil)
                            }
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(entryBackground(entry.kind), in: RoundedRectangle(cornerRadius: 10))
                    }
                }
            }
        }
    }

    private func composerBar(_ detail: BridgeTaskDetail) -> some View {
        HStack(spacing: 8) {
            TextField("Message session…", text: $promptText)
                .textFieldStyle(.roundedBorder)
                .onSubmit { sendPrompt(detail.id) }
                .disabled(isSending)
            Button("Send") {
                sendPrompt(detail.id)
            }
            .buttonStyle(.borderedProminent)
            .disabled(isSending || promptText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
        .frame(maxWidth: 860)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
    }

    private func sendPrompt(_ id: String) {
        let trimmed = promptText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        isSending = true
        promptText = ""
        Task {
            await bridge.sendTaskAction(taskID: id, type: "send_prompt", prompt: trimmed, store: store)
            await bridge.loadTaskDetail(taskID: id)
            isSending = false
        }
    }

    private func badge(_ text: String, color: Color) -> some View {
        Text(text)
            .font(.caption2.bold())
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .background(color.opacity(0.14), in: Capsule())
            .foregroundStyle(color)
    }

    private func laneColor(_ lane: String) -> Color {
        switch lane {
        case "waiting": return .orange
        case "running": return .blue
        case "review": return .purple
        case "done": return .green
        default: return .secondary
        }
    }

    private func entryColor(_ kind: String) -> Color {
        switch kind {
        case "user": return .blue
        case "assistant": return .green
        case "error": return .red
        default: return .secondary
        }
    }

    private func entryBackground(_ kind: String) -> Color {
        switch kind {
        case "user": return .blue.opacity(0.07)
        case "error": return .red.opacity(0.08)
        default: return Color.primary.opacity(0.035)
        }
    }

    private func shortTime(_ iso: String) -> String {
        if let t = iso.split(separator: "T").last {
            return String(t.prefix(8))
        }
        return iso
    }
}
