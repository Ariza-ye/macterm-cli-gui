import AppKit
import Foundation
import Observation
import os
import WebKit

private let logger = Logger(subsystem: appBundleID, category: "AgentTranscriptController")

/// One surface's renderer and reading state. Each script batch completes before the next batch starts.
@MainActor @Observable
final class AgentTranscriptController: NSObject {
    let key: AgentTranscriptHostKey
    weak var bridge: AgentBridge?
    private(set) var usesNativeFallback = false
    private(set) var webView: AgentTranscriptWKWebView?
    private(set) var pagination = AgentTranscriptPagination()
    private(set) var viewState = AgentWebViewState()
    private(set) var isVisible = false
    var hasLiveWebView: Bool { webView != nil }
    var activeSessionToken: String? { schemeHandler.sessionToken }
    var onPreviewAttachment: ((AgentBridge.Row, AgentAttachment) -> Void)?
    var onFocus: (() -> Void)?
    var onDrop: (([NSItemProvider]) -> Bool)?
    var onPaste: ((NSPasteboard) -> Bool)?
    var onDropTargetChange: ((Bool) -> Void)?
    private(set) var hasContextMessage = false

    private let schemeHandler = AgentWebSchemeHandler()
    private let encoder = JSONEncoder()
    private var input: AgentWebInput?
    private var instanceID = ""
    private var seq: UInt64 = 0
    private var generation: UInt64?
    private var conversation: String?
    private var isPageReady = false
    private var needsSnapshot = true
    private var needsFlush = false
    private var pendingScrollToBottom = false
    private var sentRowRevisions: [String: UInt64] = [:]
    private var sentRowOrder: [String] = []
    private var sentHiddenCount = 0
    private var sentTheme: [String: String] = [:]
    private var sentStatus: AgentWebStatus?
    private var inFlightID: UUID?
    private var flushTask: Task<Void, Never>?
    private var loadTimeout: Task<Void, Never>?
    private var crashTimes: [Date] = []

    init(key: AgentTranscriptHostKey, bridge: AgentBridge) {
        self.key = key
        self.bridge = bridge
        usesNativeFallback = ProcessInfo.processInfo.environment["MACTERM_AGENT_NATIVE_TRANSCRIPT"] == "1"
    }

    func makeWebView() -> AgentTranscriptWKWebView {
        if let webView { return webView }
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.setURLSchemeHandler(schemeHandler, forURLScheme: AgentWebSchemeHandler.scheme)
        configuration.userContentController.add(WeakScriptMessageProxy(self), name: "mactermAgent")
        let web = AgentTranscriptWKWebView(frame: .zero, configuration: configuration)
        web.controller = self
        web.navigationDelegate = self
        web.uiDelegate = self
        web.setValue(false, forKey: "drawsBackground")
        web.alphaValue = 0
        web.allowsBackForwardNavigationGestures = false
        web.unregisterDraggedTypes()
        #if DEBUG
        web.isInspectable = true
        #endif
        webView = web
        startPage(in: web)
        return web
    }

    func update(_ next: AgentWebInput) {
        input = next
        guard next.isReady, !next.isReceivingSnapshot else {
            schemeHandler.invalidate()
            cancelFlush()
            return
        }
        if generation != next.generation {
            generation = next.generation
            conversation = next.conversation
            pagination.reset()
            viewState = AgentWebViewState()
            needsSnapshot = true
            sentRowRevisions = [:]
            sentRowOrder = []
            sentHiddenCount = 0
            sentStatus = nil
            cancelFlush()
            if let bridge { _ = schemeHandler.authorize(bridge, generation: next.generation) }
        }
        guard conversation == next.conversation else {
            schemeHandler.invalidate()
            cancelFlush()
            return
        }
        if schemeHandler.sessionToken == nil, let bridge {
            _ = schemeHandler.authorize(bridge, generation: next.generation)
            needsSnapshot = true
        }
        needsFlush = true
        scheduleFlush()
    }

    func scrollToBottom() {
        viewState.followsBottom = true
        pendingScrollToBottom = true
        needsFlush = true
        scheduleFlush()
    }

    func setVisible(_ visible: Bool) {
        guard isVisible != visible else { return }
        isVisible = visible
        if visible {
            needsFlush = true
            scheduleFlush()
        } else {
            flushTask?.cancel()
            flushTask = nil
        }
    }

    /// Releases the hidden `WKWebView` while keeping pagination, reading anchor,
    /// and host callbacks so a later attach restores the transcript seamlessly.
    @discardableResult
    func hibernateWebView() -> Bool {
        guard !isVisible, webView != nil else { return false }
        teardownWebView()
        return true
    }

    func detach() {
        teardownWebView()
        input = nil
        isVisible = false
        pendingScrollToBottom = false
        onPreviewAttachment = nil
        onFocus = nil
        onDrop = nil
        onPaste = nil
        onDropTargetChange = nil
    }

    private func teardownWebView() {
        cancelFlush()
        inFlightID = nil
        loadTimeout?.cancel()
        loadTimeout = nil
        schemeHandler.invalidate()
        if let web = webView {
            web.stopLoading()
            web.configuration.userContentController.removeScriptMessageHandler(forName: "mactermAgent")
            web.configuration.userContentController.removeAllUserScripts()
            web.navigationDelegate = nil
            web.uiDelegate = nil
            web.controller = nil
            web.removeFromSuperview()
        }
        webView = nil
        isPageReady = false
        needsSnapshot = true
        hasContextMessage = false
        sentTheme = [:]
        sentRowRevisions = [:]
        sentRowOrder = []
        sentHiddenCount = 0
        sentStatus = nil
    }

    private func startPage(in web: AgentTranscriptWKWebView) {
        cancelFlush()
        inFlightID = nil
        schemeHandler.invalidate()
        instanceID = UUID().uuidString
        seq = 0
        isPageReady = false
        needsSnapshot = true
        needsFlush = true
        hasContextMessage = false
        sentRowRevisions = [:]
        sentRowOrder = []
        sentHiddenCount = 0
        sentTheme = [:]
        sentStatus = nil
        web.alphaValue = 0
        let scripts = web.configuration.userContentController
        scripts.removeAllUserScripts()
        scripts.addUserScript(WKUserScript(
            source: "window.__mactermAgentInstance = '\(instanceID)';",
            injectionTime: .atDocumentStart,
            forMainFrameOnly: true
        ))
        if let input, input.isReady, !input.isReceivingSnapshot, let bridge {
            _ = schemeHandler.authorize(bridge, generation: input.generation)
        }
        web.load(URLRequest(url: AgentWebSchemeHandler.indexURL))
        loadTimeout?.cancel()
        loadTimeout = Task { [weak self] in
            try? await Task.sleep(for: .seconds(10))
            guard !Task.isCancelled, let self, !isPageReady else { return }
            fallBack()
        }
    }

    private func cancelFlush() {
        flushTask?.cancel()
        flushTask = nil
    }

    private func scheduleFlush() {
        guard isVisible, isPageReady, !usesNativeFallback,
              flushTask == nil, inFlightID == nil, needsFlush,
              let input, input.isReady, !input.isReceivingSnapshot
        else { return }
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(25))
            guard !Task.isCancelled, let self else { return }
            flushTask = nil
            flush()
        }
    }

    private func nextEnvelope<Payload: Encodable>(_ type: String, _ payload: Payload) -> AgentWebEnvelope<Payload> {
        seq &+= 1
        return AgentWebEnvelope(
            type: type,
            instanceId: instanceID,
            sessionGeneration: generation ?? 0,
            seq: seq,
            payload: payload
        )
    }

    private func flush() {
        guard isVisible, isPageReady, let web = webView, let input,
              input.isReady, !input.isReceivingSnapshot,
              input.generation == generation, input.conversation == conversation,
              let token = schemeHandler.sessionToken, inFlightID == nil
        else { return }
        needsFlush = false

        var messages: [AgentWebMessage] = []
        let sendsTheme = sentTheme != input.theme
        if sendsTheme {
            messages.append(.themeUpdate(nextEnvelope("themeUpdate", AgentWebThemePayload(theme: input.theme))))
        }

        let start = pagination.visibleStartIndex(in: input.rows)
        let visibleRows = input.rows.dropFirst(start)
        var currentRevisions: [String: UInt64] = Dictionary(minimumCapacity: visibleRows.count)
        var currentOrder: [String] = []
        currentOrder.reserveCapacity(visibleRows.count)

        let sendsSnapshot = needsSnapshot
        if sendsSnapshot {
            let webRows = visibleRows.map { row -> AgentWebRow in
                let revision = input.revisions[row.id] ?? 1
                currentRevisions[row.id] = revision
                currentOrder.append(row.id)
                return AgentWebRow(row: row, revision: revision, token: token)
            }
            messages.append(.snapshot(nextEnvelope("snapshot", AgentWebSnapshotPayload(
                conversationId: input.conversation,
                agentName: input.agentName,
                rows: webRows,
                hiddenCount: start,
                status: input.status,
                restoreState: viewState
            ))))
        } else {
            var changed: [AgentWebRow] = []
            for row in visibleRows {
                let revision = input.revisions[row.id] ?? 1
                currentRevisions[row.id] = revision
                currentOrder.append(row.id)
                if sentRowRevisions[row.id] != revision {
                    changed.append(AgentWebRow(row: row, revision: revision, token: token))
                }
            }
            let removed = sentRowRevisions.keys.filter { currentRevisions[$0] == nil }
            let orderChanged = currentOrder != sentRowOrder
            let hiddenChanged = start != sentHiddenCount
            if !changed.isEmpty || !removed.isEmpty || orderChanged || hiddenChanged {
                messages.append(.rowUpsert(nextEnvelope("rowUpsert", AgentWebRowUpsertPayload(
                    rows: changed,
                    removedRowIds: Array(removed),
                    order: currentOrder,
                    hiddenCount: start,
                    status: input.status
                ))))
            } else if sentStatus != input.status {
                messages.append(.statusUpdate(nextEnvelope("statusUpdate", AgentWebStatusPayload(status: input.status))))
            }
        }

        let sendsScrollToBottom = pendingScrollToBottom
        if sendsScrollToBottom {
            messages.append(.scrollToBottom(nextEnvelope("scrollToBottom", AgentWebEmptyPayload())))
        }

        guard !messages.isEmpty,
              let data = try? encoder.encode(messages),
              let batch = String(data: data, encoding: .utf8)
        else { return }

        if sendsTheme { sentTheme = input.theme }
        if sendsSnapshot { needsSnapshot = false }
        if sendsScrollToBottom { pendingScrollToBottom = false }
        sentRowRevisions = currentRevisions
        sentRowOrder = currentOrder
        sentHiddenCount = start
        sentStatus = input.status

        let batchID = UUID()
        inFlightID = batchID
        web.callAsyncJavaScript(
            "for (const envelope of JSON.parse(batch)) window.__mactermAgent.receive(envelope); await Promise.resolve(); return true;",
            arguments: ["batch": batch], in: nil, in: .page
        ) { [weak self, weak web] result in
            guard let self, inFlightID == batchID, web === webView else { return }
            inFlightID = nil
            switch result {
            case .success:
                if sendsSnapshot { web?.alphaValue = 1 }
                scheduleFlush()
            case let .failure(error):
                handleScriptError(error, context: "Transcript update")
            }
        }
    }

    func handleScriptError(_ error: Error, context: String) {
        if Self.isWebContentTerminated(error) {
            logger.warning("\(context, privacy: .public) interrupted by WebContent termination")
            needsSnapshot = true
            needsFlush = true
            return
        }
        logger.error("\(context, privacy: .public) failed: \(EnglishErrorText.describe(error), privacy: .public)")
        fallBack()
    }

    static func isWebContentTerminated(_ error: Error) -> Bool {
        if let wkError = error as? WKError, wkError.code == .webContentProcessTerminated {
            return true
        }
        let nsError = error as NSError
        return nsError.domain == WKError.errorDomain
            && nsError.code == WKError.webContentProcessTerminated.rawValue
    }

    func recordWebContentTermination(at now: Date = Date()) {
        guard let web = webView else { return }
        crashTimes = crashTimes.filter { now.timeIntervalSince($0) < 30 }
        crashTimes.append(now)
        if crashTimes.count >= 3 { fallBack() } else { startPage(in: web) }
    }

    fileprivate func receive(_ message: WKScriptMessage) {
        guard message.webView === webView, message.frameInfo.isMainFrame,
              let url = message.frameInfo.request.url,
              url.scheme == AgentWebSchemeHandler.scheme, url.host == "app", url.path == "/index.html",
              let body = message.body as? [String: Any],
              body["instanceId"] as? String == instanceID,
              let type = body["type"] as? String,
              JSONSerialization.isValidJSONObject(body),
              let data = try? JSONSerialization.data(withJSONObject: body),
              data.count <= (type == "copyText" ? 2 * 1024 * 1024 : 64 * 1024)
        else { return }
        if type == "ready" {
            guard !isPageReady, let webView else { return }
            isPageReady = true
            loadTimeout?.cancel()
            let initTheme = input?.theme ?? [:]
            let message = AgentWebMessage.initialize(nextEnvelope(
                "init",
                AgentWebInitPayload(theme: initTheme, strings: AgentTranscriptStrings.values)
            ))
            guard let data = try? encoder.encode(message),
                  let json = String(data: data, encoding: .utf8)
            else { return }
            sentTheme = initTheme
            let pageID = instanceID
            let batchID = UUID()
            inFlightID = batchID
            webView.callAsyncJavaScript(
                "window.__mactermAgent.receive(JSON.parse(message));",
                arguments: ["message": json],
                in: nil,
                in: .page
            ) { [weak self] result in
                guard let self, pageID == instanceID, inFlightID == batchID else { return }
                inFlightID = nil
                if case let .failure(error) = result {
                    handleScriptError(error, context: "Transcript init")
                    return
                }
                needsFlush = true
                scheduleFlush()
            }
            return
        }
        switch type {
        case "openUrl":
            if let raw = body["url"] as? String, let url = URL(string: raw) { open(url) }
            return
        case "copyText":
            if let text = body["text"] as? String { copyAgentText(text) }
            return
        case "focusPane":
            onFocus?()
            return
        case "contextMenu":
            hasContextMessage = body["hasMessage"] as? Bool ?? false
            return
        default:
            break
        }
        guard let input, input.isReady, !input.isReceivingSnapshot,
              bridge?.isReady == true, bridge?.isReceivingSnapshot == false,
              bridge?.sessionGeneration == generation, bridge?.conversation == conversation,
              (body["sessionGeneration"] as? NSNumber)?.uint64Value == generation,
              input.generation == generation, input.conversation == conversation
        else { return }
        switch type {
        case "previewAttachment":
            guard let rowID = body["rowId"] as? String, let attachmentID = body["attachmentId"] as? String,
                  let row = input.rows.first(where: { $0.id == rowID }),
                  let attachment = row.resolvedAttachments.first(where: { $0.id == attachmentID })
            else { return }
            onPreviewAttachment?(row, attachment)
        case "viewState",
             "loadMore":
            guard let value = body["state"], JSONSerialization.isValidJSONObject(value),
                  let data = try? JSONSerialization.data(withJSONObject: value),
                  let state = try? JSONDecoder().decode(AgentWebViewState.self, from: data),
                  state.anchorOffsetPx.isFinite,
                  state.anchorRowId == nil || input.rows.contains(where: { $0.id == state.anchorRowId })
            else { return }
            viewState = state
            if !state.followsBottom { pagination.preserveVisibleStart(in: input.rows) }
            if type == "loadMore" {
                pagination.loadMore(in: input.rows)
                needsSnapshot = true
                needsFlush = true
                scheduleFlush()
            }
        default: break
        }
    }

    private func open(_ url: URL) {
        guard let target = Self.safeOpenTarget(for: url) else { return }
        NSWorkspace.shared.open(target)
    }

    /// Validates an HTTP, HTTPS, or local file URL before opening it.
    /// Local file URLs may include a line-anchor fragment (`#L10` or `#L10-L20`),
    /// which is stripped before `UntrustedURL` checks the target file.
    static func safeOpenTarget(for url: URL) -> URL? {
        let scheme = url.scheme?.lowercased() ?? ""
        switch scheme {
        case "":
            // 原生 Markdown 会传入无协议的绝对路径。保留编码和行号，复用文件校验。
            let path = url.absoluteString
            guard path.hasPrefix("/"), !path.hasPrefix("//"),
                  let fileURL = URL(string: "file://\(path)")
            else { return nil }
            return safeOpenTarget(for: fileURL)
        case "http",
             "https":
            guard case let .allow(target) = UntrustedURL(url.absoluteString).decision else { return nil }
            return target
        case "file":
            guard url.query == nil else { return nil }
            if let fragment = url.fragment,
               fragment.firstMatch(of: #/^L\d+(?:-L\d+)?$/#) == nil
            {
                return nil
            }
            var components = URLComponents(url: url, resolvingAgainstBaseURL: false)
            components?.fragment = nil
            guard let stripped = components?.url,
                  case let .allow(target) = UntrustedURL(stripped.absoluteString).decision
            else { return nil }
            return target
        default:
            return nil
        }
    }

    private func fallBack() {
        logger.error("Agent transcript uses the native renderer after a web content failure")
        usesNativeFallback = true
        detach()
    }
}

extension AgentTranscriptController: WKNavigationDelegate, WKUIDelegate {
    func webView(
        _ webView: WKWebView,
        decidePolicyFor navigationAction: WKNavigationAction,
        decisionHandler: @escaping @MainActor (WKNavigationActionPolicy) -> Void
    ) {
        if navigationAction.navigationType == .other, navigationAction.request.url == AgentWebSchemeHandler.indexURL,
           navigationAction.targetFrame?.isMainFrame == true
        {
            decisionHandler(.allow)
        } else {
            if navigationAction.navigationType == .linkActivated, let url = navigationAction.request.url { open(url) }
            decisionHandler(.cancel)
        }
    }

    func webView(
        _ webView: WKWebView,
        createWebViewWith configuration: WKWebViewConfiguration,
        for navigationAction: WKNavigationAction,
        windowFeatures: WKWindowFeatures
    ) -> WKWebView? {
        if let url = navigationAction.request.url { open(url) }
        return nil
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        (webView as? AgentTranscriptWKWebView)?.forwardNativeDrops()
    }

    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
        guard self.webView === webView else { return }
        recordWebContentTermination()
    }
}

@MainActor
private final class WeakScriptMessageProxy: NSObject, WKScriptMessageHandler {
    weak var target: AgentTranscriptController?
    init(_ target: AgentTranscriptController) {
        self.target = target
    }

    func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.receive(message)
    }
}
