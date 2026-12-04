import ProntoClient
import ProntoModels
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Zero-login seed host pairing view reusable as both the standalone first-run experience
/// and an in-app sheet (for Hosts and adaptive shell).
public struct ProntoOnboardingView: View {
    public enum PresentationStyle: Sendable {
        case standalone
        case sheet
    }

    @Environment(ProntoAppServices.self) private var services
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private let presentationStyle: PresentationStyle
    private let initialDraft: ProntoOnboardingDraft?
    private let onConnected: ((CachedFleetSnapshot) -> Void)?
    private let onCancel: (() -> Void)?

    @State private var seedInput = ""
    @State private var tailnetInput = ""
    @State private var portInput = ""
    @State private var unverifiedSource: ProntoOnboardingDraft.Source?
    @State private var isConnecting = false
    @State private var connectionError: String?
    @State private var qrParseError: String?
    @State private var showAdvancedFields = false
    @State private var showSetupCommand = false
    @State private var copiedCommand = false
    @State private var connectedCue = false
    @State private var networkSignals = ProntoNetworkSignalMonitor()
    #if os(iOS)
    @State private var isPresentingScanner = false
    #endif
    @ScaledMetric(relativeTo: .title) private var brandMarkSize: CGFloat = 38

    public init(
        presentationStyle: PresentationStyle = .standalone,
        initialDraft: ProntoOnboardingDraft? = nil,
        onConnected: ((CachedFleetSnapshot) -> Void)? = nil,
        onCancel: (() -> Void)? = nil
    ) {
        self.presentationStyle = presentationStyle
        self.initialDraft = initialDraft
        self.onConnected = onConnected
        self.onCancel = onCancel
    }

    private var knownTailnetSuffix: String? {
        TailnetSuffixStore.inferKnownSuffix(verifiedSeedHost: services.verifiedSeedHost)
    }

    private var resolution: SeedAddressResolution {
        SeedAddressParser.resolve(
            seed: seedInput,
            tailnetInput: tailnetInput,
            portInput: portInput,
            knownTailnetSuffix: knownTailnetSuffix
        )
    }

    private var seedLooksLikeLoopback: Bool {
        let trimmed = seedInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return trimmed.contains("127.0.0.1") || trimmed.contains("localhost") || trimmed.contains("::1")
    }

    private var showsTailscaleNotice: Bool {
        !networkSignals.tailscaleTunnelDetected && !seedLooksLikeLoopback
    }

    private var setupCommand: String {
        "tailscale serve --bg --https=6789 http://127.0.0.1:6789"
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    editorialHeader

                    if let unverifiedSource {
                        reviewRequiredCallout(for: unverifiedSource)
                            .transition(bannerTransition)
                    }

                    if networkSignals.pathStatus == .unsatisfied {
                        networkOfflineNote
                            .transition(bannerTransition)
                    } else if showsTailscaleNotice {
                        tailscaleVPNNotice
                            .transition(bannerTransition)
                    }

                    addressCard

                    actionSection

                    setupGuideSection
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 24)
                .frame(maxWidth: 560, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .background(RelayColors.canvas.ignoresSafeArea())
            .navigationTitle(presentationStyle == .standalone ? "" : "Pair Bridge Host")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(presentationStyle == .standalone ? .hidden : .visible, for: .navigationBar)
            #endif
            .toolbar {
                if presentationStyle == .sheet, let onCancel {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel", action: onCancel)
                            .disabled(isConnecting)
                    }
                }
            }
        }
        .animation(RelayMotion.spring(RelayMotion.banner, reduceMotion: reduceMotion), value: resolution)
        .animation(RelayMotion.spring(RelayMotion.banner, reduceMotion: reduceMotion), value: showsTailscaleNotice)
        .animation(RelayMotion.spring(RelayMotion.banner, reduceMotion: reduceMotion), value: connectionError != nil)
        .animation(RelayMotion.spring(RelayMotion.snappy, reduceMotion: reduceMotion), value: showAdvancedFields)
        .sensoryFeedback(.success, trigger: connectedCue)
        .sensoryFeedback(.success, trigger: copiedCommand)
        .task {
            networkSignals.start()
            applyDraftIfPresent(services.consumePendingOnboardingDraft() ?? initialDraft)
        }
        .onDisappear {
            networkSignals.stop()
        }
        .onChange(of: services.pendingOnboardingDraft) { _, newDraft in
            if !isConnecting, newDraft != nil {
                applyDraftIfPresent(services.consumePendingOnboardingDraft())
            }
        }
        .onChange(of: resolution) { _, next in
            if case .needsTailnetSuffix = next, !showAdvancedFields {
                showAdvancedFields = true
            }
        }
        .interactiveDismissDisabled(isConnecting)
        #if os(iOS)
        .sheet(isPresented: $isPresentingScanner) {
            QRCodeScannerSheet { rawPayload in
                handleQRPayload(rawPayload)
            }
        }
        #endif
    }

    private var bannerTransition: AnyTransition {
        if reduceMotion {
            return .opacity
        }
        return .move(edge: .top).combined(with: .opacity)
    }

    private var editorialHeader: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Image("RelayMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: brandMarkSize, height: brandMarkSize)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)

                Text("Paseo Pronto")
                    .font(.system(.largeTitle, design: .serif, weight: .semibold))
                    .tracking(-0.6)
                    .foregroundStyle(RelayColors.inkPrimary)
                    .accessibilityAddTraits(.isHeader)
            }

            Text("Pair directly over your private tailnet. Pronto verifies one bridge host and discovers your sibling hosts with zero accounts.")
                .font(.subheadline)
                .foregroundStyle(RelayColors.inkSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private var tailscaleVPNNotice: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "network.slash")
                    .font(.headline)
                    .foregroundStyle(RelayColors.waiting)
                    .accessibilityHidden(true)

                VStack(alignment: .leading, spacing: 3) {
                    Text("Tailscale VPN not detected")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RelayColors.inkPrimary)
                    Text("If your bridge runs over Tailscale, connect Tailscale first—or verify your address below. Some VPN configurations don’t expose tunnel interfaces locally.")
                        .font(.footnote)
                        .foregroundStyle(RelayColors.inkSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }

            HStack(spacing: 10) {
                if networkSignals.canOpenTailscaleApp {
                    Button {
                        Task { await networkSignals.openTailscaleApp() }
                    } label: {
                        Label("Open Tailscale", systemImage: "arrow.up.forward.app")
                    }
                    .buttonStyle(RelaySecondaryButtonStyle(compact: true))
                }

                Button("Check Again", systemImage: "arrow.clockwise") {
                    networkSignals.refreshSignals()
                }
                .buttonStyle(RelaySecondaryButtonStyle(compact: true))
            }

            if networkSignals.tailscaleOpenFailed {
                Text("Couldn’t open Tailscale. Switch to the Tailscale app to connect, then check again.")
                    .font(.caption)
                    .foregroundStyle(RelayColors.inkSecondary)
            }
        }
        .relayCardSurface(cornerRadius: 14, padding: 14)
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(RelayColors.waiting.opacity(0.38), lineWidth: 1)
                .allowsHitTesting(false)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pronto.onboarding.tailscaleNotice")
    }

    private func reviewRequiredCallout(for source: ProntoOnboardingDraft.Source) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: source == .qrCode ? "qrcode.viewfinder" : "link")
                .font(.headline)
                .foregroundStyle(Color.accentColor)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(source == .qrCode ? "Review scanned QR address" : "Review deep-linked address")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RelayColors.inkPrimary)
                Text("Confirm the address below, then tap Verify & Connect.")
                    .font(.footnote)
                    .foregroundStyle(RelayColors.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RelayColors.lavenderMist, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var networkOfflineNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wifi.slash")
                .foregroundStyle(RelayColors.waiting)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text("No network path detected")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RelayColors.inkPrimary)
                Text("Check Wi-Fi, cellular, or Tailscale connectivity before pairing a bridge.")
                    .font(.footnote)
                    .foregroundStyle(RelayColors.inkSecondary)
            }
        }
        .relayCardSurface(cornerRadius: 14, padding: 14)
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(RelayColors.waiting.opacity(0.38), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }

    private var addressCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Bridge Host, URL, or Service")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(RelayColors.inkPrimary)

                TextField(
                    "mac-mini, svc:paseo, or https://…",
                    text: $seedInput
                )
                .textFieldStyle(.plain)
                .font(.body)
                .foregroundStyle(RelayColors.inkPrimary)
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .background(RelayColors.surfaceSunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(RelayColors.hairline, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .textContentType(.URL)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .autocorrectionDisabled()
                .disabled(isConnecting)
                .accessibilityLabel("Bridge address")
                .accessibilityIdentifier("pronto.onboarding.seedField")

                Text("Accepts a MagicDNS host, Tailscale Service (svc:name), or full bridge URL.")
                    .font(.caption)
                    .foregroundStyle(RelayColors.inkSecondary)
            }

            DisclosureGroup("Advanced (Tailnet & Port)", isExpanded: $showAdvancedFields) {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Tailnet Suffix")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RelayColors.inkPrimary)
                            Spacer()
                            if case .needsTailnetSuffix = resolution {
                                Text("Required for TLS")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(RelayColors.waiting)
                            } else if let knownTailnetSuffix, tailnetInput.isEmpty {
                                Text("Using \(knownTailnetSuffix)")
                                    .font(.caption2)
                                    .foregroundStyle(RelayColors.inkSecondary)
                            } else {
                                Text("Optional for full URLs")
                                    .font(.caption2)
                                    .foregroundStyle(RelayColors.inkSecondary)
                            }
                        }

                        TextField(
                            knownTailnetSuffix ?? "tail1234.ts.net",
                            text: $tailnetInput
                        )
                        .textFieldStyle(.plain)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 10)
                        .background(RelayColors.surfaceSunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .strokeBorder(RelayColors.hairline, lineWidth: 1)
                                .allowsHitTesting(false)
                        }
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .keyboardType(.URL)
                        #endif
                        .autocorrectionDisabled()
                        .accessibilityLabel("Tailnet suffix")
                        .disabled(isConnecting)
                        .accessibilityIdentifier("pronto.onboarding.tailnetField")
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text("Port Override")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(RelayColors.inkPrimary)
                            Spacer()
                            Text("Defaults to 6789")
                                .font(.caption2)
                                .foregroundStyle(RelayColors.inkSecondary)
                        }

                        TextField("6789", text: $portInput)
                            .textFieldStyle(.plain)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .background(RelayColors.surfaceSunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(RelayColors.hairline, lineWidth: 1)
                                    .allowsHitTesting(false)
                            }
                            #if os(iOS)
                            .keyboardType(.numberPad)
                            #endif
                            .autocorrectionDisabled()
                            .accessibilityLabel("Port override")
                            .disabled(isConnecting)
                            .accessibilityIdentifier("pronto.onboarding.portField")
                    }
                }
                .padding(.top, 10)
            }
            .font(.footnote.weight(.medium))
            .foregroundStyle(RelayColors.inkSecondary)

            if resolution != .empty {
                Divider()
                    .overlay(RelayColors.hairline)

                resolutionStatusView
            }
        }
        .relayCardSurface(cornerRadius: 16, padding: 16)
    }

    @ViewBuilder
    private var resolutionStatusView: some View {
        switch resolution {
        case .empty:
            EmptyView()

        case let .resolved(resolved):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: resolved.isLoopbackHTTP ? "desktopcomputer" : "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RelayColors.review)
                    Text(resolvedTitle(for: resolved))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(RelayColors.inkSecondary)
                }

                Text(resolved.url.absoluteString)
                    .font(.callout.monospaced())
                    .foregroundStyle(RelayColors.inkPrimary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("pronto.onboarding.resolvedURL")

                if resolved.usedInferredSuffix, let suffix = resolved.appliedTailnetSuffix {
                    Text("Expanded using tailnet suffix \(suffix).")
                        .font(.caption)
                        .foregroundStyle(RelayColors.inkSecondary)
                }
            }

        case let .needsTailnetSuffix(hostLabel, isService, port):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.trianglebadge.exclamationmark")
                    .foregroundStyle(RelayColors.waiting)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tailnet suffix required for TLS verification")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(RelayColors.waiting)
                    Text(
                        isService
                            ? "Enter your tailnet suffix (such as tail1234.ts.net) to resolve \(hostLabel) on port \(port) with a valid HTTPS certificate."
                            : "Short MagicDNS names like \(hostLabel) require your tailnet suffix (such as tail1234.ts.net) for valid TLS on port \(port)."
                    )
                    .font(.footnote)
                    .foregroundStyle(RelayColors.inkSecondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

        case let .invalid(message):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(RelayColors.waiting)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(RelayColors.waiting)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func resolvedTitle(for resolved: ResolvedSeedAddress) -> String {
        switch resolved.kind {
        case .httpsBridge:
            "HTTPS endpoint"
        case .tailscaleService(let name):
            "Tailscale Service: \(name)"
        case .localLoopback:
            "Loopback HTTP · Local Bridge"
        }
    }

    private var actionSection: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let qrParseError {
                Label(qrParseError, systemImage: "qrcode")
                    .font(.footnote)
                    .foregroundStyle(RelayColors.waiting)
            }

            if let connectionError {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "xmark.octagon")
                            .foregroundStyle(RelayColors.danger)
                        Text(connectionError)
                            .font(.footnote)
                            .foregroundStyle(RelayColors.danger)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if networkSignals.canOpenTailscaleApp {
                        Button("Open Tailscale", systemImage: "arrow.up.forward.app") {
                            Task { await networkSignals.openTailscaleApp() }
                        }
                        .buttonStyle(RelaySecondaryButtonStyle(compact: true))
                    }

                    Text(networkSignals.tailscaleOpenFailed
                        ? "Couldn’t open Tailscale. Open it manually, then retry."
                        : "Check that Tailscale is connected and the Paseo bridge is running on your host.")
                            .font(.caption)
                            .foregroundStyle(RelayColors.inkSecondary)
                }
                .relayCardSurface(cornerRadius: 12, padding: 12)
                .overlay {
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(RelayColors.danger.opacity(0.32), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }

            HStack(spacing: 12) {
                Button {
                    submitConnection()
                } label: {
                    HStack(spacing: 8) {
                        if isConnecting {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        }
                        Text(isConnecting ? "Verifying Bridge…" : "Verify & Connect")
                    }
                    .contentTransition(.opacity)
                    .frame(maxWidth: .infinity)
                }
                .buttonStyle(RelayPrimaryButtonStyle(compact: false, fullWidth: true))
                .disabled(isConnecting || services.isRefreshing || resolution.resolvedAddress == nil)
                .accessibilityIdentifier("pronto.onboarding.connectButton")

                #if os(iOS)
                Button {
                    qrParseError = nil
                    isPresentingScanner = true
                } label: {
                    Label("Scan QR", systemImage: "qrcode.viewfinder")
                }
                .buttonStyle(RelaySecondaryButtonStyle(compact: false))
                .disabled(isConnecting)
                .accessibilityIdentifier("pronto.onboarding.scanQRButton")
                #endif
            }
        }
    }

    private var setupGuideSection: some View {
        DisclosureGroup("Host Bridge Setup Command", isExpanded: $showSetupCommand) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Run this on your Paseo host after installing the Paseo Pronto bridge plugin:")
                    .font(.footnote)
                    .foregroundStyle(RelayColors.inkSecondary)

                HStack(spacing: 10) {
                    Text(setupCommand)
                        .font(.caption.monospaced())
                        .foregroundStyle(RelayColors.inkPrimary)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button {
                        copyToPasteboard(setupCommand)
                        copiedCommand = true
                        Task {
                            try? await Task.sleep(for: .seconds(1.5))
                            copiedCommand = false
                        }
                    } label: {
                        Label(copiedCommand ? "Copied" : "Copy", systemImage: copiedCommand ? "checkmark" : "doc.on.doc")
                            .contentTransition(.symbolEffect(.replace.downUp))
                    }
                    .buttonStyle(RelayQuietButtonStyle(compact: true))
                }
                .padding(10)
                .background(RelayColors.surfaceSunken, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .padding(.top, 8)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(RelayColors.inkSecondary)
    }

    private func applyDraftIfPresent(_ draft: ProntoOnboardingDraft?) {
        guard let draft else { return }
        seedInput = draft.seed
        tailnetInput = draft.tailnet ?? ""
        portInput = draft.port ?? ""
        if !tailnetInput.isEmpty || !portInput.isEmpty {
            showAdvancedFields = true
        }
        unverifiedSource = draft.source
        connectionError = nil
        qrParseError = nil
    }

    private func handleQRPayload(_ rawPayload: String) {
        if let draft = SeedAddressParser.parseQRPayload(rawPayload) {
            applyDraftIfPresent(draft)
        } else {
            qrParseError = "The scanned QR code did not contain a supported Paseo Pronto bridge address."
        }
    }

    private func submitConnection() {
        guard let resolved = resolution.resolvedAddress, !isConnecting, !services.isRefreshing else { return }
        isConnecting = true
        connectionError = nil
        qrParseError = nil

        Task {
            defer { isConnecting = false }
            do {
                let updated = try await services.connectSeed(resolved.url.absoluteString, tailnet: nil)
                TailnetSuffixStore.recordSuffix(from: resolved.url)
                unverifiedSource = nil
                connectedCue.toggle()
                onConnected?(updated)
            } catch {
                connectionError = error.localizedDescription
            }
        }
    }

    private func copyToPasteboard(_ value: String) {
        #if os(iOS)
        UIPasteboard.general.string = value
        #elseif os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(value, forType: .string)
        #endif
    }
}
