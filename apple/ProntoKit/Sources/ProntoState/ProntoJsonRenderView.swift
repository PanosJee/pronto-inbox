#if canImport(SwiftUI)
import Foundation
import JSONRenderCatalog
import JSONRenderCore
import JSONRenderSwiftUI
import SwiftUI

/// Live SwiftUI surface backed by a host's Tailscale `json-render` endpoints
/// (`/v1/ui/spec`, `/v1/ui/stream?format=jsonl`, and `/v1/ui/action`).
public struct ProntoJsonRenderSurfaceView: View {
    private let baseURL: URL
    private let hostTitle: String
    private let readOnly: Bool

    @State private var spec: Spec?
    @State private var isStreaming = true
    @State private var statusText = "Connecting…"
    @State private var errorMessage: String?
    @State private var envFilter = "all"
    @State private var projectFilter = ""
    @State private var availableProjects: [String] = []
    @State private var inspectedTaskId: String?
    @State private var detailSpec: Spec?

    public init(baseURL: URL, hostTitle: String, readOnly: Bool = false) {
        self.baseURL = baseURL
        self.hostTitle = hostTitle
        self.readOnly = readOnly
    }

    public var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if let inspectedTaskId {
                    Button {
                        self.inspectedTaskId = nil
                        self.detailSpec = nil
                    } label: {
                        Label("Back to Feed", systemImage: "chevron.left")
                    }
                    .buttonStyle(.bordered)

                    if let detailSpec {
                        JSONRenderView(
                            spec: detailSpec,
                            registry: makeRegistry(),
                            loading: false
                        )
                    } else {
                        ProgressView("Loading \(inspectedTaskId)…")
                            .frame(maxWidth: .infinity, alignment: .center)
                            .padding(.vertical, 32)
                    }
                } else {
                    filterBar
                    if let spec {
                        JSONRenderView(
                            spec: spec,
                            registry: makeRegistry(),
                            loading: isStreaming
                        )
                    } else if let errorMessage {
                    ContentUnavailableView(
                        "Unable to Load Live Surface",
                        systemImage: "wifi.exclamationmark",
                        description: Text(errorMessage)
                    )
                } else {
                    ProgressView(statusText)
                        .frame(maxWidth: .infinity, alignment: .center)
                        .padding(.vertical, 48)
                    }
                }
            }
            .padding()
        }
        .navigationTitle("\(hostTitle) · Live")
        .task(id: "\(baseURL.absoluteString)-\(readOnly)-\(envFilter)-\(projectFilter)") {
            await connect()
        }
    }

    private var filterBar: some View {
        HStack(spacing: 10) {
            Picker("Environment", selection: $envFilter) {
                Text("All").tag("all")
                Text("Paseo").tag("paseo")
                Text("Tern").tag("tern")
            }
            .pickerStyle(.segmented)
            .frame(maxWidth: 240)

            if !availableProjects.isEmpty {
                Picker("Project", selection: $projectFilter) {
                    Text("All projects").tag("")
                    ForEach(availableProjects, id: \.self) { project in
                        Text(project).tag(project)
                    }
                }
                .pickerStyle(.menu)
            }
        }
    }

    private func makeRegistry() -> RendererRegistry<AnyView> {
        NativeCatalog.registry(
            actions: [
                "permission.respond": { params in
                    Task { await sendAction(name: "permission.respond", params: params) }
                },
                "task.inspect": { params in
                    if case let .string(taskId) = params["taskId"] {
                        Task { await loadTaskDetail(taskId: taskId) }
                    }
                },
                "task.action": { params in
                    Task { await sendAction(name: "task.action", params: params) }
                },
            ]
        )
    }

    private func endpointURL(path: String, queryItems: [URLQueryItem] = []) -> URL? {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !queryItems.isEmpty {
            components?.queryItems = queryItems
        }
        return components?.url
    }

    @MainActor
    private func connect() async {
        errorMessage = nil
        isStreaming = true
        statusText = "Loading spec…"
        var query: [URLQueryItem] = []
        if readOnly { query.append(URLQueryItem(name: "readonly", value: "1")) }
        if envFilter != "all" { query.append(URLQueryItem(name: "env", value: envFilter)) }
        if !projectFilter.isEmpty { query.append(URLQueryItem(name: "project", value: projectFilter)) }

        if let specURL = endpointURL(path: "v1/ui/spec", queryItems: query) {
            do {
                let (data, _) = try await URLSession.shared.data(from: specURL)
                if let json = String(data: data, encoding: .utf8), let decoded = Spec.decodePartial(json) {
                    spec = decoded
                    updateAvailableProjects(from: decoded)
                    statusText = "Live"
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }

        let streamQuery = [URLQueryItem(name: "format", value: "jsonl")] + query
        guard let streamURL = endpointURL(path: "v1/ui/stream", queryItems: streamQuery) else {
            isStreaming = false
            return
        }

        let compiler = SpecStreamCompiler()
        do {
            let (bytes, _) = try await URLSession.shared.bytes(from: streamURL)
            for try await line in bytes.lines {
                if Task.isCancelled { break }
                let update = compiler.push(line + "\n")
                if !update.newPatches.isEmpty {
                    let decoded = Spec.decodePartial(update.result)
                    spec = decoded
                    updateAvailableProjects(from: decoded)
                    errorMessage = nil
                    statusText = "Live"
                }
            }
            let finalSpec = Spec.decodePartial(compiler.getResult())
            spec = finalSpec
            updateAvailableProjects(from: finalSpec)
        } catch {
            if !Task.isCancelled && spec == nil {
                errorMessage = error.localizedDescription
            }
        }
        isStreaming = false
    }

    private func updateAvailableProjects(from spec: Spec) {
        guard case let .array(items) = spec.state?["availableProjects"] else { return }
        let names = items.compactMap { item -> String? in
            if case let .string(name) = item { return name }
            return nil
        }
        if names != availableProjects {
            availableProjects = names
        }
    }

    @MainActor
    private func loadTaskDetail(taskId: String) async {
        inspectedTaskId = taskId
        detailSpec = nil
        var query: [URLQueryItem] = []
        if readOnly { query.append(URLQueryItem(name: "readonly", value: "1")) }
        guard let url = endpointURL(path: "v1/ui/tasks/\(taskId)/spec", queryItems: query) else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: url)
            if let json = String(data: data, encoding: .utf8), let decoded = Spec.decodePartial(json) {
                detailSpec = decoded
            }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func sendAction(name: String, params: [String: JSONValue]) async {
        guard !readOnly, let url = endpointURL(path: "v1/ui/action") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload = ActionEnvelope(action: name, params: params)
        guard let body = try? JSONEncoder().encode(payload) else { return }
        request.httpBody = body
        _ = try? await URLSession.shared.data(for: request)
    }
}

private struct ActionEnvelope: Encodable {
    let action: String
    let params: [String: JSONValue]
}
#endif
