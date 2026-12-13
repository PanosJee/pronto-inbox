#if os(macOS)
import Foundation
import Observation
import ProntoModels
import ProntoState

@Observable
final class ProntoMacTriage {
    struct Request: Identifiable, Equatable {
        nonisolated struct ID: Hashable, Sendable {
            let host: String
            let task: String
            let permission: String

            var route: ProntoRoute { .permission(hostId: host, taskId: task, permissionId: permission) }
            @MainActor var notificationID: String { route.url.absoluteString }
        }

        let id: ID
        let title: String
        let kind: PermissionKind
        let requestedAt: Date
        let readOnly: Bool
        let binaryMode: PendingPermission.BinaryPermissionMode?
        let hasMultipleAnswers: Bool
    }

    let services: ProntoAppServices
    private(set) var busy: Set<Request.ID> = []
    var feedback: String?

    init(services: ProntoAppServices) {
        self.services = services
    }

    var requests: [Request] {
        services.feeds.flatMap { feed in
            feed.pendingPermissions.compactMap { permission -> Request? in
                guard permission.hostId == feed.hostId else { return nil }
                let task = feed.lanes.waiting.first { $0.hostId == feed.hostId && $0.id == permission.agentId }
                return Request(
                    id: .init(host: feed.hostId, task: permission.agentId, permission: permission.id),
                    title: task?.title ?? "Permission request",
                    kind: permission.kind,
                    requestedAt: permission.requestedAt,
                    readOnly: task?.isSubagentReadOnly ?? true,
                    binaryMode: permission.binaryMode,
                    hasMultipleAnswers: permission.hasMultipleAnswers
                )
            }
        }
        .sorted { ($0.requestedAt, $0.id.notificationID) < ($1.requestedAt, $1.id.notificationID) }
    }

    func isOffline(_ hostID: String) -> Bool {
        switch services.reachabilityByHost[hostID]?.status {
        case .offline, .tailscaleOff: true
        default: false
        }
    }

    /// Both local surfaces use the app's executor, which verifies live host identity
    /// before the POST and checks offline, read-only and question-approval rules.
    func respond(_ id: Request.ID, behavior: PermissionResponse.Behavior) async throws {
        guard busy.insert(id).inserted else { return }
        defer { busy.remove(id) }
        feedback = nil
        do {
            await services.reloadFromCache()
            guard let request = requests.first(where: { $0.id == id }) else { throw DecisionError.noLongerPending }
            guard !request.readOnly else { throw DecisionError.openRequired }
            let response: PermissionResponse
            if behavior == .allow {
                guard let mode = request.binaryMode else { throw DecisionError.openRequired }
                response = mode.response(agentId: id.task, approve: true)
            } else {
                response = PermissionResponse(agentId: id.task, behavior: .deny)
            }
            try await services.respondToPermission(
                hostId: id.host,
                taskId: id.task,
                permissionId: id.permission,
                response: response
            )
            feedback = behavior == .allow ? String(localized: "Request approved.") : String(localized: "Request denied.")
        } catch {
            feedback = error.localizedDescription
            throw error
        }
    }

    func respondBinary(_ id: Request.ID, approve: Bool) async throws {
        guard busy.insert(id).inserted else { return }
        defer { busy.remove(id) }
        feedback = nil
        do {
            await services.reloadFromCache()
            guard let request = requests.first(where: { $0.id == id }),
                  !request.readOnly,
                  let mode = request.binaryMode else {
                throw DecisionError.openRequired
            }
            let response = mode.response(agentId: id.task, approve: approve)
            try await services.respondToPermission(
                hostId: id.host,
                taskId: id.task,
                permissionId: id.permission,
                response: response
            )
            feedback = approve ? String(localized: "Request approved.") : String(localized: "Decision recorded.")
        } catch {
            feedback = error.localizedDescription
            throw error
        }
    }

    func respondFromMenu(_ id: Request.ID, behavior: PermissionResponse.Behavior) async {
        // respond() publishes a visible result in this popover, including failures.
        try? await respond(id, behavior: behavior)
    }

    func respondBinaryFromMenu(_ id: Request.ID, approve: Bool) async {
        try? await respondBinary(id, approve: approve)
    }

    private enum DecisionError: LocalizedError {
        case noLongerPending, openRequired

        var errorDescription: String? {
            switch self {
            case .noLongerPending: String(localized: "This request is no longer pending.")
            case .openRequired: String(localized: "Open the request in Pronto to respond.")
            }
        }
    }
}
#endif
