import Foundation
import ProntoClient
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

struct ProntoNewTaskSheet: View {
    private struct HostRoute: Hashable {
        let id: String
        let url: URL

        var client: ProntoClient { ProntoClient(baseURL: url, hostId: id) }
    }

    private struct CatalogQuery: Hashable {
        let host: HostRoute
        var workspaceId: String? = nil
        let revision: Int
    }

    private struct Catalog<Value> {
        let query: CatalogQuery
        let result: Result<Value, Error>

        func result(for query: CatalogQuery?) -> Result<Value, Error>? {
            self.query == query ? result : nil
        }
    }

    private struct Submission: Equatable {
        let hostId: String
        let workspaceId: String
        let provider: String
        let prompt: String
    }

    private struct Attempt {
        let input: Submission
        let requestId = UUID()
        var error: String?
    }

    private enum StartError: LocalizedError {
        case disconnected, mismatchedHost

        var errorDescription: String? {
            switch self {
            case .disconnected: "This host is disconnected. Your task was not sent."
            case .mismatchedHost: "The bridge returned a different host identity. Your task was not sent."
            }
        }
    }

    @Environment(ProntoAppServices.self) private var services
    private let scopedHostId: String?
    private let onSelectTask: (ProntoTaskKey) -> Void

    @State private var hostId: String?
    @State private var workspaceId: String?
    @State private var modelId: String?
    @State private var prompt = ""
    @State private var attempt: Attempt?
    @State private var isSubmitting = false
    @State private var workspaceRevision = 0
    @State private var modelRevision = 0
    @State private var workspaceCatalog: Catalog<[TaskCreationWorkspace]>?
    @State private var modelCatalog: Catalog<[TaskCreationModel]>?

    init(scopedHostId: String?, onSelectTask: @escaping (ProntoTaskKey) -> Void) {
        self.scopedHostId = scopedHostId
        self.onSelectTask = onSelectTask
    }

    var body: some View {
        let connected = services.hosts.filter { isConnected($0.hostId) }
        let workspaceQuery = self.workspaceQuery
        let modelQuery = self.modelQuery
        InboxActionSheet(title: "New Task", closeTitle: "Cancel", canClose: !isSubmitting) {
            Form {
                Section("Destination") {
                    hostPicker(connected: connected)
                    if hostRoute != nil {
                        workspacePicker(query: workspaceQuery)
                        modelPicker(query: modelQuery)
                    }
                }
                .listRowBackground(RelayColors.surface)
                .disabled(isSubmitting)

                Section("Instructions") {
                    TextField("Task instructions", text: $prompt, prompt: Text("What should the agent do?"), axis: .vertical)
                        .lineLimit(4...10)
                        .accessibilityIdentifier("pronto.inbox.taskInstructions")
                        .disabled(isSubmitting)
                }
                .listRowBackground(RelayColors.surface)

                Section {
                    if let attempt, attempt.input == draftInput, let error = attempt.error {
                        Label(error, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(RelayColors.danger)
                            .accessibilityIdentifier("pronto.inbox.startTaskError")
                    }
                    Button(action: startTask) {
                        HStack(spacing: 8) {
                            if isSubmitting {
                                ProgressView()
                                    .controlSize(.small)
                                    .tint(.white)
                                    .accessibilityHidden(true)
                            }
                            Text(isSubmitting ? "Starting Task…" : "Start Task")
                        }
                        .contentTransition(.opacity)
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(RelayPrimaryButtonStyle(compact: false, fullWidth: true))
                    .disabled(isSubmitting || submission == nil)
                    .accessibilityIdentifier("pronto.inbox.startTask")
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            .scrollContentBackground(.hidden)
            .background(RelayColors.canvas)
            .formStyle(.grouped)
        }
        .onChange(of: connected.map(\.hostId), initial: true) { _, ids in
            guard hostId == nil else { return }
            if let scopedHostId, ids.contains(scopedHostId) {
                hostId = scopedHostId
            } else if ids.count == 1 {
                hostId = ids.first
            }
        }
        .onChange(of: hostId) {
            workspaceId = nil
            modelId = nil
        }
        .onChange(of: workspaceId) { modelId = nil }
        .task(id: workspaceQuery) { await loadWorkspaces(workspaceQuery) }
        .task(id: modelQuery) { await loadModels(modelQuery) }
    }

    @ViewBuilder
    private func hostPicker(connected: [Host]) -> some View {
        Picker("Host", selection: $hostId) {
            if hostId == nil { Text("Choose a Host").tag(nil as String?) }
            if let hostId, !isConnected(hostId) {
                if let host = services.hosts.first(where: { $0.hostId == hostId }) {
                    Text("\(host.hostname) (disconnected)").tag(hostId as String?)
                } else {
                    Text("Host unavailable").tag(hostId as String?)
                }
            }
            ForEach(connected) { host in
                Text(verbatim: host.hostname).tag(host.hostId as String?)
            }
        }
        .pickerStyle(.menu)
        .accessibilityIdentifier("pronto.inbox.taskHost")
        .disabled(connected.isEmpty)

        if connected.isEmpty {
            Label("No connected hosts. Reconnect a host to start a task.", systemImage: "wifi.slash")
                .foregroundStyle(RelayColors.inkSecondary)
        }
    }

    @ViewBuilder
    private func workspacePicker(query: CatalogQuery?) -> some View {
        switch workspaceCatalog?.result(for: query) {
        case .success(let workspaces):
            if workspaces.isEmpty {
                Text("No workspaces on this host.").foregroundStyle(RelayColors.inkSecondary)
            } else {
                Picker("Workspace", selection: $workspaceId) {
                    Text("Choose a Workspace").tag(nil as String?)
                    ForEach(workspaces, id: \.id) { workspace in
                        if let project = workspace.projectName, project != workspace.name {
                            Text("\(workspace.name) — \(project)").tag(workspace.id as String?)
                        } else {
                            Text(verbatim: workspace.name).tag(workspace.id as String?)
                        }
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("pronto.inbox.taskWorkspace")
            }
        case .failure(let error):
            catalogFailure("Couldn’t load workspaces", error: error) { workspaceRevision += 1 }
        case nil:
            ProgressView("Loading workspaces…")
        }
    }

    @ViewBuilder
    private func modelPicker(query: CatalogQuery?) -> some View {
        if let query {
            switch modelCatalog?.result(for: query) {
            case .success(let models):
                if models.isEmpty {
                    Text("No models for this workspace.").foregroundStyle(RelayColors.inkSecondary)
                } else {
                    Picker("Model", selection: $modelId) {
                        Text("Choose a Model").tag(nil as String?)
                        ForEach(models, id: \.id) { model in
                            Text(verbatim: model.label).tag(model.id as String?)
                        }
                    }
                    .pickerStyle(.menu)
                    .accessibilityIdentifier("pronto.inbox.taskModel")
                }
            case .failure(let error):
                catalogFailure("Couldn’t load models", error: error) { modelRevision += 1 }
            case nil:
                ProgressView("Loading models…")
            }
        }
    }

    private func catalogFailure(_ title: LocalizedStringKey, error: Error, retry: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: "exclamationmark.triangle")
                .foregroundStyle(RelayColors.waiting)
            Text(error.localizedDescription).font(.footnote).foregroundStyle(RelayColors.inkSecondary)
            Button("Retry", action: retry)
                .buttonStyle(RelaySecondaryButtonStyle(compact: true))
        }
    }

    private func isConnected(_ id: String) -> Bool {
        services.reachabilityByHost[id]?.status == .connected
    }

    private var hostRoute: HostRoute? {
        guard let hostId, isConnected(hostId),
              let host = services.hosts.first(where: { $0.hostId == hostId }) else { return nil }
        return HostRoute(id: hostId, url: host.baseUrl)
    }

    private var workspaceQuery: CatalogQuery? {
        hostRoute.map { CatalogQuery(host: $0, revision: workspaceRevision) }
    }

    private var modelQuery: CatalogQuery? {
        guard let workspaceQuery, let workspaceId,
              case .success(let workspaces) = workspaceCatalog?.result(for: workspaceQuery),
              workspaces.contains(where: { $0.id == workspaceId }) else { return nil }
        return CatalogQuery(host: workspaceQuery.host, workspaceId: workspaceId, revision: modelRevision)
    }

    private func loadWorkspaces(_ query: CatalogQuery?) async {
        guard let query, query == workspaceQuery, !Task.isCancelled else { return }
        workspaceCatalog = nil
        let result = await loadCatalog(query, field: \.workspaces)
        guard query == workspaceQuery, !Task.isCancelled else { return }
        if case .success(let workspaces) = result, let workspaceId,
           !workspaces.contains(where: { $0.id == workspaceId }) {
            self.workspaceId = nil
        }
        workspaceCatalog = Catalog(query: query, result: result)
    }

    private func loadModels(_ query: CatalogQuery?) async {
        guard let query, query == modelQuery, !Task.isCancelled else { return }
        modelCatalog = nil
        let result = await loadCatalog(query, field: \.models)
        guard query == modelQuery, !Task.isCancelled else { return }
        if case .success(let models) = result, let modelId,
           !models.contains(where: { $0.id == modelId }) {
            self.modelId = nil
        }
        modelCatalog = Catalog(query: query, result: result)
    }

    private func loadCatalog<Value>(_ query: CatalogQuery, field: KeyPath<TaskCreationOptions, Value>) async -> Result<Value, Error> {
        do {
            let options = try await query.host.client.taskCreationOptions(workspaceId: query.workspaceId)
            return .success(options[keyPath: field])
        } catch {
            return .failure(error)
        }
    }

    private var draftInput: Submission? {
        guard let hostId, let workspaceId, let modelId, !prompt.allSatisfy(\.isWhitespace) else { return nil }
        return Submission(hostId: hostId, workspaceId: workspaceId, provider: modelId, prompt: prompt)
    }

    private var submission: Submission? {
        guard let input = draftInput, let modelQuery,
              case .success(let models) = modelCatalog?.result(for: modelQuery),
              models.contains(where: { $0.id == input.provider }) else { return nil }
        return input
    }

    private func startTask() {
        guard !isSubmitting, let input = submission, let host = hostRoute else { return }
        var next = attempt.flatMap { $0.input == input ? $0 : nil } ?? Attempt(input: input)
        next.error = nil
        attempt = next
        isSubmitting = true
        let request = CreateTaskRequest(workspaceId: input.workspaceId, provider: input.provider,
                                        prompt: input.prompt, requestId: next.requestId)
        Task {
            do {
                guard hostRoute == host else { throw StartError.disconnected }
                let client = host.client
                let health = try await client.health()
                guard health.hostId == host.id else { throw StartError.mismatchedHost }
                guard hostRoute == host else { throw StartError.disconnected }
                let result = try await client.createTask(request)
                onSelectTask(ProntoTaskKey(hostId: host.id, taskId: result.taskId))
                await services.refreshFleet(hostId: host.id)
            } catch {
                attempt?.error = error.localizedDescription
                isSubmitting = false
            }
        }
    }
}
