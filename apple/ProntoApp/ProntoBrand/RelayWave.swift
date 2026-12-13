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

    /// The Pronto palette: Petrol Teal, Lagoon, Iris, Clay, Olive, and Rosewood.
    private static var palette: DistortionWavePalette {
        DistortionWavePalette(
            colors: [
                DistortionWaveColor(0x0B, 0x6B, 0x73), // AccentColor (Petrol Teal)
                DistortionWaveColor(0x0E, 0x6F, 0x68), // Lagoon
                DistortionWaveColor(0x5B, 0x4C, 0x9A), // Iris
                DistortionWaveColor(0xA3, 0x4B, 0x32), // Clay
                DistortionWaveColor(0x4A, 0x67, 0x28), // Olive
                DistortionWaveColor(0x96, 0x3A, 0x56), // Rosewood
            ],
            ahead: DistortionWaveColor(0x3D, 0xD2, 0xC8), // AccentColor (dark)
            behind: DistortionWaveColor(0x0B, 0x6B, 0x73) // AccentColor (light)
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
                    colors: [DistortionWaveColor(0x14, 0x73, 0x47), DistortionWaveColor(0x53, 0xD8, 0x95)], // review (light/dark)
                    ahead: DistortionWaveColor(0x53, 0xD8, 0x95),
                    behind: DistortionWaveColor(0x14, 0x73, 0x47)
                )
                : DistortionWavePalette(
                    colors: [DistortionWaveColor(0xBC, 0x24, 0x24), DistortionWaveColor(0xF8, 0x80, 0x80)], // danger
                    ahead: DistortionWaveColor(0xF8, 0x80, 0x80),
                    behind: DistortionWaveColor(0xBC, 0x24, 0x24)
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
        if !reduceMotion {
            RelayWaveRunner(
                style: style,
                source: source,
                behind: { Color.clear },
                revealed: { Color.clear },
                onFinish: onFinish
            )
            .allowsHitTesting(false)
        } else {
            Color.clear
                .allowsHitTesting(false)
                .onAppear { onFinish() }
        }
        #else
        Color.clear
            .allowsHitTesting(false)
            .onAppear { onFinish() }
        #endif
    }
}
