#if os(iOS)
import Foundation
import ProntoModels
#endif

extension ProntoAppServices {
    func runPlatformServices() async {
        #if os(iOS)
        if let environment = DeviceRegistration.Environment.configuredForDevice,
           let bundleID = Bundle.main.bundleIdentifier {
            await ProntoLocalActivities().endOwnedActivities()
            await ProntoPushRegistration(environment: environment, bundleID: bundleID).run(services: self)
        } else {
            await ProntoLocalActivities().run(services: self)
        }
        #endif
    }
}
