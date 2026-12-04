import Foundation
import SwiftUI

enum RelayIdentity {
    private static let palette: [Color] = [.accentColor, Color("Lagoon"), Color("Iris"), Color("Clay")]

    // FNV-1a is stable across launches and across app and extension processes.
    static func tint(for key: String) -> Color {
        let hash = key.utf8.reduce(UInt64(0xcbf29ce484222325)) { ($0 ^ UInt64($1)) &* 0x100000001b3 }
        return palette[Int(hash % UInt64(palette.count))]
    }

    static func projectColor(_ value: String?, name: String) -> Color {
        if let value = value?.trimmingCharacters(in: .whitespacesAndNewlines),
           value.hasPrefix("#"), value.utf8.count == 7,
           let rgb = UInt32(value.dropFirst(), radix: 16), value.dropFirst().allSatisfy(\.isHexDigit) {
            return Color(.sRGB, red: Double(rgb >> 16) / 255, green: Double((rgb >> 8) & 255) / 255,
                         blue: Double(rgb & 255) / 255)
        }
        return tint(for: name.lowercased())
    }

    static func provider(_ name: String) -> (glyph: String?, tint: Color) {
        let key = name.lowercased()
        switch key {
        case "codex": return ("terminal", palette[0])
        case "omp": return ("waveform", palette[1])
        case "claude", "claude-code": return ("asterisk", palette[3])
        case "opencode": return ("chevron.left.forwardslash.chevron.right", palette[2])
        case "gemini": return ("sparkle", palette[2])
        default: return (nil, tint(for: key))
        }
    }
}
