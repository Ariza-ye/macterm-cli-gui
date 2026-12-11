import AppKit
import Foundation
@testable import Macterm
import Testing

@MainActor
struct AgentWebPayloadsTests {
    @Test
    func attachments_use_authorized_urls_without_binary_or_file_paths() throws {
        let attachment = AgentAttachment(
            id: "image/id?#", kind: .image, name: "preview.png", mimeType: "image/png",
            data: "c2VjcmV0LWltYWdl", path: "/private/image.png"
        )
        let row = AgentBridge.Row(id: "row/id", kind: .user, text: "Hello", attachments: [attachment])
        let payload = AgentWebRow(row: row, revision: 3, token: "session-token")
        let data = try JSONEncoder().encode(payload)
        let json = String(decoding: data, as: UTF8.self)
        #expect(!json.contains("c2VjcmV0LWltYWdl"))
        #expect(!json.contains("/private/image.png"))
        #expect(payload.revision == 3)
        let url = try #require(URL(string: payload.attachments[0].url))
        #expect(url.scheme == "macterm-agent")
        #expect(url.host == "attachment")
        let encoded = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath)
        #expect(encoded.contains("row%2Fid"))
        #expect(encoded.contains("image%2Fid%3F%23"))
    }

    @Test
    func hosts_with_the_same_pane_keep_separate_keys() {
        let pane = UUID()
        let first = AgentTranscriptHostKey(host: .window(UUID()), paneID: pane)
        let second = AgentTranscriptHostKey(host: .window(UUID()), paneID: pane)
        #expect(first != second)
        #expect(Set([first, second]).count == 2)
    }

    @Test
    func theme_css_resolves_dynamic_and_pattern_colors_safely() {
        let dark = NSAppearance(named: .darkAqua)
        let light = NSAppearance(named: .aqua)
        let dynamic = NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .white : .black
        }
        #expect(AgentWebTheme.css(dynamic, appearance: dark) == "rgba(255, 255, 255, 1.0)")
        #expect(AgentWebTheme.css(dynamic, appearance: light) == "rgba(0, 0, 0, 1.0)")
        let pattern = NSColor(patternImage: NSImage(size: NSSize(width: 2, height: 2)))
        #expect(AgentWebTheme.css(pattern, appearance: dark) == "rgba(128, 128, 128, 1)")
    }

    @Test
    func default_font_variables_never_emit_private_system_font_names() throws {
        let variables = AgentWebTheme.variables(appearance: .default)
        let bodyFont = try #require(variables["--body-font"])
        let codeFont = try #require(variables["--code-font"])
        #expect(!bodyFont.contains(".AppleSystemUIFont"))
        #expect(!codeFont.contains(".AppleSystemUIFont"))
        #expect(bodyFont.contains("-apple-system"))
        #expect(bodyFont.contains("PingFang SC"))
        #expect(codeFont.contains("ui-monospace"))
    }

    @Test
    func dark_themes_emit_complete_css_variable_sets_matching_terminal_keys() throws {
        let terminalVars = AgentWebTheme.variables(appearance: .default)
        let expectedKeys = Set(terminalVars.keys)
        var backgrounds = Set<String>()

        for theme in AgentTheme.darkThemes {
            var appearance = AgentAppearance.default
            appearance.theme = theme
            let vars = AgentWebTheme.variables(appearance: appearance)
            #expect(Set(vars.keys) == expectedKeys, "\(theme.rawValue) emitted mismatched CSS keys")
            #expect(vars["color-scheme"] == "dark")
            let bg = try #require(vars["--bg"])
            let surface = try #require(vars["--surface"])
            #expect(bg.hasPrefix("rgba("))
            #expect(surface.hasPrefix("rgba("))
            #expect(bg != surface)
            backgrounds.insert(bg)
        }
        #expect(backgrounds.count == AgentTheme.darkThemes.count)
    }

    @Test
    func row_pagination_never_splits_a_contiguous_tool_group() {
        var rows: [AgentBridge.Row] = [
            AgentBridge.Row(id: "u0", kind: .user, text: "hi"),
            AgentBridge.Row(id: "t0", kind: .tool, text: "a", name: "Read", status: .completed),
            AgentBridge.Row(id: "t1", kind: .tool, text: "b", name: "Read", status: .completed),
            AgentBridge.Row(id: "t2", kind: .tool, text: "c", name: "Read", status: .completed),
            AgentBridge.Row(id: "a1", kind: .assistant, text: "done"),
            AgentBridge.Row(id: "a2", kind: .assistant, text: "more"),
        ]
        var pagination = AgentTranscriptPagination(pageSize: 3)
        // Default tail of 3 starts at t2, so alignment pulls it back to t0.
        #expect(pagination.visibleStartIndex(in: rows) == 1)
        pagination.preserveVisibleStart(in: rows)
        #expect(pagination.anchorStartID == "t0")
        rows.append(AgentBridge.Row(id: "a3", kind: .assistant, text: "next"))
        #expect(pagination.visibleStartIndex(in: rows) == 1)
        pagination.loadMore(in: rows)
        #expect(pagination.anchorStartID == "u0")
    }
}
