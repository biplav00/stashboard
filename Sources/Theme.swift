import AppKit
import SwiftUI

/// How the popup looks. System, Light and Dark use the frosted background and the Mac's accent colour.
enum Theme: String, CaseIterable {
    case system, light, dark, paper, midnight, forest

    /// Solid colours of the custom themes. All text keeps at least 4.5:1 contrast, also on a selected row.
    private struct Palette { let panel, text, text2, accent, red: String }
    private var palette: Palette? {
        switch self {
        case .system, .light, .dark: return nil
        case .paper: return Palette(panel: "#F4ECDC", text: "#3A2E20", text2: "#5F4E38", accent: "#8A3D10", red: "#A8000F")
        case .midnight: return Palette(panel: "#111A2E", text: "#E6ECFA", text2: "#94A3C4", accent: "#6EA8FF", red: "#FF7D76")
        case .forest: return Palette(panel: "#15231C", text: "#E5F0E8", text2: "#A3BCAB", accent: "#62C08A", red: "#FF8A83")
        }
    }

    var name: String { rawValue.capitalized }
    var appearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light, .paper: return NSAppearance(named: .aqua)
        case .dark, .midnight, .forest: return NSAppearance(named: .darkAqua)
        }
    }
    /// nil means the frosted system background.
    var panel: Color? { palette.map { hexColor($0.panel) } }
    var accent: Color { palette.map { hexColor($0.accent) } ?? .accentColor }
    var red: Color { palette.map { hexColor($0.red) } ?? .red }
    var text: (Color, Color)? { palette.map { (hexColor($0.text), hexColor($0.text2)) } }

    var secondary: AnyShapeStyle { text.map { AnyShapeStyle($0.1) } ?? AnyShapeStyle(.secondary) }

    // Settings preview
    var swatchText: Color { text?.1 ?? .gray }
    var swatch: [Gradient.Stop] {
        let light = Color(white: 0.965), dark = Color(white: 0.17)
        switch self {
        case .system: return [.init(color: light, location: 0.5), .init(color: dark, location: 0.5)]
        case .light: return [.init(color: light, location: 0)]
        case .dark: return [.init(color: dark, location: 0)]
        default: return [.init(color: panel!, location: 0)]
        }
    }
}

extension View {
    @ViewBuilder func themed(_ t: Theme) -> some View {
        if let (primary, _) = t.text { foregroundStyle(primary).tint(t.accent) } else { self }
    }
}
