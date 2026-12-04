import SwiftUI

@main
struct PaseoProntoApp: App {
    @State private var services = ProntoAppServices()

    var body: some Scene {
        WindowGroup {
            ProntoRootView()
                .environment(services)
                .task {
                    await services.start()
                }
                .onOpenURL { url in
                    services.handleOpenURL(url)
                }
        }
        #if os(macOS)
        .defaultSize(width: 980, height: 680)
        #endif
    }
}
