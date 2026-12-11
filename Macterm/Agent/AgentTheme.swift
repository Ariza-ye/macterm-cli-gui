import AppKit
import SwiftUI

/// Color themes available for Macterm's Agent GUI.
/// `.terminal` follows Macterm's active terminal theme; all other cases are curated dark themes.
enum AgentTheme: String, CaseIterable, Identifiable, PreferenceValue {
    case terminal
    case midnight
    case tokyoNight
    case catppuccinMocha
    case dracula
    case nord
    case gruvboxDark
    case oneDark
    case rosePine
    case solarizedDark

    var id: String { rawValue }

    /// Built-in dark themes, excluding `.terminal`.
    static var darkThemes: [AgentTheme] {
        allCases.filter { $0 != .terminal }
    }

    var displayName: String {
        switch self {
        case .terminal:
            String(localized: "Match Terminal", comment: "Agent GUI theme matching the active terminal theme")
        case .midnight:
            "Midnight"
        case .tokyoNight:
            "Tokyo Night"
        case .catppuccinMocha:
            "Catppuccin Mocha"
        case .dracula:
            "Dracula"
        case .nord:
            "Nord"
        case .gruvboxDark:
            "Gruvbox Dark"
        case .oneDark:
            "One Dark"
        case .rosePine:
            "Rosé Pine"
        case .solarizedDark:
            "Solarized Dark"
        }
    }

    /// Resolves the concrete color palette for this theme.
    @MainActor
    var palette: AgentThemePalette {
        switch self {
        case .terminal:
            .terminal()
        case .midnight:
            .dark(
                bg: 0x0D1117,
                surface: 0x161B22,
                hover: 0x1F2630,
                fg: 0xE6EDF3,
                fgMuted: 0x8B949E,
                fgDim: 0x6E7681,
                border: 0x30363D,
                accent: 0x58A6FF,
                success: 0x3FB950,
                warning: 0xD29922,
                failure: 0xF85149,
                syntaxKeyword: 0xFF7B72,
                syntaxString: 0xA5D6FF,
                syntaxNumber: 0x79C0FF,
                syntaxFunction: 0xD2A8FF,
                syntaxType: 0xFFA657,
                syntaxComment: 0x8B949E,
                syntaxDeletion: 0xF85149
            )
        case .tokyoNight:
            .dark(
                bg: 0x1A1B26,
                surface: 0x24283B,
                hover: 0x292E42,
                fg: 0xC0CAF5,
                fgMuted: 0x828BB8,
                fgDim: 0x565F89,
                border: 0x3B4261,
                accent: 0x7AA2F7,
                success: 0x9ECE6A,
                warning: 0xE0AF68,
                failure: 0xF7768E,
                syntaxKeyword: 0xBB9AF7,
                syntaxString: 0x9ECE6A,
                syntaxNumber: 0xFF9E64,
                syntaxFunction: 0x7AA2F7,
                syntaxType: 0x2AC3DE,
                syntaxComment: 0x565F89,
                syntaxDeletion: 0xF7768E
            )
        case .catppuccinMocha:
            .dark(
                bg: 0x1E1E2E,
                surface: 0x26263A,
                hover: 0x313244,
                fg: 0xCDD6F4,
                fgMuted: 0xA6ADC8,
                fgDim: 0x6C7086,
                border: 0x45475A,
                accent: 0x89B4FA,
                success: 0xA6E3A1,
                warning: 0xF9E2AF,
                failure: 0xF38BA8,
                syntaxKeyword: 0xCBA6F7,
                syntaxString: 0xA6E3A1,
                syntaxNumber: 0xFAB387,
                syntaxFunction: 0x89B4FA,
                syntaxType: 0xF9E2AF,
                syntaxComment: 0x6C7086,
                syntaxDeletion: 0xF38BA8
            )
        case .dracula:
            .dark(
                bg: 0x282A36,
                surface: 0x313444,
                hover: 0x3B3F54,
                fg: 0xF8F8F2,
                fgMuted: 0xA6B0D8,
                fgDim: 0x6272A4,
                border: 0x44475A,
                accent: 0xBD93F9,
                success: 0x50FA7B,
                warning: 0xF1FA8C,
                failure: 0xFF5555,
                syntaxKeyword: 0xFF79C6,
                syntaxString: 0xF1FA8C,
                syntaxNumber: 0xBD93F9,
                syntaxFunction: 0x50FA7B,
                syntaxType: 0x8BE9FD,
                syntaxComment: 0x6272A4,
                syntaxDeletion: 0xFF5555
            )
        case .nord:
            .dark(
                bg: 0x2E3440,
                surface: 0x373E4D,
                hover: 0x434C5E,
                fg: 0xECEFF4,
                fgMuted: 0xA5B1C5,
                fgDim: 0x7B88A1,
                border: 0x4C566A,
                accent: 0x88C0D0,
                success: 0xA3BE8C,
                warning: 0xEBCB8B,
                failure: 0xBF616A,
                syntaxKeyword: 0x81A1C1,
                syntaxString: 0xA3BE8C,
                syntaxNumber: 0xB48EAD,
                syntaxFunction: 0x88C0D0,
                syntaxType: 0x8FBCBB,
                syntaxComment: 0x7B88A1,
                syntaxDeletion: 0xBF616A
            )
        case .gruvboxDark:
            .dark(
                bg: 0x1D2021,
                surface: 0x282828,
                hover: 0x32302F,
                fg: 0xEBDBB2,
                fgMuted: 0xBDAE93,
                fgDim: 0x928374,
                border: 0x3C3836,
                accent: 0xFABD2F,
                success: 0xB8BB26,
                warning: 0xFE8019,
                failure: 0xFB4934,
                syntaxKeyword: 0xFB4934,
                syntaxString: 0xB8BB26,
                syntaxNumber: 0xD3869B,
                syntaxFunction: 0xFABD2F,
                syntaxType: 0x8EC07C,
                syntaxComment: 0x928374,
                syntaxDeletion: 0xFB4934
            )
        case .oneDark:
            .dark(
                bg: 0x21252B,
                surface: 0x282C34,
                hover: 0x2F343E,
                fg: 0xD7DAE0,
                fgMuted: 0x9DA5B4,
                fgDim: 0x6C7380,
                border: 0x3B4048,
                accent: 0x61AFEF,
                success: 0x98C379,
                warning: 0xE5C07B,
                failure: 0xE06C75,
                syntaxKeyword: 0xC678DD,
                syntaxString: 0x98C379,
                syntaxNumber: 0xD19A66,
                syntaxFunction: 0x61AFEF,
                syntaxType: 0xE5C07B,
                syntaxComment: 0x7F848E,
                syntaxDeletion: 0xE06C75
            )
        case .rosePine:
            .dark(
                bg: 0x191724,
                surface: 0x211F30,
                hover: 0x2A273F,
                fg: 0xE0DEF4,
                fgMuted: 0x9E9BB8,
                fgDim: 0x6E6A86,
                border: 0x393552,
                accent: 0xC4A7E7,
                success: 0x9CCFD8,
                warning: 0xF6C177,
                failure: 0xEB6F92,
                syntaxKeyword: 0xC4A7E7,
                syntaxString: 0xF6C177,
                syntaxNumber: 0xEA9A97,
                syntaxFunction: 0x9CCFD8,
                syntaxType: 0xEBBCBA,
                syntaxComment: 0x6E6A86,
                syntaxDeletion: 0xEB6F92
            )
        case .solarizedDark:
            .dark(
                bg: 0x002B36,
                surface: 0x073642,
                hover: 0x0D4250,
                fg: 0xEEE8D5,
                fgMuted: 0x93A1A1,
                fgDim: 0x657B83,
                border: 0x1B4955,
                accent: 0x268BD2,
                success: 0x859900,
                warning: 0xB58900,
                failure: 0xDC322F,
                syntaxKeyword: 0x859900,
                syntaxString: 0x2AA198,
                syntaxNumber: 0xD33682,
                syntaxFunction: 0x268BD2,
                syntaxType: 0xB58900,
                syntaxComment: 0x657B83,
                syntaxDeletion: 0xDC322F
            )
        }
    }
}

/// Concrete resolved color palette used across native Agent UI views and the transcript WebView.
struct AgentThemePalette {
    let usesTerminalFallbackSurfaceCSS: Bool
    let nsBg: NSColor
    let nsSurface: NSColor
    let nsHover: NSColor
    let nsFg: NSColor
    let nsFgMuted: NSColor
    let nsFgDim: NSColor
    let nsBorder: NSColor
    let nsAccent: NSColor
    let nsAccentSoft: NSColor
    let nsSuccess: NSColor
    let nsWarning: NSColor
    let nsFailure: NSColor
    let nsSyntaxKeyword: NSColor
    let nsSyntaxString: NSColor
    let nsSyntaxNumber: NSColor
    let nsSyntaxFunction: NSColor
    let nsSyntaxType: NSColor
    let nsSyntaxComment: NSColor
    let nsSyntaxDeletion: NSColor
    let colorScheme: ColorScheme

    var bg: Color { Color(nsColor: nsBg) }
    var surface: Color { Color(nsColor: nsSurface) }
    var hover: Color { Color(nsColor: nsHover) }
    var fg: Color { Color(nsColor: nsFg) }
    var fgMuted: Color { Color(nsColor: nsFgMuted) }
    var fgDim: Color { Color(nsColor: nsFgDim) }
    var border: Color { Color(nsColor: nsBorder) }
    var accent: Color { Color(nsColor: nsAccent) }
    var accentSoft: Color { Color(nsColor: nsAccentSoft) }
    var success: Color { Color(nsColor: nsSuccess) }
    var warning: Color { Color(nsColor: nsWarning) }
    var failure: Color { Color(nsColor: nsFailure) }

    /// Compact representative colors displayed in Settings previews.
    var swatchColors: [Color] {
        [accent, success, warning, failure]
    }

    var nsAppearance: NSAppearance? {
        NSAppearance(named: colorScheme == .dark ? .darkAqua : .aqua)
    }

    /// Highlight.js CSS matching the palette's syntax tokens for native Markdown code blocks.
    var highlightCSS: String {
        """
        code { color: \(Self.hex(nsFg)); }
        .hljs-comment, .hljs-quote, .hljs-meta { color: \(Self.hex(nsSyntaxComment)); }
        .hljs-keyword, .hljs-selector-tag, .hljs-doctag, .hljs-formula { color: \(Self.hex(nsSyntaxKeyword)); }
        .hljs-built_in, .hljs-type, .hljs-class .hljs-title { color: \(Self.hex(nsSyntaxType)); }
        .hljs-title, .hljs-section, .hljs-link, .hljs-selector-id { color: \(Self.hex(nsSyntaxFunction)); }
        .hljs-string, .hljs-attr, .hljs-attribute, .hljs-meta-string, .hljs-regexp, .hljs-addition { color: \(Self.hex(nsSyntaxString)); }
        .hljs-number, .hljs-literal, .hljs-symbol, .hljs-variable, .hljs-template-variable { color: \(Self.hex(nsSyntaxNumber)); }
        .hljs-deletion { color: \(Self.hex(nsSyntaxDeletion)); }
        """
    }

    @MainActor
    static func terminal() -> AgentThemePalette {
        let fg = MactermTheme.nsFg
        let accent = MactermTheme.nsAccent
        let success = NSColor(MactermTheme.success)
        let warning = NSColor(MactermTheme.warning)
        let failure = NSColor(MactermTheme.failure)
        let muted = MactermTheme.nsFgMuted
        return AgentThemePalette(
            usesTerminalFallbackSurfaceCSS: true,
            nsBg: MactermTheme.nsConfiguredBg.withAlphaComponent(1),
            nsSurface: fg.withAlphaComponent(0.08),
            nsHover: fg.withAlphaComponent(0.06),
            nsFg: fg,
            nsFgMuted: muted,
            nsFgDim: fg.withAlphaComponent(0.4),
            nsBorder: MactermTheme.nsBorder,
            nsAccent: accent,
            nsAccentSoft: accent.withAlphaComponent(0.1),
            nsSuccess: success,
            nsWarning: warning,
            nsFailure: failure,
            nsSyntaxKeyword: accent,
            nsSyntaxString: success,
            nsSyntaxNumber: warning,
            nsSyntaxFunction: warning,
            nsSyntaxType: accent,
            nsSyntaxComment: muted,
            nsSyntaxDeletion: failure,
            colorScheme: MactermTheme.colorScheme
        )
    }

    // swiftlint:disable:next function_parameter_count
    fileprivate static func dark(
        bg: UInt32,
        surface: UInt32,
        hover: UInt32,
        fg: UInt32,
        fgMuted: UInt32,
        fgDim: UInt32,
        border: UInt32,
        accent: UInt32,
        success: UInt32,
        warning: UInt32,
        failure: UInt32,
        syntaxKeyword: UInt32,
        syntaxString: UInt32,
        syntaxNumber: UInt32,
        syntaxFunction: UInt32,
        syntaxType: UInt32,
        syntaxComment: UInt32,
        syntaxDeletion: UInt32
    ) -> AgentThemePalette {
        let accentColor = srgb(accent)
        return AgentThemePalette(
            usesTerminalFallbackSurfaceCSS: false,
            nsBg: srgb(bg),
            nsSurface: srgb(surface),
            nsHover: srgb(hover),
            nsFg: srgb(fg),
            nsFgMuted: srgb(fgMuted),
            nsFgDim: srgb(fgDim),
            nsBorder: srgb(border),
            nsAccent: accentColor,
            nsAccentSoft: accentColor.withAlphaComponent(0.14),
            nsSuccess: srgb(success),
            nsWarning: srgb(warning),
            nsFailure: srgb(failure),
            nsSyntaxKeyword: srgb(syntaxKeyword),
            nsSyntaxString: srgb(syntaxString),
            nsSyntaxNumber: srgb(syntaxNumber),
            nsSyntaxFunction: srgb(syntaxFunction),
            nsSyntaxType: srgb(syntaxType),
            nsSyntaxComment: srgb(syntaxComment),
            nsSyntaxDeletion: srgb(syntaxDeletion),
            colorScheme: .dark
        )
    }

    private static func srgb(_ hex: UInt32, alpha: CGFloat = 1) -> NSColor {
        let red = CGFloat((hex >> 16) & 0xFF) / 255
        let green = CGFloat((hex >> 8) & 0xFF) / 255
        let blue = CGFloat(hex & 0xFF) / 255
        return NSColor(srgbRed: red, green: green, blue: blue, alpha: alpha)
    }

    private static func hex(_ color: NSColor) -> String {
        guard let rgb = color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB) else {
            return "#808080"
        }
        let red = Int((rgb.redComponent * 255).rounded())
        let green = Int((rgb.greenComponent * 255).rounded())
        let blue = Int((rgb.blueComponent * 255).rounded())
        return String(format: "#%02X%02X%02X", red, green, blue)
    }
}
