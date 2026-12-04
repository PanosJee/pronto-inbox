import SwiftUI

struct ProntoRootView: View {
    @Environment(ProntoAppServices.self) private var services
    @State private var showsPairing = false
    @State private var inspector = ProntoTaskDetailCoordinator()

    var body: some View {
        Group {
            if let error = services.storeInitializationError {
                ContentUnavailableView {
                    Label("Offline Storage Unavailable", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text(error)
                }
            } else if !services.hasLoadedInitialCache {
                ProgressView("Opening Fleet…")
            } else if services.hosts.isEmpty {
                ProntoOnboardingView(onConnected: { _ in finishPairing() })
            } else {
                ProntoAdaptiveShell(
                    detailProvider: ProntoInspectorDetailProvider(coordinator: inspector),
                    onAddHost: { showsPairing = true }
                )
                    .sheet(isPresented: $showsPairing, onDismiss: clearPairingRoute) {
                        ProntoOnboardingView(
                            presentationStyle: .sheet,
                            onConnected: { _ in finishPairing() },
                            onCancel: { showsPairing = false }
                        )
                        #if os(macOS)
                        .frame(minWidth: 520, idealWidth: 600, minHeight: 540, idealHeight: 680)
                        #endif
                    }
            }
        }
        .onChange(of: ProntoTaskDetailSelection(services: services), initial: true) { _, selection in
            inspector.update(selection, services: services)
        }
        .onChange(of: services.activeRoute, initial: true) { _, route in
            if route == .onboarding {
                showsPairing = !services.hosts.isEmpty
            } else if route != nil {
                showsPairing = false
            }
        }
        .onChange(of: services.hasLoadedInitialCache) {
            if services.activeRoute == .onboarding && !services.hosts.isEmpty {
                showsPairing = true
            }
        }
    }

    private func finishPairing() {
        showsPairing = false
        clearPairingRoute()
    }

    private func clearPairingRoute() {
        guard services.activeRoute == .onboarding else { return }
        services.activeRoute = nil
        _ = services.consumePendingOnboardingDraft()
    }
}
