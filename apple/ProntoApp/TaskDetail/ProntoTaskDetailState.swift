import Foundation
import Observation
import ProntoClient
import ProntoModels
import struct ProntoModels.Host
import ProntoState

/// Driven by the already-running fleet SSE stream. Heartbeats alone do not
/// invalidate detail, and a replacement feed can invalidate even a quiet card.
struct ProntoTaskDetailSelection: Equatable {
    struct Revision: Equatable {
        let generatedAt: Date?
        let status: TaskSummary.Status?
        let permissionID: String?
    }

    let key: ProntoTaskKey
    let host: Host?
    let status: ReachabilityStatus?
    let revision: Revision

    init?(services: ProntoAppServices) {
        guard let key = services.selectedTaskKey else { return nil }
        self.key = key
        let host = services.hosts.first { $0.hostId == key.hostId }
        self.host = host
        status = host.map { HostReachabilityPresentation(host: $0, reachability: services.reachabilityByHost[key.hostId]).status }
        let item = ProntoFeedQuery.resolveItem(for: key, feeds: services.feeds, hosts: services.hosts,
                                              reachabilityByHost: services.reachabilityByHost)
        revision = Revision(generatedAt: item?.feedGeneratedAt ?? services.feeds.first { $0.hostId == key.hostId }?.generatedAt,
                            status: item?.task.status, permissionID: item?.pendingPermission?.id)
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.key == rhs.key && lhs.host?.baseUrl == rhs.host?.baseUrl && lhs.status == rhs.status && lhs.revision == rhs.revision
    }
}

@Observable
final class ProntoTaskDetailCoordinator {
    private(set) var session: ProntoTaskDetailState?

    func update(_ selection: ProntoTaskDetailSelection?, services: ProntoAppServices) {
        guard let selection else {
            session?.cancelLoading()
            session = nil
            return
        }
        if session?.key != selection.key {
            session?.cancelLoading()
            session = ProntoTaskDetailState(key: selection.key)
        }
        session?.update(selection, services: services)
    }
}

@Observable
final class ProntoTaskDetailState {
    enum Section: String, CaseIterable {
        case info = "Info"
        case messages = "Summary"
        case files = "Files"
    }

    let key: ProntoTaskKey
    var draft = ""
    var section: Section = .messages
    var showsChangedFiles = false
    private(set) var questionID: String?
    var selectedAnswers: [String: [String]] = [:]
    var textAnswers: [String: String] = [:]

    private(set) var snapshot: TaskDetailSnapshot?
    private var cached: CachedTaskDetail?
    private var snapshotRoute: URL?
    private(set) var loadError: String?
    private(set) var isLoading = false
    private(set) var isRetrying = false
    private(set) var isSummarizing = false
    private(set) var summaryError: String?
    private var selection: ProntoTaskDetailSelection?
    private var loadedRevision: ProntoTaskDetailSelection.Revision?
    private var resolvedPermissionIDs: Set<String> = []
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var summaryTask: Task<Void, Never>?
    @ObservationIgnored private var refreshRequested = false

    init(key: ProntoTaskKey) { self.key = key }

    var detail: TaskDetail? { snapshot?.detail ?? cached?.detail }
    var syncedAt: Date? { snapshot?.syncedAt ?? cached?.syncedAt }
    var hasFiles: Bool {
        guard let detail else { return false }
        return !detail.workSummary.files.isEmpty || detail.timeline.contains { $0.diff?.isEmpty == false }
    }
    var visibleSection: Section { section == .files && !hasFiles ? .messages : section }

    func summary(in context: ProntoTaskSelectionContext) -> TaskSummary? {
        if usesNewerFeed(context) { return context.summary ?? detail?.summary }
        return detail?.summary ?? context.summary
    }

    func permission(in context: ProntoTaskSelectionContext) -> PendingPermission? {
        let permission: PendingPermission? = if detail == nil || usesNewerFeed(context) {
            context.pendingPermission
        } else if let detailPermission = detail?.summary.topPermission {
            detailPermission
        } else if detail?.summary.status == .waitingPermission || context.summary?.status == .waitingPermission {
            context.pendingPermission
        } else {
            nil
        }
        guard let permission, !resolvedPermissionIDs.contains(permission.id) else { return nil }
        return permission
    }

    private func usesNewerFeed(_ context: ProntoTaskSelectionContext) -> Bool {
        guard context.summary != nil, let loadedRevision else { return false }
        return loadedRevision.generatedAt != context.feedGeneratedAt
            || loadedRevision.status != context.summary?.status
            || loadedRevision.permissionID != context.pendingPermission?.id
    }

    func staleReason(in context: ProntoTaskSelectionContext) -> String? {
        switch context.reachability?.status {
        case .tailscaleOff: "Tailscale is off. Reconnect to \(context.hostName) to send actions."
        case .offline: "\(context.hostName) is offline. Reconnect to send actions."
        case .reconnecting: "Reconnecting to \(context.hostName). Actions are paused."
        case nil: "This host is unavailable. Reconnect to send actions."
        case .connected:
            if loadError != nil { "The task could not be refreshed. Retry before sending actions." }
            else if snapshot?.isOffline == true { "Could not reach \(context.hostName). Retry before sending actions." }
            else if detail != nil, snapshotRoute != context.host?.baseUrl { "Waiting for current details from \(context.hostName)." }
            else { nil }
        }
    }

    func mutationBlock(in context: ProntoTaskSelectionContext, allowsArchived: Bool = false) -> String? {
        if let reason = staleReason(in: context) { return reason }
        guard let task = summary(in: context), snapshot?.source == .live else { return "Waiting for live task details." }
        if task.isSubagentReadOnly || context.summary?.isSubagentReadOnly == true { return "This subtask is read-only." }
        if !allowsArchived && (task.status == .archived || task.lane == .archived) { return "This task is archived." }
        return nil
    }

    func canSend(in context: ProntoTaskSelectionContext, services: ProntoAppServices, allowsArchived: Bool = false) -> Bool {
        services.selectedTaskKey == key && services.reachabilityByHost[key.hostId]?.status == .connected
            && services.hosts.first(where: { $0.hostId == key.hostId })?.baseUrl == snapshotRoute
            && mutationBlock(in: context, allowsArchived: allowsArchived) == nil
    }

    func selectQuestion(_ id: String?) {
        guard questionID != id else { return }
        questionID = id
        selectedAnswers.removeAll()
        textAnswers.removeAll()
    }

    func recordResolution(_ id: String, services: ProntoAppServices) {
        resolvedPermissionIDs.insert(id)
        refreshAfterAction(services: services)
    }

    func refreshAfterAction(services: ProntoAppServices) {
        guard let next = ProntoTaskDetailSelection(services: services), next.key == key else { return }
        if selection == next { requestRefresh(services: services) }
        else { update(next, services: services) }
    }

    func update(_ next: ProntoTaskDetailSelection, services: ProntoAppServices) {
        guard selection != next else { return }
        selection = next
        requestRefresh(services: services)
    }

    func cancelLoading() {
        loadTask?.cancel()
        summaryTask?.cancel()
        refreshRequested = false
    }

    func regenerateSummary(services: ProntoAppServices) {
        guard let host = selection?.host, detail != nil else { return }
        resolveSummary(host: host, services: services, force: true)
    }

    func retry(services: ProntoAppServices) {
        guard !isRetrying, !isLoading else { return }
        isRetrying = true
        Task {
            defer { isRetrying = false }
            if selection?.status != .connected, selection?.host != nil {
                await services.refreshFleet(hostId: key.hostId)
                guard services.selectedTaskKey == key else { return }
                if let failure = services.lastRefreshError { loadError = failure }
            }
            requestRefresh(services: services)
        }
    }

    private func requestRefresh(services: ProntoAppServices) {
        refreshRequested = true
        guard loadTask == nil else { return }
        isLoading = true
        loadTask = Task {
            defer {
                isLoading = false
                loadTask = nil
            }
            while refreshRequested, !Task.isCancelled, let selection {
                refreshRequested = false
                await load(selection, services: services)
            }
        }
    }

    private func load(_ input: ProntoTaskDetailSelection, services: ProntoAppServices) async {
        // Read once before a network round trip, and again when disconnected to pick up
        // background prefetches. Never drop the last full detail on a fetch failure.
        if detail == nil || input.status != .connected {
            do {
                if let saved = try await services.store?.loadTask(hostId: key.hostId, taskId: key.taskId),
                   !Task.isCancelled, saved.syncedAt >= (snapshot?.syncedAt ?? .distantPast) {
                    cached = saved
                    if snapshot?.syncedAt != saved.syncedAt {
                        snapshot = nil
                        snapshotRoute = nil
                        loadedRevision = nil
                    }
                }
            } catch {
                if !Task.isCancelled, detail == nil { loadError = "The offline snapshot could not be read." }
            }
        }
        if input.status != .connected {
            if let host = input.host, let saved = cached, saved.detail.sessionSummary?.status != .ready {
                resolveSummary(host: host, services: services, force: false)
            }
            return
        }
        guard !Task.isCancelled, selection?.status == .connected,
              let host = input.host, selection?.host?.baseUrl == host.baseUrl else { return }
        do {
            let response = try await services.taskDetail(host: host, taskId: key.taskId, summary: TaskDetailSummaryMode.none)
            guard !Task.isCancelled, selection?.host?.baseUrl == host.baseUrl else { return }
            snapshot = response
            cached = nil
            snapshotRoute = host.baseUrl
            loadedRevision = input.revision
            loadError = nil
            if response.detail.sessionSummary?.status != .ready {
                resolveSummary(host: host, services: services, force: false)
            } else {
                summaryError = nil
            }
        } catch {
            guard !Task.isCancelled else { return }
            loadError = error.localizedDescription
        }
    }

    private func resolveSummary(host: Host, services: ProntoAppServices, force: Bool) {
        summaryTask?.cancel()
        isSummarizing = true
        summaryError = nil
        summaryTask = Task {
            defer {
                if !Task.isCancelled { isSummarizing = false }
            }
            do {
                let updated = try await services.refreshTaskSummary(host: host, taskId: key.taskId, force: force)
                guard !Task.isCancelled, selection?.host?.hostId == host.hostId else { return }
                snapshot = updated
                cached = nil
                snapshotRoute = host.baseUrl
                summaryError = nil
            } catch {
                guard !Task.isCancelled else { return }
                summaryError = error.localizedDescription
            }
        }
    }
}
