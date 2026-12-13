import Foundation
import SwiftUI
import WidgetKit

/// Fleet snapshot content. The widget configuration supplies native margins and the removable Canvas background.
struct RelayFleetFace: View {
    let hostCount: Int
    let waiting: Int
    let running: Int
    let review: Int
    let savedAt: Date?

    @Environment(\.widgetFamily) private var family
    @Environment(\.widgetRenderingMode) private var renderingMode
    @ScaledMetric(relativeTo: .largeTitle) private var figureSize: CGFloat = 56

    init(hostCount: Int, waiting: Int, running: Int, review: Int, savedAt: Date?) {
        self.hostCount = hostCount
        self.waiting = waiting
        self.running = running
        self.review = review
        self.savedAt = savedAt
    }

    private enum Lane: String {
        case waiting, review, running

        var title: LocalizedStringKey {
            switch self {
            case .waiting: "Waiting"
            case .review: "For review"
            case .running: "Running"
            }
        }

        var relayKind: RelayLaneKind {
            switch self {
            case .waiting: .waiting
            case .review: .review
            case .running: .running
            }
        }

        var symbol: String { relayKind.symbol }
        var tint: Color { relayKind.tint }
    }

    // Prioritize work that needs someone over work already in progress.
    private var lead: Lane? {
        guard hostCount > 0 else { return nil }
        if waiting > 0 { return .waiting }
        if review > 0 { return .review }
        if running > 0 { return .running }
        return nil
    }

    private func count(for lane: Lane) -> Int {
        switch lane {
        case .waiting: waiting
        case .review: review
        case .running: running
        }
    }

    private var destination: URL? {
        if let lead { return URL(string: "pronto://lane/\(lead.rawValue)") }
        return URL(string: hostCount == 0 ? "pronto://onboarding" : "pronto://home")
    }

    private var statusSymbol: String {
        lead?.symbol ?? (hostCount == 0 ? "link" : "checkmark")
    }

    private var status: Text {
        switch lead {
        case .waiting: Text("\(waiting) waiting")
        case .review: Text("\(review) for review")
        case .running: Text("\(running) running")
        case nil: hostCount == 0 ? Text("Pair a host") : Text("All clear")
        }
    }

    private var stamp: Text {
        if let savedAt {
            let age = Text(.currentDate, format: .reference(to: savedAt, maxFieldCount: 1))
            return Text("Saved \(age)")
        }
        return hostCount == 0 ? Text("No saved hosts") : Text("Save time unknown")
    }

    private var spokenSummary: Text {
        if family == .systemMedium, hostCount > 0 {
            let hosts = Text("^[\(hostCount) host](inflect: true)")
            if lead == nil { return Text("Fleet. All clear. \(hosts).") }
            return Text("Fleet. \(waiting) waiting, \(review) for review, \(running) running. \(hosts).")
        }
        return Text("Fleet. \(status).")
    }

    var body: some View {
        Group {
            switch family {
            #if os(iOS)
            case .accessoryInline:
                Label { status } icon: { Image(systemName: statusSymbol) }
            case .accessoryCircular:
                VStack(spacing: 0) {
                    Image(systemName: statusSymbol)
                        .font(lead == nil ? .title2 : .caption)
                    if let lead {
                        Text(count(for: lead), format: .number)
                            .font(.title3.bold().monospacedDigit())
                            .minimumScaleFactor(0.55)
                            .lineLimit(1)
                    }
                }
            case .accessoryRectangular:
                VStack(alignment: .leading, spacing: 1) {
                    masthead
                    Label { status } icon: { Image(systemName: statusSymbol) }
                        .font(.headline)
                    stamp.font(.caption).foregroundStyle(.secondary)
                }
                .lineLimit(1)
            #endif
            case .systemMedium: page(wide: true)
            default: page(wide: false)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spokenSummary)
        .accessibilityValue(stamp)
        .widgetURL(destination)
    }

    private var masthead: some View {
        HStack(spacing: 5) {
            Image("RelayMark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .foregroundStyle(Color.accentColor)
                .widgetAccentable()
            Text("Pronto")
                .font(.caption.weight(.bold))
        }
    }

    private func page(wide: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack {
                masthead
                Spacer(minLength: 4)
                if wide, hostCount > 0 {
                    Text("^[\(hostCount) host](inflect: true)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(RelayColors.inkSecondary)
                }
            }
            Spacer(minLength: 0)
            HStack(alignment: .bottom, spacing: 14) {
                headline
                    .frame(maxWidth: .infinity, alignment: .leading)
                if wide, hostCount > 0 {
                    VStack(spacing: 6) {
                        if lead != .waiting { ledgerRow(.waiting) }
                        if lead != .review { ledgerRow(.review) }
                        if lead != .running { ledgerRow(.running) }
                    }
                    .frame(maxWidth: .infinity)
                }
            }
            Spacer(minLength: 0)
            Divider()
                .overlay(RelayColors.hairline)
            stamp
                .font(.caption2.weight(.medium))
                .foregroundStyle(RelayColors.inkSecondary)
                .padding(.top, 2)
        }
        .lineLimit(1)
    }

    @ViewBuilder private var headline: some View {
        if let lead {
            let leadTint = renderingMode == .fullColor ? lead.tint : Color.primary
            VStack(alignment: .leading, spacing: 0) {
                Text(count(for: lead), format: .number)
                    .font(.system(size: figureSize, weight: .semibold, design: .serif).monospacedDigit())
                    .foregroundStyle(leadTint)
                    .widgetAccentable()
                    .minimumScaleFactor(0.45)
                Label {
                    Text(lead.title)
                        .foregroundStyle(RelayColors.inkPrimary)
                } icon: {
                    Image(systemName: lead.symbol)
                        .foregroundStyle(leadTint)
                        .widgetAccentable()
                }
                .font(.headline)
            }
        } else {
            VStack(alignment: .leading, spacing: 3) {
                Image(systemName: statusSymbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(hostCount == 0 ? Color.accentColor : RelayColors.review)
                    .widgetAccentable()
                status
                    .font(.system(.title2, design: .serif, weight: .semibold))
                    .foregroundStyle(RelayColors.inkPrimary)
                    .minimumScaleFactor(0.75)
            }
        }
    }

    private func ledgerRow(_ lane: Lane) -> some View {
        let countValue = count(for: lane)
        let activeTint = (renderingMode == .fullColor && countValue > 0) ? lane.tint : RelayColors.inkSecondary
        return HStack(spacing: 6) {
            Image(systemName: lane.symbol)
                .frame(width: 16)
                .foregroundStyle(activeTint)
                .widgetAccentable()
            Text(lane.title)
                .foregroundStyle(RelayColors.inkPrimary)
            Spacer(minLength: 4)
            Text(countValue, format: .number)
                .fontWeight(.semibold)
                .foregroundStyle(countValue > 0 ? activeTint : RelayColors.inkSecondary)
                .monospacedDigit()
        }
        .font(.subheadline)
    }
}
