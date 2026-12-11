import AppKit
@testable import Macterm
import Testing

@MainActor
struct WindowAppearanceTests {
    private let dark = NSColor(srgbRed: 0.07, green: 0.07, blue: 0.08, alpha: 1)
    private let light = NSColor(srgbRed: 0.98, green: 0.98, blue: 0.97, alpha: 1)

    @Test
    func agentBackgroundIsScopedToItsWindow() {
        let agentWindow = NSWindow()
        let terminalWindow = NSWindow()
        let terminalBackground = WindowAppearance.backgroundColor(for: terminalWindow)
        defer { WindowAppearance.setAgentBackgroundColor(nil, for: agentWindow) }

        WindowAppearance.setAgentBackgroundColor(AgentTheme.nord.palette.nsBg, for: agentWindow)
        WindowAppearance.sync(window: agentWindow)

        #expect(WindowAppearance.backgroundColor(for: agentWindow).isVisuallyEqual(to: AgentTheme.nord.palette.nsBg))
        #expect(WindowAppearance.backgroundColor(for: terminalWindow).isVisuallyEqual(to: terminalBackground))

        WindowAppearance.setAgentBackgroundColor(AgentTheme.solarizedDark.palette.nsBg, for: agentWindow)
        #expect(WindowAppearance.backgroundColor(for: agentWindow).isVisuallyEqual(to: AgentTheme.solarizedDark.palette.nsBg))
    }

    @Test
    func hidingAgentRestoresTheWindowsTerminalTint() {
        let window = NSWindow()
        GhosttyApp.shared.adoptAdaptiveBackgroundColor(light, for: window)
        defer {
            WindowAppearance.setAgentBackgroundColor(nil, for: window)
            GhosttyApp.shared.forgetAdaptiveBackgroundColor(for: window)
        }

        WindowAppearance.setAgentBackgroundColor(dark, for: window)
        #expect(WindowAppearance.backgroundColor(for: window).isVisuallyEqual(to: dark))

        WindowAppearance.setAgentBackgroundColor(nil, for: window)
        #expect(WindowAppearance.backgroundColor(for: window).isVisuallyEqual(to: light))
    }

    /// Where the titlebar shows the terminal, the title takes the scheme of
    /// the terminal background, as Ghostty.app's transparent titlebar does.
    @Test
    func theTitleFollowsTheTerminalBackground() {
        #expect(WindowAppearance.titleAppearanceName(background: dark, titlebarBackgroundShown: false) == .darkAqua)
        #expect(WindowAppearance.titleAppearanceName(background: light, titlebarBackgroundShown: false) == .aqua)
    }

    /// Where AppKit paints its own titlebar background, the title is on
    /// chrome and keeps the window's appearance.
    @Test
    func theTitleOnAppKitsTitlebarKeepsTheWindowAppearance() {
        #expect(WindowAppearance.titleAppearanceName(background: dark, titlebarBackgroundShown: true) == nil)
        #expect(WindowAppearance.titleAppearanceName(background: light, titlebarBackgroundShown: true) == nil)
    }
}
