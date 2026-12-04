#if os(macOS)
import AppKit
import Observation
import ProntoModels
import ProntoState
import UserNotifications
import os

final class ProntoMacNotificationDelegate: NSObject, NSApplicationDelegate, UNUserNotificationCenterDelegate {
    let triage = ProntoMacTriage(services: ProntoAppServices())
    let notifications = ProntoMacApprovalNotifications()
    private var widgetTask: Task<Void, Never>?
    private var notificationTask: Task<Void, Never>?

    func applicationWillFinishLaunching(_ notification: Notification) {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        notifications.registerCategories()
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        widgetTask = Task {
            await triage.services.start()
            await ProntoWidgetUpdates().run(services: triage.services)
        }
        notificationTask = Task { await notifications.run(triage: triage) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        widgetTask?.cancel()
        notificationTask?.cancel()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        // Read the system callback on its own executor; only carry the typed route and action into the app.
        let action: ProntoMacApprovalNotifications.Action? =
            response.actionIdentifier == UNNotificationDefaultActionIdentifier ? .open : .init(rawValue: response.actionIdentifier)
        guard let action, let rawURL = response.notification.request.content.userInfo["permissionRoute"] as? String,
              ProntoMacApprovalNotifications.permissionCategories.contains(response.notification.request.content.categoryIdentifier),
              response.notification.request.identifier == rawURL else { return }
        await handle(action, route: rawURL)
    }

    private func handle(_ action: ProntoMacApprovalNotifications.Action, route: String) async {
        guard let url = URL(string: route),
              case .permission(let host, let task, let permission) = ProntoRoute(url: url) else { return }
        let id = ProntoMacTriage.Request.ID(host: host, task: task, permission: permission)
        switch action {
        case .open:
            do {
                _ = try await NSWorkspace.shared.open([id.route.url], withApplicationAt: Bundle.main.bundleURL, configuration: .init())
            } catch {
                triage.feedback = String(localized: "Could not open the request window.")
            }
        case .approve, .deny:
            do {
                try await triage.respond(id, behavior: action == .approve ? .allow : .deny)
            } catch {
                await notifications.reportUnconfirmedDecision()
            }
        }
    }
}

@Observable
final class ProntoMacApprovalNotifications {
    nonisolated enum Action: String {
        case approve = "pronto.permission.approve"
        case deny = "pronto.permission.deny"
        case open
    }

    nonisolated private static let approvalCategory = "pronto.permission"
    nonisolated private static let questionCategory = "pronto.permission.question"
    nonisolated private static let reviewCategory = "pronto.permission.review"
    nonisolated static let permissionCategories: Set<String> = [approvalCategory, questionCategory, reviewCategory]
    private static let postedKey = "pronto.mac-approval-notifications.posted"

    private let center = UNUserNotificationCenter.current()
    private let logger = Logger(subsystem: "app.pronto.client", category: "approval-notifications")
    private(set) var permission: UNAuthorizationStatus?
    private(set) var authorizationFailed = false

    func registerCategories() {
        let approve = UNNotificationAction(identifier: Action.approve.rawValue, title: String(localized: "Approve"), options: .authenticationRequired)
        let deny = UNNotificationAction(identifier: Action.deny.rawValue, title: String(localized: "Deny"), options: [.authenticationRequired, .destructive])
        center.setNotificationCategories([
            UNNotificationCategory(identifier: Self.approvalCategory, actions: [approve, deny], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.questionCategory, actions: [deny], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: Self.reviewCategory, actions: [], intentIdentifiers: [], options: [])
        ])
    }

    func updateAuthorization() async {
        permission = await center.notificationSettings().authorizationStatus
    }

    func requestAuthorization() async {
        authorizationFailed = false
        do {
            _ = try await center.requestAuthorization(options: .alert)
            await updateAuthorization()
        } catch {
            authorizationFailed = true
            logger.error("Could not request macOS notification authorization")
        }
    }

    private struct Queue: Equatable {
        let pending: [ProntoMacTriage.Request]
        let connected: Set<String>
        let authorization: UNAuthorizationStatus?
    }

    func run(triage: ProntoMacTriage) async {
        await updateAuthorization()
        var posted = Set(UserDefaults.standard.stringArray(forKey: Self.postedKey) ?? [])
        var previous: Queue?
        let changes = Observations {
            let services = triage.services
            let connected = Set(services.reachabilityByHost.compactMap { $0.value.status == .connected ? $0.key : nil })
            return services.hasLoadedInitialCache ? Queue(pending: triage.requests, connected: connected, authorization: self.permission) : nil
        }
        for await state in changes {
            guard let queue = state, queue != previous else { continue }
            previous = queue
            let pending = Set(queue.pending.map(\.id.notificationID))
            let resolved = posted.subtracting(pending)
            if !resolved.isEmpty {
                let identifiers = Array(resolved)
                center.removePendingNotificationRequests(withIdentifiers: identifiers)
                center.removeDeliveredNotifications(withIdentifiers: identifiers)
                posted.subtract(resolved)
            }
            if queue.authorization == .authorized || queue.authorization == .provisional {
                for request in queue.pending where queue.connected.contains(request.id.host) && !posted.contains(request.id.notificationID) {
                    if await notify(request) { posted.insert(request.id.notificationID) }
                }
            }
            UserDefaults.standard.set(Array(posted), forKey: Self.postedKey)
        }
    }

    private func notify(_ request: ProntoMacTriage.Request) async -> Bool {
        // Never put task titles, hostnames, commands, diffs, questions or prompts in Notification Center.
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Paseo permission requested")
        content.body = String(localized: "Open Pronto to review the request.")
        content.categoryIdentifier = request.readOnly ? Self.reviewCategory : (request.kind == .question ? Self.questionCategory : Self.approvalCategory)
        let route = request.id.notificationID
        content.userInfo = ["permissionRoute": route]
        do {
            try await center.add(UNNotificationRequest(identifier: route, content: content, trigger: nil))
            return true
        } catch {
            logger.error("Could not deliver macOS approval notification")
            return false
        }
    }

    func reportUnconfirmedDecision() async {
        let content = UNMutableNotificationContent()
        content.title = String(localized: "Decision not confirmed")
        content.body = String(localized: "Open Pronto to check the request before trying again.")
        do {
            try await center.add(UNNotificationRequest(identifier: "pronto.permission.feedback", content: content, trigger: nil))
        } catch {
            logger.error("Could not deliver macOS approval feedback notification")
        }
    }
}
#endif
