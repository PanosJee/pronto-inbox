import Foundation
import Network

public enum ReachabilityStatus: String, Codable, Equatable, Sendable {
    case connected, reconnecting, offline, tailscaleOff
}

/// Generic Network.framework VPN/path hints cannot identify Tailscale. Only use `.unavailable`
/// with explicit, trustworthy Tailscale evidence. A missing (or present) tunnel proves neither state.
public enum TailscaleAvailability: Sendable { case unknown, available, unavailable }

public struct HostReachability: Equatable, Sendable {
    public let status: ReachabilityStatus
    public let lastSeenAt: Date?
}

public actor ReachabilityMonitor {
    private var pathMonitor: NWPathMonitor?
    private var pathIsUsable: Bool?
    private var tailscale: TailscaleAvailability = .unknown
    private var hosts: [String: HostReachability] = [:]
    private var observers: [UUID: AsyncStream<[String: HostReachability]>.Continuation] = [:]

    public init() {}

    deinit { pathMonitor?.cancel() }

    public func status(for hostId: String) -> HostReachability {
        effective(hosts[hostId] ?? HostReachability(status: .reconnecting, lastSeenAt: nil))
    }

    public func updates() -> AsyncStream<[String: HostReachability]> {
        let id = UUID()
        let (stream, continuation) = AsyncStream.makeStream(of: [String: HostReachability].self,
                                                            bufferingPolicy: .bufferingNewest(1))
        observers[id] = continuation
        continuation.yield(hosts.mapValues(effective))
        continuation.onTermination = { [weak self] _ in Task { await self?.removeObserver(id) } }
        return stream
    }

    public func setTailscaleAvailability(_ availability: TailscaleAvailability) {
        tailscale = availability
        if availability == .unavailable { markHostsOffline() }
        publish()
    }

    public func markReconnecting(hostId: String) {
        guard mayConnect(), hosts[hostId]?.status == .offline else { return }
        record(.reconnecting, hostId: hostId)
    }

    func start() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] path in
            let usable = path.status == .satisfied
            Task { await self?.updatePath(usable: usable) }
        }
        monitor.start(queue: DispatchQueue(label: "app.pronto.client.reachability"))
    }

    func updatePath(usable: Bool) {
        guard pathIsUsable != usable else { return }
        pathIsUsable = usable
        if !usable { markHostsOffline() }
        publish()
    }

    func mayConnect() -> Bool { pathIsUsable != false && tailscale != .unavailable }

    func record(_ status: ReachabilityStatus, hostId: String, seenAt: Date? = nil) {
        let updated = HostReachability(status: mayConnect() ? status : .offline,
                                       lastSeenAt: seenAt ?? hosts[hostId]?.lastSeenAt)
        guard hosts[hostId] != updated else { return }
        hosts[hostId] = updated
        publish()
    }

    func streamInterrupted(hostId: String) {
        switch status(for: hostId).status {
        case .connected, .reconnecting: record(.reconnecting, hostId: hostId)
        case .offline, .tailscaleOff: break
        }
    }

    private func markHostsOffline() {
        hosts = hosts.mapValues { HostReachability(status: .offline, lastSeenAt: $0.lastSeenAt) }
    }

    private func effective(_ entry: HostReachability) -> HostReachability {
        let status: ReachabilityStatus = if tailscale == .unavailable { .tailscaleOff }
            else if pathIsUsable == false { .offline }
            else { entry.status }
        return HostReachability(status: status, lastSeenAt: entry.lastSeenAt)
    }

    private func publish() {
        guard !observers.isEmpty else { return }
        let snapshot = hosts.mapValues(effective)
        for observer in observers.values { observer.yield(snapshot) }
    }

    private func removeObserver(_ id: UUID) { observers[id] = nil }
}

struct HeartbeatWatchdog: Sendable {
    enum Decision: Equatable { case wait, probe, disconnect }
    static let offlineAfter: Duration = .seconds(45)
    private var lastBeat: ContinuousClock.Instant
    private var probed = false

    init(startedAt: ContinuousClock.Instant) { lastBeat = startedAt }

    mutating func receive(at instant: ContinuousClock.Instant) {
        lastBeat = instant
        probed = false
    }

    mutating func check(at instant: ContinuousClock.Instant) -> Decision {
        let elapsed = lastBeat.duration(to: instant)
        if elapsed >= Self.offlineAfter { return .disconnect }
        if elapsed >= .seconds(20), !probed {
            probed = true
            return .probe
        }
        return .wait
    }
}

struct ReconnectBackoff: Sendable {
    private var seconds = 2

    mutating func next() -> Duration {
        let delay = seconds
        seconds = min(seconds * 2, 30)
        return .seconds(delay)
    }

    mutating func reset() { seconds = 2 }
}
