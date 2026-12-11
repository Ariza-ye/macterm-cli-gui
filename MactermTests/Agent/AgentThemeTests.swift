import AppKit
@testable import Macterm
import Testing

@MainActor
struct AgentThemeTests {
    @Test
    func darkThemesUseDarkColorSchemeAndAccessibleContrast() {
        #expect(!AgentTheme.darkThemes.isEmpty)
        #expect(!AgentTheme.darkThemes.contains(.terminal))

        for theme in AgentTheme.darkThemes {
            let palette = theme.palette
            #expect(palette.colorScheme == .dark, "\(theme.rawValue) must use dark colorScheme")
            #expect(!palette.usesTerminalFallbackSurfaceCSS, "\(theme.rawValue) must use explicit dark surface colors")
            #expect(!theme.displayName.isEmpty)

            let fgBgContrast = palette.nsFg.contrastRatio(with: palette.nsBg)
            let fgSurfaceContrast = palette.nsFg.contrastRatio(with: palette.nsSurface)
            let mutedBgContrast = palette.nsFgMuted.contrastRatio(with: palette.nsBg)
            #expect(fgBgContrast >= 7.0, "\(theme.rawValue) fg/bg contrast \(fgBgContrast) is too low")
            #expect(fgSurfaceContrast >= 4.5, "\(theme.rawValue) fg/surface contrast \(fgSurfaceContrast) is too low")
            #expect(mutedBgContrast >= 4.5, "\(theme.rawValue) muted/bg contrast \(mutedBgContrast) is too low")

            let css = palette.highlightCSS
            #expect(css.contains(".hljs-keyword"))
            #expect(css.contains(".hljs-string"))
            #expect(css.contains(".hljs-comment"))
        }
    }

    @Test
    func terminalThemeUsesTerminalFallbackSurfaceCSS() {
        let palette = AgentTheme.terminal.palette
        #expect(palette.usesTerminalFallbackSurfaceCSS)
        #expect(!AgentTheme.terminal.displayName.isEmpty)
    }
}
