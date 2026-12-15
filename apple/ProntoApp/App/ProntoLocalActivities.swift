#if os(iOS) && !targetEnvironment(macCatalyst)
@preconcurrency import ActivityKit // ActivityKit's Activity handle is not Sendable in the SDK.
import Foundation
import Observation
import ProntoModels
import ProntoState
import UIKit
import os

/// Projects the paired fleet's existing feed into Live Activities without APNs.
@MainActor
final class ProntoLocalActivities {
    private typealias LiveActivity = Activity<ProntoActivityAttributes>
    private typealias Content = ActivityContent<ActivityContentState>
    private typealias Receipts = [String: [String: Receipt]]

    private nonisolated struct Receipt: Codable, Equatable {
        let activityID: String
        var turnAnchor: Date
        var offeredPermissionID: String?
        var dismissed: Bool

        init(activityID: String, turnAnchor: Date, offeredPermissionID: String?, dismissed: Bool = false) {
            self.activityID = activityID
            self.turnAnchor = turnAnchor
            self.offeredPermissionID = offeredPermissionID
            self.dismissed = dismissed
        }

        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            activityID = try container.decode(String.self, forKey: .activityID)
            turnAnchor = try container.decode(Date.self, forKey: .turnAnchor)
            offeredPermissionID = try container.decodeIfPresent(String.self, forKey: .offeredPermissionID)
            dismissed = try container.decodeIfPresent(Bool.self, forKey: .dismissed) ?? false
        }
    }

    // Persist both ownership and dismissal suppression: ActivityKit only lists current
    // activities, and a missing push token doesn't prove that an activity is local.
    private static let receiptsKey = "ProntoLocalActivities.receipts.v1"
    private var receipts: Receipts = UserDefaults.standard.data(forKey: ProntoLocalActivities.receiptsKey).flatMap {
        try? PropertyListDecoder().decode(Receipts.self, from: $0)
    } ?? [:]
    private let logger = Logger(subsystem: "app.pronto.client", category: "local-activities")

    func run(services: ProntoAppServices) async {
        let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let activation = Task {
            for await _ in NotificationCenter.default.notifications(named: UIApplication.didBecomeActiveNotification) {
                signal.yield()
            }
        }
        defer { activation.cancel() }

        let observation = Task {
            let inputs = Observations {
                _ = services.verifiedSeedHost
                _ = services.snapshot
                _ = services.reachabilityByHost
            }
            for await _ in inputs { signal.yield() }
        }
        defer { observation.cancel() }

        signal.yield()

        // Serialize ActivityKit writes; no independent foreground/feed reconcilers.
        for await _ in changes {
            guard !Task.isCancelled else { break }
            await reconcile(services: services)
        }
    }

    /// Retire the local fallback before starting APNs registration in a signed build.
    func endOwnedActivities() async {
        guard !receipts.isEmpty else { return }
        for activity in LiveActivity.activities where Self.isLive(activity) {
            guard !Task.isCancelled else { return }
            let attributes = activity.attributes
            guard receipts[attributes.hostId]?[attributes.taskId]?.activityID == activity.id else { continue }
            await activity.end(nil, dismissalPolicy: .immediate)
        }
        receipts.removeAll()
        saveReceipts()
    }

    private func reconcile(services: ProntoAppServices) async {
        let seed = services.verifiedSeedHost
        let snapshot: CachedFleetSnapshot?
        if seed != nil, let store = services.store,
           services.reachabilityByHost.values.contains(where: { $0.status == .connected }) {
            // FleetSync persists the feed before publishing a connected heartbeat, but the
            // service may not yet have copied it off disk. Never start from that old copy.
            do { snapshot = try await store.loadFleet() ?? services.snapshot }
            catch {
                logger.error("Couldn't read the fleet snapshot for Live Activities")
                return
            }
        } else {
            snapshot = services.snapshot
        }
        guard !Task.isCancelled, services.verifiedSeedHost == seed else { return }
        let reachability = services.reachabilityByHost

        var occupied: Set<ProntoTaskKey> = []
        var owned: [ProntoTaskKey: LiveActivity] = [:]
        var observedActivityIDs: Set<String> = []
        for activity in LiveActivity.activities {
            observedActivityIDs.insert(activity.id)
            let key = ProntoTaskKey(hostId: activity.attributes.hostId, taskId: activity.attributes.taskId)
            if Self.isLive(activity) {
                occupied.insert(key)
                if receipts[key.hostId]?[key.taskId]?.activityID == activity.id { owned[key] = activity }
            } else if var receipt = receipts[key.hostId]?[key.taskId], receipt.activityID == activity.id {
                if activity.activityState == .dismissed {
                    receipt.dismissed = true
                    setReceipt(receipt, for: key)
                } else {
                    setReceipt(nil, for: key)
                }
            }
        }

        let paired = seed.map { seed in
            snapshot?.hosts.contains { $0.hostId == seed.hostId && $0.baseUrl == seed.baseURL } == true
        } ?? false
        let fleetHosts = Dictionary(uniqueKeysWithValues: (paired ? snapshot?.hosts ?? [] : []).map { ($0.hostId, $0) })
        var authoritativeHosts: Set<String> = []
        for feed in snapshot?.feeds ?? [] {
            guard !Task.isCancelled, services.verifiedSeedHost == seed else { return }
            let hostID = feed.hostId
            guard let seen = reachability[hostID]?.lastSeenAt,
                  reachability[hostID]?.status == .connected,
                  services.reachabilityByHost[hostID]?.status == .connected,
                  let host = fleetHosts[hostID] else { continue }
            authoritativeHosts.insert(hostID)

            var missing = receipts[hostID].map { Set($0.keys) } ?? []
            let permissionsByTask = Dictionary(
                feed.pendingPermissions
                    .filter { $0.hostId == hostID }
                    .map { ($0.agentId, $0) },
                uniquingKeysWith: { first, _ in first }
            )
            // Pending approvals have priority if the system limits the number of activities.
            for lane in [feed.lanes.waiting, feed.lanes.running, feed.lanes.review, feed.lanes.done] {
                for rawTask in lane where rawTask.hostId == hostID {
                    var task = rawTask
                    if task.topPermission == nil, let fallback = permissionsByTask[task.id] {
                        task.topPermission = fallback
                    }
                    guard !Task.isCancelled, services.verifiedSeedHost == seed else { return }
                    let key = ProntoTaskKey(hostId: hostID, taskId: task.id)
                    missing.remove(task.id)
                    let existing = owned.removeValue(forKey: key)
                    var receipt = receipts[hostID]?[task.id]
                    if let currentReceipt = receipt, !currentReceipt.dismissed,
                       existing == nil, !observedActivityIDs.contains(currentReceipt.activityID) {
                        setReceipt(nil, for: key)
                        receipt = nil
                    }
                    let phase = Self.phase(for: task)
                    let ongoing = phase == .running || phase == .waitingPermission
                    if let existing, let receipt {
                        await apply(task, hostName: host.hostname, phase: phase, seen: seen,
                                    to: existing, receipt: receipt)
                    } else if ongoing, !task.isSubagentReadOnly, !occupied.contains(key),
                              Self.canStart(turn: task.turnStartedAt, after: receipt),
                              UIApplication.shared.applicationState == .active,
                              ActivityAuthorizationInfo().areActivitiesEnabled,
                              services.reachabilityByHost[hostID]?.status == .connected {
                        let state = Self.state(for: task, hostName: host.hostname, phase: phase, seen: seen)
                        do {
                            let started = try LiveActivity.request(
                                attributes: ProntoActivityAttributes(hostId: hostID, taskId: task.id),
                                content: Self.content(state, staleDate: nil), pushType: nil)
                            occupied.insert(key)
                            // A host without an explicit turn start can still prove a later
                            // turn: it must start after this feed, using the same host clock.
                            setReceipt(Receipt(activityID: started.id, turnAnchor: task.turnStartedAt ?? feed.generatedAt,
                                               offeredPermissionID: state.permissionSummary?.id), for: key)
                        } catch {
                            logger.error("Couldn't start a local Live Activity: \(error.localizedDescription, privacy: .public)")
                        }
                    } else if !ongoing, receipt != nil, !occupied.contains(key) {
                        setReceipt(nil, for: key)
                    }
                }
            }
            for taskID in missing {
                guard !Task.isCancelled, services.verifiedSeedHost == seed else { return }
                let key = ProntoTaskKey(hostId: hostID, taskId: taskID)
                if let activity = owned.removeValue(forKey: key) {
                    await activity.end(nil, dismissalPolicy: .immediate)
                }
                setReceipt(nil, for: key)
            }
        }

        for (key, activity) in owned {
            guard !Task.isCancelled, services.verifiedSeedHost == seed else { return }
            if fleetHosts[key.hostId] == nil {
                await activity.end(nil, dismissalPolicy: .immediate)
            } else if !authoritativeHosts.contains(key.hostId),
                      UIApplication.shared.applicationState == .active,
                      let status = reachability[key.hostId]?.status,
                      status == .offline || status == .tailscaleOff {
                let timestamp = Date.now
                let current = activity.content
                var state = current.state
                state.phase = .offline
                await Self.update(activity, from: current, to: Self.content(state, staleDate: nil), at: timestamp)
            }
        }
        guard !Task.isCancelled, services.verifiedSeedHost == seed else { return }
        let unpaired = receipts.keys.filter { fleetHosts[$0] == nil }
        if !unpaired.isEmpty {
            for hostID in unpaired { receipts.removeValue(forKey: hostID) }
            saveReceipts()
        }
    }

    private func apply(_ task: TaskSummary, hostName: String, phase: ActivityPhase, seen: Date,
                       to activity: LiveActivity, receipt: Receipt) async {
        let key = ProntoTaskKey(hostId: task.hostId, taskId: task.id)
        if task.status == .archived || task.isSubagentReadOnly {
            await activity.end(nil, dismissalPolicy: .immediate)
            setReceipt(nil, for: key)
            return
        }

        var state = Self.state(for: task, hostName: hostName, phase: phase, seen: seen)
        if phase != .running && phase != .waitingPermission {
            let dismissal: ActivityUIDismissalPolicy = (phase == .failed || phase == .completed)
                ? .after(.now.addingTimeInterval(300)) : .immediate
            await activity.end(Self.content(state, staleDate: nil), dismissalPolicy: dismissal)
            setReceipt(nil, for: key)
            return
        }

        let timestamp = Date.now
        let current = activity.content
        let started = task.turnStartedAt
        let newTurn = Self.canStart(turn: started, after: receipt)
        let proposedPermissionID = state.permissionSummary?.id
        var updatedReceipt = receipt
        if newTurn, let started {
            updatedReceipt.turnAnchor = started
            updatedReceipt.offeredPermissionID = nil
        }
        if let proposedPermissionID { updatedReceipt.offeredPermissionID = proposedPermissionID }
        if !newTurn {
            // The intent may have removed this permission before the feed sees its resolution.
            if let proposedPermissionID, proposedPermissionID == receipt.offeredPermissionID,
               current.state.permissionSummary == nil {
                state.permissionSummary = nil
                state.phase = .running
            }
            if current.state.phase != .offline,
               state.permissionSummary?.id == current.state.permissionSummary?.id {
                state.intentFeedback = current.state.intentFeedback
            }
        }
        await Self.update(activity, from: current, to: Self.content(state, staleDate: nil), at: timestamp)
        setReceipt(updatedReceipt, for: key)
    }

    private static func phase(for task: TaskSummary) -> ActivityPhase {
        switch task.status {
        case .running: .running
        // The shared store can clear a resolved permission before the next feed changes status.
        case .waitingPermission: task.topPermission == nil ? .running : .waitingPermission
        case .idle, .completed, .archived: .completed
        case .failed: .failed
        case .canceled: .canceled
        }
    }

    private static func state(for task: TaskSummary, hostName: String, phase: ActivityPhase, seen: Date) -> ActivityContentState {
        let permission = task.topPermission.flatMap { request in
            phase == .waitingPermission && !task.isSubagentReadOnly && request.hostId == task.hostId && request.agentId == task.id
                ? PushPermissionSummary(id: request.id, kind: request.kind) : nil
        }
        let activeSubtasksCount = task.subtaskCounts.running + task.subtaskCounts.waiting
        return ActivityContentState(
            hostName: String(hostName.unicodeScalars.prefix(80)),
            title: String(task.title.unicodeScalars.prefix(100)),
            projectName: task.projectName.map { String($0.unicodeScalars.prefix(80)) },
            phase: phase,
            turnStartedAt: task.turnStartedAt?.formatted(.iso8601),
            lastSeenAt: seen.formatted(.iso8601),
            contextUsageRatio: task.contextUsageRatio,
            permissionSummary: permission,
            model: task.model.map { String($0.unicodeScalars.prefix(80)) },
            branch: task.workspaceName.map { String($0.unicodeScalars.prefix(120)) },
            planCompleted: task.planSummary?.completed,
            planTotal: task.planSummary?.total,
            planLabel: task.planSummary?.label.map { String($0.unicodeScalars.prefix(80)) },
            linesAdded: task.linesAdded,
            linesRemoved: task.linesRemoved,
            activeSubtasks: activeSubtasksCount > 0 ? activeSubtasksCount : nil
        )
    }

    private static func content(_ state: ActivityContentState, staleDate: Date?) -> Content {
        let relevance: Double = switch state.phase {
        case .waitingPermission: 100
        case .running: 50
        case .offline, .completed, .failed, .canceled: 0
        }
        return Content(state: state, staleDate: staleDate, relevanceScore: relevance)
    }

    private static func update(_ activity: LiveActivity, from old: Content, to new: Content, at timestamp: Date) async {
        guard old.state != new.state || old.staleDate != new.staleDate || old.relevanceScore != new.relevanceScore else { return }
        // If a direct intent publishes while this projection is in flight, newer content wins.
        await activity.update(new, timestamp: timestamp)
    }

    private static func canStart(turn: Date?, after receipt: Receipt?) -> Bool {
        guard let receipt, receipt.dismissed else { return true }
        return turn.map { $0 > receipt.turnAnchor } ?? false
    }

    private static func isLive(_ activity: LiveActivity) -> Bool {
        switch activity.activityState {
        case .active, .stale, .pending: true
        case .dismissed, .ended: false
        @unknown default: false
        }
    }

    private func setReceipt(_ receipt: Receipt?, for key: ProntoTaskKey) {
        guard receipts[key.hostId]?[key.taskId] != receipt else { return }
        receipts[key.hostId, default: [:]][key.taskId] = receipt
        if receipts[key.hostId]?.isEmpty == true { receipts.removeValue(forKey: key.hostId) }
        saveReceipts()
    }

    private func saveReceipts() {
        do { UserDefaults.standard.set(try PropertyListEncoder().encode(receipts), forKey: Self.receiptsKey) }
        catch { logger.error("Couldn't save local Live Activity ownership") }
    }
}
#endif
