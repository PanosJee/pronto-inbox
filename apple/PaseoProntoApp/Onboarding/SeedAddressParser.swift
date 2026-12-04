import Foundation
import ProntoClient

public struct ResolvedSeedAddress: Equatable, Sendable {
    public enum Kind: Equatable, Sendable {
        case httpsBridge
        case tailscaleService(name: String)
        case localLoopback
    }

    public let url: URL
    public let kind: Kind
    public let appliedTailnetSuffix: String?
    public let usedInferredSuffix: Bool

    public var isLoopbackHTTP: Bool { kind == .localLoopback }
}

public enum SeedAddressResolution: Equatable, Sendable {
    case empty
    case resolved(ResolvedSeedAddress)
    case needsTailnetSuffix(hostLabel: String, isService: Bool, port: Int)
    case invalid(String)

    public var resolvedAddress: ResolvedSeedAddress? {
        if case let .resolved(address) = self { return address }
        return nil
    }
}

/// Resolves only the address. URLSession verifies TLS when the user explicitly connects.
public enum SeedAddressParser {
    private static let defaultPort = 6789

    public static func resolve(
        seed: String,
        tailnetInput: String = "",
        portInput: String = "",
        knownTailnetSuffix: String? = nil
    ) -> SeedAddressResolution {
        let input = seed.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty else { return .empty }
        guard input.rangeOfCharacter(from: .whitespacesAndNewlines.union(.controlCharacters)) == nil else {
            return .invalid("Remove spaces or line breaks from the bridge address.")
        }
        let rawPort = portInput.trimmingCharacters(in: .whitespacesAndNewlines)
        let override = parsePort(rawPort)
        guard rawPort.isEmpty || override != nil else { return .invalid("Enter a port between 1 and 65535.") }

        let isService = input.lowercased().hasPrefix("svc:")
        let hasScheme = !isService && input.contains("://")
        let endpoint = isService ? String(input.dropFirst(4)) : input
        guard var components = URLComponents(string: hasScheme ? endpoint : "https://\(endpoint)"),
              let scheme = components.scheme?.lowercased(), let host = components.host, !host.isEmpty,
              components.user == nil, components.password == nil, components.query == nil, components.fragment == nil,
              hasScheme || components.path.isEmpty || (!isService && components.path == "/") else {
            return .invalid("Enter a MagicDNS hostname, svc:<name>, or a complete HTTPS bridge URL.")
        }
        if let port = components.port, !(1...65535).contains(port) {
            return .invalid("Enter a port between 1 and 65535.")
        }
        let port = override ?? components.port ?? defaultPort
        components.port = port

        let loopback = ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased())
        guard scheme == "https" || (scheme == "http" && loopback) else {
            return .invalid("Remote bridges require HTTPS. HTTP is only allowed for a local loopback bridge.")
        }
        if loopback && !hasScheme && !isService {
            return .invalid("Enter the full loopback URL, such as http://127.0.0.1:\(port).")
        }

        let kind: ResolvedSeedAddress.Kind
        if isService {
            guard TailnetSuffixStore.isDNSLabel(host[...]) else {
                return .invalid("A Service name must be one DNS label, such as svc:paseo.")
            }
            kind = .tailscaleService(name: host.lowercased())
        } else {
            kind = scheme == "http" ? .localLoopback : .httpsBridge
        }

        if isService || (!loopback && !host.contains(".") && !host.contains(":")) {
            guard TailnetSuffixStore.isDNSLabel(host[...]) else { return .invalid("Enter a valid MagicDNS hostname.") }
            let explicit = tailnetInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !explicit.isEmpty && TailnetSuffixStore.normalizeSuffixInput(explicit) == nil {
                return .invalid("Enter a tailnet name or suffix, such as example.ts.net.")
            }
            let inferred = explicit.isEmpty
            let rawSuffix = inferred ? knownTailnetSuffix : explicit
            guard let suffix = rawSuffix.flatMap(TailnetSuffixStore.normalizeSuffixInput) else {
                return .needsTailnetSuffix(hostLabel: isService ? "svc:\(host)" : host, isService: isService, port: port)
            }
            components.host = "\(host.lowercased()).\(suffix)"
            return address(components, kind: kind, appliedSuffix: suffix, inferred: inferred)
        }
        return address(components, kind: kind)
    }

    /// A scan only fills the review form; even a valid payload cannot initiate a connection.
    public static func parseQRPayload(_ rawPayload: String) -> ProntoOnboardingDraft? {
        let payload = rawPayload.trimmingCharacters(in: .whitespacesAndNewlines)
        let link = URL(string: payload).flatMap(ProntoOnboardingDraft.init(deepLinkURL:))
        let draft = ProntoOnboardingDraft(seed: link?.seed ?? payload, tailnet: link?.tailnet, port: link?.port, source: .qrCode)
        switch resolve(seed: draft.seed, tailnetInput: draft.tailnet ?? "", portInput: draft.port ?? "") {
        case .empty, .invalid: return nil
        case .resolved, .needsTailnetSuffix: return draft
        }
    }

    private static func address(
        _ components: URLComponents,
        kind: ResolvedSeedAddress.Kind,
        appliedSuffix: String? = nil,
        inferred: Bool = false
    ) -> SeedAddressResolution {
        guard let input = components.url?.absoluteString, let url = try? ProntoClient.normalizeSeed(input) else {
            return .invalid("Enter a valid bridge address.")
        }
        return .resolved(ResolvedSeedAddress(url: url, kind: kind, appliedTailnetSuffix: appliedSuffix, usedInferredSuffix: inferred))
    }

    private static func parsePort(_ raw: String) -> Int? {
        guard raw.utf8.allSatisfy({ (48...57).contains($0) }),
              let value = Int(raw), (1...65535).contains(value) else { return nil }
        return value
    }
}
