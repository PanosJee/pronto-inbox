import ProntoModels
import struct ProntoModels.Host
import ProntoState
import SwiftUI

/// Reusable fleet host row for `ProntoHostsView` and adaptive sidebar / host pickers.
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
            VStack(alignment: .leading, spacing: density == .compact ? 5 : 8) {
                if density == .compact {
                    HStack(alignment: .center, spacing: 6) {
                        Circle()
                            .fill(presentation.tint)
                            .frame(width: 7, height: 7)
                            .accessibilityHidden(true)

                        Text(host.hostname)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(RelayColors.inkPrimary)
                            .lineLimit(1)

                        Spacer(minLength: 4)

                        if isVerifiedSeed {
                            Text("Seed")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(RelayColors.inkSecondary)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(RelayColors.inkSecondary.opacity(0.12), in: Capsule())
                                .fixedSize()
                        }
                    }

                    HStack(alignment: .center, spacing: 8) {
                        Text(badgeText)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(
                                presentation.status == .connected
                                    ? RelayColors.inkSecondary
                                    : presentation.tint
                            )
                            .lineLimit(1)

                        laneCountsRow
                    }
                } else {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(host.hostname)
                            .font(.headline)
                            .foregroundStyle(RelayColors.inkPrimary)
                            .lineLimit(1)

                        if isVerifiedSeed {
                            Text("Seed")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(RelayColors.inkSecondary)
                                .padding(.horizontal, 7)
                                .padding(.vertical, 2)
                                .background(RelayColors.inkSecondary.opacity(0.12), in: Capsule())
                        }

                        Spacer(minLength: 8)

                        reachabilityPill(text: badgeText)
                    }

                    HStack(alignment: .center, spacing: 8) {
                        Text(displayEndpoint)
                            .font(.caption.monospaced())
                            .foregroundStyle(RelayColors.inkSecondary)
                            .lineLimit(1)
                            .truncationMode(.middle)

                        Spacer(minLength: 8)

                        if let version = host.paseoVersion, !version.isEmpty {
                            Text("v\(version)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(RelayColors.inkSecondary)
                        }
                    }

                    laneCountsRow
                }

                if let intentFeedback {
                    HStack(alignment: .firstTextBaseline, spacing: 5) {
                        Image(systemName: "exclamationmark.triangle")
                            .font(.caption)
                            .accessibilityHidden(true)
                        Text(intentFeedback.message)
                            .font(.caption)
                            .lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(RelayColors.waiting)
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
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(presentation.tint)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(presentation.tint.opacity(0.12), in: Capsule())
    }

    private var laneCountsRow: some View {
        HStack(spacing: 10) {
            if waiting == 0 && running == 0 && review == 0 {
                Label("All clear", systemImage: RelayLaneKind.done.symbol)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(RelayColors.inkSecondary)
            } else {
                if waiting > 0 {
                    laneCountItem(
                        label: density == .compact ? "W" : "Waiting",
                        count: waiting,
                        tint: RelayLaneKind.waiting.tint
                    )
                }
                if running > 0 {
                    laneCountItem(
                        label: density == .compact ? "R" : "Running",
                        count: running,
                        tint: RelayLaneKind.running.tint
                    )
                }
                if review > 0 {
                    laneCountItem(
                        label: density == .compact ? "V" : "Review",
                        count: review,
                        tint: RelayLaneKind.review.tint
                    )
                }
            }
            Spacer(minLength: 0)
        }
    }

    private func laneCountItem(label: String, count: Int, tint: Color) -> some View {
        HStack(spacing: 4) {
            Circle()
                .fill(tint)
                .frame(width: 6, height: 6)
                .accessibilityHidden(true)
            Text("\(count)")
                .font(.caption.weight(.semibold).monospacedDigit())
                .foregroundStyle(tint)
                .contentTransition(.numericText())
            Text(label)
                .font(.caption)
                .foregroundStyle(RelayColors.inkSecondary)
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
            parts.append("Bridge \(version)")
        }
        return parts.joined(separator: ", ")
    }
}
