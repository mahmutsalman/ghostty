import AppKit
import SwiftUI

/// Custom fork (Slice 4): the tab color palette is the ProjectsCycle extension's 18-color palette
/// (6 families × 3), so a project's color is consistent between ProjectsCycle (VS Code) and Ghostty.
/// `none` clears the color. Int-backed + Codable so the choice persists in restorable state.
enum TerminalTabColor: Int, CaseIterable, Codable {
    case none = 0
    // Solar
    case crimson, ember, amber
    // Citrus
    case citron, limeVolt, toxicLime
    // Verdant
    case emerald, auroraGreen, aqua
    // Neon
    case electricBlue, skySpark, azure
    // Cobalt
    case cobalt, indigo, violet
    // Plasma
    case magenta, plasmaMagenta, hotPink

    var localizedName: String {
        switch self {
        case .none:          return "None"
        case .crimson:       return "Crimson"
        case .ember:         return "Ember"
        case .amber:         return "Amber"
        case .citron:        return "Citron"
        case .limeVolt:      return "Lime Volt"
        case .toxicLime:     return "Toxic Lime"
        case .emerald:       return "Emerald"
        case .auroraGreen:   return "Aurora Green"
        case .aqua:          return "Aqua"
        case .electricBlue:  return "Electric Blue"
        case .skySpark:      return "Sky Spark"
        case .azure:         return "Azure"
        case .cobalt:        return "Cobalt"
        case .indigo:        return "Indigo"
        case .violet:        return "Violet"
        case .magenta:       return "Magenta"
        case .plasmaMagenta: return "Plasma Magenta"
        case .hotPink:       return "Hot Pink"
        }
    }

    /// The exact ProjectsCycle hex for this color (`nil` for `.none`).
    var hex: String? {
        switch self {
        case .none:          return nil
        case .crimson:       return "#ff1f1f"
        case .ember:         return "#ff8c1a"
        case .amber:         return "#ffc61a"
        case .citron:        return "#f2f91f"
        case .limeVolt:      return "#aaff00"
        case .toxicLime:     return "#37f910"
        case .emerald:       return "#00ff80"
        case .auroraGreen:   return "#00e676"
        case .aqua:          return "#00f5f5"
        case .electricBlue:  return "#00b4ff"
        case .skySpark:      return "#38c8ff"
        case .azure:         return "#1fa2ff"
        case .cobalt:        return "#3d6eff"
        case .indigo:        return "#2916f3"
        case .violet:        return "#9447ff"
        case .magenta:       return "#ff33ff"
        case .plasmaMagenta: return "#e040fb"
        case .hotPink:       return "#ff2d78"
        }
    }

    var displayColor: NSColor? {
        guard let hex else { return nil }
        return NSColor(hex: hex)
    }

    /// Map an arbitrary hex (e.g. from the ProjectTwitch `!color` bridge) to a palette color:
    /// an exact palette match when possible, otherwise the nearest color by RGB distance.
    static func closest(toHex hex: String) -> TerminalTabColor {
        let normalized = (hex.hasPrefix("#") ? hex : "#" + hex).lowercased()

        // Exact palette match.
        for c in allCases where c != .none {
            if c.hex?.lowercased() == normalized { return c }
        }

        // Nearest by squared RGB distance in sRGB.
        guard let target = NSColor(hex: hex)?.usingColorSpace(.sRGB) else { return .none }
        var best: TerminalTabColor = .none
        var bestDistance = CGFloat.greatestFiniteMagnitude
        for c in allCases where c != .none {
            guard let candidate = c.displayColor?.usingColorSpace(.sRGB) else { continue }
            let dr = candidate.redComponent - target.redComponent
            let dg = candidate.greenComponent - target.greenComponent
            let db = candidate.blueComponent - target.blueComponent
            let distance = dr * dr + dg * dg + db * db
            if distance < bestDistance {
                bestDistance = distance
                best = c
            }
        }
        return best
    }

    func swatchImage(selected: Bool) -> NSImage {
        let size = NSSize(width: 18, height: 18)
        return NSImage(size: size, flipped: false) { rect in
            let circleRect = rect.insetBy(dx: 1, dy: 1)
            let circlePath = NSBezierPath(ovalIn: circleRect)

            if let fillColor = self.displayColor {
                fillColor.setFill()
                circlePath.fill()
            } else {
                NSColor.clear.setFill()
                circlePath.fill()
                NSColor.quaternaryLabelColor.setStroke()
                circlePath.lineWidth = 1
                circlePath.stroke()
            }

            if self == .none {
                let slash = NSBezierPath()
                slash.move(to: NSPoint(x: circleRect.minX + 2, y: circleRect.minY + 2))
                slash.line(to: NSPoint(x: circleRect.maxX - 2, y: circleRect.maxY - 2))
                slash.lineWidth = 1.5
                NSColor.secondaryLabelColor.setStroke()
                slash.stroke()
            }

            if selected {
                let highlight = NSBezierPath(ovalIn: rect.insetBy(dx: 0.5, dy: 0.5))
                highlight.lineWidth = 2
                NSColor.controlAccentColor.setStroke()
                highlight.stroke()
            }

            return true
        }
    }
}

// MARK: - Menu View

/// A SwiftUI view displaying a color palette for tab color selection.
/// Used as a custom view inside an NSMenuItem in the tab context menu.
struct TabColorMenuView: View {
    @State private var currentSelection: TerminalTabColor
    let onSelect: (TerminalTabColor) -> Void

    init(selectedColor: TerminalTabColor, onSelect: @escaping (TerminalTabColor) -> Void) {
        self._currentSelection = State(initialValue: selectedColor)
        self.onSelect = onSelect
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text("Tab Color")
                .padding(.bottom, 2)

            ForEach(Self.paletteRows, id: \.self) { row in
                HStack(spacing: 2) {
                    ForEach(row, id: \.self) { color in
                        TabColorSwatch(
                            color: color,
                            isSelected: color == currentSelection
                        ) {
                            currentSelection = color
                            onSelect(color)
                        }
                    }
                }
            }
        }
        .padding(.leading, Self.leadingPadding)
        .padding(.trailing, 12)
        .padding(.top, 4)
        .padding(.bottom, 4)
    }

    static let paletteRows: [[TerminalTabColor]] = [
        [.none, .crimson, .ember, .amber, .citron, .limeVolt],
        [.toxicLime, .emerald, .auroraGreen, .aqua, .electricBlue, .skySpark],
        [.azure, .cobalt, .indigo, .violet, .magenta, .plasmaMagenta],
        [.hotPink],
    ]

    /// Leading padding to align with the menu's icon gutter.
    /// macOS 26 introduced icons in menus, requiring additional padding.
    private static var leadingPadding: CGFloat {
        if #available(macOS 26.0, *) {
            return 40
        } else {
            return 12
        }
    }
}

/// A single color swatch button in the tab color palette.
private struct TabColorSwatch: View {
    let color: TerminalTabColor
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if color == .none {
                    Image(systemName: isSelected ? "circle.slash" : "circle")
                        .foregroundStyle(.secondary)
                } else if let displayColor = color.displayColor {
                    Image(systemName: isSelected ? "checkmark.circle.fill" : "circle.fill")
                        .foregroundStyle(Color(nsColor: displayColor))
                }
            }
            .font(.system(size: 16))
            .frame(width: 20, height: 20)
        }
        .buttonStyle(.plain)
        .help(color.localizedName)
    }
}
