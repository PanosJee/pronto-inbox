import SwiftUI
import WidgetKit

/// Identity only: the activity presentation owns its background, margins and status.
struct RelayActivityIdentity: View {
    let host: String

    init(host: String) {
        self.host = host
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            RelayActivityMark(size: 18)
                .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }

            Text(verbatim: host)
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.primary)
                .truncationMode(.middle)
                .privacySensitive()
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(Text("Host: \(host)"))
    }
}

struct RelayActivityProjectLabel: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.colorScheme) private var colorScheme
    let project: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: "folder.fill")
                .foregroundStyle(renderingMode == .fullColor ? RelayIdentity.projectColor(nil, name: project, colorScheme: colorScheme) : Color.primary)
                .widgetAccentable()
            Text(verbatim: project)
                .foregroundStyle(.primary)
        }
        .font(.footnote.weight(.medium))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text("Project: \(project)"))
        .privacySensitive()
    }
}

/// The compact leading region is physically constrained even at accessibility text sizes.
struct RelayActivityMark: View {
    @Environment(\.widgetRenderingMode) private var renderingMode
    var size: CGFloat = 21

    var body: some View {
        Image("RelayMark")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: size, height: size)
            .foregroundStyle(renderingMode == .fullColor ? Color.accentColor : Color.primary)
            .widgetAccentable()
            .accessibilityLabel("Pronto")
    }
}
