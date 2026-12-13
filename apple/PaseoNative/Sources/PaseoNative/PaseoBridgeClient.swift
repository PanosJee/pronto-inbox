import Foundation
import JSONRenderCatalog
import JSONRenderCore
import JSONRenderSwiftUI
import SwiftUI

enum LaneFilter: String, CaseIterable, Identifiable {
    case active = "Active"
    case waiting = "Waiting"
    case running = "Running"
    case review = "Review"
    case done = "Done"
    case all = "All"

    var id: String { rawValue }

    func matches(lane: String) -> Bool {
        switch self {
        case .active:
            return lane == "waiting" || lane == "running" || lane == "review"
        case .waiting:
            return lane == "waiting"
        case .running:
            return lane == "running"
        case .review:
            return lane == "review"
        case .done:
            return lane == "done"
        case .all:
            return true
        }
    }

    func matches(status: SessionStatus) -> Bool {
        switch self {
        case .active:
            return status == .needsApproval || status == .working || status == .paused || status == .failed
        case .waiting:
            return status == .needsApproval
        case .running:
            return status == .working
        case .review:
            return status == .paused || status == .failed
        case .done:
            return status == .done
        case .all:
            return true
        }
    }
}

struct SessionFilter: Equatable {
    var lane: LaneFilter = .active
    var project: String? = nil
    var provider: String? = nil
    var query: String = ""

    var isUnfilteredAll: Bool {
        lane == .all && project == nil && provider == nil && query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var hasActiveSecondaryFilters: Bool {
        project != nil || provider != nil || !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    func matches(task: BridgeTask) -> Bool {
        guard lane.matches(lane: task.lane) else { return false }
        if let project, task.projectName != project { return false }
        if let provider, task.provider != provider { return false }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            let haystack = [
                task.title,
                task.projectName ?? "",
                task.workspaceName ?? "",
                task.provider ?? "",
                task.model ?? "",
                task.lane,
            ].joined(separator: " ").lowercased()
            if !haystack.contains(q) { return false }
        }
        return true
    }

    func matches(session: AgentSession) -> Bool {
        guard lane.matches(status: session.status) else { return false }
        if let project, session.worktree != project { return false }
        if let provider, session.agent != provider { return false }
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if !q.isEmpty {
            let haystack = [
                session.title,
                session.summary,
                session.worktree,
                session.branch,
                session.agent,
                session.status.label,
            ].joined(separator: " ").lowercased()
            if !haystack.contains(q) { return false }
        }
        return true
    }
}

/// Live client for `paseo-pronto-bridge` (`http://127.0.0.1:6789` by default).
/// Loads `/v1/ui/spec`, streams RFC 6902 JSONL patches from `/v1/ui/stream?format=jsonl`,
/// mirrors `/v1/feed` into `SessionStore`, and dispatches actions to `POST /v1/ui/action`.
@MainActor
final class PaseoBridgeClient: ObservableObject {
    enum ConnectionState: String {
        case disconnected = "Disconnected"
        case connecting = "Connecting…"
        case live = "Live"
        case failed = "Failed"
    }

    @Published private(set) var state: ConnectionState = .disconnected
    @Published private(set) var liveSpec: Spec?
    @Published private(set) var liveSpecJSON: String = ""
    @Published private(set) var latestFeed: BridgeFeedResponse?
    @Published private(set) var lastError: String?
    @Published private(set) var eventLog: [String] = []
    @Published private(set) var isUsingLiveData = false
    @Published private(set) var selectedDetail: BridgeTaskDetail?
    @Published private(set) var selectedDetailSpec: Spec?
    @Published private(set) var isLoadingDetail = false
    @Published private(set) var detailError: String?

    private var streamTask: Task<Void, Never>?
    private var currentBaseURL: URL?

    var availableProjects: [String] {
        guard let feed = latestFeed else { return [] }
        let names = feed.allTasks.compactMap(\.projectName).filter { !$0.isEmpty }
        return Array(Set(names)).sorted()
    }

    var availableProviders: [String] {
        guard let feed = latestFeed else { return [] }
        let names = feed.allTasks.compactMap(\.provider).filter { !$0.isEmpty }
        return Array(Set(names)).sorted()
    }

    func count(for lane: LaneFilter, project: String?, provider: String?, query: String) -> Int {
        guard let feed = latestFeed else { return 0 }
        let probe = SessionFilter(lane: lane, project: project, provider: provider, query: query)
        return feed.allTasks.filter { probe.matches(task: $0) }.count
    }

    func filteredSessions(for filter: SessionFilter) -> [AgentSession] {
        guard let feed = latestFeed else { return [] }
        return feed.toAgentSessions(matching: filter)
    }

    /// Returns the raw server `liveSpec` when `filter.isUnfilteredAll`, or a focused
    /// `NativeCatalog`-compatible `Spec` projected from `latestFeed` matching `filter`.
    func spec(for filter: SessionFilter) -> Spec? {
        if filter.isUnfilteredAll, let liveSpec {
            return liveSpec
        }
        guard let feed = latestFeed else { return liveSpec }
        return Self.buildFilteredSpec(feed: feed, filter: filter)
    }

    func connect(baseURLString: String, store: SessionStore) {
        disconnect()
        let trimmed = baseURLString.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URL(string: trimmed) else {
            state = .failed
            lastError = "Invalid bridge URL: \(baseURLString)"
            log("Invalid bridge URL: \(baseURLString)")
            return
        }
        currentBaseURL = url
        state = .connecting
        lastError = nil
        log("Connecting to \(url.absoluteString) …")

        streamTask = Task { [weak self] in
            guard let self else { return }
            await self.runConnection(baseURL: url, store: store)
        }
    }

    func disconnect() {
        streamTask?.cancel()
        streamTask = nil
        if state != .disconnected {
            state = .disconnected
            log("Disconnected.")
        }
    }

    func makeRegistry(store: SessionStore) -> RendererRegistry<AnyView> {
        NativeCatalog.registry(
            actions: [
                "permission.respond": { [weak self] params in
                    Task { @MainActor in
                        await self?.sendAction(name: "permission.respond", params: params, store: store)
                    }
                },
                "task.action": { [weak self] params in
                    Task { @MainActor in
                        await self?.sendAction(name: "task.action", params: params, store: store)
                    }
                },
                "task.inspect": { params in
                    if case .string(let taskId) = params["taskId"] {
                        Task { @MainActor in
                            store.selectedSessionID = taskId
                        }
                    }
                }
            ]
        )
    }

    func loadTaskDetail(taskID: String) async {
        guard let baseURL = currentBaseURL,
              let detailURL = endpointURL(baseURL: baseURL, path: "v1/tasks/\(taskID)") else {
            detailError = "Bridge not connected."
            return
        }
        isLoadingDetail = true
        detailError = nil
        defer { isLoadingDetail = false }

        do {
            let (data, response) = try await URLSession.shared.data(from: detailURL)
            if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                throw NSError(
                    domain: "PaseoBridgeClient",
                    code: http.statusCode,
                    userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) from /v1/tasks/\(taskID)"]
                )
            }
            selectedDetail = try JSONDecoder().decode(BridgeTaskDetail.self, from: data)
            log("Loaded task detail for \(taskID)")
        } catch {
            detailError = error.localizedDescription
            log("Task detail failed for \(taskID): \(error.localizedDescription)")
        }

        if let specURL = endpointURL(baseURL: baseURL, path: "v1/ui/tasks/\(taskID)/spec") {
            if let (data, response) = try? await URLSession.shared.data(from: specURL),
               let http = response as? HTTPURLResponse, http.statusCode == 200,
               let json = String(data: data, encoding: .utf8) {
                selectedDetailSpec = Spec.decodePartial(json)
            } else {
                selectedDetailSpec = nil
            }
        }
    }

    func sendTaskAction(taskID: String, type: String, prompt: String? = nil, store: SessionStore) async {
        guard let baseURL = currentBaseURL,
              let url = endpointURL(baseURL: baseURL, path: "v1/tasks/\(taskID)/action") else { return }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        var bodyObj: [String: Any] = ["action": type]
        if let prompt { bodyObj["prompt"] = prompt }
        guard let body = try? JSONSerialization.data(withJSONObject: bodyObj) else { return }
        request.httpBody = body

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            store.log("Task action '\(type)' on \(taskID) → HTTP \(code)")
            log("POST /v1/tasks/\(taskID)/action \(type) → \(code)")
            await refreshFeed(store: store)
        } catch {
            store.log("Task action '\(type)' failed: \(error.localizedDescription)")
        }
    }

    func refreshFeed(store: SessionStore) async {
        guard let baseURL = currentBaseURL,
              let feedURL = endpointURL(baseURL: baseURL, path: "v1/feed") else { return }
        do {
            let (data, _) = try await URLSession.shared.data(from: feedURL)
            let feed = try JSONDecoder().decode(BridgeFeedResponse.self, from: data)
            latestFeed = feed
            store.applyLiveSessions(feed.toAgentSessions())
            isUsingLiveData = true
        } catch {
            log("Feed refresh failed: \(error.localizedDescription)")
        }
    }

    private func runConnection(baseURL: URL, store: SessionStore) async {
        if let specURL = endpointURL(baseURL: baseURL, path: "v1/ui/spec") {
            do {
                let (data, response) = try await URLSession.shared.data(from: specURL)
                if let http = response as? HTTPURLResponse, http.statusCode != 200 {
                    throw NSError(
                        domain: "PaseoBridgeClient",
                        code: http.statusCode,
                        userInfo: [NSLocalizedDescriptionKey: "HTTP \(http.statusCode) from /v1/ui/spec"]
                    )
                }
                if let json = String(data: data, encoding: .utf8),
                   let decoded = Spec.decodePartial(json) {
                    liveSpec = decoded
                    liveSpecJSON = prettyJSON(data) ?? json
                    state = .live
                    lastError = nil
                    log("Loaded initial spec from \(specURL.absoluteString)")
                }
            } catch {
                lastError = error.localizedDescription
                state = .failed
                log("Initial spec failed: \(error.localizedDescription)")
            }
        }

        await refreshFeed(store: store)

        guard let streamURL = endpointURL(
            baseURL: baseURL,
            path: "v1/ui/stream",
            queryItems: [URLQueryItem(name: "format", value: "jsonl")]
        ) else {
            return
        }

        let compiler = SpecStreamCompiler()
        do {
            let (bytes, _) = try await URLSession.shared.bytes(from: streamURL)
            log("Streaming JSONL patches from \(streamURL.absoluteString)")
            for try await line in bytes.lines {
                if Task.isCancelled { break }
                let update = compiler.push(line + "\n")
                if !update.newPatches.isEmpty {
                    let result = update.result
                    liveSpec = Spec.decodePartial(result)
                    let encoder = JSONEncoder()
                    encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
                    if let encoded = try? encoder.encode(result),
                       let text = String(data: encoded, encoding: .utf8) {
                        liveSpecJSON = text
                    }
                    state = .live
                    lastError = nil
                    log("Applied \(update.newPatches.count) patch(es)")
                    await refreshFeed(store: store)
                }
            }
        } catch {
            if !Task.isCancelled {
                lastError = error.localizedDescription
                if liveSpec == nil {
                    state = .failed
                }
                log("Stream ended: \(error.localizedDescription)")
            }
        }
    }

    private func sendAction(name: String, params: [String: JSONValue], store: SessionStore) async {
        guard let baseURL = currentBaseURL,
              let url = endpointURL(baseURL: baseURL, path: "v1/ui/action") else {
            store.log("Bridge not connected — action '\(name)' not sent")
            return
        }
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")

        let payload = BridgeActionEnvelope(action: name, params: params)
        guard let body = try? JSONEncoder().encode(payload) else { return }
        request.httpBody = body

        do {
            let (_, response) = try await URLSession.shared.data(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 0
            store.log("Bridge action '\(name)' → HTTP \(code)")
            log("POST /v1/ui/action \(name) → \(code)")
            await refreshFeed(store: store)
        } catch {
            store.log("Bridge action '\(name)' failed: \(error.localizedDescription)")
            log("POST /v1/ui/action \(name) failed: \(error.localizedDescription)")
        }
    }

    private func endpointURL(baseURL: URL, path: String, queryItems: [URLQueryItem] = []) -> URL? {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: false)
        if !queryItems.isEmpty {
            components?.queryItems = queryItems
        }
        return components?.url
    }

    private func prettyJSON(_ data: Data) -> String? {
        guard let obj = try? JSONSerialization.jsonObject(with: data),
              let pretty = try? JSONSerialization.data(withJSONObject: obj, options: [.prettyPrinted, .sortedKeys]) else {
            return nil
        }
        return String(data: pretty, encoding: .utf8)
    }

    private func log(_ message: String) {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        eventLog.insert("[\(formatter.string(from: Date()))] \(message)", at: 0)
        if eventLog.count > 200 {
            eventLog.removeLast(eventLog.count - 200)
        }
    }

    // MARK: - Filtered NativeCatalog Spec projection

    private static func buildFilteredSpec(feed: BridgeFeedResponse, filter: SessionFilter) -> Spec? {
        var elements: [String: Any] = [:]
        var rootChildren: [String] = []

        let matchingTasks = feed.allTasks.filter { filter.matches(task: $0) }
        let matchingTaskIDs = Set(matchingTasks.map(\.id))

        let matchingPerms = feed.pendingPermissions.filter { perm in
            matchingTaskIDs.isEmpty ? filter.lane.matches(lane: "waiting") : matchingTaskIDs.contains(perm.agentId)
        }

        if !matchingPerms.isEmpty {
            var permCardIDs: [String] = []
            for (idx, perm) in matchingPerms.enumerated() {
                let allowID = "perm-\(idx)-allow"
                let denyID = "perm-\(idx)-deny"
                let rowID = "perm-\(idx)-actions"
                let cardID = "perm-\(idx)"

                elements[allowID] = [
                    "type": "Button",
                    "props": ["label": "Allow", "variant": "primary", "icon": "checkmark.circle.fill"],
                    "on": ["press": ["action": "permission.respond", "params": [
                        "permissionId": perm.id,
                        "agentId": perm.agentId,
                        "behavior": "allow",
                    ]]]
                ]
                elements[denyID] = [
                    "type": "Button",
                    "props": ["label": "Deny", "variant": "destructive", "icon": "xmark.circle.fill"],
                    "on": ["press": ["action": "permission.respond", "params": [
                        "permissionId": perm.id,
                        "agentId": perm.agentId,
                        "behavior": "deny",
                    ]]]
                ]
                elements[rowID] = [
                    "type": "Stack",
                    "props": ["direction": "horizontal", "gap": "sm"],
                    "children": [allowID, denyID],
                ]
                elements[cardID] = [
                    "type": "Card",
                    "props": [
                        "title": perm.summary ?? perm.toolName ?? "Approval needed",
                        "description": perm.detail ?? "Pending permission on host",
                        "icon": "exclamationmark.shield.fill",
                        "tint": "orange",
                    ],
                    "children": [rowID],
                ]
                permCardIDs.append(cardID)
            }
            elements["permissions-stack"] = [
                "type": "Stack",
                "props": ["direction": "vertical", "gap": "sm"],
                "children": permCardIDs,
            ]
            rootChildren.append("permissions-stack")
        }

        let laneSpecs: [(key: String, title: String, icon: String, tint: String, tasks: [BridgeTask])] = [
            ("waiting", "Waiting", "exclamationmark.shield.fill", "orange", feed.lanes.waiting.filter { filter.matches(task: $0) }),
            ("running", "Running", "bolt.fill", "blue", feed.lanes.running.filter { filter.matches(task: $0) }),
            ("review", "Review", "eye.fill", "purple", feed.lanes.review.filter { filter.matches(task: $0) }),
            ("done", "Done", "checkmark.circle.fill", "green", feed.lanes.done.filter { filter.matches(task: $0) }),
        ]

        for lane in laneSpecs where !lane.tasks.isEmpty {
            var itemIDs: [String] = []
            for (idx, task) in lane.tasks.enumerated() {
                let itemID = "lane-\(lane.key)-item-\(idx)"
                let badgeID = "\(itemID)-badge"
                var itemChildren = [badgeID]

                let badgeVariant: String = {
                    if task.failed || task.status == "failed" { return "destructive" }
                    if task.status == "waitingPermission" { return "warning" }
                    if task.status == "completed" { return "success" }
                    return "default"
                }()

                elements[badgeID] = [
                    "type": "Badge",
                    "props": ["text": task.status, "variant": badgeVariant],
                ]

                if lane.key == "running" {
                    let stopID = "\(itemID)-stop"
                    elements[stopID] = [
                        "type": "Button",
                        "props": ["label": "Stop", "variant": "secondary", "icon": "stop.fill"],
                        "on": ["press": ["action": "task.action", "params": [
                            "taskId": task.id,
                            "type": "stop",
                        ]]]
                    ]
                    itemChildren.append(stopID)
                } else if lane.key == "review" {
                    let readID = "\(itemID)-read"
                    elements[readID] = [
                        "type": "Button",
                        "props": ["label": "Mark Read", "variant": "secondary", "icon": "checkmark"],
                        "on": ["press": ["action": "task.action", "params": [
                            "taskId": task.id,
                            "type": "mark_read",
                        ]]]
                    ]
                    itemChildren.append(readID)
                }
                let inspectID = "\(itemID)-inspect"
                elements[inspectID] = [
                    "type": "Button",
                    "props": ["label": "Inspect", "variant": "secondary", "icon": "info.circle"],
                    "on": ["press": ["action": "task.inspect", "params": ["taskId": task.id]]]
                ]
                itemChildren.append(inspectID)

                let subtitle = [task.projectName, task.workspaceName, task.provider, task.model]
                    .compactMap { $0 }
                    .filter { !$0.isEmpty }
                    .joined(separator: " · ")

                elements[itemID] = [
                    "type": "ListItem",
                    "props": [
                        "title": task.title,
                        "subtitle": subtitle,
                        "icon": lane.icon,
                        "tint": lane.tint,
                    ],
                    "children": itemChildren,
                ]
                itemIDs.append(itemID)
            }

            let listID = "lane-\(lane.key)"
            elements[listID] = [
                "type": "List",
                "props": ["title": "\(lane.title) (\(lane.tasks.count))"],
                "children": itemIDs,
            ]
            rootChildren.append(listID)
        }

        if rootChildren.isEmpty {
            elements["empty"] = [
                "type": "Alert",
                "props": [
                    "title": "No matching sessions",
                    "message": "Try switching lanes or clearing filters.",
                    "variant": "info",
                ]
            ]
            rootChildren.append("empty")
        }

        elements["root"] = [
            "type": "Stack",
            "props": ["direction": "vertical", "gap": "md"],
            "children": rootChildren,
        ]

        let payload: [String: Any] = [
            "root": "root",
            "state": [:],
            "elements": elements,
        ]

        guard let data = try? JSONSerialization.data(withJSONObject: payload),
              let json = String(data: data, encoding: .utf8) else {
            return nil
        }
        return Spec.decodePartial(json)
    }
}

private struct BridgeActionEnvelope: Encodable {
    let action: String
    let params: [String: JSONValue]
}

// MARK: - /v1/feed decoding

struct BridgeFeedResponse: Decodable {
    let lanes: BridgeLanes
    let pendingPermissions: [BridgePendingPermission]

    var allTasks: [BridgeTask] {
        lanes.waiting + lanes.running + lanes.review + lanes.done
    }

    func toAgentSessions(matching filter: SessionFilter? = nil) -> [AgentSession] {
        let permissionsByAgent = Dictionary(grouping: pendingPermissions, by: \.agentId)
        let ordered = filter.map { f in allTasks.filter { f.matches(task: $0) } } ?? allTasks
        return ordered.map { task in
            let status: SessionStatus
            if task.failed || task.status == "failed" {
                status = .failed
            } else if task.lane == "waiting" || task.status == "waitingPermission" {
                status = .needsApproval
            } else if task.lane == "running" || task.status == "running" {
                status = .working
            } else if task.lane == "done" {
                status = .done
            } else {
                status = .paused
            }

            let perm = permissionsByAgent[task.id]?.first.map { p in
                ApprovalRequest(
                    id: p.id,
                    command: p.summary ?? p.toolName ?? "Permission requested",
                    reason: p.detail ?? "Pending approval on host"
                )
            }

            let summaryParts = [task.projectName, task.workspaceName, task.model].compactMap { $0 }.filter { !$0.isEmpty }
            return AgentSession(
                id: task.id,
                title: task.title,
                agent: task.provider ?? "paseo",
                status: status,
                summary: summaryParts.isEmpty ? task.lane.capitalized : summaryParts.joined(separator: " · "),
                branch: task.workspaceName ?? "",
                worktree: task.projectName ?? "",
                progress: status == .done ? 1.0 : (status == .working ? 0.5 : 0.0),
                filesChanged: 0,
                additions: 0,
                deletions: 0,
                approval: perm
            )
        }
    }
}

struct BridgeLanes: Decodable {
    let waiting: [BridgeTask]
    let running: [BridgeTask]
    let review: [BridgeTask]
    let done: [BridgeTask]
}

struct BridgeTask: Decodable {
    let id: String
    let lane: String
    let status: String
    let failed: Bool
    let title: String
    let projectName: String?
    let workspaceName: String?
    let provider: String?
    let model: String?
}

struct BridgePendingPermission: Decodable {
    let id: String
    let agentId: String
    let toolName: String?
    let summary: String?
    let detail: String?
}

// MARK: - /v1/tasks/:id decoding

struct BridgeTaskDetail: Decodable, Identifiable {
    let id: String
    let title: String
    let lane: String
    let status: String
    let failed: Bool
    let projectName: String?
    let workspaceName: String?
    let provider: String?
    let model: String?
    let thinkingLevel: String?
    let mode: String?
    let lastError: String?
    let properties: BridgeTaskProperties
    let usage: BridgeUsage
    let workSummary: BridgeWorkSummary
    let firstPrompt: String?
    let lastReply: String?
    let timeline: [BridgeTimelineEntry]
}

struct BridgeTaskProperties: Decodable {
    let workspaceKind: String?
    let directory: String?
    let branch: String?
    let gitDirty: Bool?
    let linkedPrUrl: String?
    let linkedPrNumber: Int?
}

struct BridgeUsage: Decodable {
    let contextRatio: Double?
    let inputTokens: Int?
    let cachedTokens: Int?
    let outputTokens: Int?
    let totalCostUsd: Double?
    let lastTurnDurationMs: Int?
}

struct BridgeWorkSummary: Decodable {
    let stepCount: Int
    let toolCallCount: Int
    let editedFileCount: Int
    let linesAdded: Int
    let linesRemoved: Int
    let files: [BridgeFileChange]
}

struct BridgeFileChange: Decodable, Identifiable {
    let path: String
    let linesAdded: Int
    let linesRemoved: Int
    var id: String { path }
}

struct BridgeTimelineEntry: Decodable, Identifiable {
    let id: String
    let at: String?
    let kind: String
    let title: String?
    let text: String?
}
