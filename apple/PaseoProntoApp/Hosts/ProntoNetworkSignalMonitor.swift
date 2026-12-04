import Darwin
import Foundation
import Network
import Observation
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Observes strictly supported real OS network signals (`NWPathMonitor`), whether a Tailscale
/// `utun` tunnel interface is currently active locally (`fd7a:115c:a1e0::/48` or `100.64.0.0/10`),
/// and whether the Tailscale client app can be opened on this device.
///
/// Generic OS network path or interface checks cannot prove remote bridge availability across
/// every setup, so this monitor is used strictly for advisory onboarding/offline UX and never
/// asserts confirmed `tailscaleOff` status into `ReachabilityMonitor`.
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
    public private(set) var tailscaleTunnelDetected = false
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

    public init() {
        tailscaleTunnelDetected = Self.detectTailscaleTunnel()
    }

    public func start() {
        refreshSignals()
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
            let tunnelActive = Self.detectTailscaleTunnel()
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.pathStatus != nextState {
                    self.pathStatus = nextState
                }
                if self.tailscaleTunnelDetected != tunnelActive {
                    self.tailscaleTunnelDetected = tunnelActive
                }
            }
        }
        pathMonitor.start(queue: queue)
    }

    public func refreshSignals() {
        let tunnelActive = Self.detectTailscaleTunnel()
        if tailscaleTunnelDetected != tunnelActive {
            tailscaleTunnelDetected = tunnelActive
        }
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

    /// Inspects active `utun*` interfaces for Tailscale's deterministic ULA IPv6 prefix
    /// (`fd7a:115c:a1e0::/48`) or CGNAT IPv4 range (`100.64.0.0/10`) without any embedded SDK.
    private nonisolated static func detectTailscaleTunnel() -> Bool {
        var pointer: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&pointer) == 0, let first = pointer else { return false }
        defer { freeifaddrs(first) }

        let requiredFlags = UInt32(IFF_UP | IFF_RUNNING)
        var cursor: UnsafeMutablePointer<ifaddrs>? = first
        while let current = cursor {
            let entry = current.pointee
            cursor = entry.ifa_next

            guard (entry.ifa_flags & requiredFlags) == requiredFlags,
                  let namePtr = entry.ifa_name,
                  let addrPtr = entry.ifa_addr else {
                continue
            }
            let name = String(cString: namePtr)
            guard name.hasPrefix("utun") else { continue }

            let family = Int32(addrPtr.pointee.sa_family)
            if family == AF_INET6 {
                let sin6 = addrPtr.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee }
                let bytes = withUnsafeBytes(of: sin6.sin6_addr) { Array($0) }
                if bytes.count >= 6,
                   bytes[0] == 0xFD, bytes[1] == 0x7A,
                   bytes[2] == 0x11, bytes[3] == 0x5C,
                   bytes[4] == 0xA1, bytes[5] == 0xE0 {
                    return true
                }
            } else if family == AF_INET {
                let sin = addrPtr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee }
                let ipv4 = UInt32(bigEndian: sin.sin_addr.s_addr)
                if (ipv4 & 0xFFC0_0000) == 0x6440_0000 {
                    return true
                }
            }
        }
        return false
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
