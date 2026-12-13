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
        var target: TaskCreationTarget? = nil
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
        let target: TaskCreationTarget
        let isolation: TaskCreationIsolation?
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
    @State private var selectedTarget: TaskCreationTarget?
    @State private var customFolder: TaskCreationFolder?
    @State private var isolation: TaskCreationIsolation = .worktree
    @State private var modelId: String?
    @State private var prompt = ""
    @State private var attempt: Attempt?
    @State private var isSubmitting = false
    @State private var isShowingFolderPicker = false
    @State private var projectRevision = 0
    @State private var modelRevision = 0
    @State private var projectCatalog: Catalog<[TaskCreationProject]>?
    @State private var modelCatalog: Catalog<[TaskCreationModel]>?
    @FocusState private var isInstructionsFocused: Bool

    init(scopedHostId: String?, onSelectTask: @escaping (ProntoTaskKey) -> Void) {
        self.scopedHostId = scopedHostId
        self.onSelectTask = onSelectTask
    }

    var body: some View {
        let connected = services.hosts.filter { isConnected($0.hostId) }
        let projectQuery = self.projectQuery
        let modelQuery = self.modelQuery
        InboxActionSheet(title: "New Task", closeTitle: "Cancel", canClose: !isSubmitting) {
            Form {
                Section("Destination") {
                    hostPicker(connected: connected)
                    if let host = hostRoute {
                        targetPicker(query: projectQuery, host: host)
                        if selectedTargetIsGit && !(modelId?.hasPrefix("tern/") ?? false) {
                            Picker("Workspace", selection: $isolation) {
                                Text("New Worktree").tag(TaskCreationIsolation.worktree)
                                Text("Local Folder").tag(TaskCreationIsolation.local)
                            }
                            .pickerStyle(.menu)
                            .accessibilityIdentifier("pronto.inbox.taskIsolation")
                        }
                        modelPicker(query: modelQuery)
                    }
                }
                .listRowBackground(RelayColors.surface)
                .disabled(isSubmitting)

                Section("Instructions") {
                    TextField("Task instructions", text: $prompt, prompt: Text("What should the agent do?"), axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(.body)
                        .foregroundStyle(RelayColors.inkPrimary)
                        .lineLimit(4...10)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 11)
                        .relayInputSurface(isFocused: isInstructionsFocused, cornerRadius: 12)
                        .focused($isInstructionsFocused)
                        .accessibilityIdentifier("pronto.inbox.taskInstructions")
                        .disabled(isSubmitting)
                        .listRowBackground(Color.clear)
                        .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                }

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
                                    .tint(RelayColors.primaryButtonInk)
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
        .sheet(isPresented: $isShowingFolderPicker) {
            if let host = hostRoute {
                ProntoFolderPickerSheet(
                    client: host.client,
                    initialPath: selectedTargetPath
                ) { folder in
                    customFolder = folder
                    selectedTarget = .folder(path: folder.path)
                    isolation = folder.kind == .git ? .worktree : .local
                }
            }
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
            selectedTarget = nil
            customFolder = nil
            modelId = nil
        }
        .onChange(of: selectedTarget) {
            modelId = nil
            isolation = selectedTargetIsGit ? .worktree : .local
        }
        .task(id: projectQuery) { await loadProjects(projectQuery) }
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
    private func targetPicker(query: CatalogQuery?, host: HostRoute) -> some View {
        switch projectCatalog?.result(for: query) {
        case .success(let projects):
            let duplicateNames = Set(Dictionary(grouping: projects, by: \.name).filter { $0.value.count > 1 }.keys)
            if !projects.isEmpty || customFolder != nil {
                Picker("Project / Folder", selection: $selectedTarget) {
                    Text("Choose a Project or Folder").tag(nil as TaskCreationTarget?)
                    if let customFolder, !projects.contains(where: { $0.path == customFolder.path }) {
                        Text("\(customFolder.name) — \(abbreviatedPath(customFolder.path))")
                            .tag(TaskCreationTarget.folder(path: customFolder.path) as TaskCreationTarget?)
                    }
                    ForEach(projects, id: \.id) { project in
                        if duplicateNames.contains(project.name) {
                            Text("\(project.name) — \(abbreviatedPath(project.path))")
                                .tag(TaskCreationTarget.project(id: project.id) as TaskCreationTarget?)
                        } else {
                            Text(verbatim: project.name)
                                .tag(TaskCreationTarget.project(id: project.id) as TaskCreationTarget?)
                        }
                    }
                }
                .pickerStyle(.menu)
                .accessibilityIdentifier("pronto.inbox.taskProject")
            } else {
                Text("No saved projects on this host.")
                    .foregroundStyle(RelayColors.inkSecondary)
            }

            if let path = selectedTargetPath {
                Text(verbatim: path)
                    .font(.caption)
                    .foregroundStyle(RelayColors.inkSecondary)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Button {
                isShowingFolderPicker = true
            } label: {
                Label("Choose Folder on Host…", systemImage: "folder")
            }
            .accessibilityIdentifier("pronto.inbox.chooseFolder")
        case .failure(let error):
            catalogFailure("Couldn’t load projects", error: error) { projectRevision += 1 }
        case nil:
            ProgressView("Loading projects…")
        }
    }

    @ViewBuilder
    private func modelPicker(query: CatalogQuery?) -> some View {
        if let query {
            switch modelCatalog?.result(for: query) {
            case .success(let models):
                if models.isEmpty {
                    Text("No models for this project or folder.").foregroundStyle(RelayColors.inkSecondary)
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

    private var projectQuery: CatalogQuery? {
        hostRoute.map { CatalogQuery(host: $0, revision: projectRevision) }
    }

    private var modelQuery: CatalogQuery? {
        guard let projectQuery, let selectedTarget,
              case .success(let projects) = projectCatalog?.result(for: projectQuery) else { return nil }
        switch selectedTarget {
        case .project(let id):
            guard projects.contains(where: { $0.id == id }) else { return nil }
        case .folder(let path):
            guard customFolder?.path == path else { return nil }
        }
        return CatalogQuery(host: projectQuery.host, target: selectedTarget, revision: modelRevision)
    }

    private var selectedProject: TaskCreationProject? {
        guard case .project(let id) = selectedTarget,
              let projectQuery,
              case .success(let projects) = projectCatalog?.result(for: projectQuery) else { return nil }
        return projects.first(where: { $0.id == id })
    }

    private var selectedTargetPath: String? {
        switch selectedTarget {
        case .project: selectedProject?.path
        case .folder(let path): customFolder?.path == path ? path : nil
        case nil: nil
        }
    }

    private var selectedTargetIsGit: Bool {
        switch selectedTarget {
        case .project: selectedProject?.kind == .git
        case .folder: customFolder?.kind == .git
        case nil: false
        }
    }

    private func abbreviatedPath(_ path: String) -> String {
        let components = path.split(separator: "/").map(String.init)
        if components.count >= 2 {
            return "…/\(components.suffix(2).joined(separator: "/"))"
        }
        return path
    }

    private func loadProjects(_ query: CatalogQuery?) async {
        guard let query, query == projectQuery, !Task.isCancelled else { return }
        projectCatalog = nil
        let result = await loadOptions(query).map(\.projects)
        guard query == projectQuery, !Task.isCancelled else { return }
        if case .success(let projects) = result,
           case .project(let id) = selectedTarget,
           !projects.contains(where: { $0.id == id }) {
            self.selectedTarget = nil
        }
        projectCatalog = Catalog(query: query, result: result)
    }

    private func loadModels(_ query: CatalogQuery?) async {
        guard let query, query == modelQuery, !Task.isCancelled else { return }
        modelCatalog = nil
        let result = await loadOptions(query)
        guard query == modelQuery, !Task.isCancelled else { return }
        if case .success(let options) = result {
            if let folder = options.folder, case .folder(let path) = selectedTarget, folder.path == path {
                customFolder = folder
                isolation = folder.kind == .git ? .worktree : .local
            }
            if let modelId, !options.models.contains(where: { $0.id == modelId }) {
                self.modelId = nil
            }
        }
        modelCatalog = Catalog(query: query, result: result.map(\.models))
    }

    private func loadOptions(_ query: CatalogQuery) async -> Result<TaskCreationOptions, Error> {
        do {
            return .success(try await query.host.client.taskCreationOptions(target: query.target))
        } catch {
            return .failure(error)
        }
    }

    private var draftInput: Submission? {
        guard let hostId, let selectedTarget, let modelId, !prompt.allSatisfy(\.isWhitespace) else { return nil }
        let effectiveIsolation: TaskCreationIsolation? = modelId.hasPrefix("tern/")
            ? nil
            : (selectedTargetIsGit ? isolation : .local)
        return Submission(
            hostId: hostId,
            target: selectedTarget,
            isolation: effectiveIsolation,
            provider: modelId,
            prompt: prompt
        )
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
        let request: CreateTaskRequest = switch input.target {
        case .project(let id):
            CreateTaskRequest(
                projectId: id,
                isolation: input.isolation,
                provider: input.provider,
                prompt: input.prompt,
                requestId: next.requestId
            )
        case .folder(let path):
            CreateTaskRequest(
                path: path,
                isolation: input.isolation,
                provider: input.provider,
                prompt: input.prompt,
                requestId: next.requestId
            )
        }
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

private struct ProntoFolderPickerSheet: View {
    @Environment(\.dismiss) private var dismiss

    let client: ProntoClient
    let initialPath: String?
    let onSelect: (TaskCreationFolder) -> Void

    @State private var pathInput: String
    @State private var requestedPath: String?
    @State private var revision = 0
    @State private var response: TaskCreationFoldersResponse?
    @State private var loadError: Error?
    @State private var isLoading = false

    init(client: ProntoClient, initialPath: String?, onSelect: @escaping (TaskCreationFolder) -> Void) {
        self.client = client
        self.initialPath = initialPath
        self.onSelect = onSelect
        _pathInput = State(initialValue: initialPath ?? "")
        _requestedPath = State(initialValue: initialPath)
    }

    private struct Query: Hashable {
        let path: String?
        let revision: Int
    }

    var body: some View {
        InboxActionSheet(title: "Choose Folder", closeTitle: "Cancel") {
            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    TextField("~/Sources/project", text: $pathInput)
                        .textFieldStyle(.plain)
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        #endif
                        .font(.subheadline.monospaced())
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .relayInputSurface(isFocused: false, cornerRadius: 10)
                        .onSubmit { navigate(to: pathInput) }
                    Button("Go") { navigate(to: pathInput) }
                        .buttonStyle(RelaySecondaryButtonStyle(compact: true))
                        .disabled(pathInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .background(RelayColors.canvas)

                Divider().overlay(RelayColors.hairline)

                List {
                    if let parentPath = response?.parentPath {
                        Button {
                            navigate(to: parentPath)
                        } label: {
                            Label("Parent Folder", systemImage: "arrow.up.left")
                                .foregroundStyle(RelayColors.inkSecondary)
                        }
                        .listRowBackground(RelayColors.surface)
                    }

                    if isLoading && response == nil {
                        ProgressView("Loading folders…")
                            .listRowBackground(RelayColors.surface)
                    } else if let loadError {
                        VStack(alignment: .leading, spacing: 6) {
                            Label("Couldn’t open folder", systemImage: "exclamationmark.triangle")
                                .foregroundStyle(RelayColors.waiting)
                            Text(loadError.localizedDescription)
                                .font(.footnote)
                                .foregroundStyle(RelayColors.inkSecondary)
                            Button("Retry") { revision += 1 }
                                .buttonStyle(RelaySecondaryButtonStyle(compact: true))
                        }
                        .listRowBackground(RelayColors.surface)
                    } else if let response {
                        if response.folders.isEmpty {
                            Text("No subfolders here.")
                                .foregroundStyle(RelayColors.inkSecondary)
                                .listRowBackground(RelayColors.surface)
                        } else {
                            ForEach(response.folders) { entry in
                                Button {
                                    navigate(to: entry.path)
                                } label: {
                                    HStack(spacing: 10) {
                                        Image(systemName: entry.isGit ? "arrow.triangle.branch" : "folder")
                                            .foregroundStyle(entry.isGit ? RelayColors.review : RelayColors.inkSecondary)
                                        Text(verbatim: entry.name)
                                            .foregroundStyle(RelayColors.inkPrimary)
                                        Spacer()
                                        Image(systemName: "chevron.right")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(RelayColors.inkSecondary)
                                    }
                                }
                                .listRowBackground(RelayColors.surface)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
                .background(RelayColors.canvas)

                if let response {
                    Divider().overlay(RelayColors.hairline)
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 6) {
                            Image(systemName: response.currentIsGit ? "arrow.triangle.branch" : "folder")
                                .font(.caption)
                                .foregroundStyle(RelayColors.inkSecondary)
                            Text(verbatim: response.currentPath)
                                .font(.caption.monospaced())
                                .foregroundStyle(RelayColors.inkSecondary)
                                .lineLimit(1)
                                .truncationMode(.head)
                        }
                        Button {
                            let name = URL(fileURLWithPath: response.currentPath).lastPathComponent
                            onSelect(TaskCreationFolder(
                                name: name.isEmpty ? response.currentPath : name,
                                path: response.currentPath,
                                kind: response.currentIsGit ? .git : .directory
                            ))
                            dismiss()
                        } label: {
                            let name = URL(fileURLWithPath: response.currentPath).lastPathComponent
                            Text("Select “\(name.isEmpty ? response.currentPath : name)”")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(RelayPrimaryButtonStyle(compact: false, fullWidth: true))
                        .accessibilityIdentifier("pronto.inbox.selectCurrentFolder")
                    }
                    .padding(16)
                    .background(RelayColors.canvas)
                }
            }
        }
        .task(id: Query(path: requestedPath, revision: revision)) {
            await load(path: requestedPath)
        }
    }

    private func navigate(to rawPath: String) {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        requestedPath = trimmed
        revision += 1
    }

    private func load(path: String?) async {
        isLoading = true
        loadError = nil
        do {
            let result = try await client.taskCreationFolders(path: path)
            guard !Task.isCancelled else { return }
            response = result
            pathInput = result.currentPath
            isLoading = false
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error
            isLoading = false
        }
    }
}
