import Foundation
import SwiftUI

nonisolated enum RelayLaneKind: String, Sendable {
    case waiting
    case running
    case review
    case done
    case archived

    var symbol: String {
        switch self {
        case .waiting: "hourglass"
        case .running: "play.circle.fill"
        case .review: "eye.fill"
        case .done: "checkmark.circle.fill"
        case .archived: "archivebox"
        }
    }

    var tint: Color {
        switch self {
        case .waiting: RelayColors.waiting
        case .running: .accentColor
        case .review: RelayColors.review
        case .done, .archived: RelayColors.inkSecondary
        }
    }
}

nonisolated enum RelayIdentity {
    private static let palette: [Color] = [
        .accentColor,
        Color("Lagoon"),
        Color("Iris"),
        Color("Clay"),
        Color("Olive"),
        Color("Rosewood"),
    ]

    // FNV-1a is stable across launches and across app and extension processes.
    static func tint(for key: String) -> Color {
        let hash = key.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return palette[Int(hash % UInt64(palette.count))]
    }

    static func projectColor(_ value: String?, name: String) -> Color {
        projectColor(value, name: name, colorScheme: .light)
    }

    static func projectColor(_ value: String?, name: String, colorScheme: ColorScheme) -> Color {
        if let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
           value.hasPrefix("#"), value.utf8.count == 7,
           let rgb = UInt32(value.dropFirst(), radix: 16), value.dropFirst().allSatisfy(\.isHexDigit) {
            var r = Double(rgb >> 16) / 255
            var g = Double((rgb >> 8) & 255) / 255
            var b = Double(rgb & 255) / 255
            let luminance = relativeLuminance(r: r, g: g, b: b)
            if colorScheme == .dark && luminance < 0.25 {
                // Lift dark hex colors toward neutral off-white so project chips retain >= 4.5:1 contrast on #171A1F.
                let lift = min(0.72, (0.28 - luminance) * 1.9 + 0.22)
                r += (0.96 - r) * lift
                g += (0.96 - g) * lift
                b += (0.97 - b) * lift
            } else if colorScheme == .light && luminance > 0.55 {
                // Deepen overly bright hex strings slightly on light stone surfaces.
                let deepen = min(0.55, (luminance - 0.50) * 1.3 + 0.15)
                r *= (1 - deepen)
                g *= (1 - deepen)
                b *= (1 - deepen)
            }
            return Color(.sRGB, red: r, green: g, blue: b)
        }
        return tint(for: name.lowercased())
    }

    static func provider(_ name: String) -> (glyph: String?, tint: Color) {
        let key = name.lowercased()
        switch key {
        case "codex": return ("terminal", palette[0])
        case "omp": return ("waveform", palette[1])
        case "tern": return ("rectangle.split.2x1", palette[1])
        case "claude", "claude-code": return ("asterisk", palette[3])
        case "opencode": return ("chevron.left.forwardslash.chevron.right", palette[4])
        case "gemini": return ("sparkle", palette[2])
        default: return (nil, tint(for: key))
        }
    }

    private static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linear(_ c: Double) -> Double {
            c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }
}
