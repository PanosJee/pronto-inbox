import AppIntents
import ProntoIntents
import SwiftUI
import WidgetKit

struct ProntoWidgetsIntentsPackage: AppIntentsPackage {
    static var includedPackages: [any AppIntentsPackage.Type] {
        [ProntoIntentsPackage.self]
    }
}

@main
struct ProntoWidgetsBundle: WidgetBundle {
    var body: some Widget {
        ProntoFleetStatusWidget()
        PendingApprovalsWidget()
        #if os(iOS) && !targetEnvironment(macCatalyst)
        ProntoLiveActivity()
        #endif
    }
}
