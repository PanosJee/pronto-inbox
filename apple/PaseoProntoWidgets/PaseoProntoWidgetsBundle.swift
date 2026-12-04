import AppIntents
import ProntoIntents
import SwiftUI
import WidgetKit

struct PaseoProntoWidgetsIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] {
        [ProntoIntentsPackage.self]
    }
}

@main
struct PaseoProntoWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ProntoFleetStatusWidget()
        PendingApprovalsWidget()
        #if os(iOS) && !targetEnvironment(macCatalyst)
        ProntoLiveActivity()
        #endif
    }
}
