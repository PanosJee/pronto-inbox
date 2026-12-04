import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Reusable fleet host row for T8 `ProntoHostsView` and T9 adaptive sidebar / host pickers.
public struct ProntoHostRowView: View {
    public enum Density: Sendable {
        case standard
        case compact
    }

    private let host: Host
    private let reachability: HostReachability?
    private let isVerifiedSeed: Bool
    private let intentFeedback: OfflineSnapshotStore.IntentFeedback?
    private let density: Density
    private let feedCounts: LaneCounts?

    public init(
        host: Host,
        reachability: HostReachability?,
        isVerifiedSeed: Bool = false,
        intentFeedback: OfflineSnapshotStore.IntentFeedback? = nil,
        density: Density = .standard,
        feedCounts: LaneCounts? = nil
    ) {
        self.host = host
        self.reachability = reachability
        self.isVerifiedSeed = isVerifiedSeed
        self.intentFeedback = intentFeedback
        self.density = density
        self.feedCounts = feedCounts
    }

    private var presentation: HostReachabilityPresentation {
        HostReachabilityPresentation(host: host, reachability: reachability)
    }

    private var waiting: Int { feedCounts?.waiting ?? host.waitingCount }
    private var running: Int { feedCounts?.running ?? host.runningCount }
    private var review: Int { feedCounts?.review ?? host.reviewCount }

    public var body: some View {
        TimelineView(.periodic(from: .now, by: 30)) { context in
            let badgeText = presentation.badgeText(referenceDate: context.date)
            VStack(alignment: .leading, spacing: density == .compact ? 6 : 8) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text(host.hostname)
                        .font(density == .compact ? .subheadline.weight(.semibold) : .headline)
                        .lineLimit(1)

                    if isVerifiedSeed {
                        Text("Seed")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 2)
                            .background(.quaternary.opacity(0.7), in: Capsule())
                    }

                    Spacer(minLength: 8)

                    reachabilityPill(text: badgeText)
                }

                if density == .standard {
                    HStack(alignment: .center, spacing: 8) {
                        Text(displayEndpoint)
                            .font(.caption.monospaced())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: 8)

                        if let version = host.paseoVersion, !version.isEmpty {
                            Text("v\(version)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(.secondary)
                        }
                    }
                }

                laneCountsRow

                if let intentFeedback {
                    Label(intentFeedback.message, systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .lineLimit(2)
                }
            }
            .padding(.vertical, density == .compact ? 2 : 4)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(accessibilitySummary(badgeText: badgeText))
        }
    }

    private func reachabilityPill(text: String) -> some View {
        HStack(spacing: 4) {
            Image(systemName: presentation.systemImage)
                .font(.caption2)
                .accessibilityHidden(true)
            Text(text)
                .font(.caption.weight(.medium))
                .lineLimit(1)
        }
        .foregroundStyle(presentation.tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(presentation.tint.opacity(0.12), in: Capsule())
    }

    private var laneCountsRow: some View {
        HStack(spacing: 12) {
            laneCountItem(
                label: density == .compact ? "W" : "Waiting",
                count: waiting,
                tint: waiting > 0 ? .orange : .secondary
            )
            laneCountItem(
                label: density == .compact ? "R" : "Running",
                count: running,
                tint: running > 0 ? .blue : .secondary
            )
            laneCountItem(
                label: density == .compact ? "V" : "Review",
                count: review,
                tint: review > 0 ? .green : .secondary
            )
            Spacer(minLength: 0)
        }
    }

    private func laneCountItem(label: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 4) {
            Text("\(count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
            Text(label)
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    private var displayEndpoint: String {
        if host.baseUrl.scheme?.lowercased() == "http" {
            return host.baseUrl.absoluteString
        }
        return host.dnsName.isEmpty ? host.baseUrl.absoluteString : host.dnsName
    }

    private func accessibilitySummary(badgeText: String) -> String {
        var parts = [
            host.hostname,
            badgeText,
            "\(waiting) waiting",
            "\(running) running",
            "\(review) review",
        ]
        if isVerifiedSeed { parts.append("verified seed host") }
        if let version = host.paseoVersion {
            parts.append("Paseo \(version)")
        }
        return parts.joined(separator: ", ")
    }
}
