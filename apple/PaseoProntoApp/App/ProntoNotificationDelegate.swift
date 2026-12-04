#if os(iOS)
import Foundation
import Observation
import ProntoIntents
import ProntoModels
import ProntoState
import UIKit
@preconcurrency import UserNotifications
import os

@MainActor
@Observable
final class ProntoNotificationState {
    static let shared = ProntoNotificationState()
    fileprivate(set) var alertToken: String?
    var pendingRouteURL: URL?

    func requestRegistration() async {
        do {
            let allowed = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound])
            if allowed, !Task.isCancelled { UIApplication.shared.registerForRemoteNotifications() }
        } catch {
            Logger(subsystem: "app.pronto.client", category: "push-registration")
                .notice("Could not request notification authorization")
        }
    }
}

final class ProntoNotificationDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private let logger = Logger(subsystem: "app.pronto.client", category: "approval-notifications")

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        center.setNotificationCategories(ProntoPermissionNotificationCatalog.makeCategories())
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        ProntoNotificationState.shared.alertToken = deviceToken.hexToken
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        Logger(subsystem: "app.pronto.client", category: "push-registration")
            .notice("APNs alert registration did not succeed")
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let actionIdentifier = response.actionIdentifier
        let rawURL = response.notification.request.content.userInfo["permissionRoute"] as? String
        let categoryIdentifier = response.notification.request.content.categoryIdentifier
        let requestIdentifier = response.notification.request.identifier

        await handleNotificationResponse(
            actionIdentifier: actionIdentifier,
            rawURL: rawURL,
            categoryIdentifier: categoryIdentifier,
            requestIdentifier: requestIdentifier
        )
    }

    @MainActor
    private func handleNotificationResponse(
        actionIdentifier: String,
        rawURL: String?,
        categoryIdentifier: String,
        requestIdentifier: String
    ) async {
        let action: ProntoPermissionNotificationCatalog.Action? =
            actionIdentifier == UNNotificationDefaultActionIdentifier
            ? .open
            : .init(rawValue: actionIdentifier)
        guard let action,
              let rawURL,
              let url = URL(string: rawURL),
              case .permission(let hostID, let taskID, let permissionID) = ProntoRoute(url: url),
              ProntoPermissionNotificationCatalog.permissionCategories.contains(categoryIdentifier) else {
            return
        }

        switch action {
        case .open, .openAnswer:
            ProntoNotificationState.shared.pendingRouteURL = url
        case .approve, .deny, .yes, .no:
            do {
                let store = try OfflineSnapshotStore()
                let fleet = try await store.loadFleet()
                let feed = fleet?.feeds.first(where: { $0.hostId == hostID })
                let summary = feed.flatMap { feed in
                    [feed.lanes.waiting, feed.lanes.running, feed.lanes.review, feed.lanes.done]
                        .lazy.compactMap { $0.first(where: { $0.id == taskID }) }.first
                }
                guard summary?.isSubagentReadOnly != true,
                      let pending = feed?.pendingPermissions.first(where: {
                          $0.id == permissionID && $0.agentId == taskID && $0.hostId == hostID
                      }) else {
                    await reportUnconfirmedDecision()
                    return
                }

                let responsePayload: PermissionResponse
                switch action {
                case .yes, .no:
                    guard let mode = pending.binaryMode,
                          case .binaryQuestion = mode else {
                        ProntoNotificationState.shared.pendingRouteURL = url
                        return
                    }
                    responsePayload = mode.response(agentId: taskID, approve: action == .yes)
                case .approve:
                    guard let mode = pending.binaryMode else {
                        ProntoNotificationState.shared.pendingRouteURL = url
                        return
                    }
                    responsePayload = mode.response(agentId: taskID, approve: true)
                case .deny:
                    responsePayload = PermissionResponse(agentId: taskID, behavior: .deny)
                case .open, .openAnswer:
                    return
                }

                try await IntentExecutor(store: store).respond(
                    hostId: hostID,
                    taskId: taskID,
                    permissionId: permissionID,
                    response: responsePayload
                )
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [requestIdentifier])
            } catch {
                logger.notice("Notification action failed: \(error.localizedDescription, privacy: .private)")
                await reportUnconfirmedDecision()
            }
        }
    }

    private func reportUnconfirmedDecision() async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Decision not confirmed")
        content.body = String(localized: "Open Pronto to check the request before trying again.")
        do {
            try await UNUserNotificationCenter.current().add(
                UNNotificationRequest(identifier: "pronto.permission.feedback", content: content, trigger: nil)
            )
        } catch {
            logger.notice("Could not deliver confirmation feedback notification")
        }
    }
}

@MainActor
final class ProntoLocalNotifications {
    private static let postedKey = "pronto.ios-local-notifications.posted.v1"
    private let center = UNUserNotificationCenter.current()
    private let logger = Logger(subsystem: "app.pronto.client", category: "local-notifications")

    private struct Item: Equatable {
        let route: String
        let kind: PermissionKind
        let readOnly: Bool
        let binaryMode: PendingPermission.BinaryPermissionMode?
        let hasMultipleAnswers: Bool
    }

    func run(services: ProntoAppServices) async {
        var posted = Set(UserDefaults.standard.stringArray(forKey: Self.postedKey) ?? [])
        let (changes, signal) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let observation = Task {
            let inputs = Observations {
                _ = services.feeds
                _ = services.reachabilityByHost
                _ = ProntoNotificationState.shared.alertToken
            }
            for await _ in inputs { signal.yield() }
        }
        defer { observation.cancel() }

        var previous: [Item]?
        for await _ in changes {
            guard !Task.isCancelled else { break }
            let connected = Set(services.reachabilityByHost.compactMap { $0.value.status == .connected ? $0.key : nil })
            let items: [Item] = services.feeds.flatMap { feed in
                feed.pendingPermissions.compactMap { permission -> Item? in
                    guard permission.hostId == feed.hostId, connected.contains(feed.hostId) else { return nil }
                    let task = feed.lanes.waiting.first { $0.hostId == feed.hostId && $0.id == permission.agentId }
                    let route = ProntoRoute.permission(hostId: feed.hostId, taskId: permission.agentId, permissionId: permission.id).url.absoluteString
                    return Item(
                        route: route,
                        kind: permission.kind,
                        readOnly: task?.isSubagentReadOnly ?? true,
                        binaryMode: permission.binaryMode,
                        hasMultipleAnswers: permission.hasMultipleAnswers
                    )
                }
            }
            guard items != previous else { continue }
            previous = items

            let activeIDs = Set(items.map(\.route))
            let resolved = posted.subtracting(activeIDs)
            if !resolved.isEmpty {
                let ids = Array(resolved)
                center.removePendingNotificationRequests(withIdentifiers: ids)
                center.removeDeliveredNotifications(withIdentifiers: ids)
                posted.subtract(resolved)
            }

            // Avoid duplicating notifications when signed APNs delivery is active.
            if ProntoNotificationState.shared.alertToken == nil {
                var settings = await center.notificationSettings()
                if settings.authorizationStatus == .notDetermined,
                   !items.isEmpty,
                   UIApplication.shared.applicationState == .active {
                    _ = try? await center.requestAuthorization(options: [.alert, .sound])
                    settings = await center.notificationSettings()
                }
                if settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional {
                    for item in items where !posted.contains(item.route) {
                        if await notify(item) { posted.insert(item.route) }
                    }
                }
            }
            UserDefaults.standard.set(Array(posted), forKey: Self.postedKey)
        }
    }

    private func notify(_ item: Item) async -> Bool {
        let copy = ProntoPermissionNotificationCatalog.zeroPIIContent(
            readOnly: item.readOnly,
            kind: item.kind,
            binaryMode: item.binaryMode,
            hasMultipleAnswers: item.hasMultipleAnswers
        )
        let content = UNMutableNotificationContent()
        content.title = copy.title
        content.body = copy.body
        content.sound = .default
        content.categoryIdentifier = ProntoPermissionNotificationCatalog.categoryIdentifier(
            readOnly: item.readOnly,
            kind: item.kind,
            binaryMode: item.binaryMode
        )
        content.userInfo = ["permissionRoute": item.route]
        do {
            try await center.add(UNNotificationRequest(identifier: item.route, content: content, trigger: nil))
            return true
        } catch {
            logger.notice("Could not schedule local permission notification")
            return false
        }
    }
}
#endif
