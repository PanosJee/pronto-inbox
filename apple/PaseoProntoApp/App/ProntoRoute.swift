import Foundation
import ProntoModels

public struct ProntoTaskKey: Hashable, Sendable {
    public let hostId: String
    public let taskId: String

    public init(hostId: String, taskId: String) {
        self.hostId = hostId
        self.taskId = taskId
    }
}

/// Unverified onboarding seed prefill extracted from a `pronto://onboarding` or `pronto://setup`
/// deep link or QR payload. Always presented for explicit user review before connecting.
public struct ProntoOnboardingDraft: Equatable, Sendable {
    public enum Source: String, Equatable, Sendable {
        case deepLink
        case qrCode
    }

    public let seed: String
    public let tailnet: String?
    public let port: String?
    public let source: Source

    public init(seed: String, tailnet: String? = nil, port: String? = nil, source: Source) {
        self.seed = seed
        self.tailnet = tailnet
        self.port = port
        self.source = source
    }

    public init?(deepLinkURL url: URL) {
        guard url.scheme?.lowercased() == ProntoRoute.scheme else { return nil }
        let routeHost = url.host()?.lowercased() ?? ""
        guard routeHost == "onboarding" || routeHost == "setup" else { return nil }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let queryItems = components.queryItems, !queryItems.isEmpty else {
            return nil
        }

        let values = Dictionary(
            queryItems.compactMap { item -> (String, String)? in
                guard let value = item.value?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !value.isEmpty else { return nil }
                return (item.name.lowercased(), value)
            },
            uniquingKeysWith: { first, _ in first }
        )

        guard let rawSeed = values["seed"] ?? values["url"] ?? values["host"] else {
            return nil
        }
        self.seed = rawSeed
        self.tailnet = values["tailnet"] ?? values["suffix"]
        self.port = values["port"]
        self.source = .deepLink
    }
}

/// Canonical `pronto://` deep-link routes shared across app views, widgets, and Live Activities.
public enum ProntoRoute: Equatable, Sendable {
    case home
    case onboarding
    case host(hostId: String)
    case lane(TaskSummary.Lane)
    case task(hostId: String, taskId: String)
    case permission(hostId: String, taskId: String, permissionId: String)

    public static let scheme = "pronto"

    public init?(url: URL) {
        guard url.scheme?.lowercased() == Self.scheme else { return nil }
        let routeHost = url.host()?.lowercased() ?? ""
        let pathSegments = url.pathComponents
            .filter { $0 != "/" }
            .map { $0.removingPercentEncoding ?? $0 }

        switch routeHost {
        case "", "home":
            self = .home
        case "onboarding", "setup":
            self = .onboarding
        case "host":
            guard let hostId = pathSegments.first, !hostId.isEmpty else { return nil }
            self = .host(hostId: hostId)
        case "lane":
            guard let rawLane = pathSegments.first,
                  let lane = TaskSummary.Lane(rawValue: rawLane.lowercased()) else { return nil }
            self = .lane(lane)
        case "task":
            guard pathSegments.count >= 2,
                  !pathSegments[0].isEmpty,
                  !pathSegments[1].isEmpty else { return nil }
            self = .task(hostId: pathSegments[0], taskId: pathSegments[1])
        case "permission":
            guard pathSegments.count >= 3,
                  !pathSegments[0].isEmpty,
                  !pathSegments[1].isEmpty,
                  !pathSegments[2].isEmpty else { return nil }
            self = .permission(hostId: pathSegments[0], taskId: pathSegments[1], permissionId: pathSegments[2])
        default:
            return nil
        }
    }

    public var url: URL {
        var components = URLComponents()
        components.scheme = Self.scheme
        switch self {
        case .home:
            components.host = "home"
        case .onboarding:
            components.host = "onboarding"
        case .host(let hostId):
            components.host = "host"
            components.path = "/\(hostId)"
        case .lane(let lane):
            components.host = "lane"
            components.path = "/\(lane.rawValue)"
        case .task(let hostId, let taskId):
            components.host = "task"
            components.path = "/\(hostId)/\(taskId)"
        case .permission(let hostId, let taskId, let permissionId):
            components.host = "permission"
            components.path = "/\(hostId)/\(taskId)/\(permissionId)"
        }
        return components.url ?? URL(string: "pronto://home")!
    }
}
