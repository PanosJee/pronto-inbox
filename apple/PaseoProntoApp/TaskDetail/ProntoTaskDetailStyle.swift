import Foundation
import ProntoModels
import SwiftUI
#if os(iOS)
import UIKit
#elseif os(macOS)
import AppKit
#endif

struct ProntoDetailPalette {
    let canvas: Color
    let surface: Color
    let destructive: Color
    let added: Color
    let waiting: Color

    init(_ scheme: ColorScheme) {
        let dark = scheme == .dark
        canvas = Self.color(dark ? 0x191829 : 0xF7F4EC)
        surface = Self.color(dark ? 0x232138 : 0xFFFDF9)
        destructive = Self.color(dark ? 0xFF907D : 0xAF3728)
        added = Self.color(dark ? 0x82D7B3 : 0x246C52)
        waiting = Self.color(dark ? 0xFFBD86 : 0x8B4F21)
    }

    private static func color(_ rgb: UInt32) -> Color {
        Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
              blue: Double(rgb & 255) / 255)
    }
}

extension View {
    func prontoDetailSurface() -> some View { modifier(ProntoDetailSurface()) }
}

private struct ProntoDetailSurface: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(ProntoDetailPalette(colorScheme).surface, in: RoundedRectangle(cornerRadius: 12))
            .overlay {
                RoundedRectangle(cornerRadius: 12).strokeBorder(.primary.opacity(0.09))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

struct ProntoDetailHeading: View {
    let title: LocalizedStringKey
    let icon: String

    var body: some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }
}

struct ProntoDetailCopyButton: View {
    let title: LocalizedStringKey
    let value: String

    var body: some View {
        Button { prontoCopyDetailText(value) } label: {
            Label(title, systemImage: "document.on.document")
                .labelStyle(.iconOnly)
                .font(.subheadline)
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .help(title)
    }
}

func prontoCopyDetailText(_ value: String) {
    #if os(iOS)
    UIPasteboard.general.setItems([["public.utf8-plain-text": value]], options: [.localOnly: true])
    #elseif os(macOS)
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(value, forType: .string)
    #endif
}

func prontoDetailNonblank(_ value: String?) -> String? {
    guard let value, value.contains(where: { !$0.isWhitespace }) else { return nil }
    return value
}

struct ProntoDetailStatus: View {
    @Environment(\.colorScheme) private var colorScheme
    let task: TaskSummary

    var body: some View {
        let palette = ProntoDetailPalette(colorScheme)
        let appearance: (title: LocalizedStringKey, icon: String, tint: Color) = if task.status == .archived || task.lane == .archived {
            ("Archived", "archivebox", .secondary)
        } else if task.failed || task.status == .failed {
            ("Failed", "exclamationmark.circle.fill", palette.destructive)
        } else {
            switch task.status {
            case .idle: ("Idle", "circle", .secondary)
            case .running: ("Running", "play.circle.fill", .accentColor)
            case .waitingPermission: ("Waiting", "pause.circle.fill", palette.waiting)
            case .completed: ("Completed", "checkmark.circle.fill", palette.added)
            case .canceled: ("Canceled", "stop.circle", .secondary)
            case .failed, .archived: ("", "circle", .secondary)
            }
        }
        Label(appearance.title, systemImage: appearance.icon)
            .font(.footnote.weight(.semibold))
            .foregroundStyle(appearance.tint)
    }
}

struct ProntoDetailModelLine: View {
    let task: TaskSummary

    var body: some View {
        let provider = prontoDetailNonblank(task.provider)
        let identity = provider.map(RelayIdentity.provider)
        let parts = [provider, prontoDetailNonblank(task.model), prontoDetailNonblank(task.thinkingLevel)].compactMap { $0 }
        if !parts.isEmpty {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                if let identity, let glyph = identity.glyph {
                    Image(systemName: glyph)
                        .foregroundStyle(identity.tint)
                        .accessibilityHidden(true)
                }
                Text(verbatim: parts.joined(separator: " · "))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }
}
