import SwiftUI

#if canImport(BorderBeamKit)
import BorderBeamKit
#endif

/// Unified input chrome for Pronto text fields.
/// At rest: crisp sunken fill with 1pt hairline border.
/// When focused: subtle Ocean BorderBeam (libraries.dev/beam) that adapts to light/dark
/// appearance, falling back to a clean 1.5pt accent stroke under Reduce Motion.
private struct RelayInputSurfaceModifier: ViewModifier {
    let isFocused: Bool
    let cornerRadius: CGFloat

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)

        let base = content
            .background(RelayColors.surfaceSunken, in: shape)
            .overlay {
                shape
                    .strokeBorder(
                        isFocused
                            ? Color.accentColor.opacity(reduceMotion ? 0.85 : 0.35)
                            : RelayColors.hairline,
                        lineWidth: isFocused && reduceMotion ? 1.5 : 1
                    )
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }

        #if canImport(BorderBeamKit)
        if !reduceMotion {
            base.borderBeam(
                .sm,
                colorVariant: .ocean,
                theme: colorScheme == .dark ? .dark : .light,
                active: isFocused,
                borderRadius: Double(cornerRadius),
                strength: colorScheme == .dark ? 0.85 : 0.72
            )
        } else {
            base
        }
        #else
        base
        #endif
    }
}

extension View {
    func relayInputSurface(isFocused: Bool, cornerRadius: CGFloat = 11) -> some View {
        modifier(RelayInputSurfaceModifier(isFocused: isFocused, cornerRadius: cornerRadius))
    }
}
