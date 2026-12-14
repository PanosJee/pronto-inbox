import Foundation
import ProntoModels
import ProntoState
import WidgetKit
import os
#if os(macOS)
import Security
#endif

nonisolated struct ProntoFleetStatusEntry: WidgetKit.TimelineEntry, Sendable {
    enum Availability: Sendable { case ready, noSnapshot, sharedStorageUnavailable }
    enum Connection: Sendable { case tailscaleOff, offline, someOffline, partial }

    let date: Date
    let hostCount: Int
    var waitingCount: Int
    var runningCount: Int
    var reviewCount: Int
    let savedAt: Date?
    var availability: Availability = .ready
    var connection: Connection?
    var approvals: [Approval] = []
    var approvalCount = 0
    var isPreview = false

    struct Approval: Sendable, Identifiable {
        struct ID: Hashable, Sendable, Codable {
            let host: String
            let task: String
            let permission: String
        }

        let id: ID
        let title: String
        let note: String?
        let isCommandNote: Bool
        let kind: PermissionKind
        let requestedAt: Date
        let readOnly: Bool
        let offline: Bool
        var failed = false

        static func summarize(_ permission: PendingPermission, taskTitle: String?) -> (note: String?, isCommand: Bool) {
            func clean(_ raw: String?) -> String? {
                guard let raw else { return nil }
                let collapsed = raw
                    .components(separatedBy: .whitespacesAndNewlines)
                    .filter { !$0.isEmpty }
                    .joined(separator: " ")
                return collapsed.isEmpty ? nil : collapsed
            }

            let summary = clean(permission.summary)
            let normalizedTitle = clean(taskTitle)?.lowercased()
            let distinctSummary = summary.flatMap { $0.lowercased() == normalizedTitle ? nil : $0 }

            switch permission.kind {
            case .command:
                if let command = clean(permission.command) {
                    return (command, true)
                }
                return (distinctSummary ?? summary, false)
            case .diff:
                if let path = firstDiffPath(permission.diff) {
                    if let distinctSummary, !distinctSummary.localizedCaseInsensitiveContains(path) {
                        return ("\(path) · \(distinctSummary)", false)
                    }
                    return ("Edit \(path)", false)
                }
                return (distinctSummary ?? summary, false)
            case .question:
                if let prompt = clean(permission.questions?.first?.prompt) {
                    return (prompt, false)
                }
                return (distinctSummary ?? summary, false)
            case .other:
                return (distinctSummary ?? summary, false)
            }
        }

        private static func firstDiffPath(_ diff: String?) -> String? {
            guard let diff else { return nil }
            for line in diff.split(whereSeparator: \.isNewline) {
                if line.hasPrefix("+++ ") {
                    var path = String(line.dropFirst(4)).trimmingCharacters(in: .whitespaces)
                    if path.hasPrefix("b/") { path = String(path.dropFirst(2)) }
                    if !path.isEmpty, path != "/dev/null" { return path }
                }
            }
            return nil
        }
        var permissionURL: URL {
            URL(string: "pronto://permission")!.appending(component: id.host)
                .appending(component: id.task).appending(component: id.permission)
        }

        var taskURL: URL {
            URL(string: "pronto://task")!.appending(component: id.host).appending(component: id.task)
        }
    }

    static var empty: Self { unavailable(.noSnapshot) }

    static func unavailable(_ reason: Availability) -> Self {
        Self(date: .now, hostCount: 0, waitingCount: 0, runningCount: 0, reviewCount: 0,
             savedAt: nil, availability: reason)
    }

    static func preview(approvals: Bool, offline: Bool = false) -> Self {
        let now = Date.now
        var entry = Self(date: now, hostCount: 2, waitingCount: 3, runningCount: 5, reviewCount: 1,
                         savedAt: now.addingTimeInterval(-240), connection: offline ? .offline : nil,
                         isPreview: true)
        if approvals {
            entry.approvals = [
                Approval(id: .init(host: "preview", task: "edit", permission: "one"),
                         title: "Update the release notes",
                         note: "notes.txt · Update changelog for v0.2",
                         isCommandNote: false,
                         kind: .diff,
                         requestedAt: now.addingTimeInterval(-180), readOnly: false, offline: offline),
                Approval(id: .init(host: "preview", task: "check", permission: "two"),
                         title: "Verify build & tests",
                         note: "swift test && xcodebuild build",
                         isCommandNote: true,
                         kind: .command,
                         requestedAt: now.addingTimeInterval(-90), readOnly: false, offline: offline),
                Approval(id: .init(host: "preview", task: "branch", permission: "three"),
                         title: "Confirm release target",
                         note: "Deploy to staging or production?",
                         isCommandNote: false,
                         kind: .question,
                         requestedAt: now, readOnly: false, offline: offline)
            ]
            entry.approvalCount = entry.approvals.count
        }
        return entry
    }
}

nonisolated struct ProntoWidgetProvider: TimelineProvider {
    let includesApprovals: Bool
    private let logger = Logger(subsystem: "app.pronto.client", category: "widgets")

    func placeholder(in context: Context) -> ProntoFleetStatusEntry {
        .preview(approvals: includesApprovals)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (ProntoFleetStatusEntry) -> Void) {
        if context.isPreview {
            completion(placeholder(in: context))
        } else {
            Task { await completion(loadEntry()) }
        }
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<ProntoFleetStatusEntry>) -> Void) {
        Task {
            let entry = await loadEntry()
            // App-side changes request a targeted reload. The budgeted refresh also catches
            // changes made while Pronto was not running. A provider never requests a reload.
            let policy: TimelineReloadPolicy = entry.availability == .sharedStorageUnavailable
                ? .never : .after(entry.date.addingTimeInterval(900))
            completion(Timeline(entries: [entry], policy: policy))
        }
    }

    private func loadEntry() async -> ProntoFleetStatusEntry {
        let identifier = OfflineSnapshotStore.appGroupIdentifier
        #if os(macOS)
        // Ad-hoc desktop builds intentionally omit this entitlement. Do not look up or
        // access a Group Container (or the app's private Application Support) in that case.
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String],
              groups.contains(identifier) else { return .unavailable(.sharedStorageUnavailable) }
        #endif
        if let directory = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: identifier) {
            do {
                let store = try OfflineSnapshotStore(directory: directory)
                guard let snapshot = try await store.loadFleet(), !snapshot.feeds.isEmpty else { return .empty }
                // v1 sidecar written only by the app's reachability observer, not inferred from timestamps or VPN interfaces.
                let signals = directory.appending(component: "widget-reachability-v1.json")
                let status = (try? JSONDecoder().decode([String: ReachabilityStatus].self, from: Data(contentsOf: signals))) ?? [:]
                var feedbackByHost: [String: OfflineSnapshotStore.IntentFeedback] = [:]
                if includesApprovals {
                    for host in snapshot.hosts {
                        if let feedback = try? await store.loadIntentFeedback(hostId: host.hostId) {
                            feedbackByHost[host.hostId] = feedback
                        }
                    }
                }
                return project(snapshot, status: status, feedbackByHost: feedbackByHost)
            } catch {
                logger.error("Could not read the App Group fleet snapshot: \(error.localizedDescription, privacy: .public)")
                #if !os(iOS)
                return .unavailable(.sharedStorageUnavailable)
                #endif
            }
        }

        #if os(iOS)
        switch WidgetKeychainSnapshotStore.load() {
        case .loaded(let shared):
            guard !shared.snapshot.feeds.isEmpty else { return .empty }
            return project(shared.snapshot, status: shared.reachability, feedbackByHost: shared.intentFeedback)
        case .empty:
            return .empty
        case .unavailable(let status):
            logger.error("Shared Keychain widget snapshot unavailable (OSStatus \(status))")
            return .unavailable(.sharedStorageUnavailable)
        }
        #else
        return .unavailable(.sharedStorageUnavailable)
        #endif
    }

    private func project(_ snapshot: CachedFleetSnapshot, status: [String: ReachabilityStatus],
                         feedbackByHost: [String: OfflineSnapshotStore.IntentFeedback]) -> ProntoFleetStatusEntry {
        var entry = ProntoFleetStatusEntry(date: .now, hostCount: snapshot.hosts.count, waitingCount: 0,
                                           runningCount: 0, reviewCount: 0, savedAt: snapshot.savedAt)
        let offlineCount = snapshot.hosts.count { isOffline(status[$0.hostId]) }
        if !snapshot.hosts.isEmpty, snapshot.hosts.allSatisfy({ status[$0.hostId] == .tailscaleOff }) {
            entry.connection = .tailscaleOff
        } else if !snapshot.hosts.isEmpty, offlineCount == snapshot.hosts.count {
            entry.connection = .offline
        }
        for feed in snapshot.feeds {
            entry.waitingCount += feed.counts.waiting
            entry.runningCount += feed.counts.running
            entry.reviewCount += feed.counts.review
            guard includesApprovals, snapshot.hosts.contains(where: { $0.hostId == feed.hostId }) else { continue }
            for permission in feed.pendingPermissions where permission.hostId == feed.hostId {
                entry.approvalCount += 1
                // Keep only the oldest three requests that can appear in the large family.
                let index = entry.approvals.firstIndex { $0.requestedAt > permission.requestedAt } ?? entry.approvals.endIndex
                guard index < 3 else { continue }
                let task = feed.lanes.waiting.first { $0.id == permission.agentId && $0.hostId == feed.hostId }
                let id = ProntoFleetStatusEntry.Approval.ID(host: feed.hostId, task: permission.agentId, permission: permission.id)
                let noteInfo = ProntoFleetStatusEntry.Approval.summarize(permission, taskTitle: task?.title)
                entry.approvals.insert(.init(id: id, title: task?.title ?? "Permission request",
                                             note: noteInfo.note, isCommandNote: noteInfo.isCommand,
                                             kind: permission.kind,
                                             requestedAt: permission.requestedAt, readOnly: task?.isSubagentReadOnly ?? true,
                                             offline: isOffline(status[feed.hostId])), at: index)
                if entry.approvals.count > 3 { entry.approvals.removeLast() }
            }
        }
        for index in entry.approvals.indices {
            let request = entry.approvals[index]
            if let feedback = feedbackByHost[request.id.host],
               feedback.taskId == request.id.task, feedback.recordedAt >= request.requestedAt {
                entry.approvals[index].failed = true
            }
        }
        return entry
    }

    private func isOffline(_ status: ReachabilityStatus?) -> Bool {
        status == .offline || status == .tailscaleOff
    }
}
