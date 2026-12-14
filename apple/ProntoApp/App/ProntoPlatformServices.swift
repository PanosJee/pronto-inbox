#if os(iOS)
import Foundation
import ProntoModels
#endif

extension ProntoAppServices {
    func runPlatformServices() async {
        #if os(iOS)
        #if DEBUG
        if ProcessInfo.processInfo.environment["PRONTO_QUIET_ALERTS"] == "1" {
            await runActivityLifecycle()
            return
        }
        #endif
        async let localNotifications: Void = ProntoLocalNotifications().run(services: self)
        async let activityLifecycle: Void = runActivityLifecycle()
        _ = await (localNotifications, activityLifecycle)
        #endif
    }

    #if os(iOS)
    private func runActivityLifecycle() async {
        if let configuredEnvironment = DeviceRegistration.Environment.configuredForDevice,
           let bundleID = Bundle.main.bundleIdentifier {
            await ProntoLocalActivities().endOwnedActivities()
            await ProntoPushRegistration(environment: configuredEnvironment, bundleID: bundleID).run(services: self)
        } else {
            await ProntoLocalActivities().run(services: self)
        }
    }
    #endif
}
