import Foundation
import ProntoModels
import Security

/// Compact fleet payload mirrored into the shared Keychain access group on iOS builds
/// without an App Group entitlement (such as Personal Team installs), so WidgetKit
/// extensions can render real fleet counts and pending approvals.
public struct WidgetSharedSnapshot: Codable, Equatable, Sendable {
    public let snapshot: CachedFleetSnapshot
    public let reachability: [String: ReachabilityStatus]
    public let intentFeedback: [String: OfflineSnapshotStore.IntentFeedback]

    public init(
        snapshot: CachedFleetSnapshot,
        reachability: [String: ReachabilityStatus],
        intentFeedback: [String: OfflineSnapshotStore.IntentFeedback]
    ) {
        self.snapshot = Self.compact(snapshot)
        self.reachability = reachability
        self.intentFeedback = intentFeedback
    }

    /// Strips non-waiting task arrays while preserving lane counts, waiting tasks (for
    /// approval titles), and pending permissions so the Keychain payload stays small.
    public static func compact(_ snapshot: CachedFleetSnapshot) -> CachedFleetSnapshot {
        let compactFeeds = snapshot.feeds.map { feed in
            Feed(
                hostId: feed.hostId,
                generatedAt: feed.generatedAt,
                counts: feed.counts,
                lanes: Feed.Lanes(
                    waiting: feed.lanes.waiting,
                    running: [],
                    review: [],
                    done: []
                ),
                pendingPermissions: feed.pendingPermissions
            )
        }
        return CachedFleetSnapshot(savedAt: snapshot.savedAt, hosts: snapshot.hosts, feeds: compactFeeds)
    }
}

public enum WidgetKeychainSnapshotStore: Sendable {
    public enum LoadResult: Sendable {
        case loaded(WidgetSharedSnapshot)
        case empty
        case unavailable(OSStatus)
    }

    private static let service = "app.pronto.client.widget-snapshot-v1"
    private static let account = "fleet"

    @discardableResult
    public static func save(_ payload: WidgetSharedSnapshot) -> OSStatus {
        guard let data = try? ProntoJSON.encoder().encode(payload) else {
            return errSecParam
        }

        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
        ]
        let attributes: [CFString: Any] = [
            kSecValueData: data,
            kSecAttrAccessible: kSecAttrAccessibleAfterFirstUnlock,
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return errSecSuccess
        }
        if updateStatus == errSecItemNotFound {
            var addQuery = query
            addQuery[kSecValueData] = data
            addQuery[kSecAttrAccessible] = kSecAttrAccessibleAfterFirstUnlock
            return SecItemAdd(addQuery as CFDictionary, nil)
        }
        return updateStatus
    }

    public static func load() -> LoadResult {
        let query: [CFString: Any] = [
            kSecClass: kSecClassGenericPassword,
            kSecAttrService: service,
            kSecAttrAccount: account,
            kSecReturnData: true,
            kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        if status == errSecItemNotFound {
            return .empty
        }
        guard status == errSecSuccess, let data = item as? Data else {
            return .unavailable(status)
        }
        guard let decoded = try? ProntoJSON.decoder().decode(WidgetSharedSnapshot.self, from: data) else {
            return .empty
        }
        return .loaded(decoded)
    }
}
