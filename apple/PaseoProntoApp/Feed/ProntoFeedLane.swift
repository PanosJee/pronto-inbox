import Foundation
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Presentation metadata and stable lane ordering for the four active triage lanes.
public enum ProntoFeedLane {
    public static let triageLanes: [TaskSummary.Lane] = [.waiting, .running, .review, .done]

    public static func title(for lane: TaskSummary.Lane) -> String {
        switch lane {
        case .waiting: "Waiting"
        case .running: "Running"
        case .review: "Review"
        case .done: "Done"
        case .archived: "Archived"
        }
    }

    public static func systemImage(for lane: TaskSummary.Lane) -> String {
        switch lane {
        case .waiting: "hourglass"
        case .running: "play.circle"
        case .review: "eye"
        case .done: "checkmark.circle"
        case .archived: "archivebox"
        }
    }

    public static func tint(for lane: TaskSummary.Lane) -> Color {
        switch lane {
        case .waiting: .orange
        case .running: .blue
        case .review: .green
        case .done: .secondary
        case .archived: .secondary
        }
    }

    public static func shortcutKey(for lane: TaskSummary.Lane) -> KeyEquivalent? {
        switch lane {
        case .waiting: "1"
        case .running: "2"
        case .review: "3"
        case .done: "4"
        case .archived: nil
        }
    }

    public static func emptyState(for lane: TaskSummary.Lane) -> (title: String, symbol: String, description: String) {
        switch lane {
        case .waiting:
            ("Nothing Waiting", "checkmark.shield", "Agents waiting on permission approvals or answers will appear here.")
        case .running:
            ("No Active Turns", "bolt.horizontal.circle", "Running agent turns and active parent tasks will appear here.")
        case .review:
            ("All Caught Up", "eye.slash", "Unread finished turns and failed tasks needing review will appear here.")
        case .done:
            ("No Completed Tasks", "checkmark.circle", "Completed tasks from connected and cached hosts will appear here.")
        case .archived:
            ("No Archived Tasks", "archivebox", "Archived tasks are hidden from active triage lanes.")
        }
    }
}

/// A resolved task row in the triage feed combining composite key, host reachability,
/// cached feed timestamp, and any matching pending permission.
public struct ProntoFeedItem: Identifiable, Equatable, Sendable {
    public let key: ProntoTaskKey
    public let task: TaskSummary
    public let host: Host?
    public let reachability: HostReachabilityPresentation
    public let feedGeneratedAt: Date
    public let pendingPermission: PendingPermission?

    public var id: ProntoTaskKey { key }

    public var hostName: String {
        host?.hostname ?? task.hostId
    }

    public var isHostOffline: Bool {
        reachability.status == .offline || reachability.status == .tailscaleOff
    }

    public var isFailed: Bool {
        task.failed || task.status == .failed
    }

    public init(
        task: TaskSummary,
        host: Host?,
        reachability: HostReachabilityPresentation,
        feedGeneratedAt: Date,
        pendingPermission: PendingPermission?
    ) {
        self.key = ProntoTaskKey(hostId: task.hostId, taskId: task.id)
        self.task = task
        self.host = host
        self.reachability = reachability
        self.feedGeneratedAt = feedGeneratedAt
        self.pendingPermission = pendingPermission
    }
}

/// Pure, side-effect-free projection helpers for filtering, counting, sorting, and looking up
/// tasks across one or all hosts.
public enum ProntoFeedQuery {
    public static func scopedFeeds(
        feeds: [Feed],
        selectedHostId: String?
    ) -> [Feed] {
        guard let selectedHostId else { return feeds }
        return feeds.filter { $0.hostId == selectedHostId }
    }

    public static func counts(
        feeds: [Feed],
        selectedHostId: String?
    ) -> LaneCounts {
        let active = scopedFeeds(feeds: feeds, selectedHostId: selectedHostId)
        var waiting = 0
        var running = 0
        var review = 0
        var done = 0
        var archived = 0
        for feed in active {
            waiting += feed.counts.waiting
            running += feed.counts.running
            review += feed.counts.review
            done += feed.counts.done
            archived += feed.counts.archived
        }
        return LaneCounts(waiting: waiting, running: running, review: review, done: done, archived: archived)
    }

    public static func count(for lane: TaskSummary.Lane, in counts: LaneCounts) -> Int {
        switch lane {
        case .waiting: counts.waiting
        case .running: counts.running
        case .review: counts.review
        case .done: counts.done
        case .archived: counts.archived
        }
    }

    public static func items(
        in lane: TaskSummary.Lane,
        feeds: [Feed],
        hosts: [Host],
        reachabilityByHost: [String: HostReachability],
        selectedHostId: String?
    ) -> [ProntoFeedItem] {
        let hostById = Dictionary(uniqueKeysWithValues: hosts.map { ($0.hostId, $0) })
        let activeFeeds = scopedFeeds(feeds: feeds, selectedHostId: selectedHostId)
        var projected: [ProntoFeedItem] = []

        for feed in activeFeeds {
            let tasks = tasks(in: lane, of: feed)
            guard !tasks.isEmpty else { continue }
            let host = hostById[feed.hostId]
            let presentation = reachabilityPresentation(
                hostId: feed.hostId,
                host: host,
                reachabilityByHost: reachabilityByHost
            )
            for task in tasks {
                let permission = resolvePermission(for: task, in: feed)
                projected.append(
                    ProntoFeedItem(
                        task: task,
                        host: host,
                        reachability: presentation,
                        feedGeneratedAt: feed.generatedAt,
                        pendingPermission: permission
                    )
                )
            }
        }

        return sort(projected, for: lane)
    }

    public static func resolveItem(
        for key: ProntoTaskKey,
        feeds: [Feed],
        hosts: [Host],
        reachabilityByHost: [String: HostReachability]
    ) -> ProntoFeedItem? {
        guard let feed = feeds.first(where: { $0.hostId == key.hostId }) else { return nil }
        let lanes: [[TaskSummary]] = [feed.lanes.waiting, feed.lanes.running, feed.lanes.review, feed.lanes.done]
        guard let task = lanes.lazy.compactMap({ $0.first(where: { $0.id == key.taskId }) }).first else {
            return nil
        }
        let host = hosts.first(where: { $0.hostId == key.hostId })
        let presentation = reachabilityPresentation(
            hostId: key.hostId,
            host: host,
            reachabilityByHost: reachabilityByHost
        )
        return ProntoFeedItem(
            task: task,
            host: host,
            reachability: presentation,
            feedGeneratedAt: feed.generatedAt,
            pendingPermission: resolvePermission(for: task, in: feed)
        )
    }

    public static func tasks(in lane: TaskSummary.Lane, of feed: Feed) -> [TaskSummary] {
        switch lane {
        case .waiting: feed.lanes.waiting
        case .running: feed.lanes.running
        case .review: feed.lanes.review
        case .done: feed.lanes.done
        case .archived: []
        }
    }

    private static func resolvePermission(for task: TaskSummary, in feed: Feed) -> PendingPermission? {
        if let top = task.topPermission {
            return top
        }
        return feed.pendingPermissions.first(where: { $0.agentId == task.id })
    }

    private static func reachabilityPresentation(
        hostId: String,
        host: Host?,
        reachabilityByHost: [String: HostReachability]
    ) -> HostReachabilityPresentation {
        if let host {
            return HostReachabilityPresentation(host: host, reachability: reachabilityByHost[hostId])
        }
        let syntheticHost = Host(
            hostId: hostId,
            hostname: hostId,
            dnsName: "",
            baseUrl: URL(string: "https://localhost:6789")!,
            online: false,
            bridgeReachable: false,
            waitingCount: 0,
            runningCount: 0,
            reviewCount: 0
        )
        return HostReachabilityPresentation(host: syntheticHost, reachability: reachabilityByHost[hostId])
    }

    private static func sort(_ items: [ProntoFeedItem], for lane: TaskSummary.Lane) -> [ProntoFeedItem] {
        items.sorted { lhs, rhs in
            switch lane {
            case .waiting:
                let lhsDate = lhs.task.waitingSince ?? lhs.pendingPermission?.requestedAt ?? lhs.feedGeneratedAt
                let rhsDate = rhs.task.waitingSince ?? rhs.pendingPermission?.requestedAt ?? rhs.feedGeneratedAt
                if lhsDate != rhsDate { return lhsDate < rhsDate }
            case .running:
                let lhsDate = lhs.task.turnStartedAt ?? lhs.feedGeneratedAt
                let rhsDate = rhs.task.turnStartedAt ?? rhs.feedGeneratedAt
                if lhsDate != rhsDate { return lhsDate < rhsDate }
            case .review:
                if lhs.isFailed != rhs.isFailed { return lhs.isFailed }
                if lhs.task.unread != rhs.task.unread { return lhs.task.unread }
                let lhsDate = lhs.task.turnEndedAt ?? lhs.feedGeneratedAt
                let rhsDate = rhs.task.turnEndedAt ?? rhs.feedGeneratedAt
                if lhsDate != rhsDate { return lhsDate > rhsDate }
            case .done, .archived:
                let lhsDate = lhs.task.turnEndedAt ?? lhs.feedGeneratedAt
                let rhsDate = rhs.task.turnEndedAt ?? rhs.feedGeneratedAt
                if lhsDate != rhsDate { return lhsDate > rhsDate }
            }
            if lhs.task.hostId != rhs.task.hostId {
                return lhs.task.hostId < rhs.task.hostId
            }
            return lhs.task.id < rhs.task.id
        }
    }
}
