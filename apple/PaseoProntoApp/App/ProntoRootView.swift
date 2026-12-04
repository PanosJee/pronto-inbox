import SwiftUI

struct ProntoRootView: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var showsPairing = false
    @State private var inspector = ProntoTaskDetailCoordinator()

    private var rootPhase: Int {
        if services.storeInitializationError != nil { return 0 }
        if !services.hasLoadedInitialCache { return 1 }
        if services.hosts.isEmpty { return 2 }
        return 3
    }

    var body: some View {
        Group {
            if let error = services.storeInitializationError {
                ContentUnavailableView {
                    Label("Offline Storage Unavailable", systemImage: "externaldrive.badge.exclamationmark")
                } description: {
                    Text(error)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RelayColors.canvas.ignoresSafeArea())
            } else if !services.hasLoadedInitialCache {
                VStack(spacing: 12) {
                    Image("RelayMark")
                        .resizable()
                        .scaledToFit()
                        .frame(width: 36, height: 36)
                        .foregroundStyle(Color.accentColor)
                        .accessibilityHidden(true)
                    ProgressView("Opening Fleet…")
                        .foregroundStyle(RelayColors.inkSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RelayColors.canvas.ignoresSafeArea())
            } else if services.hosts.isEmpty {
                ProntoOnboardingView(onConnected: { _ in finishPairing() })
                    .transition(.opacity)
            } else {
                ProntoAdaptiveShell(
                    detailProvider: ProntoInspectorDetailProvider(coordinator: inspector),
                    onAddHost: { showsPairing = true }
                )
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .scale(scale: 0.99)))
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
        .animation(RelayMotion.spring(.spring(response: 0.36, dampingFraction: 0.94), reduceMotion: reduceMotion), value: rootPhase)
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
