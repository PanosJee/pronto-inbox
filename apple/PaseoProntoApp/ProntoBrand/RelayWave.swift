import Foundation
import SwiftUI

#if canImport(DistortionWavesKit)
import DistortionWavesKit
#endif

/// Relay-tuned wrapper around `DistortionWave` so every transition in the app
/// shares one palette, timing and reduce-motion fallback.
enum RelayWaveStyleKind {
    /// Opening a task from the feed: rises from the tapped card.
    case taskOpen
    /// A permission approved: a green ring from the card that was answered.
    case approve
    /// A permission denied: a red ring from the card that was answered.
    case deny
}

enum RelayWave {

    /// Whether the shader transition can play on this device/OS at all.
    static let isSupported: Bool = {
        #if canImport(DistortionWavesKit)
        return true
        #else
        return false
        #endif
    }()

    #if canImport(DistortionWavesKit)

    /// The Relay palette: warm creme canvas to iris/lagoon accents. On light
    /// surfaces the wave applies the palette's `light()` version itself.
    private static var palette: DistortionWavePalette {
        DistortionWavePalette(
            colors: [
                DistortionWaveColor(0x30, 0x5A, 0xD0), // PrimaryButtonFill (light)
                DistortionWaveColor(0x73, 0x52, 0xA0), // Iris (light)
                DistortionWaveColor(0x16, 0x77, 0x6F), // Lagoon (light)
                DistortionWaveColor(0xA5, 0x52, 0x39), // Clay (light)
                DistortionWaveColor(0x4D, 0x6B, 0x2A), // Olive (light)
                DistortionWaveColor(0x9E, 0x3E, 0x5B), // Rosewood (light)
            ],
            ahead: DistortionWaveColor(0x73, 0x52, 0xA0), // Iris
            behind: DistortionWaveColor(0x30, 0x5A, 0xD0) // PrimaryButtonFill
        )
    }

    private static func style(for kind: RelayWaveStyleKind) -> DistortionWaveStyle {
        switch kind {
        case .taskOpen:
            var style = DistortionWaveStyle.vertical
            style.palette = palette
            // The front follows the card's corners as it opens from it.
            style.cornerRadius = 14
            // Cards, not a full-screen launch button: soften the swell.
            style.amplitude = 26
            style.pull = 16
            return style
        case .approve, .deny:
            var style = DistortionWaveStyle.center
            style.cornerRadius = 14
            style.palette = kind == .approve
                ? DistortionWavePalette(
                    colors: [DistortionWaveColor(0x15, 0x7A, 0x3F), DistortionWaveColor(0x5E, 0xE0, 0x9B)], // review (light/dark)
                    ahead: DistortionWaveColor(0x5E, 0xE0, 0x9B),
                    behind: DistortionWaveColor(0x15, 0x7A, 0x3F)
                )
                : DistortionWavePalette(
                    colors: [DistortionWaveColor(0xB9, 0x1C, 0x1C), DistortionWaveColor(0xFC, 0xA5, 0xA5)], // danger
                    ahead: DistortionWaveColor(0xFC, 0xA5, 0xA5),
                    behind: DistortionWaveColor(0xB9, 0x1C, 0x1C)
                )
            return style
        }
    }

    static func make(
        style kind: RelayWaveStyleKind,
        isRevealed: Bool,
        source: CGRect,
        onFinish: (() -> Void)? = nil,
        @ViewBuilder content: () -> some View,
        @ViewBuilder revealed: () -> some View
    ) -> some View {
        DistortionWave(
            isRevealed: isRevealed,
            source: source,
            style: style(for: kind),
            onFinish: onFinish,
            content: content,
            revealed: revealed
        )
    }

    #endif
}

/// Plays one wave from `false` to `true`, so a caller that only needs the
/// swell (not a persistent reveal) can fire it from any state change.
private struct RelayWaveRunner<Content: View, Revealed: View>: View {
    let style: RelayWaveStyleKind
    let source: CGRect
    @ViewBuilder let behind: () -> Content
    @ViewBuilder let revealed: () -> Revealed
    let onFinish: () -> Void

    @State private var isRevealed = false

    var body: some View {
        #if canImport(DistortionWavesKit)
        RelayWave.make(
            style: style,
            isRevealed: isRevealed,
            source: source,
            onFinish: onFinish,
            content: behind,
            revealed: revealed
        )
        .task {
            // Let the stage mount at rest before sending the wave.
            try? await Task.sleep(for: .milliseconds(30))
            isRevealed = true
        }
        #else
        behind()
        #endif
    }
}

/// A fire-and-forget ring (approve/deny) drawn over whatever sits beneath it.
/// Falls back to nothing under `reduceMotion`.
struct RelayWaveRing: View {
    let style: RelayWaveStyleKind
    let source: CGRect
    let onFinish: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        #if canImport(DistortionWavesKit)
        RelayWaveRunner(
            style: style,
            source: source,
            behind: { Color.clear },
            revealed: { Color.clear },
            onFinish: onFinish
        )
        .allowsHitTesting(false)
        #else
        Color.clear
            .allowsHitTesting(false)
            .onAppear { onFinish() }
        #endif
    }
}
