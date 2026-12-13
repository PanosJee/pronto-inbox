import SwiftUI

struct ProntoRootView: View {
    @Environment(ProntoAppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme
    @State private var showsPairing = false
    @State private var inspector = ProntoTaskDetailCoordinator()
    @State private var launchSource: CGRect = .zero
    @State private var launchWaveDone = true
    @State private var launchWavePlayed = false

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
                        .background {
                            GeometryReader { geo in
                                Color.clear.onAppear { launchSource = geo.frame(in: .local) }
                            }
                        }
                    ProgressView("Opening Fleet…")
                        .foregroundStyle(RelayColors.inkSecondary)
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(RelayColors.canvas.ignoresSafeArea())
                .background {
                    GeometryReader { geo in
                        Color.clear.onAppear { launchSource = geo.frame(in: .local) }
                    }
                }
            } else if services.hosts.isEmpty {
                ProntoOnboardingView(onConnected: { _ in finishPairing() })
                    .transition(.opacity)
            } else if !launchWaveDone && RelayWave.isSupported && !reduceMotion {
                Color.clear
                    .onAppear {
                        // Never re-plays: rootPhase can bounce back to 2 if the
                        // cache reloads, but the shell must not flash away again.
                        launchWaveDone = true
                    }
                    .overlay {
                        if !launchWavePlayed {
                            RelayWave.make(
                                style: .taskOpen,
                                isRevealed: true,
                                source: launchSource,
                                onFinish: { launchWavePlayed = true },
                                content: {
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
                                },
                                revealed: {
                                    ProntoAdaptiveShell(
                                        detailProvider: ProntoInspectorDetailProvider(coordinator: inspector),
                                        onAddHost: { showsPairing = true }
                                    )
                                }
                            )
                        } else {
                            shell
                        }
                    }
            } else {
                shell
            }
        }
        .animation(RelayMotion.spring(.spring(response: 0.36, dampingFraction: 0.94), reduceMotion: reduceMotion), value: rootPhase)
        .onChange(of: rootPhase) { _, phase in
            // Enter phase 3 for the first time: play the launch wave from the mark.
            if phase == 3, !launchWavePlayed, !reduceMotion, launchWaveDone, launchSource != .zero {
                launchWaveDone = false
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

    private var shell: some View {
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
