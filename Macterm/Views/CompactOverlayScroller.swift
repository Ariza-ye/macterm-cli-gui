import AppKit
import SwiftUI

/// Configures the AppKit `NSScrollView` backing a SwiftUI `List` or `ScrollView`
/// to use a compact scroller. Plain scroll views use the overlay style regardless
/// of the system scrollbar preference; table and outline scroll views keep the
/// system scroller style to avoid reentrant AppKit layout during SwiftUI updates.
struct CompactOverlayScroller: NSViewRepresentable {
    enum Scope {
        case outline
        case any
    }

    let scope: Scope

    init(scope: Scope = .any) {
        self.scope = scope
    }

    func makeNSView(context _: Context) -> ConfigView {
        ConfigView(scope: scope)
    }

    func updateNSView(_ view: ConfigView, context _: Context) {
        view.scope = scope
        view.scheduleAttachAndApply()
    }

    final class ConfigView: NSView {
        var scope: Scope
        private weak var scrollView: NSScrollView?
        private weak var observedVerticalScroller: NSScroller?
        private weak var observedHorizontalScroller: NSScroller?
        private var applyScheduled = false
        private var applyGeneration: UInt64 = 0
        nonisolated(unsafe) private var styleObserver: NSObjectProtocol?
        private var scrollStyleObservation: NSKeyValueObservation?
        private var verticalScrollerObservation: NSKeyValueObservation?
        private var horizontalScrollerObservation: NSKeyValueObservation?
        private var verticalControlSizeObservation: NSKeyValueObservation?
        private var horizontalControlSizeObservation: NSKeyValueObservation?
        private var edgeTrackingArea: NSTrackingArea?

        init(scope: Scope = .any) {
            self.scope = scope
            super.init(frame: .zero)
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) {
            fatalError("init(coder:) is not supported")
        }

        deinit {
            if let styleObserver {
                NotificationCenter.default.removeObserver(styleObserver)
            }
        }

        override func hitTest(_: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window == nil {
                tearDownObservers()
                return
            }
            installPreferenceObserverIfNeeded()
            scheduleAttachAndApply()
        }

        override func layout() {
            super.layout()
            scheduleAttachAndApply()
        }

        override func updateTrackingAreas() {
            super.updateTrackingAreas()
            if let existing = edgeTrackingArea {
                removeTrackingArea(existing)
                edgeTrackingArea = nil
            }
            let width = NSScroller.scrollerWidth(for: .small, scrollerStyle: .overlay)
            guard bounds.width > 0, bounds.height > 0 else { return }
            let strip = NSRect(
                x: max(0, bounds.maxX - width),
                y: bounds.minY,
                width: min(width, bounds.width),
                height: bounds.height
            )
            let area = NSTrackingArea(
                rect: strip,
                options: [.mouseEnteredAndExited, .mouseMoved, .activeInKeyWindow, .inVisibleRect],
                owner: self
            )
            addTrackingArea(area)
            edgeTrackingArea = area
        }

        override func mouseEntered(with event: NSEvent) {
            super.mouseEntered(with: event)
            flashForLegacyPreference()
        }

        override func mouseMoved(with event: NSEvent) {
            super.mouseMoved(with: event)
            flashForLegacyPreference()
        }

        func scheduleAttachAndApply() {
            guard window != nil, !applyScheduled else { return }
            applyScheduled = true
            let generation = applyGeneration
            DispatchQueue.main.async { [weak self] in
                guard let self, self.applyGeneration == generation else { return }
                self.applyScheduled = false
                self.attachAndApply()
            }
        }

        func attachAndApply() {
            guard window != nil else { return }
            if let existing = scrollView, existing.window === window {
                if !Self.allowsOverlayStyle(for: existing) {
                    scrollStyleObservation = nil
                }
                syncScrollerObservations(of: existing)
                Self.apply(to: existing)
                return
            }
            guard let target = Self.targetScrollView(for: self, scope: scope) else { return }
            bind(to: target)
            Self.apply(to: target)
        }

        private func flashForLegacyPreference() {
            guard NSScroller.preferredScrollerStyle == .legacy,
                  let scrollView,
                  scrollView.scrollerStyle == .overlay
            else { return }
            scrollView.flashScrollers()
        }

        private func installPreferenceObserverIfNeeded() {
            guard styleObserver == nil else { return }
            styleObserver = NotificationCenter.default.addObserver(
                forName: NSScroller.preferredScrollerStyleDidChangeNotification,
                object: nil,
                queue: .main
            ) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.scheduleAttachAndApply()
                }
            }
        }

        private func bind(to target: NSScrollView) {
            scrollStyleObservation = nil
            verticalScrollerObservation = nil
            horizontalScrollerObservation = nil
            verticalControlSizeObservation = nil
            horizontalControlSizeObservation = nil
            observedVerticalScroller = nil
            observedHorizontalScroller = nil
            scrollView = target

            if Self.allowsOverlayStyle(for: target) {
                scrollStyleObservation = target.observe(\.scrollerStyle, options: [.new]) { [weak self] _, _ in
                    MainActor.assumeIsolated {
                        self?.scheduleAttachAndApply()
                    }
                }
            }
            verticalScrollerObservation = target.observe(\.verticalScroller, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.scheduleAttachAndApply()
                }
            }
            horizontalScrollerObservation = target.observe(\.horizontalScroller, options: [.new]) { [weak self] _, _ in
                MainActor.assumeIsolated {
                    self?.scheduleAttachAndApply()
                }
            }
            syncScrollerObservations(of: target)
        }

        private func syncScrollerObservations(of target: NSScrollView) {
            if observedVerticalScroller !== target.verticalScroller {
                observedVerticalScroller = target.verticalScroller
                verticalControlSizeObservation = target.verticalScroller?.observe(\.controlSize, options: [.new]) { [weak self] _, _ in
                    MainActor.assumeIsolated {
                        self?.scheduleAttachAndApply()
                    }
                }
            }
            if observedHorizontalScroller !== target.horizontalScroller {
                observedHorizontalScroller = target.horizontalScroller
                horizontalControlSizeObservation = target.horizontalScroller?.observe(\.controlSize, options: [.new]) { [weak self] _, _ in
                    MainActor.assumeIsolated {
                        self?.scheduleAttachAndApply()
                    }
                }
            }
        }

        private func tearDownObservers() {
            applyScheduled = false
            applyGeneration &+= 1
            if let styleObserver {
                NotificationCenter.default.removeObserver(styleObserver)
                self.styleObserver = nil
            }
            scrollStyleObservation = nil
            verticalScrollerObservation = nil
            horizontalScrollerObservation = nil
            verticalControlSizeObservation = nil
            horizontalControlSizeObservation = nil
            observedVerticalScroller = nil
            observedHorizontalScroller = nil
            scrollView = nil
        }

        /// Returns whether `scrollView` can safely force `.overlay` scroller style.
        /// SwiftUI resets `scrollerStyle` during AttributeGraph updates in
        /// `ScrollViewHelper.didChangeProperties(from:)`. On `NSTableView` and
        /// `NSOutlineView` scroll views, toggling `scrollerStyle` back to `.legacy`
        /// triggers `NSScrollView.tile()` -> disclosure button relayout ->
        /// `NSHostingView.layout()`, causing a reentrant AttributeGraph abort.
        static func allowsOverlayStyle(for scrollView: NSScrollView) -> Bool {
            if scrollView.documentView is NSTableView {
                return false
            }
            return !NSStringFromClass(type(of: scrollView)).contains("ListCore")
        }

        /// Applies small control size to the scroll view's scrollers, and overlay
        /// style when safe for the scroll view's document view, then tiles if any
        /// property changed.
        @discardableResult
        static func apply(to scrollView: NSScrollView) -> Bool {
            var changed = false
            if allowsOverlayStyle(for: scrollView), scrollView.scrollerStyle != .overlay {
                scrollView.scrollerStyle = .overlay
                changed = true
            }
            if let scroller = scrollView.verticalScroller, scroller.controlSize != .small {
                scroller.controlSize = .small
                changed = true
            }
            if let scroller = scrollView.horizontalScroller, scroller.controlSize != .small {
                scroller.controlSize = .small
                changed = true
            }
            if changed {
                scrollView.tile()
            }
            return changed
        }

        /// Locates the `NSScrollView` paired with `probeView` without crossing an
        /// `NSSplitView` boundary. When multiple scroll views share the same
        /// ancestor container, chooses the one with the largest frame overlap.
        static func targetScrollView(for probeView: NSView, scope: Scope = .any) -> NSScrollView? {
            if let enclosing = probeView.enclosingScrollView, matches(enclosing, scope: scope) {
                return enclosing
            }
            var ancestor = probeView.superview
            while let current = ancestor {
                if current is NSSplitView {
                    return nil
                }
                let candidates = collectScrollViews(in: current, scope: scope)
                if let match = bestCandidate(candidates, for: probeView, in: current) {
                    return match
                }
                ancestor = current.superview
            }
            return nil
        }

        private static func matches(_ scrollView: NSScrollView, scope: Scope) -> Bool {
            switch scope {
            case .outline:
                scrollView.documentView is NSOutlineView
            case .any:
                true
            }
        }

        private static func collectScrollViews(in view: NSView, scope: Scope) -> [NSScrollView] {
            var result: [NSScrollView] = []
            if let scrollView = view as? NSScrollView, matches(scrollView, scope: scope) {
                result.append(scrollView)
            }
            for subview in view.subviews where !(subview is NSSplitView) {
                result.append(contentsOf: collectScrollViews(in: subview, scope: scope))
            }
            return result
        }

        private static func bestCandidate(
            _ candidates: [NSScrollView],
            for probeView: NSView,
            in container: NSView
        ) -> NSScrollView? {
            guard !candidates.isEmpty else { return nil }
            if candidates.count == 1 {
                return candidates[0]
            }
            let probeRect = probeView.convert(probeView.bounds, to: container)
            var best: NSScrollView?
            var bestArea: CGFloat = 0
            for candidate in candidates {
                let candidateRect = candidate.convert(candidate.bounds, to: container)
                let overlap = probeRect.intersection(candidateRect)
                let area = overlap.isNull ? 0 : overlap.width * overlap.height
                if area > bestArea {
                    bestArea = area
                    best = candidate
                }
            }
            return best
        }
    }
}

extension View {
    /// Applies a compact overlay scroller to the underlying AppKit `NSScrollView`.
    func compactOverlayScroller(scope: CompactOverlayScroller.Scope = .any) -> some View {
        background(CompactOverlayScroller(scope: scope))
    }
}
