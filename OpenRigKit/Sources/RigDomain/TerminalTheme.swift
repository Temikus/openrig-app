import Foundation

/// An sRGB colour, 8 bits a channel.
public struct RGB: Hashable, Sendable {
    public var r: UInt8
    public var g: UInt8
    public var b: UInt8

    public init(_ hex: UInt32) {
        r = UInt8((hex >> 16) & 0xFF)
        g = UInt8((hex >> 8) & 0xFF)
        b = UInt8(hex & 0xFF)
    }

    public init(r: UInt8, g: UInt8, b: UInt8) {
        self.r = r
        self.g = g
        self.b = b
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func linear(_ c: UInt8) -> Double {
            let v = Double(c) / 255
            return v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// WCAG contrast ratio, 1 to 21.
    public func contrast(with other: RGB) -> Double {
        let (a, b) = (luminance, other.luminance)
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// `self` moved toward `other` by `t` (0 is self, 1 is other).
    public func mixed(with other: RGB, _ t: Double) -> RGB {
        func mix(_ a: UInt8, _ b: UInt8) -> UInt8 { UInt8((Double(a) + (Double(b) - Double(a)) * t).rounded()) }
        return RGB(r: mix(r, other.r), g: mix(g, other.g), b: mix(b, other.b))
    }
}

/// A terminal colour scheme: what the tiles and the typing terminal draw with.
public struct TerminalTheme: Hashable, Sendable, Identifiable {
    public var id: String
    public var name: String
    public var isDark: Bool
    public var background: RGB
    public var foreground: RGB
    public var cursor: RGB
    public var selection: RGB
    /// The 16 ANSI colours: black, red, green, yellow, blue, magenta, cyan, white, then their bright forms.
    public var ansi: [RGB]

    /// The app's own quieter text on a tile ("No session running."): as dim as it can be while still 4.5:1 on the
    /// background. When the foreground itself is under 4.5:1 (Solarized Light's is 4.1), it moves away from the
    /// background instead, toward black or white.
    public var secondary: RGB {
        for step in stride(from: 0.5, through: 0, by: -0.05) {
            let candidate = foreground.mixed(with: background, step)
            if candidate.contrast(with: background) >= 4.5 { return candidate }
        }
        let away = isDark ? RGB(0xFFFFFF) : RGB(0x000000)
        for step in stride(from: 0.05, through: 1, by: 0.05) {
            let candidate = foreground.mixed(with: away, step)
            if candidate.contrast(with: background) >= 4.5 { return candidate }
        }
        return away
    }
}

extension TerminalTheme {
    /// The "needs you" colour for a tile's border, chosen by the theme's darkness rather than the app's, so a light
    /// theme in a dark app still gets the deep red. These are the app's `attention` colours (Theme.swift).
    public var attention: RGB { isDark ? RGB(0xED8775) : RGB(0xC74033) }
}

/// Settings › General › Terminal theme: one theme, or the light or dark one that matches the app's appearance.
public enum TerminalThemeChoice: Hashable, Sendable, Identifiable {
    case matchAppearance
    case theme(String)

    public var id: String { rawValue }

    /// Nothing saved, or a theme that's gone, reads as OpenRig Dark: the tiles' look before themes, so an update
    /// changes no one's terminals until they pick.
    public init(rawValue: String?) {
        if rawValue == "match" {
            self = .matchAppearance
        } else if let rawValue, TerminalTheme.named(rawValue) != nil {
            self = .theme(rawValue)
        } else {
            self = .default
        }
    }

    public static let `default` = TerminalThemeChoice.theme(TerminalTheme.openRigDark.id)

    /// What Settings saves.
    public var rawValue: String {
        switch self {
        case .matchAppearance: "match"
        case .theme(let id): id
        }
    }

    public var title: String {
        switch self {
        case .matchAppearance: "Match Appearance"
        case .theme(let id): TerminalTheme.named(id)?.name ?? id
        }
    }

    public static var all: [TerminalThemeChoice] { [.matchAppearance] + TerminalTheme.all.map { .theme($0.id) } }

    /// The theme to draw with when the app is dark (`dark`) or light.
    public func resolve(dark: Bool) -> TerminalTheme {
        switch self {
        case .matchAppearance: dark ? .solarizedDark : .solarizedLight
        case .theme(let id): TerminalTheme.named(id) ?? .openRigDark
        }
    }
}

extension TerminalTheme {
    public static func named(_ id: String) -> TerminalTheme? { all.first { $0.id == id } }

    public static let all: [TerminalTheme] = [
        openRigDark, solarizedDark, solarizedLight, dracula, nord, gruvboxDark, gruvboxLight, oneDark, oneLight,
        tomorrowNight,
    ]

    private static func palette(_ hex: [UInt32]) -> [RGB] { hex.map(RGB.init) }

    /// The tiles' look before themes: SwiftTerm's default palette (Terminal.app's colours) on near-black.
    public static let openRigDark = TerminalTheme(
        id: "openrig-dark", name: "OpenRig Dark", isDark: true, background: RGB(0x141414), foreground: RGB(0xE0E0E0),
        cursor: RGB(0xE0E0E0), selection: RGB(0x00A6B2),
        ansi: palette([
            0x000000, 0xC23621, 0x25BC24, 0xADAD27, 0x492EE1, 0xD338D3, 0x33BBC8, 0xCBCCCD,
            0x818383, 0xFC391F, 0x31E722, 0xEAEC23, 0x5833FF, 0xF935F8, 0x14F0F0, 0xE9EBEB,
        ]))

    // The schemes below use the values in iTerm2-Color-Schemes (github.com/mbadolato/iTerm2-Color-Schemes, MIT), as
    // Ghostty ships them. Each scheme's own licence is noted beside it.

    /// Solarized by Ethan Schoonover (MIT), iTerm2's variant.
    public static let solarizedDark = TerminalTheme(
        id: "solarized-dark", name: "Solarized Dark", isDark: true, background: RGB(0x002B36),
        foreground: RGB(0x839496), cursor: RGB(0x839496), selection: RGB(0x073642),
        ansi: palette([
            0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xEEE8D5,
            0x335E69, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0xFDF6E3,
        ]))

    /// Solarized by Ethan Schoonover (MIT), iTerm2's variant.
    public static let solarizedLight = TerminalTheme(
        id: "solarized-light", name: "Solarized Light", isDark: false, background: RGB(0xFDF6E3),
        foreground: RGB(0x657B83), cursor: RGB(0x657B83), selection: RGB(0xEEE8D5),
        ansi: palette([
            0x073642, 0xDC322F, 0x859900, 0xB58900, 0x268BD2, 0xD33682, 0x2AA198, 0xBBB5A2,
            0x002B36, 0xCB4B16, 0x586E75, 0x657B83, 0x839496, 0x6C71C4, 0x93A1A1, 0xFDF6E3,
        ]))

    /// Dracula by Zeno Rocha (MIT).
    public static let dracula = TerminalTheme(
        id: "dracula", name: "Dracula", isDark: true, background: RGB(0x282A36), foreground: RGB(0xF8F8F2),
        cursor: RGB(0xF8F8F2), selection: RGB(0x44475A),
        ansi: palette([
            0x21222C, 0xFF5555, 0x50FA7B, 0xF1FA8C, 0xBD93F9, 0xFF79C6, 0x8BE9FD, 0xF8F8F2,
            0x6272A4, 0xFF6E6E, 0x69FF94, 0xFFFFA5, 0xD6ACFF, 0xFF92DF, 0xA4FFFF, 0xFFFFFF,
        ]))

    /// Nord by Arctic Ice Studio (MIT). The selection is Nord's own grey (nord2), not the scheme file's near-white:
    /// SwiftTerm only fills behind a selection and keeps the text's colour, so light text would vanish on it.
    public static let nord = TerminalTheme(
        id: "nord", name: "Nord", isDark: true, background: RGB(0x2E3440), foreground: RGB(0xD8DEE9),
        cursor: RGB(0xECEFF4), selection: RGB(0x434C5E),
        ansi: palette([
            0x3B4252, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x88C0D0, 0xE5E9F0,
            0x596377, 0xBF616A, 0xA3BE8C, 0xEBCB8B, 0x81A1C1, 0xB48EAD, 0x8FBCBB, 0xECEFF4,
        ]))

    /// Gruvbox by Pavel Pertsev (MIT).
    public static let gruvboxDark = TerminalTheme(
        id: "gruvbox-dark", name: "Gruvbox Dark", isDark: true, background: RGB(0x282828), foreground: RGB(0xEBDBB2),
        cursor: RGB(0xEBDBB2), selection: RGB(0x665C54),
        ansi: palette([
            0x282828, 0xCC241D, 0x98971A, 0xD79921, 0x458588, 0xB16286, 0x689D6A, 0xA89984,
            0x928374, 0xFB4934, 0xB8BB26, 0xFABD2F, 0x83A598, 0xD3869B, 0x8EC07C, 0xEBDBB2,
        ]))

    /// Gruvbox by Pavel Pertsev (MIT). The selection is Gruvbox's own light3 grey, not the scheme file's foreground
    /// colour, for the same reason as Nord's.
    public static let gruvboxLight = TerminalTheme(
        id: "gruvbox-light", name: "Gruvbox Light", isDark: false, background: RGB(0xFBF1C7),
        foreground: RGB(0x3C3836), cursor: RGB(0x3C3836), selection: RGB(0xD5C4A1),
        ansi: palette([
            0xFBF1C7, 0xCC241D, 0x98971A, 0xD79921, 0x458588, 0xB16286, 0x689D6A, 0x7C6F64,
            0x928374, 0x9D0006, 0x79740E, 0xB57614, 0x076678, 0x8F3F71, 0x427B58, 0x3C3836,
        ]))

    /// Atom's One Dark (MIT).
    public static let oneDark = TerminalTheme(
        id: "one-dark", name: "One Dark", isDark: true, background: RGB(0x21252B), foreground: RGB(0xABB2BF),
        cursor: RGB(0xABB2BF), selection: RGB(0x323844),
        ansi: palette([
            0x21252B, 0xE06C75, 0x98C379, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xABB2BF,
            0x767676, 0xE06C75, 0x98C379, 0xE5C07B, 0x61AFEF, 0xC678DD, 0x56B6C2, 0xABB2BF,
        ]))

    /// Atom's One Light (MIT).
    public static let oneLight = TerminalTheme(
        id: "one-light", name: "One Light", isDark: false, background: RGB(0xF9F9F9), foreground: RGB(0x2A2C33),
        cursor: RGB(0xBBBBBB), selection: RGB(0xD0DFFC),
        ansi: palette([
            0x000000, 0xDE3E35, 0x3F953A, 0xD2B67C, 0x2F5AF3, 0x950095, 0x3F953A, 0xBBBBBB,
            0x000000, 0xDE3E35, 0x3F953A, 0xD2B67C, 0x2F5AF3, 0xA00095, 0x3F953A, 0xFFFFFF,
        ]))

    /// Tomorrow Night by Chris Kempson (MIT).
    public static let tomorrowNight = TerminalTheme(
        id: "tomorrow-night", name: "Tomorrow Night", isDark: true, background: RGB(0x1D1F21),
        foreground: RGB(0xC5C8C6), cursor: RGB(0xC5C8C6), selection: RGB(0x373B41),
        ansi: palette([
            0x000000, 0xCC6666, 0xB5BD68, 0xF0C674, 0x81A2BE, 0xB294BB, 0x8ABEB7, 0xFFFFFF,
            0x4C4C4C, 0xCC6666, 0xB5BD68, 0xF0C674, 0x81A2BE, 0xB294BB, 0x8ABEB7, 0xFFFFFF,
        ]))
}
