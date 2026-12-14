import Foundation
import Observation
import ProntoModels
import ProntoState
import WidgetKit
import os
#if os(iOS)
import Security
#endif

/// The widget reads the canonical snapshot and the latest explicit connectivity evidence.
/// Bridge heartbeats, unchanged feeds and the widget's own reads do not invalidate its timeline.
struct ProntoWidgetUpdates {
    private struct Fleet: Equatable {
        struct Host: Equatable {
            let id: String
            let counts: LaneCounts?
        }

        let hosts: [Host]
        let status: [String: ReachabilityStatus]
    }

    private struct Approval: Equatable {
        let id: String
        let hostId: String
        let taskId: String
        let kind: PermissionKind
        let requestedAt: Date
        let title: String?
        let readOnly: Bool
    }

    private struct Projection: Equatable {
        let fleet: Fleet
        let approvals: [Approval]
        let feedback: [String: OfflineSnapshotStore.IntentFeedback]

        init(services: ProntoAppServices) {
            let feeds = services.feeds
            let counts = Dictionary(uniqueKeysWithValues: feeds.map { ($0.hostId, $0.counts) })
            fleet = Fleet(hosts: services.hosts.map { Fleet.Host(id: $0.hostId, counts: counts[$0.hostId]) },
                          status: services.reachabilityByHost.mapValues(\.status))
            approvals = feeds.flatMap { feed in
                feed.pendingPermissions.map { permission in
                    let task = feed.lanes.waiting.first { $0.id == permission.agentId }
                    return Approval(id: permission.id, hostId: feed.hostId, taskId: permission.agentId,
                                    kind: permission.kind, requestedAt: permission.requestedAt,
                                    title: task?.title, readOnly: task?.isSubagentReadOnly ?? true)
                }
            }
            feedback = services.intentFeedbackByHost
        }
    }

    func run(services: ProntoAppServices) async {
        guard let store = services.store else { return }
        let useAppGroup = store.location == .appGroup
        #if !os(iOS)
        guard useAppGroup else { return }
        #endif
        let logger = Logger(subsystem: "app.pronto.client", category: "widget-updates")
        let file = store.directory.appending(component: "widget-reachability-v1.json")
        var previous: Projection?
        var writtenStatus: [String: ReachabilityStatus]?
        var writtenShared: WidgetSharedSnapshot?
        for await current in Observations({ Projection(services: services) }) {
            if useAppGroup {
                if current.fleet.status != writtenStatus {
                    do {
                        #if os(iOS)
                        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
                        #else
                        let options: Data.WritingOptions = .atomic
                        #endif
                        try JSONEncoder().encode(current.fleet.status).write(to: file, options: options)
                        writtenStatus = current.fleet.status
                    } catch {
                        logger.error("Could not publish widget reachability evidence")
                    }
                }
            } else {
                #if os(iOS)
                if let snapshot = services.snapshot, !snapshot.feeds.isEmpty {
                    let shared = WidgetSharedSnapshot(
                        snapshot: snapshot,
                        reachability: current.fleet.status,
                        intentFeedback: current.feedback
                    )
                    if shared != writtenShared {
                        let status = WidgetKeychainSnapshotStore.save(shared)
                        if status == errSecSuccess {
                            let firstWrite = writtenShared == nil
                            writtenShared = shared
                            if firstWrite {
                                WidgetCenter.shared.reloadTimelines(ofKind: "app.pronto.client.widget.fleet-status")
                                WidgetCenter.shared.reloadTimelines(ofKind: "app.pronto.client.widget.pending-approvals")
                            }
                        } else {
                            logger.error("Could not publish shared Keychain widget snapshot (OSStatus \(status))")
                        }
                    }
                }
                #endif
            }
            if current.fleet != previous?.fleet {
                WidgetCenter.shared.reloadTimelines(ofKind: "app.pronto.client.widget.fleet-status")
            }
            if current.fleet != previous?.fleet || current.approvals != previous?.approvals || current.feedback != previous?.feedback {
                WidgetCenter.shared.reloadTimelines(ofKind: "app.pronto.client.widget.pending-approvals")
            }
            previous = current
        }
    }
}
