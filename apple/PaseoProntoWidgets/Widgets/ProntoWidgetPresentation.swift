import SwiftUI
import WidgetKit

extension ProntoFleetStatusEntry {
    var statusTitle: LocalizedStringKey {
        switch availability {
        case .sharedStorageUnavailable: "Shared data unavailable"
        case .noSnapshot: "No saved fleet yet"
        case .ready:
            switch connection {
            case .tailscaleOff: "Tailscale last seen off"
            case .offline: "Offline snapshot"
            case .someOffline: "Some hosts offline"
            case .partial: "Partial snapshot"
            case nil: isPreview ? "Preview" : "Saved snapshot"
            }
        }
    }

    var statusSymbol: String {
        switch availability {
        case .sharedStorageUnavailable: "lock"
        case .noSnapshot: "link"
        case .ready:
            switch connection {
            case .tailscaleOff, .offline, .someOffline: "network.slash"
            case .partial: "exclamationmark.circle"
            case nil: "clock"
            }
        }
    }

    var timestamp: Text {
        guard let savedAt else { return Text("Save time unknown") }
        let age = Text(.currentDate, format: .reference(to: savedAt, maxFieldCount: 1))
        return Text("Saved \(age)")
    }
}

struct ProntoWidgetMasthead: View {
    let title: LocalizedStringKey

    var body: some View {
        Label {
            Text(title).font(.caption.weight(.bold))
        } icon: {
            Image("RelayMark")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 16, height: 16)
                .foregroundStyle(Color.accentColor)
                .widgetAccentable()
        }
        .accessibilityAddTraits(.isHeader)
    }
}

struct ProntoWidgetUnavailable: View {
    let entry: ProntoFleetStatusEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(entry.statusTitle)
                .font(.system(.headline, design: .serif, weight: .semibold))
            if entry.availability == .sharedStorageUnavailable {
                Text("View your fleet in Pronto.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Open Pronto to sync a host.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .lineLimit(2)
    }
}
