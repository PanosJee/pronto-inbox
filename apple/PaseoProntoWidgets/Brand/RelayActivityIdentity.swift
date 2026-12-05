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
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            RelayActivityMark(size: 18)
                .alignmentGuide(.firstTextBaseline) { $0.height * 0.8 }

            if let project {
                Text(verbatim: project)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .privacySensitive()

                Text("·")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)

                Text(verbatim: host)
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                    .truncationMode(.middle)
                    .privacySensitive()
            } else {
                Text(verbatim: host)
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.primary)
                    .truncationMode(.middle)
                    .privacySensitive()
            }
        }
        .lineLimit(1)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(project.map { Text("Project: \($0), Host: \(host)") } ?? Text("Host: \(host)"))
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
            .accessibilityLabel("Paseo Pronto")
    }
}
