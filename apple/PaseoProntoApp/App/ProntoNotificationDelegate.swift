#if os(iOS)
import Observation
import UIKit
import UserNotifications
import os

@MainActor
@Observable
final class ProntoNotificationState {
    static let shared = ProntoNotificationState()
    fileprivate(set) var alertToken: String?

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

final class ProntoNotificationDelegate: NSObject, UIApplicationDelegate {
    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        ProntoNotificationState.shared.alertToken = deviceToken.hexToken
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: any Error) {
        Logger(subsystem: "app.pronto.client", category: "push-registration")
            .notice("APNs alert registration did not succeed")
    }
}
#endif
