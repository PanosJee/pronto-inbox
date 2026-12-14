import SwiftUI

@main
struct ProntoApp: App {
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
        Window("Pronto", id: windowID) {
            mainView
        }
        .defaultSize(width: 980, height: 680)
        .windowToolbarStyle(.unified)

        MenuBarExtra {
            ProntoMenuBarView(triage: macDelegate.triage, notifications: macDelegate.notifications, windowID: windowID)
        } label: {
            ProntoMenuBarLabel(services: services)
        }
        .menuBarExtraStyle(.window)

        Settings {
            ProntoMacSettingsView()
                .environment(services)
        }
        #else
        WindowGroup {
            mainView.task {
                await services.start()
                #if DEBUG
                if let raw = ProcessInfo.processInfo.environment["PRONTO_INITIAL_ROUTE"],
                   let url = URL(string: raw) {
                    services.handleOpenURL(url)
                }
                #endif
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
                    await services.reconnectOfflineHosts()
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

#if os(macOS)
private struct ProntoMacSettingsView: View {
    @Environment(ProntoAppServices.self) private var services
    @State private var showsPairing = false

    var body: some View {
        NavigationStack {
            ProntoHostsView(onAddHost: { showsPairing = true })
        }
        .frame(minWidth: 540, idealWidth: 600, minHeight: 460, idealHeight: 540)
        .sheet(isPresented: $showsPairing) {
            ProntoOnboardingView(
                presentationStyle: .sheet,
                onConnected: { _ in showsPairing = false },
                onCancel: { showsPairing = false }
            )
            .frame(minWidth: 520, idealWidth: 600, minHeight: 540, idealHeight: 680)
        }
    }
}
#endif
