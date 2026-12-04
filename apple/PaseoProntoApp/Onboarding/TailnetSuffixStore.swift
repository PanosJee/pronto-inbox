import Foundation

/// Persists and infers the user's known `.ts.net` tailnet suffix so MagicDNS short names
/// and `svc:<name>` services can resolve to valid TLS hostnames without weakening certificate checks.
public enum TailnetSuffixStore {
    private static let defaultsKey = "app.pronto.client.lastKnownTailnetSuffix"

    /// Returns a suffix from the current or last successful seed connection, never from a discovered peer.
    public static func inferKnownSuffix(
        verifiedSeedHost: VerifiedSeedHost?,
        defaults: UserDefaults = .standard
    ) -> String? {
        if let seedHost = verifiedSeedHost?.baseURL.host(),
           let suffix = extractTailnetSuffix(fromHost: seedHost) {
            return suffix
        }

        if let stored = defaults.string(forKey: defaultsKey),
           let normalized = normalizeSuffixInput(stored) {
            return normalized
        }

        return nil
    }

    /// Remembers the suffix of a successfully paired TLS endpoint.
    public static func recordSuffix(from url: URL, defaults: UserDefaults = .standard) {
        guard let host = url.host(),
              let suffix = extractTailnetSuffix(fromHost: host) else { return }
        defaults.set(suffix, forKey: defaultsKey)
    }

    /// Extracts `<tailnet>.ts.net` from a full MagicDNS hostname like `mac-mini.example.ts.net`.
    public static func extractTailnetSuffix(fromHost rawHost: String) -> String? {
        let host = rawHost
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        guard host.hasSuffix(".ts.net") else { return nil }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 4, labels.allSatisfy(isDNSLabel) else { return nil }
        return labels.dropFirst().joined(separator: ".")
    }

    /// Normalizes a user-supplied tailnet name or suffix (`tail1234` or `tail1234.ts.net`)
    /// into a canonical `<tailnet>.ts.net` suffix.
    public static func normalizeSuffixInput(_ raw: String) -> String? {
        let trimmed = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "."))
            .lowercased()
        guard !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            return nil
        }

        let candidate = trimmed.hasSuffix(".ts.net") ? trimmed : "\(trimmed).ts.net"
        let labels = candidate.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 3, labels.allSatisfy(isDNSLabel) else { return nil }
        return candidate
    }

    static func isDNSLabel(_ label: Substring) -> Bool {
        (1...63).contains(label.utf8.count)
            && label.first != "-"
            && label.last != "-"
            && label.utf8.allSatisfy { isASCIIAlphanumeric($0) || $0 == 45 }
    }

    private static func isASCIIAlphanumeric(_ byte: UInt8) -> Bool {
        (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
    }
}
