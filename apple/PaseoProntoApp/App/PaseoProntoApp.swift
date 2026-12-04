import SwiftUI

@main
struct PaseoProntoApp: App {
    #if os(iOS)
    @UIApplicationDelegateAdaptor(ProntoNotificationDelegate.self) private var notifications
    @State private var services = ProntoAppServices()
    #elseif os(macOS)
    @NSApplicationDelegateAdaptor(ProntoMacNotificationDelegate.self) private var macDelegate
    private var services: ProntoAppServices { macDelegate.triage.services }
    private let windowID = "pronto-main"
    #endif
    @Environment(\.scenePhase) private var scenePhase

    var body: some Scene {
        #if os(macOS)
        Window("Paseo Pronto", id: windowID) {
            mainView
        }
        .defaultSize(width: 980, height: 680)

        MenuBarExtra {
            ProntoMenuBarView(triage: macDelegate.triage, notifications: macDelegate.notifications, windowID: windowID)
        } label: {
            ProntoMenuBarLabel(services: services)
        }
        .menuBarExtraStyle(.window)
        #else
        WindowGroup {
            mainView.task {
                await services.start()
                await ProntoWidgetUpdates().run(services: services)
            }
        }
        #endif
    }

    private var mainView: some View {
        ProntoRootView()
            .environment(services)
            .onOpenURL { services.handleOpenURL($0) }
            .task(id: scenePhase) {
                // Widget and Shortcut intents may have written the snapshot outside the app.
                if scenePhase == .active, services.isStarted {
                    await services.reloadFromCache()
                }
            }
            #if os(iOS)
            .onChange(of: ProntoNotificationState.shared.pendingRouteURL, initial: true) { _, url in
                guard let url else { return }
                ProntoNotificationState.shared.pendingRouteURL = nil
                services.handleOpenURL(url)
            }
            #endif
    }
}
