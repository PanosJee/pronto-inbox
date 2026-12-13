import Foundation
import SwiftUI

nonisolated enum RelayColors {
    static let canvas = Color("Canvas")
    static let surface = Color("Surface")
    static let surfaceSunken = Color("SurfaceSunken")
    static let lavenderMist = Color("LavenderMist")
    static let hairline = Color("Hairline")
    static let inkPrimary = Color("InkPrimary")
    static let inkSecondary = Color("InkSecondary")
    static let waiting = Color("StatusWaiting")
    static let review = Color("StatusReview")
    static let danger = Color("StatusDanger")
    static let primaryButtonFill = Color("PrimaryButtonFill")
    static let primaryButtonInk = Color("PrimaryButtonInk")
    static let prominentActionFill = Color("ProminentActionFill")
}

nonisolated enum RelayMotion {
    static let snappy = Animation.snappy(duration: 0.28, extraBounce: 0)
    static let laneSwitch = Animation.spring(response: 0.30, dampingFraction: 0.88)
    static let banner = Animation.spring(response: 0.34, dampingFraction: 1.0)
    static let pressDown = Animation.spring(response: 0.16, dampingFraction: 0.85)
    static let pressRelease = Animation.spring(response: 0.28, dampingFraction: 0.72)

    static func spring(_ animation: Animation, reduceMotion: Bool) -> Animation {
        reduceMotion ? .easeInOut(duration: 0.16) : animation
    }
}

/// Overrides SwiftUI List's automatic icon-column alignment inside button labels
/// so capsule action buttons always keep tight optical spacing between icon and text.
struct RelayButtonLabelStyle: LabelStyle {
    var spacing: CGFloat = 6

    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: spacing) {
            configuration.icon
            configuration.title
        }
    }
}

struct RelayPrimaryButtonStyle: ButtonStyle {
    var compact = false
    var fullWidth = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let minHeight: CGFloat = compact ? 36 : 48
        let horizontalPadding: CGFloat = compact ? 14 : 18
        let pressed = configuration.isPressed && isEnabled

        configuration.label
            .labelStyle(RelayButtonLabelStyle(spacing: compact ? 5 : 7))
            .font((compact ? Font.footnote : Font.subheadline).weight(.semibold))
            .foregroundStyle(isEnabled ? RelayColors.primaryButtonInk : RelayColors.inkSecondary)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: minHeight)
            .background {
                Capsule()
                    .fill(isEnabled ? RelayColors.primaryButtonFill : RelayColors.surfaceSunken)
                    .overlay {
                        if !isEnabled {
                            Capsule()
                                .strokeBorder(RelayColors.hairline, lineWidth: 1)
                        }
                    }
            }
            .contentShape(Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .scaleEffect(pressed && !reduceMotion ? 0.97 : 1.0)
            .opacity(pressed ? 0.92 : 1.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : (pressed ? RelayMotion.pressDown : RelayMotion.pressRelease),
                value: pressed
            )
    }
}

struct RelaySecondaryButtonStyle: ButtonStyle {
    var compact = false
    var fullWidth = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency

    func makeBody(configuration: Configuration) -> some View {
        let minHeight: CGFloat = compact ? 36 : 48
        let horizontalPadding: CGFloat = compact ? 14 : 18
        let pressed = configuration.isPressed && isEnabled

        let base = configuration.label
            .labelStyle(RelayButtonLabelStyle(spacing: compact ? 5 : 7))
            .font((compact ? Font.footnote : Font.subheadline).weight(.semibold))
            .foregroundStyle(isEnabled ? RelayColors.inkPrimary : RelayColors.inkSecondary)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: minHeight)
        Group {
            if !reduceTransparency {
                base
                    .glassEffect(isEnabled ? .regular.interactive() : .regular, in: .capsule)
                    .opacity(isEnabled ? 1 : 0.65)
            } else {
                base
                    .background {
                        Capsule()
                            .fill(isEnabled ? RelayColors.surface : RelayColors.surfaceSunken)
                            .overlay {
                                Capsule()
                                    .strokeBorder(RelayColors.hairline, lineWidth: 1)
                            }
                    }
                    .scaleEffect(pressed && !reduceMotion ? 0.965 : 1.0)
                    .opacity(pressed ? 0.9 : 1.0)
                    .animation(
                        reduceMotion ? .easeOut(duration: 0.12) : (pressed ? RelayMotion.pressDown : RelayMotion.pressRelease),
                        value: pressed
                    )
            }
        }
        .contentShape(Capsule())
        .frame(minHeight: 44)
        .contentShape(Rectangle())
    }
}

struct RelayDestructiveButtonStyle: ButtonStyle {
    var compact = false
    var fullWidth = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let minHeight: CGFloat = compact ? 36 : 48
        let horizontalPadding: CGFloat = compact ? 14 : 18
        let pressed = configuration.isPressed && isEnabled
        let dark = colorScheme == .dark

        configuration.label
            .labelStyle(RelayButtonLabelStyle(spacing: compact ? 5 : 7))
            .font((compact ? Font.footnote : Font.subheadline).weight(.semibold))
            .foregroundStyle(isEnabled ? RelayColors.danger : RelayColors.inkSecondary)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: minHeight)
            .background {
                Capsule()
                    .fill(isEnabled ? RelayColors.danger.opacity(dark ? 0.16 : 0.10) : RelayColors.surfaceSunken)
                    .overlay {
                        Capsule()
                            .strokeBorder(
                                isEnabled ? RelayColors.danger.opacity(dark ? 0.28 : 0.22) : RelayColors.hairline,
                                lineWidth: 1
                            )
                    }
            }
            .contentShape(Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .scaleEffect(pressed && !reduceMotion ? 0.965 : 1.0)
            .opacity(pressed ? 0.90 : 1.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : (pressed ? RelayMotion.pressDown : RelayMotion.pressRelease),
                value: pressed
            )
    }
}

struct RelayQuietButtonStyle: ButtonStyle {
    var compact = true
    var fullWidth = false

    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        let minHeight: CGFloat = compact ? 36 : 44
        let horizontalPadding: CGFloat = compact ? 12 : 16
        let pressed = configuration.isPressed && isEnabled

        configuration.label
            .labelStyle(RelayButtonLabelStyle(spacing: compact ? 5 : 7))
            .font((compact ? Font.footnote : Font.subheadline).weight(.medium))
            .foregroundStyle(isEnabled ? RelayColors.inkPrimary : RelayColors.inkSecondary)
            .padding(.horizontal, horizontalPadding)
            .frame(maxWidth: fullWidth ? .infinity : nil, minHeight: minHeight)
            .background {
                Capsule()
                    .fill(isEnabled ? RelayColors.lavenderMist : RelayColors.surfaceSunken)
                    .overlay {
                        Capsule()
                            .strokeBorder(RelayColors.hairline.opacity(0.75), lineWidth: 1)
                    }
            }
            .contentShape(Capsule())
            .frame(minHeight: 44)
            .contentShape(Rectangle())
            .scaleEffect(pressed && !reduceMotion ? 0.965 : 1.0)
            .opacity(pressed ? 0.90 : 1.0)
            .animation(
                reduceMotion ? .easeOut(duration: 0.12) : (pressed ? RelayMotion.pressDown : RelayMotion.pressRelease),
                value: pressed
            )
    }
}

private struct RelayCardSurfaceModifier: ViewModifier {
    let cornerRadius: CGFloat
    let padding: CGFloat

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
        content
            .padding(padding)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(RelayColors.surface, in: shape)
            .overlay {
                shape
                    .strokeBorder(RelayColors.hairline, lineWidth: 1)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

extension View {
    func relayCardSurface(cornerRadius: CGFloat = 14, padding: CGFloat = 14) -> some View {
        modifier(RelayCardSurfaceModifier(cornerRadius: cornerRadius, padding: padding))
    }
}

struct RelayTagChip: View {
    let title: String
    var symbol: String? = nil
    var tint: Color = RelayColors.inkSecondary
    var monospaced = false
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(tint)
                    .accessibilityHidden(true)
            }
            Text(verbatim: title)
                .font(monospaced ? .caption.monospaced().weight(.medium) : .caption.weight(.medium))
                .foregroundStyle(RelayColors.inkPrimary)
                .lineLimit(1)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(tint.opacity(colorScheme == .dark ? 0.18 : 0.11), in: Capsule())
    }
}

struct RelayFlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        arrange(maxWidth: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        let layout = arrange(maxWidth: bounds.width, subviews: subviews)
        for (index, subview) in subviews.enumerated() where index < layout.origins.count {
            let origin = layout.origins[index]
            subview.place(
                at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                anchor: .topLeading,
                proposal: ProposedViewSize(layout.sizes[index])
            )
        }
    }

    private func arrange(
        maxWidth: CGFloat,
        subviews: Subviews
    ) -> (size: CGSize, origins: [CGPoint], sizes: [CGSize]) {
        guard !subviews.isEmpty else { return (.zero, [], []) }

        let limit = maxWidth.isFinite ? max(maxWidth, 1) : .greatestFiniteMagnitude
        var origins: [CGPoint] = []
        var sizes: [CGSize] = []
        origins.reserveCapacity(subviews.count)
        sizes.reserveCapacity(subviews.count)

        var x: CGFloat = 0
        var y: CGFloat = 0
        var rowHeight: CGFloat = 0
        var totalWidth: CGFloat = 0

        for subview in subviews {
            let size = subview.sizeThatFits(ProposedViewSize(width: maxWidth.isFinite ? limit : nil, height: nil))
            let cappedWidth = min(size.width, limit)
            let fitted = CGSize(width: cappedWidth, height: size.height)

            if x > 0 && x + fitted.width > limit {
                x = 0
                y += rowHeight + lineSpacing
                rowHeight = 0
            }

            origins.append(CGPoint(x: x, y: y))
            sizes.append(fitted)
            rowHeight = max(rowHeight, fitted.height)
            x += fitted.width + spacing
            totalWidth = max(totalWidth, x - spacing)
        }

        let resolvedWidth = maxWidth.isFinite ? limit : totalWidth
        return (CGSize(width: resolvedWidth, height: y + rowHeight), origins, sizes)
    }
}
