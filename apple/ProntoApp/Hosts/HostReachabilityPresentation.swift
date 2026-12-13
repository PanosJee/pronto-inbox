import Foundation
import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Presentation helpers for host reachability badges, relative timestamps, and fleet ordering.
/// Shared across T8 Hosts views and T9 sidebar / feed seams.
public struct HostReachabilityPresentation: Equatable, Sendable {
    public let status: ReachabilityStatus
    public let lastSeenAt: Date?

    public init(host: Host, reachability: HostReachability?) {
        if let reachability {
            self.status = reachability.status
            self.lastSeenAt = reachability.lastSeenAt ?? host.lastSeenAt
        } else if host.online && host.bridgeReachable {
            self.status = .reconnecting
            self.lastSeenAt = host.lastSeenAt
        } else {
            self.status = .offline
            self.lastSeenAt = host.lastSeenAt
        }
    }

    public var shortLabel: String {
        switch status {
        case .connected:
            "Connected"
        case .reconnecting:
            "Reconnecting…"
        case .offline:
            "Offline"
        case .tailscaleOff:
            "Tailscale Off"
        }
    }

    public func badgeText(referenceDate: Date = .now) -> String {
        switch status {
        case .connected:
            return "Connected"
        case .reconnecting:
            return "Reconnecting…"
        case .offline:
            if let lastSeenAt {
                return "Offline · \(Self.compactRelative(from: lastSeenAt, to: referenceDate))"
            }
            return "Offline"
        case .tailscaleOff:
            return "Tailscale Off"
        }
    }

    public var systemImage: String {
        switch status {
        case .connected:
            "checkmark.circle.fill"
        case .reconnecting:
            "arrow.triangle.2.circlepath"
        case .offline:
            "icloud.slash"
        case .tailscaleOff:
            "network.slash"
        }
    }

    public var tint: Color {
        switch status {
        case .connected:
            RelayColors.review
        case .reconnecting:
            RelayColors.waiting
        case .offline:
            RelayColors.inkSecondary
        case .tailscaleOff:
            RelayColors.waiting
        }
    }

    public var sortRank: Int {
        switch status {
        case .connected: 0
        case .reconnecting: 1
        case .offline: 2
        case .tailscaleOff: 3
        }
    }

    public static func compactRelative(from date: Date, to now: Date = .now) -> String {
        let elapsed = max(0, now.timeIntervalSince(date))
        if elapsed < 60 { return "just now" }
        let minutes = Int(elapsed / 60)
        if minutes < 60 { return "\(minutes)m ago" }
        let hours = Int(elapsed / 3600)
        if hours < 24 { return "\(hours)h ago" }
        let days = Int(elapsed / 86_400)
        return "\(days)d ago"
    }

    public static func sortHosts(
        _ hosts: [Host],
        verifiedSeedHostId: String?,
        reachabilityByHost: [String: HostReachability]
    ) -> [Host] {
        hosts.sorted { lhs, rhs in
            let lhsSeed = lhs.hostId == verifiedSeedHostId
            let rhsSeed = rhs.hostId == verifiedSeedHostId
            if lhsSeed != rhsSeed { return lhsSeed }

            let lhsRank = HostReachabilityPresentation(host: lhs, reachability: reachabilityByHost[lhs.hostId]).sortRank
            let rhsRank = HostReachabilityPresentation(host: rhs, reachability: reachabilityByHost[rhs.hostId]).sortRank
            if lhsRank != rhsRank { return lhsRank < rhsRank }

            return lhs.hostname.localizedCaseInsensitiveCompare(rhs.hostname) == .orderedAscending
        }
    }
}
