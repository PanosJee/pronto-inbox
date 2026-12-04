import ProntoClient
import ProntoModels
import SwiftUI
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Zero-login seed host pairing view reusable as both the standalone first-run experience
/// and an in-app sheet (for T8 Hosts and T9 Adaptive Shell / Feed).
public struct ProntoOnboardingView: View {
    public enum PresentationStyle: Sendable {
        case standalone
        case sheet
    }

    @Environment(ProntoAppServices.self) private var services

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
    @State private var showSetupCommand = false
    @State private var copiedCommand = false
    @State private var networkSignals = ProntoNetworkSignalMonitor()
    #if os(iOS)
    @State private var isPresentingScanner = false
    #endif
    @ScaledMetric(relativeTo: .title) private var brandMarkSize: CGFloat = 40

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

    private var setupCommand: String {
        "tailscale serve --bg --https=6789 http://127.0.0.1:6789"
    }

    public var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    editorialHeader

                    if let unverifiedSource {
                        reviewRequiredCallout(for: unverifiedSource)
                    }

                    if networkSignals.pathStatus == .unsatisfied {
                        networkOfflineNote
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
            .background(Color("Canvas"))
            .navigationTitle(presentationStyle == .standalone ? "Connect a host" : "Pair Bridge Host")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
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
        .interactiveDismissDisabled(isConnecting)
        #if os(iOS)
        .sheet(isPresented: $isPresentingScanner) {
            QRCodeScannerSheet { rawPayload in
                handleQRPayload(rawPayload)
            }
        }
        #endif
    }

    private var editorialHeader: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image("RelayMark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: brandMarkSize, height: brandMarkSize)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                Text("Paseo Pronto")
                    .font(.system(.largeTitle, design: .serif, weight: .semibold))
                    .accessibilityAddTraits(.isHeader)
            }

            Text("Pair directly over your private tailnet. Pronto verifies the bridge identity and discovers sibling hosts without accounts or cloud relays.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func reviewRequiredCallout(for source: ProntoOnboardingDraft.Source) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: source == .qrCode ? "qrcode.viewfinder" : "link")
                .font(.headline)
                .foregroundStyle(.tint)
                .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 4) {
                Text(source == .qrCode ? "Review scanned QR address" : "Review deep-linked address")
                    .font(.subheadline.weight(.semibold))
                Text("Review the address below, then choose Verify & Connect. Opening a link or scanning a code does not connect.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.tint.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
        .overlay {
            RoundedRectangle(cornerRadius: 12)
                .strokeBorder(.tint.opacity(0.22), lineWidth: 1)
        }
    }

    private var networkOfflineNote: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: "wifi.slash")
                .foregroundStyle(.orange)
            VStack(alignment: .leading, spacing: 2) {
                Text("No network path detected")
                    .font(.subheadline.weight(.semibold))
                Text("Check Wi-Fi, cellular, or Tailscale connectivity before pairing a new bridge.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.1), in: RoundedRectangle(cornerRadius: 12))
    }

    private var addressCard: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Bridge Host, URL, or Service")
                    .font(.subheadline.weight(.medium))

                TextField(
                    "Host, URL, or service",
                    text: $seedInput
                )
                .textFieldStyle(.roundedBorder)
                .textContentType(.URL)
                #if os(iOS)
                .textInputAutocapitalization(.never)
                .keyboardType(.URL)
                #endif
                .autocorrectionDisabled()
                .disabled(isConnecting)
                .accessibilityLabel("Bridge address")
                .accessibilityIdentifier("pronto.onboarding.seedField")

                Text("Accepts a MagicDNS short name, Tailscale Service (svc:name or svc:name:443), or full bridge URL.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .firstTextBaseline) {
                    Text("Tailnet Suffix")
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    if case .needsTailnetSuffix = resolution {
                        Text("Required for TLS")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.orange)
                    } else if let knownTailnetSuffix, tailnetInput.isEmpty {
                        Text("Using \(knownTailnetSuffix)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text("Optional for full URLs")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }

                TextField(
                    knownTailnetSuffix ?? "tail1234.ts.net",
                    text: $tailnetInput
                )
                .textFieldStyle(.roundedBorder)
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
                        .font(.subheadline.weight(.medium))
                    Spacer()
                    Text("Defaults to 6789")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                TextField("6789", text: $portInput)
                    .textFieldStyle(.roundedBorder)
                    #if os(iOS)
                    .keyboardType(.numberPad)
                    #endif
                    .autocorrectionDisabled()
                    .accessibilityLabel("Port override")
                    .disabled(isConnecting)
                    .accessibilityIdentifier("pronto.onboarding.portField")
            }

            Divider()

            resolutionStatusView
        }
        .padding(16)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 14))
    }

    @ViewBuilder
    private var resolutionStatusView: some View {
        switch resolution {
        case .empty:
            HStack(spacing: 8) {
                Image(systemName: "lock.shield")
                    .foregroundStyle(.secondary)
                Text("Enter a bridge address to see where Pronto will connect.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

        case let .resolved(resolved):
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 6) {
                    Image(systemName: resolved.isLoopbackHTTP ? "desktopcomputer" : "lock.fill")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                    Text(resolvedTitle(for: resolved))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }

                Text(resolved.url.absoluteString)
                    .font(.callout.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .accessibilityIdentifier("pronto.onboarding.resolvedURL")

                if resolved.usedInferredSuffix, let suffix = resolved.appliedTailnetSuffix {
                    Text("Expanded using your previously known tailnet suffix (\(suffix)).")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }

        case let .needsTailnetSuffix(hostLabel, isService, port):
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "lock.trianglebadge.exclamationmark")
                    .foregroundStyle(.orange)
                VStack(alignment: .leading, spacing: 4) {
                    Text("Tailnet suffix required for TLS verification")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(
                        isService
                            ? "Enter your tailnet suffix (such as tail1234.ts.net) to resolve \(hostLabel) on port \(port) with a valid HTTPS certificate."
                            : "Short MagicDNS names like \(hostLabel) require your tailnet suffix (such as tail1234.ts.net) for valid TLS on port \(port)."
                    )
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                }
            }

        case let .invalid(message):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
                Text(message)
                    .font(.footnote)
                    .foregroundStyle(.orange)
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
                    .foregroundStyle(.orange)
            }

            if let connectionError {
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "xmark.octagon")
                            .foregroundStyle(.red)
                        Text(connectionError)
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if networkSignals.canOpenTailscaleApp {
                        Button("Open Tailscale", systemImage: "arrow.up.forward.app") {
                            Task { await networkSignals.openTailscaleApp() }
                        }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                    }
                    Text(networkSignals.tailscaleOpenFailed
                        ? "Couldn’t open Tailscale. Open it manually, then check the connection."
                        : "Check that Tailscale is connected and the Paseo bridge is running on your host.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.red.opacity(0.08), in: RoundedRectangle(cornerRadius: 12))
            }

            HStack(spacing: 12) {
                Button {
                    submitConnection()
                } label: {
                    HStack(spacing: 8) {
                        if isConnecting {
                            ProgressView()
                                .controlSize(.small)
                        }
                        Text(isConnecting ? "Verifying Bridge…" : "Verify & Connect")
                            .fontWeight(.semibold)
                    }
                    .frame(maxWidth: .infinity, minHeight: 36)
                }
                .buttonStyle(.borderedProminent)
                .disabled(isConnecting || services.isRefreshing || resolution.resolvedAddress == nil)
                .accessibilityIdentifier("pronto.onboarding.connectButton")

                #if os(iOS)
                Button {
                    qrParseError = nil
                    isPresentingScanner = true
                } label: {
                    Label("Scan QR", systemImage: "qrcode.viewfinder")
                        .frame(minHeight: 36)
                }
                .buttonStyle(.bordered)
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
                    .foregroundStyle(.secondary)

                HStack(spacing: 10) {
                    Text(setupCommand)
                        .font(.caption.monospaced())
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)

                    Button(copiedCommand ? "Copied" : "Copy", systemImage: copiedCommand ? "checkmark" : "doc.on.doc") {
                        copyToPasteboard(setupCommand)
                        copiedCommand = true
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                }
                .padding(10)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            }
            .padding(.top, 8)
        }
        .font(.subheadline.weight(.medium))
        .foregroundStyle(.secondary)
    }

    private func applyDraftIfPresent(_ draft: ProntoOnboardingDraft?) {
        guard let draft else { return }
        seedInput = draft.seed
        tailnetInput = draft.tailnet ?? ""
        portInput = draft.port ?? ""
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
