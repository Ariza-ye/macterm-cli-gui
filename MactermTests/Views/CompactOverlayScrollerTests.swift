import AppKit
@testable import Macterm
import SwiftUI
import Testing

@MainActor
struct CompactOverlayScrollerTests {
    @Test
    func apply_sets_overlay_style_and_small_scrollers_once() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 300))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.scrollerStyle = .legacy
        scrollView.verticalScroller?.controlSize = .regular
        scrollView.horizontalScroller?.controlSize = .regular

        let firstChanged = CompactOverlayScroller.ConfigView.apply(to: scrollView)
        let secondChanged = CompactOverlayScroller.ConfigView.apply(to: scrollView)

        #expect(firstChanged)
        #expect(!secondChanged)
        #expect(scrollView.scrollerStyle == .overlay)
        #expect(scrollView.verticalScroller?.controlSize == .small)
        #expect(scrollView.horizontalScroller?.controlSize == .small)
    }

    @Test
    func apply_preserves_scroller_style_for_outline_view() {
        let scrollView = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 300))
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.documentView = NSOutlineView(frame: scrollView.bounds)
        scrollView.scrollerStyle = .legacy
        scrollView.verticalScroller?.controlSize = .regular
        scrollView.horizontalScroller?.controlSize = .regular

        let firstChanged = CompactOverlayScroller.ConfigView.apply(to: scrollView)
        let secondChanged = CompactOverlayScroller.ConfigView.apply(to: scrollView)

        #expect(firstChanged)
        #expect(!secondChanged)
        #expect(!CompactOverlayScroller.ConfigView.allowsOverlayStyle(for: scrollView))
        #expect(scrollView.scrollerStyle == .legacy)
        #expect(scrollView.verticalScroller?.controlSize == .small)
        #expect(scrollView.horizontalScroller?.controlSize == .small)
    }

    @Test
    func lookup_finds_outline_scroll_view_without_crossing_split_view() {
        let splitView = NSSplitView(frame: NSRect(x: 0, y: 0, width: 600, height: 300))

        let sidebarHost = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 300))
        let probeHost = NSView(frame: sidebarHost.bounds)
        let probe = CompactOverlayScroller.ConfigView(scope: .outline)
        probe.frame = sidebarHost.bounds
        probeHost.addSubview(probe)
        sidebarHost.addSubview(probeHost)

        let sidebarScroll = NSScrollView(frame: sidebarHost.bounds)
        sidebarScroll.hasVerticalScroller = true
        sidebarScroll.documentView = NSOutlineView(frame: sidebarHost.bounds)
        sidebarHost.addSubview(sidebarScroll)

        let detailHost = NSView(frame: NSRect(x: 200, y: 0, width: 400, height: 300))
        let detailScroll = NSScrollView(frame: detailHost.bounds)
        detailScroll.hasVerticalScroller = true
        detailScroll.documentView = NSOutlineView(frame: detailHost.bounds)
        detailHost.addSubview(detailScroll)

        splitView.addSubview(sidebarHost)
        splitView.addSubview(detailHost)

        #expect(CompactOverlayScroller.ConfigView.targetScrollView(for: probe, scope: .outline) === sidebarScroll)

        sidebarScroll.removeFromSuperview()
        #expect(CompactOverlayScroller.ConfigView.targetScrollView(for: probe, scope: .outline) == nil)
    }

    @Test
    func lookup_selects_overlapping_sibling_scroll_view_among_multiple() {
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 300))

        let leftScroll = NSScrollView(frame: NSRect(x: 0, y: 0, width: 200, height: 300))
        let rightScroll = NSScrollView(frame: NSRect(x: 200, y: 0, width: 200, height: 300))
        let leftProbe = CompactOverlayScroller.ConfigView(scope: .any)
        leftProbe.frame = NSRect(x: 0, y: 0, width: 200, height: 300)
        let rightProbe = CompactOverlayScroller.ConfigView(scope: .any)
        rightProbe.frame = NSRect(x: 200, y: 0, width: 200, height: 300)

        host.addSubview(leftProbe)
        host.addSubview(leftScroll)
        host.addSubview(rightProbe)
        host.addSubview(rightScroll)

        #expect(CompactOverlayScroller.ConfigView.targetScrollView(for: leftProbe, scope: .any) === leftScroll)
        #expect(CompactOverlayScroller.ConfigView.targetScrollView(for: rightProbe, scope: .any) === rightScroll)
    }

    @Test
    func config_view_restores_overlay_small_asynchronously_when_scroll_view_resets() async throws {
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 200, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let host = NSView(frame: NSRect(x: 0, y: 0, width: 200, height: 300))
        let scrollView = NSScrollView(frame: host.bounds)
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = true
        scrollView.scrollerStyle = .legacy
        scrollView.verticalScroller?.controlSize = .regular
        scrollView.horizontalScroller?.controlSize = .regular
        scrollView.documentView = NSView(frame: host.bounds)

        let probe = CompactOverlayScroller.ConfigView(scope: .any)
        probe.frame = host.bounds
        host.addSubview(probe)
        host.addSubview(scrollView)
        window.contentView = host

        probe.attachAndApply()
        #expect(scrollView.scrollerStyle == .overlay)
        #expect(scrollView.verticalScroller?.controlSize == .small)
        #expect(scrollView.horizontalScroller?.controlSize == .small)

        scrollView.scrollerStyle = .legacy
        scrollView.verticalScroller?.controlSize = .regular
        scrollView.horizontalScroller?.controlSize = .regular

        // KVO notifications must defer reapplication to the next run-loop turn
        // instead of mutating and tiling synchronously inside the setter.
        #expect(scrollView.scrollerStyle == .legacy)

        try await Task.sleep(for: .milliseconds(50))

        #expect(scrollView.scrollerStyle == .overlay)
        #expect(scrollView.verticalScroller?.controlSize == .small)
        #expect(scrollView.horizontalScroller?.controlSize == .small)
    }

    @Test
    func outline_list_with_disclosure_group_survives_swiftui_updates() async throws {
        let model = SidebarFixtureModel()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 240, height: 300),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        let hostingView = NSHostingView(rootView: SidebarFixtureView(model: model))
        window.contentView = hostingView
        hostingView.layoutSubtreeIfNeeded()
        try await Task.sleep(for: .milliseconds(100))

        model.margin = 14
        model.tick += 1
        model.selection = [2]
        try await Task.sleep(for: .milliseconds(100))

        model.expanded = false
        model.tick += 1
        try await Task.sleep(for: .milliseconds(100))

        func findOutlineScrollView(in view: NSView) -> NSScrollView? {
            if let scrollView = view as? NSScrollView, scrollView.documentView is NSOutlineView {
                return scrollView
            }
            for subview in view.subviews {
                if let match = findOutlineScrollView(in: subview) {
                    return match
                }
            }
            return nil
        }

        let scrollView = findOutlineScrollView(in: hostingView)
        #expect(scrollView != nil)
        #expect(scrollView?.scrollerStyle == NSScroller.preferredScrollerStyle)
        #expect(scrollView?.verticalScroller?.controlSize == .small)
    }
}

@MainActor
@Observable
private final class SidebarFixtureModel {
    var tick = 0
    var margin: CGFloat = 10
    var scrollPosition: Int? = 1
    var selection: Set<Int> = [1]
    var expanded = true
}

private struct SidebarFixtureView: View {
    @Bindable var model: SidebarFixtureModel

    var body: some View {
        List(selection: $model.selection) {
            DisclosureGroup(isExpanded: $model.expanded) {
                ForEach(1 ... 12, id: \.self) { index in
                    Text(verbatim: "Tab \(index) (\(model.tick))").tag(index)
                }
            } label: {
                Text(verbatim: "Project \(model.tick)")
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
        .compactOverlayScroller(scope: .outline)
        .contentMargins(.top, model.margin, for: .scrollContent)
        .scrollPosition(id: $model.scrollPosition)
    }
}
