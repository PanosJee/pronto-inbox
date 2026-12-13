import CoreGraphics
import SwiftUI

/// Orientation of an active hardware `.division` reserved region (fold crease) on iPhone Duo.
public nonisolated enum DuoDivisionAxis: Equatable, Sendable {
    /// Crease spans horizontally (wide > tall), dividing an upper viewing pane and lower control pane (seated / standing).
    case horizontal
    /// Crease spans vertically (tall > wide), dividing leading and trailing panes side-by-side (book pose).
    case vertical
}

/// Equatable, `Sendable` snapshot of iOS 27.1+ `GeometryProxy.reservedRegions(kind:options:layoutDirectionBehavior:)`
/// extracted inside `onGeometryChange` so pose-driven layout updates stay minimal and Swift 6 safe.
public nonisolated struct DuoFoldGeometry: Equatable, Sendable {
    public let hasAnyDivision: Bool
    public let activeDivisionAxis: DuoDivisionAxis?
    public let activeDivisionFrame: CGRect?

    public static let flat = DuoFoldGeometry(
        hasAnyDivision: false,
        activeDivisionAxis: nil,
        activeDivisionFrame: nil
    )

    public var isFoldedActive: Bool {
        activeDivisionAxis != nil
    }

    public init(
        hasAnyDivision: Bool,
        activeDivisionAxis: DuoDivisionAxis?,
        activeDivisionFrame: CGRect?
    ) {
        self.hasAnyDivision = hasAnyDivision
        self.activeDivisionAxis = activeDivisionAxis
        self.activeDivisionFrame = activeDivisionFrame
    }

    #if os(iOS)
    /// Extracts division reserved regions using `.includeInactive` to track fold capability while
    /// strictly filtering `isActive` before displacing or switching to a folded arrangement.
    /// Preserves `.mirrors` default `layoutDirectionBehavior` for RTL interface alignment.
    public nonisolated static func extract(from proxy: GeometryProxy) -> DuoFoldGeometry {
        guard #available(iOS 27.1, *) else {
            return .flat
        }
        let divisions = proxy.reservedRegions(
            kind: .division,
            options: .includeInactive,
            layoutDirectionBehavior: .mirrors
        )

        let active = divisions.first(where: { region in
            region.isActive && (region.frame.width > 0 || region.frame.height > 0)
        })

        guard let active else {
            return DuoFoldGeometry(
                hasAnyDivision: !divisions.isEmpty,
                activeDivisionAxis: nil,
                activeDivisionFrame: nil
            )
        }

        let frame = active.frame
        let axis: DuoDivisionAxis = frame.height > frame.width ? .vertical : .horizontal

        return DuoFoldGeometry(
            hasAnyDivision: true,
            activeDivisionAxis: axis,
            activeDivisionFrame: frame
        )
    }
    #endif
}
