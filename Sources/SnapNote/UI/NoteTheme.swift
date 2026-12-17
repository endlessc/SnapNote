import AppKit
import SwiftUI
import SnapNoteCore

extension AppearanceMode {
    var panelAppearance: NSAppearance? {
        switch self {
        case .system: return nil
        case .light, .fog: return NSAppearance(named: .aqua)
        case .dark: return NSAppearance(named: .darkAqua)
        }
    }
}

/// Shared layout geometry so Notes, Bullet Journal, and Quick Switcher never shift vertically/horizontally on transition.
enum NoteChrome {
    static func headerHeight(compact: Bool) -> CGFloat {
        compact ? 44 : 50
    }

    static func horizontalInset(compact: Bool) -> CGFloat {
        compact ? 16 : 20
    }
}

// A single sRGB source for TextKit drawing and SwiftUI controls.
struct NoteColors {
    let paper, ink, muted, secondary, accent, checkbox, danger: NSColor

    init(paper: Int, ink: Int, muted: Int, secondary: Int, accent: Int, checkbox: Int, danger: Int) {
        func rgb(_ value: Int) -> NSColor {
            NSColor(srgbRed: CGFloat((value >> 16) & 0xff) / 255,
                    green: CGFloat((value >> 8) & 0xff) / 255,
                    blue: CGFloat(value & 0xff) / 255, alpha: 1)
        }
        self.paper = rgb(paper)
        self.ink = rgb(ink)
        self.muted = rgb(muted)
        self.secondary = rgb(secondary)
        self.accent = rgb(accent)
        self.checkbox = rgb(checkbox)
        self.danger = rgb(danger)
    }

    static let cream = NoteColors(paper: 0xFCF9F2, ink: 0x312B24, muted: 0x786E60,
                                  secondary: 0x695E51, accent: 0xA9532C, checkbox: 0x948775, danger: 0xAE392A)
    static let fog = NoteColors(paper: 0xFEFEFF, ink: 0x212735, muted: 0x626E80,
                                secondary: 0x4E5C70, accent: 0x3065B7, checkbox: 0x8392A6, danger: 0xBC3035)
    static let graphite = NoteColors(paper: 0x202525, ink: 0xE5EDE9, muted: 0xA1AFAA,
                                     secondary: 0xB2BEBA, accent: 0x84D3B8, checkbox: 0x7F918B, danger: 0xFFA18F)
}

extension NoteTheme {
    static let cornerRadius: CGFloat = 18
    var colors: NoteColors {
        switch self {
        case .cream: return .cream
        case .fog: return .fog
        case .graphite: return .graphite
        }
    }

    var paper: Color { Color(nsColor: colors.paper) }
    var ink: Color { Color(nsColor: colors.ink) }
    var muted: Color { Color(nsColor: colors.muted) }
    var secondary: Color { Color(nsColor: colors.secondary) }
    var accent: Color { Color(nsColor: colors.accent) }
    var checkbox: Color { Color(nsColor: colors.checkbox) }
    var danger: Color { Color(nsColor: colors.danger) }
    var line: Color { ink.opacity(0.11) }
    var hoverFill: Color { ink.opacity(self == .graphite ? 0.08 : 0.06) }
    var pressFill: Color { ink.opacity(self == .graphite ? 0.14 : 0.10) }
    var selection: Color { accent.opacity(self == .graphite ? 0.18 : 0.11) }
    var onAccent: Color { self == .graphite ? paper : .white }

    /// Distinct elevated surface for cards/composer that stays clearly separated even on pure-white `fog`.
    var surfaceElevated: Color {
        switch self {
        case .cream:
            return Color.white.opacity(0.76)
        case .fog:
            return Color(nsColor: NSColor(srgbRed: 0.962, green: 0.972, blue: 0.988, alpha: 1))
        case .graphite:
            return ink.opacity(0.055)
        }
    }

    func headingFont(level: Int, bodySize: CGFloat) -> NSFont {
        let delta: CGFloat
        switch level {
        case 1: delta = self == .cream ? 12 : 7
        case 2: delta = 5
        case 3: delta = 3
        default: delta = 1
        }
        let size = bodySize + delta
        if self == .cream, level == 1, let song = NSFont(name: "STSongti-SC-Bold", size: size) {
            return song
        }
        return NSFont.systemFont(ofSize: size, weight: .semibold)
    }
}

/// Reusable macOS-grade hover + press chrome button style harmonized with `NoteTheme`.
struct SubtleChromeButtonStyle: ButtonStyle {
    enum ShapeKind {
        case rounded(CGFloat)
        case capsule
        case circle
    }

    var active: Bool = false
    var shape: ShapeKind = .rounded(8)

    func makeBody(configuration: Configuration) -> some View {
        HoverChromeWrapper(configuration: configuration, active: active, shape: shape)
    }

    private struct HoverChromeWrapper: View {
        let configuration: ButtonStyle.Configuration
        let active: Bool
        let shape: ShapeKind

        @Environment(\.noteTheme) private var theme
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .background {
                    let fill: Color = {
                        if configuration.isPressed { return active ? theme.accent.opacity(0.24) : theme.pressFill }
                        if active { return theme.selection }
                        if isHovered { return theme.hoverFill }
                        return .clear
                    }()
                    switch shape {
                    case .rounded(let r):
                        RoundedRectangle(cornerRadius: r, style: .continuous).fill(fill)
                    case .capsule:
                        Capsule().fill(fill)
                    case .circle:
                        Circle().fill(fill)
                    }
                }
                .contentShape(Rectangle())
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovered)
                .animation(.easeOut(duration: 0.08), value: configuration.isPressed)
        }
    }
}

/// Soft secondary pill/rounded action button style for Settings & Preview toolbars.
struct SoftSecondaryButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        SoftButtonBody(configuration: configuration)
    }

    private struct SoftButtonBody: View {
        let configuration: ButtonStyle.Configuration
        @Environment(\.noteTheme) private var theme
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(theme.ink)
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(configuration.isPressed ? theme.pressFill : (isHovered ? theme.hoverFill : theme.ink.opacity(0.05)))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(theme.line, lineWidth: 0.7)
                )
                .onHover { isHovered = $0 }
                .animation(.easeOut(duration: 0.12), value: isHovered)
        }
    }
}

private struct NoteThemeKey: EnvironmentKey {
    static let defaultValue: NoteTheme = .cream
}

extension EnvironmentValues {
    var noteTheme: NoteTheme {
        get { self[NoteThemeKey.self] }
        set { self[NoteThemeKey.self] = newValue }
    }
}
