import Foundation

public struct Health: Codable, Equatable, Sendable {
    public let version: Int
    public let hostId: String
    public let hostname: String
    public let tailnetDnsName: String
    public let paseoVersion: String
    public let ok: Bool
    public let serverTime: Date

    public init(hostId: String, hostname: String, tailnetDnsName: String, paseoVersion: String, serverTime: Date) {
        version = 1
        self.hostId = hostId
        self.hostname = hostname
        self.tailnetDnsName = tailnetDnsName
        self.paseoVersion = paseoVersion
        ok = true
        self.serverTime = serverTime
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        version = try container.decode(Int.self, forKey: .version)
        guard version == 1 else {
            throw DecodingError.dataCorruptedError(forKey: .version, in: container, debugDescription: "Expected health version 1.")
        }
        ok = try container.decode(Bool.self, forKey: .ok)
        guard ok else {
            throw DecodingError.dataCorruptedError(forKey: .ok, in: container, debugDescription: "Expected a healthy bridge.")
        }
        hostId = try container.decode(String.self, forKey: .hostId)
        hostname = try container.decode(String.self, forKey: .hostname)
        tailnetDnsName = try container.decode(String.self, forKey: .tailnetDnsName)
        paseoVersion = try container.decode(String.self, forKey: .paseoVersion)
        serverTime = try container.decode(Date.self, forKey: .serverTime)
    }
}

public struct Host: Codable, Equatable, Identifiable, Sendable {
    public let hostId: String
    public let hostname: String
    public let dnsName: String
    public let baseUrl: URL
    public let online: Bool
    public let bridgeReachable: Bool
    public let lastSeenAt: Date?
    public let paseoVersion: String?
    public let waitingCount: Int
    public let runningCount: Int
    public let reviewCount: Int

    public var id: String { hostId }

    public init(
        hostId: String, hostname: String, dnsName: String, baseUrl: URL,
        online: Bool, bridgeReachable: Bool, lastSeenAt: Date? = nil, paseoVersion: String? = nil,
        waitingCount: Int, runningCount: Int, reviewCount: Int
    ) {
        self.hostId = hostId
        self.hostname = hostname
        self.dnsName = dnsName
        self.baseUrl = baseUrl
        self.online = online
        self.bridgeReachable = bridgeReachable
        self.lastSeenAt = lastSeenAt
        self.paseoVersion = paseoVersion
        self.waitingCount = waitingCount
        self.runningCount = runningCount
        self.reviewCount = reviewCount
    }
}

public struct Hosts: Codable, Equatable, Sendable {
    public let selfHost: Host
    public let discoveredHosts: [Host]

    public init(selfHost: Host, discoveredHosts: [Host]) {
        self.selfHost = selfHost
        self.discoveredHosts = discoveredHosts
    }
}

public struct LaneCounts: Codable, Equatable, Sendable {
    public let waiting: Int
    public let running: Int
    public let review: Int
    public let done: Int
    public let archived: Int

    public init(waiting: Int, running: Int, review: Int, done: Int, archived: Int) {
        self.waiting = waiting
        self.running = running
        self.review = review
        self.done = done
        self.archived = archived
    }
}

public struct Feed: Codable, Equatable, Sendable {
    public struct Lanes: Codable, Equatable, Sendable {
        public var waiting: [TaskSummary]
        public var running: [TaskSummary]
        public var review: [TaskSummary]
        public var done: [TaskSummary]

        public init(waiting: [TaskSummary], running: [TaskSummary], review: [TaskSummary], done: [TaskSummary]) {
            self.waiting = waiting
            self.running = running
            self.review = review
            self.done = done
        }
    }

    public let hostId: String
    public var generatedAt: Date
    public let counts: LaneCounts
    public var lanes: Lanes
    public var pendingPermissions: [PendingPermission]

    public init(hostId: String, generatedAt: Date, counts: LaneCounts, lanes: Lanes, pendingPermissions: [PendingPermission]) {
        self.hostId = hostId
        self.generatedAt = generatedAt
        self.counts = counts
        self.lanes = lanes
        self.pendingPermissions = pendingPermissions
    }
}

public struct CachedFleetSnapshot: Codable, Equatable, Sendable {
    public let version: Int
    public var savedAt: Date
    public var hosts: [Host]
    public var feeds: [Feed]

    public init(savedAt: Date, hosts: [Host], feeds: [Feed]) {
        version = 1
        self.savedAt = savedAt
        self.hosts = hosts
        self.feeds = feeds
    }
}

public struct CachedTaskDetail: Codable, Equatable, Sendable {
    public let version: Int
    public let syncedAt: Date
    public var detail: TaskDetail

    public init(syncedAt: Date, detail: TaskDetail) {
        version = 1
        self.syncedAt = syncedAt
        self.detail = detail
    }
}
