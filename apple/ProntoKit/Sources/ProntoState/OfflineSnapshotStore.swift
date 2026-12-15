import CryptoKit
import Foundation
import ProntoModels
import struct ProntoModels.Host
import os

public enum SnapshotStoreError: Error, Equatable, Sendable {
    case invalidIdentifier
    case mismatchedIdentity
    case coordinationFailed
}

/// The v1 disk cache. All access, including read/modify/write and eviction, coordinates on
/// the same directory URL so independent app, widget and intent processes serialize writers.
public actor OfflineSnapshotStore {
    public static let defaultAppGroupIdentifier = "group.app.pronto.client"

    public static var appGroupIdentifier: String {
        resolveAppGroupIdentifier(infoDictionary: Bundle.main.infoDictionary)
    }

    public static func resolveAppGroupIdentifier(infoDictionary: [String: Any]?) -> String {
        guard let raw = infoDictionary?["ProntoAppGroupIdentifier"] as? String else {
            return defaultAppGroupIdentifier
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.contains("$(") else {
            return defaultAppGroupIdentifier
        }
        return trimmed
    }

    public enum Location: Sendable { case appGroup, applicationSupport, explicit }
    public nonisolated let directory: URL
    public nonisolated let location: Location
    nonisolated let tasksPerHost: Int

    public init(tasksPerHost: Int = 100) throws {
        let files = FileManager.default
        try self.init(
            appGroupDirectory: files.containerURL(forSecurityApplicationGroupIdentifier: Self.appGroupIdentifier),
            applicationSupportDirectory: URL.applicationSupportDirectory,
            tasksPerHost: tasksPerHost
        )
    }

    public init(appGroupDirectory: URL?, applicationSupportDirectory: URL, tasksPerHost: Int = 100) throws {
        self.tasksPerHost = max(1, tasksPerHost)
        if let appGroupDirectory {
            do {
                try Self.prepare(appGroupDirectory)
                directory = appGroupDirectory
                location = .appGroup
                return
            } catch {
                Logger(subsystem: "app.pronto.client", category: "snapshots")
                    .notice("App Group unavailable; using local Application Support")
            }
        }
        directory = applicationSupportDirectory.appending(component: "app.pronto.client", directoryHint: .isDirectory)
        location = .applicationSupport
        try Self.prepare(directory)
    }

    public init(directory: URL, tasksPerHost: Int = 100) throws {
        self.directory = directory
        location = .explicit
        self.tasksPerHost = max(1, tasksPerHost)
        try Self.prepare(directory)
    }

    public func loadFleet() throws -> CachedFleetSnapshot? {
        try coordinate(writing: false) { root in
            guard var snapshot = try read(CachedFleetSnapshot.self, at: fleetFile(root)) else { return nil }
            snapshot.hosts.removeAll(where: Self.isUnverifiedProvisionalHost)
            return snapshot
        }
    }

    public func saveFleet(_ snapshot: CachedFleetSnapshot) throws {
        try coordinate { try write(snapshot, at: fleetFile($0)) }
    }

    /// Merge a single live update without losing other hosts' feeds written by another process.
    @discardableResult
    public func mergeFleet(hosts: [Host] = [], feed: Feed? = nil, savedAt: Date = .now) throws -> CachedFleetSnapshot {
        try mergeFleet(hosts: hosts, feed: feed, savedAt: savedAt, routes: .replace)
    }

    /// Discovery can update metadata, not replace the independently configured route of a known host.
    @discardableResult
    func mergeDiscoveredFleet(hosts: [Host], feed: Feed? = nil, verifiedSeedId: String? = nil) throws -> CachedFleetSnapshot {
        try mergeFleet(hosts: hosts, feed: feed, savedAt: .now, routes: .preserve(except: verifiedSeedId))
    }

    private enum RouteUpdate {
        case replace
        case preserve(except: String?)
    }

    private func mergeFleet(hosts: [Host], feed: Feed?, savedAt: Date,
                            routes: RouteUpdate) throws -> CachedFleetSnapshot {
        try coordinate { root in
            let file = fleetFile(root)
            var snapshot = try read(CachedFleetSnapshot.self, at: file)
                ?? CachedFleetSnapshot(savedAt: savedAt, hosts: [], feeds: [])
            snapshot.hosts.removeAll(where: Self.isUnverifiedProvisionalHost)
            for host in hosts where !Self.isUnverifiedProvisionalHost(host) {
                if let index = snapshot.hosts.firstIndex(where: { $0.hostId == host.hostId }) {
                    if case let .preserve(exception) = routes, host.hostId != exception {
                        snapshot.hosts[index] = host.withBaseURL(snapshot.hosts[index].baseUrl)
                    } else {
                        snapshot.hosts[index] = host
                    }
                } else {
                    snapshot.hosts.append(host)
                }
            }
            if let feed {
                if let index = snapshot.feeds.firstIndex(where: { $0.hostId == feed.hostId }) {
                    if snapshot.feeds[index].generatedAt <= feed.generatedAt { snapshot.feeds[index] = feed }
                } else {
                    snapshot.feeds.append(feed)
                }
            }
            snapshot.savedAt = max(snapshot.savedAt, savedAt)
            try write(snapshot, at: file)
            return snapshot
        }
    }

    public func loadTask(hostId: String, taskId: String) throws -> CachedTaskDetail? {
        try coordinate { root in
            let file = try taskFile(root, hostId: hostId, taskId: taskId)
            guard let cached = try read(CachedTaskDetail.self, at: file) else { return nil }
            guard cached.detail.hostId == hostId, cached.detail.id == taskId else {
                throw SnapshotStoreError.mismatchedIdentity
            }
            try touch(file)
            return cached
        }
    }

    public func saveTask(_ cached: CachedTaskDetail) throws {
        try coordinate { root in
            let file = try taskFile(root, hostId: cached.detail.hostId, taskId: cached.detail.id)
            let parent = file.deletingLastPathComponent()
            try FileManager.default.createDirectory(at: parent, withIntermediateDirectories: true)
            if let existing = try read(CachedTaskDetail.self, at: file), existing.syncedAt > cached.syncedAt { return }
            try write(cached, at: file)
            try evict(in: parent, retaining: file.lastPathComponent)
        }
    }

    /// Removes a host and everything cached about it: its feed entry, task detail cache
    /// directory, and intent feedback. Returns nothing; missing artifacts are ignored.
    public func removeHost(hostId: String) throws {
        try coordinate { root in
            let file = fleetFile(root)
            var snapshot = try read(CachedFleetSnapshot.self, at: file)
                ?? CachedFleetSnapshot(savedAt: .now, hosts: [], feeds: [])
            snapshot.hosts.removeAll(where: { $0.hostId == hostId })
            snapshot.feeds.removeAll(where: { $0.hostId == hostId })
            try write(snapshot, at: file)
            try? FileManager.default.removeItem(at: root.appending(component: "tasks", directoryHint: .isDirectory)
                .appending(component: Self.component(hostId), directoryHint: .isDirectory))
            try? FileManager.default.removeItem(at: feedbackFile(root, hostId: hostId))
        }
    }

    /// Clear a server-confirmed resolution without guessing the task's next status or sync time.
    public func resolvePermission(hostId: String, taskId: String, permissionId: String) throws {
        try coordinate { root in
            let fleet = fleetFile(root)
            if var snapshot = try read(CachedFleetSnapshot.self, at: fleet),
               let index = snapshot.feeds.firstIndex(where: { $0.hostId == hostId }) {
                snapshot.feeds[index].pendingPermissions.removeAll { $0.id == permissionId && $0.agentId == taskId }
                for lane in [\Feed.lanes.waiting, \.lanes.running, \.lanes.review, \.lanes.done] {
                    if let task = snapshot.feeds[index][keyPath: lane].firstIndex(where: {
                        $0.id == taskId && $0.topPermission?.id == permissionId
                    }) {
                        snapshot.feeds[index][keyPath: lane][task].topPermission = nil
                    }
                }
                try write(snapshot, at: fleet)
            }
            let file = try taskFile(root, hostId: hostId, taskId: taskId)
            if var cached = try read(CachedTaskDetail.self, at: file), cached.detail.summary.topPermission?.id == permissionId {
                cached.detail.summary.topPermission = nil
                try write(cached, at: file)
            }
        }
    }

    /// Intent feedback is separate from the canonical v1 snapshot shapes. Keep only the latest per host.
    public struct IntentFeedback: Codable, Equatable, Sendable {
        public let taskId: String?
        public let message: String
        public let recordedAt: Date

        public init(taskId: String?, message: String, recordedAt: Date = .now) {
            self.taskId = taskId
            self.message = message
            self.recordedAt = recordedAt
        }
    }

    public func saveIntentFeedback(hostId: String, taskId: String?, message: String) throws {
        try coordinate { root in
            let file = try feedbackFile(root, hostId: hostId)
            try write(IntentFeedback(taskId: taskId, message: message, recordedAt: .now), at: file)
        }
    }

    public func loadIntentFeedback(hostId: String) throws -> IntentFeedback? {
        try coordinate(writing: false) { root in
            try read(IntentFeedback.self, at: feedbackFile(root, hostId: hostId))
        }
    }

    public func clearIntentFeedback(hostId: String, taskId: String?) throws {
        try coordinate { root in
            let file = try feedbackFile(root, hostId: hostId)
            if let feedback = try read(IntentFeedback.self, at: file), feedback.taskId == taskId {
                try FileManager.default.removeItem(at: file)
            }
        }
    }

    private static func prepare(_ root: URL) throws {
        let files = FileManager.default
        try files.createDirectory(at: root, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        // Some unsigned builds receive a container URL that they cannot actually write into.
        let probe = root.appending(component: ".access-\(UUID().uuidString)")
        try Data().write(to: probe, options: .withoutOverwriting)
        try files.removeItem(at: probe)
    }

    private func coordinate<T>(writing: Bool = true, _ operation: (URL) throws -> T) throws -> T {
        var coordinationError: NSError?
        var result: Result<T, any Error>?
        let coordinator = NSFileCoordinator(filePresenter: nil)
        if writing {
            coordinator.coordinate(writingItemAt: directory, options: [], error: &coordinationError) { url in
                result = Result { try operation(url) }
            }
        } else {
            coordinator.coordinate(readingItemAt: directory, options: [], error: &coordinationError) { url in
                result = Result { try operation(url) }
            }
        }
        if let coordinationError { throw coordinationError }
        guard let result else { throw SnapshotStoreError.coordinationFailed }
        return try result.get()
    }

    private func read<T: Decodable>(_ type: T.Type, at file: URL) throws -> T? {
        do { return try ProntoJSON.decoder().decode(type, from: Data(contentsOf: file)) }
        catch let error as CocoaError where error.code == .fileReadNoSuchFile { return nil }
    }

    private func write<T: Encodable>(_ value: T, at file: URL) throws {
        #if os(iOS)
        let options: Data.WritingOptions = [.atomic, .completeFileProtectionUntilFirstUserAuthentication]
        #else
        let options: Data.WritingOptions = .atomic
        #endif
        try ProntoJSON.encoder().encode(value).write(to: file, options: options)
    }

    private static func isUnverifiedProvisionalHost(_ host: Host) -> Bool {
        (host.hostId.hasPrefix("ts-node-") || host.hostId.hasPrefix("ts-dns-"))
            && !host.bridgeReachable
            && host.lastSeenAt == nil
    }

    private func fleetFile(_ root: URL) -> URL { root.appending(component: "fleet-summary.json") }

    private func taskFile(_ root: URL, hostId: String, taskId: String) throws -> URL {
        try root.appending(component: "tasks", directoryHint: .isDirectory)
            .appending(component: Self.component(hostId), directoryHint: .isDirectory)
            .appending(component: Self.component(taskId) + ".json")
    }

    private func feedbackFile(_ root: URL, hostId: String) throws -> URL {
        try root.appending(component: "intent-feedback-" + Self.component(hostId) + ".json")
    }

    private static func component(_ id: String) throws -> String {
        func letterDigitOrSeparator(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45 || byte == 95
        }
        let bytes = id.utf8
        guard let first = bytes.first, bytes.count <= 128, letterDigitOrSeparator(first),
              bytes.dropFirst().allSatisfy({ letterDigitOrSeparator($0) || $0 == 46 }) else {
            throw SnapshotStoreError.invalidIdentifier
        }
        // IDs are case-sensitive, but the default Apple filesystem is not. A prefix outside
        // the v1 ID grammar keeps the escaped namespace disjoint from literal filenames.
        if bytes.contains(where: { (65...90).contains($0) }) {
            return "~" + SHA256.hash(data: Data(bytes)).map { String(format: "%02x", $0) }.joined()
        }
        return id
    }

    private func touch(_ file: URL) throws {
        try FileManager.default.setAttributes([.modificationDate: Date.now], ofItemAtPath: file.path)
    }

    private func evict(in directory: URL, retaining name: String) throws {
        let files = FileManager.default
        let entries = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.contentModificationDateKey],
                                                    options: .skipsHiddenFiles).filter { $0.pathExtension == "json" }
        let excess = entries.count - tasksPerHost
        guard excess > 0 else { return }
        let ordered = try entries.filter { $0.lastPathComponent != name }.map { url in
            (url, try url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate ?? .distantPast)
        }.sorted { ($0.1, $0.0.lastPathComponent) < ($1.1, $1.0.lastPathComponent) }
        for (file, _) in ordered.prefix(excess) { try files.removeItem(at: file) }
    }
}
