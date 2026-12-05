import AppIntents
import Foundation
import ProntoModels
import ProntoState
import WidgetKit
#if os(iOS)
import ActivityKit
#endif

/// Include this package in the app and widget targets' `AppIntentsPackage.includedPackages`.
public struct ProntoIntentsPackage: AppIntentsPackage {}

public struct ApprovePermissionIntent: AppIntent {
    public static let title: LocalizedStringResource = "Approve Permission"
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "Host ID") public var hostId: String
    @Parameter(title: "Task ID") public var taskId: String
    @Parameter(title: "Permission ID") public var permissionId: String

    public init() {}
    public init(hostId: String, taskId: String, permissionId: String) {
        self.hostId = hostId
        self.taskId = taskId
        self.permissionId = permissionId
    }

    public func perform() async throws -> some IntentResult {
        try await runPermission(hostId: hostId, taskId: taskId, permissionId: permissionId, behavior: .allow)
        return .result()
    }
}

public struct DenyPermissionIntent: AppIntent {
    public static let title: LocalizedStringResource = "Deny Permission"
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "Host ID") public var hostId: String
    @Parameter(title: "Task ID") public var taskId: String
    @Parameter(title: "Permission ID") public var permissionId: String

    public init() {}
    public init(hostId: String, taskId: String, permissionId: String) {
        self.hostId = hostId
        self.taskId = taskId
        self.permissionId = permissionId
    }

    public func perform() async throws -> some IntentResult {
        try await runPermission(hostId: hostId, taskId: taskId, permissionId: permissionId, behavior: .deny)
        return .result()
    }
}

public struct StopTaskIntent: AppIntent {
    public static let title: LocalizedStringResource = "Stop Task"
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresLocalDeviceAuthentication
    @Parameter(title: "Host ID") public var hostId: String
    @Parameter(title: "Task ID") public var taskId: String

    public init() {}
    public init(hostId: String, taskId: String) {
        self.hostId = hostId
        self.taskId = taskId
    }

    public func perform() async throws -> some IntentResult {
        defer { WidgetCenter.shared.reloadAllTimelines() }
        do {
            try await IntentExecutor(store: OfflineSnapshotStore()).action(hostId: hostId, taskId: taskId, action: .stop)
        } catch {
            try Task.checkCancellation()
            #if os(iOS)
            await updateActivities(hostId: hostId, taskId: taskId, feedback: error.localizedDescription)
            #endif
            throw error
        }
        #if os(iOS)
        await updateActivities(hostId: hostId, taskId: taskId, feedback: "Stop requested")
        #endif
        return .result()
    }
}

public struct RefreshFleetIntent: AppIntent {
    public static let title: LocalizedStringResource = "Refresh Pronto Hosts"
    @Parameter(title: "Host ID") public var hostId: String?

    public init() {}
    public init(hostId: String) { self.hostId = hostId }

    public func perform() async throws -> some IntentResult {
        defer { WidgetCenter.shared.reloadAllTimelines() }
        let store = try OfflineSnapshotStore()
        do {
            try await IntentExecutor(store: store).refreshFleet(hostId: hostId)
        } catch {
            try Task.checkCancellation()
            #if os(iOS)
            if let hostId { await updateActivities(hostId: hostId, feedback: error.localizedDescription) }
            #endif
            throw error
        }
        #if os(iOS)
        if let hostId, let feed = try? await store.loadFleet()?.feeds.first(where: { $0.hostId == hostId }) {
            await recoverActivities(from: feed)
        }
        #endif
        return .result()
    }
}

private func runPermission(hostId: String, taskId: String, permissionId: String,
                           behavior: PermissionResponse.Behavior) async throws {
    defer { WidgetCenter.shared.reloadAllTimelines() }
    do {
        try await IntentExecutor(store: OfflineSnapshotStore()).respond(
            hostId: hostId, taskId: taskId, permissionId: permissionId,
            response: PermissionResponse(agentId: taskId, behavior: behavior))
    } catch {
        try Task.checkCancellation()
        #if os(iOS)
        await updateActivities(hostId: hostId, taskId: taskId, permissionId: permissionId,
                               resolved: (error as? IntentActionError) == .alreadyResolved,
                               feedback: error.localizedDescription)
        #endif
        throw error
    }
    #if os(iOS)
    await updateActivities(hostId: hostId, taskId: taskId, permissionId: permissionId, resolved: true, feedback: nil)
    #endif
}

#if os(iOS)
extension ApprovePermissionIntent: LiveActivityIntent {}
extension DenyPermissionIntent: LiveActivityIntent {}
extension StopTaskIntent: LiveActivityIntent {}
extension RefreshFleetIntent: LiveActivityIntent {}

private func updateActivities(hostId: String, taskId: String? = nil, permissionId: String? = nil,
                              resolved: Bool = false, feedback: String?) async {
    for activity in Activity<ProntoActivityAttributes>.activities
    where activity.attributes.hostId == hostId && (taskId == nil || activity.attributes.taskId == taskId) {
        let content = activity.content
        var state = content.state
        if let permissionId {
            guard state.permissionSummary?.id == permissionId else { continue }
            if resolved {
                state.permissionSummary = nil
                if state.phase == .waitingPermission { state.phase = .running }
            }
        }
        state.intentFeedback = feedback
        await activity.update(ActivityContent(state: state, staleDate: content.staleDate,
                                              relevanceScore: content.relevanceScore))
    }
}

private func recoverActivities(from feed: Feed) async {
    let seenAt = Date.now
    let stamp = Date.ISO8601FormatStyle(includingFractionalSeconds: true)
    for activity in Activity<ProntoActivityAttributes>.activities where activity.attributes.hostId == feed.hostId {
        var state = activity.content.state
        guard activity.activityState == .stale || state.phase == .offline || state.intentFeedback != nil else { continue }
        let taskId = activity.attributes.taskId
        guard let task = [feed.lanes.waiting, feed.lanes.running, feed.lanes.review, feed.lanes.done]
            .lazy.compactMap({ $0.first(where: { $0.id == taskId }) }).first else {
            await activity.end(nil, dismissalPolicy: .immediate)
            continue
        }

        state.lastSeenAt = stamp.format(seenAt)
        state.turnStartedAt = task.turnStartedAt.map { stamp.format($0) }
        state.contextUsageRatio = task.contextUsageRatio
        state.model = task.model.map { String($0.unicodeScalars.prefix(80)) }
        state.branch = task.workspaceName.map { String($0.unicodeScalars.prefix(120)) }
        state.planCompleted = task.planSummary?.completed
        state.planTotal = task.planSummary?.total
        state.planLabel = task.planSummary?.label.map { String($0.unicodeScalars.prefix(80)) }
        state.linesAdded = task.linesAdded
        state.linesRemoved = task.linesRemoved
        let activeSubtasksCount = task.subtaskCounts.running + task.subtaskCounts.waiting
        state.activeSubtasks = activeSubtasksCount > 0 ? activeSubtasksCount : nil
        state.intentFeedback = nil
        state.permissionSummary = nil
        switch task.status {
        case .running: state.phase = .running
        case .waitingPermission:
            state.phase = .waitingPermission
            let permission = task.topPermission ?? feed.pendingPermissions.first { $0.agentId == taskId }
            state.permissionSummary = permission.map { PushPermissionSummary(id: $0.id, kind: $0.kind) }
        case .failed: state.phase = .failed
        case .canceled: state.phase = .canceled
        case .idle, .completed, .archived: state.phase = .completed
        }

        switch state.phase {
        case .running, .waitingPermission:
            let waiting = state.phase == .waitingPermission
            await activity.update(ActivityContent(state: state, staleDate: seenAt.addingTimeInterval(waiting ? 300 : 120),
                                                  relevanceScore: waiting ? 100 : 50))
        default:
            await activity.end(ActivityContent(state: state, staleDate: nil),
                               dismissalPolicy: .after(seenAt.addingTimeInterval(60)))
        }
    }
}
#endif
