import SwiftUI
import AppKit

/// Accent choices. Orange (nil) is the default; "system" follows the accent colour set in System Settings.
enum AccentChoice: String, CaseIterable, Identifiable {
    case orange, system, teal, indigo, purple, pink, graphite
    var id: String { rawValue }
    var title: String { rawValue == "system" ? "System" : rawValue.capitalized }
    /// Light and dark values; both keep white text at 4.5:1 or better on filled buttons in light mode.
    var hex: (light: UInt32, dark: UInt32)? {
        switch self {
        case .system: return nil
        case .teal: return (0x0B6E77, 0x3FB5BF)
        case .indigo: return (0x4F46E5, 0x8B85FF)
        case .purple: return (0x8E44AD, 0xC58BE0)
        case .pink: return (0xC2185B, 0xF27AA8)
        case .orange: return (0xB9583A, 0xEB9475)
        case .graphite: return (0x545458, 0xAEAEB2)
        }
    }
}

/// Read by the colour providers at draw time. Views that must repaint on a change key themselves on
/// `config.accent` (see PopoverView and the Settings window).
enum AccentStore {
    nonisolated(unsafe) static var value: String? = nil

    static var nsColor: NSColor {
        NSColor(name: nil) { ap in
            if let v = value, v.hasPrefix("#"), let n = UInt32(v.dropFirst(), radix: 16) { return NSColor(hex: n) }
            if let c = AccentChoice(rawValue: value ?? "orange"), let h = c.hex {
                return NSColor(hex: ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? h.dark : h.light)
            }
            return .controlAccentColor
        }
    }
}

/// App palette. Native surfaces and text; one accent, the system's unless the user picks another.
/// Limit and status colours never use the accent, so a red or green accent can't read as a warning.
enum Clay {
    // Accent: buttons, selection, links.
    static var accent: Color { Color(nsColor: AccentStore.nsColor) }
    static var accentText: Color { accent }
    static var accentFill: Color { accent }
    /// Text on accent fills: black on light accents (dark-mode presets), white otherwise.
    static var accentInk: Color {
        Color(nsColor: NSColor(name: nil) { ap in
            var c = AccentStore.nsColor
            ap.performAsCurrentDrawingAppearance { c = c.usingColorSpace(.sRGB) ?? .controlAccentColor }
            let lum = 0.2126 * c.redComponent + 0.7152 * c.greenComponent + 0.0722 * c.blueComponent
            return lum > 0.6 ? .black : .white
        })
    }
    // Surfaces
    static let paper = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .controlBackgroundColor)
    static let surface2 = Color.primary.opacity(0.06)
    static let hairline = Color.primary.opacity(0.10)
    // Status
    static let fresh = Color.dynamic(light: 0x1F7A45, dark: 0x5BD18A)        // full 5h window available
    static let freshInk = Color.dynamic(light: 0xFFFFFF, dark: 0x10261A)     // text on a fresh-coloured fill
    static let amber = Color.dynamic(light: 0x8C5F0B, dark: 0xE8BA5A)        // 75% and up
    static let limit = Color.dynamic(light: 0xB5352E, dark: 0xF27D72)        // 90% and up
    static let meter = Color.dynamic(light: 0x636366, dark: 0xAEAEB2)        // under 75%
    // Harbor scene (optional, Settings > Appearance)
    static let sky = Color.dynamic(light: 0xFBF9F5, dark: 0x24231F)
    static let sea = Color.dynamic(light: 0xDDEAE8, dark: 0x1F2E2D)
    static let foam = Color.dynamic(light: 0xFFFFFF, dark: 0x3C5654)
    static let seabed = Color.dynamic(light: 0xEBD3C6, dark: 0x3A2A22)
    static let chain = Color.dynamic(light: 0x8A7F72, dark: 0x8F877C)
    /// The app icon's teal. Fixed, whatever accent is chosen.
    static let brand = Color.dynamic(light: 0x0B5C66, dark: 0x0B5C66)

    enum Level { case ok, warn, crit }
    static func level(_ percent: Double) -> Level { percent >= 90 ? .crit : percent >= 75 ? .warn : .ok }

    /// Solid colour for a utilization percentage (text, small bars).
    static func color(_ percent: Double) -> Color {
        switch level(percent) { case .ok: return meter; case .warn: return amber; case .crit: return limit }
    }

    /// Kept as a gradient type for the rings and bars; now one flat colour per level.
    static func gradient(_ percent: Double) -> LinearGradient {
        LinearGradient(colors: [color(percent), color(percent)], startPoint: .leading, endPoint: .trailing)
    }
}
