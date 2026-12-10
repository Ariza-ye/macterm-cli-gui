import AppKit
import SwiftUI
import UniformTypeIdentifiers
import WebKit

struct AgentTranscriptWebView: NSViewRepresentable {
    let controller: AgentTranscriptController
    let input: AgentWebInput
    let focus: AgentPaneFocus
    let onPreviewAttachment: (AgentBridge.Row, AgentAttachment) -> Void
    let onFocus: () -> Void
    let onDrop: ([NSItemProvider]) -> Bool
    let onPaste: (NSPasteboard) -> Bool
    let onDropTargetChange: (Bool) -> Void

    func makeNSView(context: Context) -> AgentTranscriptContainer {
        configure()
        let container = AgentTranscriptContainer()
        container.controller = controller
        container.attach()
        focus.transcript = controller.webView
        return container
    }

    func updateNSView(_ nsView: AgentTranscriptContainer, context: Context) {
        configure()
        nsView.attach()
        focus.transcript = controller.webView
    }

    private func configure() {
        controller.onPreviewAttachment = onPreviewAttachment
        controller.onFocus = onFocus
        controller.onDrop = onDrop
        controller.onPaste = onPaste
        controller.onDropTargetChange = onDropTargetChange
        controller.update(input)
    }

    static func dismantleNSView(_ nsView: AgentTranscriptContainer, coordinator: ()) {}
}

/// The surface owns the web view. A replaced SwiftUI container cannot remove it from its new host.
final class AgentTranscriptContainer: NSView {
    weak var controller: AgentTranscriptController?

    func attach() {
        guard let controller, !controller.usesNativeFallback else { return }
        if controller.webView == nil, window != nil, isHiddenOrHasHiddenAncestor { return }
        let web = controller.makeWebView()
        guard window != nil || web.superview == nil else { return }
        if web.superview !== self { addSubview(web) }
        web.frame = bounds
        web.autoresizingMask = [.width, .height]
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window != nil, !isHiddenOrHasHiddenAncestor { attach() }
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        if window != nil, !isHiddenOrHasHiddenAncestor { attach() }
    }
}

final class AgentTranscriptWKWebView: WKWebView {
    weak var controller: AgentTranscriptController?

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        forwardNativeDrops()
        syncVisibility()
    }

    override func viewDidHide() {
        super.viewDidHide()
        syncVisibility()
    }

    override func viewDidUnhide() {
        super.viewDidUnhide()
        syncVisibility()
    }

    private func syncVisibility() {
        controller?.setVisible(window != nil && !isHiddenOrHasHiddenAncestor)
    }

    func forwardNativeDrops() {
        func unregister(_ view: NSView) {
            view.unregisterDraggedTypes()
            view.subviews.forEach(unregister)
        }
        subviews.forEach(unregister)
        registerForDraggedTypes([.fileURL, .png, .tiff])
    }

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation {
        let accepted = AgentAttachmentLoader.canLoadFromPasteboard(sender.draggingPasteboard)
        controller?.onDropTargetChange?(accepted)
        return accepted ? .copy : []
    }

    override func draggingUpdated(_ sender: any NSDraggingInfo) -> NSDragOperation {
        draggingEntered(sender)
    }

    override func draggingExited(_ sender: (any NSDraggingInfo)?) {
        controller?.onDropTargetChange?(false)
    }

    override func draggingEnded(_ sender: any NSDraggingInfo) {
        controller?.onDropTargetChange?(false)
    }

    override func prepareForDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        AgentAttachmentLoader.canLoadFromPasteboard(sender.draggingPasteboard)
    }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        defer { controller?.onDropTargetChange?(false) }
        let pasteboard = sender.draggingPasteboard
        let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        if !urls.isEmpty {
            return controller?.onDrop?(urls.map { NSItemProvider(object: $0 as NSURL) }) ?? false
        }
        return controller?.onPaste?(pasteboard) ?? false
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        if HotkeyAction.allCases.contains(where: { HotkeyRegistry.matches(event, action: $0) }) { return false }
        return super.performKeyEquivalent(with: event)
    }

    override func willOpenMenu(_ menu: NSMenu, with event: NSEvent) {
        super.willOpenMenu(menu, with: event)
        for item in menu.items where item.action != #selector(NSText.copy(_:)) {
            menu.removeItem(item)
        }
        if controller?.hasContextMessage == true {
            let item = NSMenuItem(title: String(localized: "Copy Message"), action: #selector(copyMessage), keyEquivalent: "")
            item.target = self
            menu.addItem(item)
        }
    }

    @objc
    private func copyMessage() {
        callAsyncJavaScript("window.__mactermAgent.copyContextMessage();", arguments: [:], in: nil, in: .page, completionHandler: nil)
    }
}
