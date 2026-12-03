import Testing

@testable import RigDomain

@Suite struct TerminalThemeTests {
    @Test func everyThemeIsComplete() {
        #expect(TerminalTheme.all.count == 10)
        #expect(Set(TerminalTheme.all.map(\.id)).count == TerminalTheme.all.count, "ids are unique")
        for theme in TerminalTheme.all {
            #expect(theme.ansi.count == 16, "\(theme.name) has 16 ANSI colours")
            #expect(theme.isDark == (theme.background.luminance < 0.2), "\(theme.name)'s isDark matches its background")
            // The schemes' own text colours, as published. Solarized Light's is 4.1:1 by design.
            let floor = theme == .solarizedLight ? 4.0 : 4.5
            #expect(theme.foreground.contrast(with: theme.background) >= floor, "\(theme.name)'s text reads")
            // A tile's quieter text, such as "No session running.", still reads on the theme's body.
            #expect(theme.secondary.contrast(with: theme.background) >= 4.5, "\(theme.name)'s secondary text reads")
            // A border is a UI component: 3:1 (WCAG 1.4.11). Every pair is 4.4:1 or more today.
            #expect(theme.attention.contrast(with: theme.background) >= 4.3, "\(theme.name)'s needs-you border shows")
            #expect(theme.cursor != theme.background, "\(theme.name)'s cursor shows")
            #expect(theme.selection != theme.background, "\(theme.name)'s selection shows")
        }
    }

    @Test func matchAppearanceUsesSolarized() {
        #expect(TerminalThemeChoice.matchAppearance.resolve(dark: true) == .solarizedDark)
        #expect(TerminalThemeChoice.matchAppearance.resolve(dark: false) == .solarizedLight)
        #expect(TerminalThemeChoice.theme("dracula").resolve(dark: false) == .dracula, "a named theme ignores it")
        #expect(TerminalThemeChoice.theme("gone").resolve(dark: true) == .openRigDark)
    }

    @Test func theSavedChoiceRoundTrips() {
        for choice in TerminalThemeChoice.all {
            #expect(TerminalThemeChoice(rawValue: choice.rawValue) == choice)
        }
        #expect(TerminalThemeChoice.all.count == 11)
        // Never set, or a removed theme: today's look, so an update changes no one's terminals.
        #expect(TerminalThemeChoice(rawValue: nil) == .theme("openrig-dark"))
        #expect(TerminalThemeChoice(rawValue: "no-such-theme") == .theme("openrig-dark"))
        #expect(TerminalThemeChoice.default.resolve(dark: false) == .openRigDark, "even in light mode")
        #expect(TerminalThemeChoice(rawValue: "match") == .matchAppearance)
        #expect(TerminalThemeChoice.theme("nord").title == "Nord")
        #expect(TerminalThemeChoice.matchAppearance.title == "Match Appearance")
    }

    @Test func contrastIsWCAGs() {
        #expect(abs(RGB(0x000000).contrast(with: RGB(0xFFFFFF)) - 21) < 0.01)
        #expect(abs(RGB(0x777777).contrast(with: RGB(0xFFFFFF)) - 4.48) < 0.01)
        #expect(RGB(0x000000).mixed(with: RGB(0xFFFFFF), 0.5) == RGB(0x808080))
    }
}
