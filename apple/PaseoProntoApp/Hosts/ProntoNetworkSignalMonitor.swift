import Foundation
import Network
import Observation
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Observes strictly supported real OS network signals (`NWPathMonitor`) and whether the
/// Tailscale client app can be opened on this device.
///
/// Generic OS network path or VPN interface checks cannot prove whether Tailscale is on or off,
/// so this monitor intentionally never asserts confirmed `tailscaleOff` status.
@MainActor
@Observable
public final class ProntoNetworkSignalMonitor {
    public enum NetworkPathState: Equatable, Sendable {
        case unknown
        case satisfied
        case unsatisfied
        case requiresConnection
    }

    public private(set) var pathStatus: NetworkPathState = .unknown
    public private(set) var tailscaleOpenFailed = false

    public var canOpenTailscaleApp: Bool {
        #if os(iOS)
        true
        #else
        tailscaleMacApplicationURL() != nil
        #endif
    }

    private var monitor: NWPathMonitor?
    private let queue = DispatchQueue(label: "app.pronto.client.ui-network-signals")

    public init() {}

    public func start() {
        guard monitor == nil else { return }
        let pathMonitor = NWPathMonitor()
        monitor = pathMonitor
        pathMonitor.pathUpdateHandler = { [weak self] path in
            let nextState: NetworkPathState = switch path.status {
            case .satisfied: .satisfied
            case .unsatisfied: .unsatisfied
            case .requiresConnection: .requiresConnection
            @unknown default: .unknown
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.pathStatus != nextState {
                    self.pathStatus = nextState
                }
            }
        }
        pathMonitor.start(queue: queue)
    }

    public func stop() {
        monitor?.cancel()
        monitor = nil
    }

    public func openTailscaleApp() async {
        #if os(iOS)
        guard let url = URL(string: "tailscale://") else { return }
        tailscaleOpenFailed = !(await UIApplication.shared.open(url))
        #elseif os(macOS)
        guard let appURL = tailscaleMacApplicationURL() else {
            tailscaleOpenFailed = true
            return
        }
        do {
            _ = try await NSWorkspace.shared.openApplication(at: appURL, configuration: NSWorkspace.OpenConfiguration())
            tailscaleOpenFailed = false
        } catch {
            tailscaleOpenFailed = true
        }
        #endif
    }

    #if os(macOS)
    private func tailscaleMacApplicationURL() -> URL? {
        let bundleIdentifiers = [
            "io.tailscale.ipn.macsys",
            "io.tailscale.ipn.macos",
        ]
        for identifier in bundleIdentifiers {
            if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: identifier) {
                return url
            }
        }
        return nil
    }
    #endif
}
