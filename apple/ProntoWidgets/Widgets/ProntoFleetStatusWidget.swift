import SwiftUI
import WidgetKit

// Preserve the installed kind and the standalone RelayFleetFace previews.
struct ProntoFleetStatusWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "app.pronto.client.widget.fleet-status", provider: ProntoWidgetProvider(includesApprovals: false)) { entry in
            ProntoFleetStatusWidgetView(entry: entry)
                .containerBackground(Color("Canvas"), for: .widget)
        }
        .configurationDisplayName("Fleet Status")
        .description("See waiting, running, and review counts from your saved fleet.")
        #if os(iOS)
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryInline, .accessoryCircular, .accessoryRectangular])
        #else
        .supportedFamilies([.systemSmall, .systemMedium])
        #endif
    }
}

private struct ProntoFleetStatusWidgetView: View {
    let entry: ProntoFleetStatusEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode

    private var destination: URL? {
        if entry.isPreview { return nil }
        if entry.availability != .ready { return URL(string: "pronto://home") }
        if entry.waitingCount > 0 { return URL(string: "pronto://lane/waiting") }
        if entry.reviewCount > 0 { return URL(string: "pronto://lane/review") }
        if entry.runningCount > 0 { return URL(string: "pronto://lane/running") }
        return URL(string: "pronto://home")
    }

    var body: some View {
        if family == .systemMedium, entry.availability == .ready, entry.connection == nil, !entry.isPreview {
            RelayFleetFace(hostCount: entry.hostCount, waiting: entry.waitingCount, running: entry.runningCount,
                           review: entry.reviewCount, savedAt: entry.savedAt)
                .privacySensitive()
        } else {
            compactFace.widgetURL(destination)
        }
    }

    @ViewBuilder private var compactFace: some View {
        switch family {
        #if os(iOS)
        case .accessoryInline:
            if entry.availability != .ready || entry.connection != nil {
                Label(entry.statusTitle, systemImage: entry.statusSymbol)
            } else {
                Text("\(entry.waitingCount) waiting · \(entry.runningCount) running · \(entry.reviewCount) review")
                    .privacySensitive()
            }
        case .accessoryCircular:
            VStack(spacing: 0) {
                Image(systemName: entry.connection == nil && entry.availability == .ready ? RelayLaneKind.waiting.symbol : entry.statusSymbol)
                if entry.availability == .ready {
                    Text(entry.waitingCount, format: .number).font(.headline.monospacedDigit()).privacySensitive()
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(entry.availability == .ready ? Text("\(entry.waitingCount) waiting") : Text(entry.statusTitle))
            .accessibilityValue(Text(entry.statusTitle))
            .privacySensitive(entry.availability == .ready)
        case .accessoryRectangular:
            VStack(alignment: .leading, spacing: 2) {
                Label(entry.statusTitle, systemImage: entry.statusSymbol).font(.caption.bold())
                if entry.availability == .ready {
                    Text("\(entry.waitingCount) W · \(entry.runningCount) R · \(entry.reviewCount) Rev")
                        .font(.caption.monospacedDigit())
                        .accessibilityLabel(Text("\(entry.waitingCount) waiting, \(entry.runningCount) running, \(entry.reviewCount) for review"))
                        .privacySensitive()
                    entry.timestamp.font(.caption2).foregroundStyle(.secondary)
                } else {
                    Text("Open Pronto").font(.caption)
                }
            }
            .lineLimit(1)
        #endif
        default:
            VStack(alignment: .leading, spacing: 4) {
                ProntoWidgetMasthead(title: "Fleet")
                Spacer(minLength: 0)
                if entry.availability == .ready {
                    ledger.font(.subheadline.monospacedDigit()).privacySensitive()
                    Spacer(minLength: 0)
                    Divider()
                        .overlay(RelayColors.hairline)
                    if entry.connection != nil || entry.isPreview {
                        Label(entry.statusTitle, systemImage: entry.statusSymbol)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(RelayColors.waiting)
                    }
                    entry.timestamp.font(.caption2).foregroundStyle(RelayColors.inkSecondary)
                } else {
                    ProntoWidgetUnavailable(entry: entry)
                    Spacer(minLength: 0)
                }
            }
            .lineLimit(1)
            .minimumScaleFactor(0.75)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var ledger: some View {
        VStack(spacing: 3) {
            lane("Waiting", kind: .waiting, count: entry.waitingCount)
            lane("Running", kind: .running, count: entry.runningCount)
            lane("Review", kind: .review, count: entry.reviewCount)
        }
    }

    private func lane(_ title: LocalizedStringKey, kind: RelayLaneKind, count: Int) -> some View {
        let tint = (renderingMode == .fullColor && count > 0) ? kind.tint : RelayColors.inkSecondary
        return HStack(spacing: 5) {
            Label {
                Text(title)
                    .foregroundStyle(RelayColors.inkPrimary)
            } icon: {
                Image(systemName: kind.symbol)
                    .foregroundStyle(tint)
                    .widgetAccentable()
            }
            Spacer(minLength: 3)
            Text(count, format: .number)
                .fontWeight(.semibold)
                .foregroundStyle(count > 0 ? tint : RelayColors.inkSecondary)
        }
        .accessibilityElement(children: .combine)
    }
}
