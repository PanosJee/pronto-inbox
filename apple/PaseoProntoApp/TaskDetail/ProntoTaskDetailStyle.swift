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
    let surfaceSunken: Color
    let hairline: Color
    let inkPrimary: Color
    let inkSecondary: Color
    let destructive: Color
    let added: Color
    let waiting: Color

    init(_ scheme: ColorScheme) {
        _ = scheme
        canvas = RelayColors.canvas
        surface = RelayColors.surface
        surfaceSunken = RelayColors.surfaceSunken
        hairline = RelayColors.hairline
        inkPrimary = RelayColors.inkPrimary
        inkSecondary = RelayColors.inkSecondary
        destructive = RelayColors.danger
        added = RelayColors.review
        waiting = RelayColors.waiting
    }
}

extension View {
    func prontoDetailSurface() -> some View {
        relayCardSurface(cornerRadius: 14, padding: 14)
    }
}

struct ProntoDetailHeading: View {
    let title: LocalizedStringKey
    let icon: String

    var body: some View {
        Label(title, systemImage: icon)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(RelayColors.inkPrimary)
            .accessibilityAddTraits(.isHeader)
    }
}

struct ProntoDetailCopyButton: View {
    let title: LocalizedStringKey
    let value: String
    @State private var copied = false

    var body: some View {
        Button {
            prontoCopyDetailText(value)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(1.4))
                copied = false
            }
        } label: {
            Label(copied ? "Copied" : title, systemImage: copied ? "checkmark" : "document.on.document")
                .labelStyle(.iconOnly)
                .font(.caption.weight(.semibold))
                .foregroundStyle(copied ? RelayColors.review : RelayColors.inkSecondary)
                .contentTransition(.symbolEffect(.replace.downUp))
                .frame(width: 30, height: 30)
                .background(
                    copied ? RelayColors.review.opacity(0.14) : RelayColors.surfaceSunken,
                    in: Circle()
                )
                .overlay {
                    Circle()
                        .strokeBorder(copied ? RelayColors.review.opacity(0.35) : RelayColors.hairline, lineWidth: 1)
                        .allowsHitTesting(false)
                }
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .buttonBorderShape(.circle)
        .sensoryFeedback(.success, trigger: copied)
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
        let appearance: (title: LocalizedStringKey, icon: String, tint: Color) = if task.status == .archived || task.lane == .archived {
            ("Archived", RelayLaneKind.archived.symbol, RelayLaneKind.archived.tint)
        } else if task.failed || task.status == .failed {
            ("Failed", "exclamationmark.triangle.fill", RelayColors.danger)
        } else {
            switch task.status {
            case .idle: ("Idle", "circle", RelayColors.inkSecondary)
            case .running: ("Running", RelayLaneKind.running.symbol, RelayLaneKind.running.tint)
            case .waitingPermission: ("Waiting", RelayLaneKind.waiting.symbol, RelayLaneKind.waiting.tint)
            case .completed: ("Completed", RelayLaneKind.review.symbol, RelayLaneKind.review.tint)
            case .canceled: ("Canceled", "stop.circle", RelayColors.inkSecondary)
            case .failed, .archived: ("", "circle", RelayColors.inkSecondary)
            }
        }
        HStack(spacing: 5) {
            Image(systemName: appearance.icon)
                .font(.caption.weight(.semibold))
                .accessibilityHidden(true)
            Text(appearance.title)
                .font(.caption.weight(.semibold))
        }
        .foregroundStyle(appearance.tint)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(appearance.tint.opacity(colorScheme == .dark ? 0.18 : 0.12), in: Capsule())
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
            .font(.footnote.weight(.medium))
            .foregroundStyle(RelayColors.inkSecondary)
        }
    }
}
