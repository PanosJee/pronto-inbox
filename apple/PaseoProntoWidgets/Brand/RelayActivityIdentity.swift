import SwiftUI
import WidgetKit

/// Identity only: the activity presentation owns its background, margins and status.
struct RelayActivityIdentity: View {
    let host: String
    private let project: String?

    init(host: String, project: String?) {
        self.host = host
        let name = project?.trimmingCharacters(in: .whitespacesAndNewlines)
        self.project = name?.isEmpty == false ? name : nil
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 7) {
            RelayActivityMark()
                .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }

            if let project {
                let label = RelayActivityProjectLabel(project: project)
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        hostLabel
                        label
                    }
                    VStack(alignment: .leading, spacing: 3) {
                        hostLabel
                        label
                    }
                }
            } else {
                hostLabel
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
    }

    private var hostLabel: some View {
        Text(verbatim: host)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .truncationMode(.middle)
            .accessibilityLabel(Text("Host: \(host)"))
            .privacySensitive()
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

    var body: some View {
        Image("RelayMark")
            .renderingMode(.template)
            .resizable()
            .scaledToFit()
            .frame(width: 21, height: 21)
            .foregroundStyle(renderingMode == .fullColor ? Color.accentColor : Color.primary)
            .widgetAccentable()
            .accessibilityLabel("Paseo Pronto")
    }
}
