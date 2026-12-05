#if os(iOS)
import AVFoundation
import SwiftUI
import Vision
import VisionKit

/// The camera returns only an unverified draft. Pairing is confirmed in the address form.
struct QRCodeScannerSheet: View {
    let onCodeScanned: (String) -> Void

    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var authorization = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var scanFailed = false

    var body: some View {
        NavigationStack {
            Group {
                if !DataScannerViewController.isSupported || scanFailed {
                    ContentUnavailableView {
                        Label("Camera Unavailable", systemImage: "camera.slash")
                    } description: {
                        Text("You can enter the bridge address instead.")
                    } actions: {
                        Button("Enter Manually") { dismiss() }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                    }
                } else if authorization == .notDetermined {
                    ContentUnavailableView {
                        Label("Camera Access", systemImage: "qrcode.viewfinder")
                    } description: {
                        Text("Use the camera to scan a bridge QR code. You’ll review the address before Pronto connects.")
                    } actions: {
                        Button("Allow Camera") {
                            Task {
                                _ = await AVCaptureDevice.requestAccess(for: .video)
                                updateAuthorization()
                            }
                        }
                        .buttonStyle(.borderedProminent)
                        .buttonBorderShape(.capsule)
                    }
                } else if authorization != .authorized {
                    ContentUnavailableView {
                        Label("Camera Access Needed", systemImage: "camera.slash")
                    } description: {
                        Text("Allow camera access in Settings or enter the bridge address manually.")
                    } actions: {
                        if authorization == .denied, let settings = URL(string: UIApplication.openSettingsURLString) {
                            Button("Open Settings") { openURL(settings) }
                                .buttonStyle(.borderedProminent)
                                .buttonBorderShape(.capsule)
                        }
                        Button("Enter Manually") { dismiss() }
                            .buttonStyle(.bordered)
                            .buttonBorderShape(.capsule)
                    }
                } else {
                    CameraQRScanner(onScan: { payload in
                        onCodeScanned(payload)
                        dismiss()
                    }, onUnavailable: { scanFailed = true })
                    .safeAreaInset(edge: .bottom) {
                        Text("Point the camera at the QR code, then tap it to review the address.")
                            .font(.subheadline)
                            .multilineTextAlignment(.center)
                            .padding()
                            .frame(maxWidth: .infinity)
                            .background(.regularMaterial)
                    }
                }
            }
            .navigationTitle("Scan Bridge QR")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { updateAuthorization() }
        }
    }

    private func updateAuthorization() {
        authorization = AVCaptureDevice.authorizationStatus(for: .video)
    }
}

private struct CameraQRScanner: UIViewControllerRepresentable {
    let onScan: (String) -> Void
    let onUnavailable: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onScan: onScan, onUnavailable: onUnavailable)
    }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(
            recognizedDataTypes: [.barcode(symbologies: [.qr])],
            isHighlightingEnabled: true
        )
        scanner.delegate = context.coordinator
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {
        guard !scanner.isScanning, !context.coordinator.finished else { return }
        do {
            try scanner.startScanning()
        } catch {
            let coordinator = context.coordinator
            Task { coordinator.reportUnavailable() }
        }
    }

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        coordinator.finished = true
        scanner.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        private let onScan: (String) -> Void
        private let onUnavailable: () -> Void
        var finished = false

        init(onScan: @escaping (String) -> Void, onUnavailable: @escaping () -> Void) {
            self.onScan = onScan
            self.onUnavailable = onUnavailable
        }

        func dataScanner(_ scanner: DataScannerViewController, didTapOn item: RecognizedItem) {
            guard !finished, case let .barcode(code) = item, let payload = code.payloadStringValue else { return }
            finished = true
            scanner.stopScanning()
            onScan(payload)
        }

        func dataScanner(_ scanner: DataScannerViewController, becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            reportUnavailable()
        }

        func reportUnavailable() {
            guard !finished else { return }
            finished = true
            onUnavailable()
        }
    }
}
#endif
