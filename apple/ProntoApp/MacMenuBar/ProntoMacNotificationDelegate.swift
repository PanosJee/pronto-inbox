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
        let action: ProntoPermissionNotificationCatalog.Action? =
            response.actionIdentifier == UNNotificationDefaultActionIdentifier ? .open : .init(rawValue: response.actionIdentifier)
        guard let action, let rawURL = response.notification.request.content.userInfo["permissionRoute"] as? String,
              ProntoPermissionNotificationCatalog.permissionCategories.contains(response.notification.request.content.categoryIdentifier),
              response.notification.request.identifier == rawURL else { return }
        await handle(action, route: rawURL)
    }

    private func handle(_ action: ProntoPermissionNotificationCatalog.Action, route: String) async {
        guard let url = URL(string: route),
              case .permission(let host, let task, let permission) = ProntoRoute(url: url) else { return }
        let id = ProntoMacTriage.Request.ID(host: host, task: task, permission: permission)
        switch action {
        case .open, .openAnswer:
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
        case .yes, .no:
            do {
                try await triage.respondBinary(id, approve: action == .yes)
            } catch {
                await notifications.reportUnconfirmedDecision()
            }
        }
    }
}

@Observable
final class ProntoMacApprovalNotifications {
    private static let postedKey = "pronto.mac-approval-notifications.posted"

    private let center = UNUserNotificationCenter.current()
    private let logger = Logger(subsystem: "app.pronto.client", category: "approval-notifications")
    private(set) var permission: UNAuthorizationStatus?
    private(set) var authorizationFailed = false

    func registerCategories() {
        center.setNotificationCategories(ProntoPermissionNotificationCatalog.makeCategories())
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
        let copy = ProntoPermissionNotificationCatalog.zeroPIIContent(
            readOnly: request.readOnly,
            kind: request.kind,
            binaryMode: request.binaryMode,
            hasMultipleAnswers: request.hasMultipleAnswers
        )
        let content = UNMutableNotificationContent()
        content.title = copy.title
        content.body = copy.body
        content.categoryIdentifier = ProntoPermissionNotificationCatalog.categoryIdentifier(
            readOnly: request.readOnly,
            kind: request.kind,
            binaryMode: request.binaryMode
        )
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
