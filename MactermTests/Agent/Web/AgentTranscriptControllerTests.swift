import AppKit
import Darwin
import Foundation
@testable import Macterm
import Testing
import WebKit

@MainActor
struct AgentTranscriptControllerTests {
    @Test
    func safe_open_target_validates_web_and_local_file_links_with_line_fragments() throws {
        let directory = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("macterm-file-link-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let javaFile = directory.appendingPathComponent("OrderCartServiceImpl.java")
        try "class OrderCartServiceImpl {}\n".write(to: javaFile, atomically: true, encoding: .utf8)

        let commandFile = directory.appendingPathComponent("run.command")
        try "#!/bin/sh\necho hi\n".write(to: commandFile, atomically: true, encoding: .utf8)

        let httpsURL = try #require(URL(string: "https://example.com/docs"))
        #expect(AgentTranscriptController.safeOpenTarget(for: httpsURL) == httpsURL)

        let plainFileTarget = try #require(AgentTranscriptController.safeOpenTarget(for: javaFile))
        #expect(plainFileTarget.path == javaFile.standardizedFileURL.resolvingSymlinksInPath().path)

        let anchoredFileURL = try #require(URL(string: "\(javaFile.absoluteString)#L137-L160"))
        let anchoredTarget = try #require(AgentTranscriptController.safeOpenTarget(for: anchoredFileURL))
        #expect(anchoredTarget.path == plainFileTarget.path)
        #expect(anchoredTarget.fragment == nil)

        // 原生渲染器传入的绝对路径与 file URL 使用相同的校验规则。
        let localPath = try #require(URL(string: "\(javaFile.path(percentEncoded: true))#L137-L160"))
        #expect(AgentTranscriptController.safeOpenTarget(for: localPath) == plainFileTarget)
        let commandPath = try #require(URL(string: commandFile.path(percentEncoded: true)))
        #expect(AgentTranscriptController.safeOpenTarget(for: commandPath) == nil)
        let networkPath = try #require(URL(string: "//evil.example\(javaFile.path(percentEncoded: true))"))
        #expect(AgentTranscriptController.safeOpenTarget(for: networkPath) == nil)

        let badFragmentURL = try #require(URL(string: "\(javaFile.absoluteString)#arbitrary"))
        #expect(AgentTranscriptController.safeOpenTarget(for: badFragmentURL) == nil)

        let queryFileURL = try #require(URL(string: "\(javaFile.absoluteString)?raw=1"))
        #expect(AgentTranscriptController.safeOpenTarget(for: queryFileURL) == nil)

        let remoteFileURL = try #require(URL(string: "file://evil.example/etc/passwd"))
        #expect(AgentTranscriptController.safeOpenTarget(for: remoteFileURL) == nil)

        #expect(AgentTranscriptController.safeOpenTarget(for: commandFile) == nil)
    }

    @Test
    func termination_circuit_breaker_respects_thirty_second_window_and_script_error() async throws {
        let (path, serverFD, cleanup) = try makeSocket(prefix: "ctrl-crash")
        defer { cleanup() }

        let registry = AgentRegistry()
        let token = UUID()
        let bridge = AgentBridge(
            provider: .antigravity,
            path: path,
            conversation: "conv-crash",
            token: token,
            windowID: UUID(),
            registry: registry
        )
        registry.bind(bridge, toSession: "crash-\(UUID().uuidString)")
        defer { bridge.close() }

        let peer = try await acceptPeer(on: serverFD)
        defer { Darwin.close(peer) }
        try writeJSONLine(["type": "snapshot", "conversation": "conv-crash"], to: peer)
        try writeJSONLine(["type": "snapshotEnd", "busy": false, "waiting": false], to: peer)
        try await waitUntil { bridge.isReady }

        let controller = AgentTranscriptController(
            key: AgentTranscriptHostKey(host: .window(UUID()), paneID: UUID()),
            bridge: bridge
        )
        defer { controller.detach() }

        let web = controller.makeWebView()
        controller.update(AgentWebInput(bridge: bridge, appearance: .default))

        // A WKError.webContentProcessTerminated from an in-flight script call must not trigger permanent fallback.
        let terminatedError = NSError(
            domain: WKError.errorDomain,
            code: WKError.webContentProcessTerminated.rawValue
        )
        #expect(AgentTranscriptController.isWebContentTerminated(terminatedError))
        controller.handleScriptError(terminatedError, context: "Test")
        #expect(!controller.usesNativeFallback)
        #expect(controller.webView === web)

        // Two crashes followed by a 31s gap must reset the window rather than tripping fallback.
        let t0 = Date(timeIntervalSince1970: 10000)
        controller.recordWebContentTermination(at: t0)
        controller.recordWebContentTermination(at: t0.addingTimeInterval(5))
        #expect(!controller.usesNativeFallback)

        let tLater = t0.addingTimeInterval(35)
        controller.recordWebContentTermination(at: tLater)
        #expect(!controller.usesNativeFallback)
        #expect(controller.webView === web)

        // Three crashes within 30 seconds trip the circuit breaker to native fallback.
        controller.recordWebContentTermination(at: tLater.addingTimeInterval(4))
        #expect(!controller.usesNativeFallback)
        controller.recordWebContentTermination(at: tLater.addingTimeInterval(8))
        #expect(controller.usesNativeFallback)
        #expect(controller.webView == nil)
    }

    @Test
    func hibernation_releases_hidden_webview_keeps_reading_state_and_wakes_on_unhide() async throws {
        let (path, serverFD, cleanup) = try makeSocket(prefix: "ctrl-hib")
        defer { cleanup() }

        let registry = AgentRegistry()
        let token = UUID()
        let bridge = AgentBridge(
            provider: .antigravity,
            path: path,
            conversation: "conv-hib",
            token: token,
            windowID: UUID(),
            registry: registry
        )
        registry.bind(bridge, toSession: "hib-\(UUID().uuidString)")
        defer { bridge.close() }

        let peer = try await acceptPeer(on: serverFD)
        defer { Darwin.close(peer) }
        try writeJSONLine(["type": "snapshot", "conversation": "conv-hib"], to: peer)
        for index in 0 ..< 35 {
            try writeJSONLine([
                "type": "row",
                "row": ["id": "m-\(index)", "kind": "assistant", "text": "Message \(index)"],
            ], to: peer)
        }
        try writeJSONLine([
            "type": "row",
            "row": ["id": "tool-0", "kind": "tool", "name": "Read", "status": "completed", "text": "Tool output"],
        ], to: peer)
        try writeJSONLine(["type": "snapshotEnd", "busy": false, "waiting": false], to: peer)
        try await waitUntil { bridge.isReady && bridge.rows.count == 36 }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 640, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let controller = AgentTranscriptController(
            key: AgentTranscriptHostKey(host: .window(UUID()), paneID: UUID()),
            bridge: bridge
        )
        defer { controller.detach() }

        let container = AgentTranscriptContainer(frame: NSRect(x: 0, y: 0, width: 640, height: 480))
        container.controller = controller
        window.contentView?.addSubview(container)
        controller.update(AgentWebInput(bridge: bridge, appearance: .default))
        container.attach()

        let initialWeb = try #require(controller.webView)
        try await waitForWeb(initialWeb, "String(document.querySelectorAll('[data-row-id]').length)", equals: "30")

        // Expand history and open the tool group so the controller captures non-default state.
        _ = try await webString(initialWeb, "document.querySelector('.history-control button').click(); return 'ok'")
        try await waitForWeb(initialWeb, "String(document.querySelectorAll('[data-row-id]').length)", equals: "36")
        _ = try await webString(initialWeb, "document.querySelector('.tool-summary').click(); return 'ok'")
        try await waitUntil { controller.viewState.expandedToolGroupIds.contains("tool-0") }

        // Visible web view cannot hibernate.
        #expect(controller.isVisible)
        #expect(!controller.hibernateWebView())
        #expect(controller.hasLiveWebView)

        // Hide container, hibernate web view, and confirm token invalidation + state retention.
        let tokenBeforeHibernate = controller.activeSessionToken
        #expect(tokenBeforeHibernate != nil)
        container.isHidden = true
        #expect(!controller.isVisible)
        #expect(controller.hibernateWebView())
        #expect(!controller.hasLiveWebView)
        #expect(controller.activeSessionToken == nil)
        #expect(controller.pagination.anchorStartID == "m-0")
        #expect(controller.viewState.expandedToolGroupIds.contains("tool-0"))

        // Calling attach while still hidden must not recreate the hibernated web view.
        container.attach()
        #expect(!controller.hasLiveWebView)

        // Unhiding recreates the web view and restores expanded pagination + tool state.
        container.isHidden = false
        let wokenWeb = try #require(controller.webView)
        #expect(wokenWeb !== initialWeb)
        try await waitForWeb(wokenWeb, "String(document.querySelectorAll('[data-row-id]').length)", equals: "36")
        #expect(try await webString(wokenWeb, "return String(document.querySelector('.tool-group').open)") == "true")
        #expect(controller.activeSessionToken != nil)
        #expect(controller.activeSessionToken != tokenBeforeHibernate)
    }

    @Test
    func streaming_preserves_dom_selection_scrolls_to_bottom_and_accepts_focus_during_snapshot() async throws {
        let (path, serverFD, cleanup) = try makeSocket(prefix: "ctrl-stream")
        defer { cleanup() }

        let registry = AgentRegistry()
        let token = UUID()
        let bridge = AgentBridge(
            provider: .antigravity,
            path: path,
            conversation: "conv-stream",
            token: token,
            windowID: UUID(),
            registry: registry
        )
        registry.bind(bridge, toSession: "stream-\(UUID().uuidString)")
        defer { bridge.close() }

        let peer = try await acceptPeer(on: serverFD)
        defer { Darwin.close(peer) }
        try writeJSONLine(["type": "snapshot", "conversation": "conv-stream"], to: peer)
        try writeJSONLine([
            "type": "row",
            "row": ["id": "u-1", "kind": "user", "text": "Explain the architecture in detail."],
        ], to: peer)
        try writeJSONLine(["type": "snapshotEnd", "busy": true, "waiting": false], to: peer)
        try await waitUntil { bridge.isReady && bridge.rows.count == 1 }

        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 720, height: 480),
            styleMask: [.titled],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        defer { window.close() }

        let controller = AgentTranscriptController(
            key: AgentTranscriptHostKey(host: .window(UUID()), paneID: UUID()),
            bridge: bridge
        )
        defer { controller.detach() }

        let container = AgentTranscriptContainer(frame: NSRect(x: 0, y: 0, width: 720, height: 480))
        container.controller = controller
        window.contentView?.addSubview(container)

        let coldStartBegin = ContinuousClock.now
        controller.update(AgentWebInput(bridge: bridge, appearance: .default))
        container.attach()
        let web = try #require(controller.webView)
        try await waitForWeb(web, "String(document.querySelectorAll('[data-row-id]').length)", equals: "1")
        let coldStartDuration = coldStartBegin.duration(to: .now)
        #expect(coldStartDuration < .seconds(5))

        // Build a 2,500+ character streaming reply across headings, code fences, table, and CJK prose.
        let initialChunk = """
        # Architecture Overview

        This first paragraph must keep its DOM node identity across streaming updates.

        ```swift
        struct Sample {
            let id: Int
        }
        ```

        | Stage | Description |
        | --- | --- |
        | 1 | Initial streaming block |
        """
        try writeJSONLine([
            "type": "row",
            "row": ["id": "a-1", "kind": "assistant", "text": initialChunk],
        ], to: peer)
        try await waitUntil { bridge.rows.count == 2 }
        controller.update(AgentWebInput(bridge: bridge, appearance: .default))
        try await waitForWeb(web, "String(document.querySelectorAll('.markdown-block').length >= 3)", equals: "true")

        // Pin a reference to the first completed block and select text inside it.
        let selectedBefore = try await webString(
            web,
            """
            const firstBlock = document.querySelector('.markdown-block');
            window.__pinnedBlock = firstBlock;
            const range = document.createRange();
            range.selectNodeContents(firstBlock);
            const sel = window.getSelection();
            sel.removeAllRanges();
            sel.addRange(range);
            return sel.toString().trim();
            """
        )
        #expect(selectedBefore == "Architecture Overview")

        // Stream additional chunks until total text exceeds 2,500 characters.
        var accumulated = initialChunk + "\n\n"
        let streamBegin = ContinuousClock.now
        for chunkIndex in 0 ..< 40 {
            accumulated += "流式增量更新批次 \(chunkIndex)：验证长回复期间上方已完成段落与代码块节点不被重建，且用户选区保持稳定，滚动位置不跳动。".appending("\n\n")
            if chunkIndex == 10 {
                accumulated += "```typescript\nexport function measure(x: number) { return x * 2; }\n```\n\n"
            } else if chunkIndex == 25 {
                accumulated += "```rust\nfn stable_hash(input: &str) -> usize { input.len() }\n```\n\n"
            }
            try writeJSONLine([
                "type": "row",
                "row": ["id": "a-1", "kind": "assistant", "text": accumulated],
            ], to: peer)
            let expectedLength = accumulated.count
            try await waitUntil { bridge.rows.last?.text.count == expectedLength }
            controller.update(AgentWebInput(bridge: bridge, appearance: .default))
        }
        #expect(accumulated.count > 2500)

        try await waitForWeb(
            web,
            "String(document.querySelector('[data-row-id=\"a-1\"]').textContent.includes('批次 39'))",
            equals: "true"
        )
        let streamDuration = streamBegin.duration(to: .now)
        #expect(streamDuration < .seconds(5))

        // Verify sealed DOM node identity and active user text selection survived streaming.
        let domAndSelectionIntact = try await webString(
            web,
            """
            const firstBlock = document.querySelector('.markdown-block');
            const sameNode = window.__pinnedBlock === firstBlock && firstBlock.isConnected;
            const selected = window.getSelection().toString().trim();
            return String(sameNode && selected === 'Architecture Overview');
            """
        )
        #expect(domAndSelectionIntact == "true")

        // Verify scrollToBottom pulls a scrolled-up viewport back to the bottom.
        _ = try await webString(
            web,
            """
            window.getSelection().removeAllRanges();
            const vp = document.querySelector('.transcript-viewport');
            vp.scrollTop = 0;
            vp.dispatchEvent(new Event('scroll'));
            return 'ok';
            """
        )
        try await waitUntil { !controller.viewState.followsBottom }
        controller.scrollToBottom()
        try await waitForWeb(
            web,
            """
            (() => {
              const vp = document.querySelector('.transcript-viewport');
              return String(vp.scrollHeight - vp.scrollTop - vp.clientHeight < 40);
            })()
            """,
            equals: "true"
        )

        // Verify page-level focusPane still succeeds while the bridge is mid-snapshot.
        var focusCount = 0
        controller.onFocus = { focusCount += 1 }
        try writeJSONLine(["type": "snapshot", "conversation": "conv-stream-2"], to: peer)
        try await waitUntil { bridge.isReceivingSnapshot }
        _ = try await webString(
            web,
            "document.querySelector('main').dispatchEvent(new PointerEvent('pointerdown', { bubbles: true })); return 'ok'"
        )
        try await waitUntil { focusCount == 1 }
    }

    private func makeSocket(prefix: String) throws -> (String, Int32, () -> Void) {
        let token = String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(6))
        let directory = "/tmp/macterm-\(prefix)-\(token)"
        try FileManager.default.createDirectory(
            atPath: directory,
            withIntermediateDirectories: false,
            attributes: [.posixPermissions: NSNumber(value: mode_t(0o700))]
        )
        let path = "\(directory)/bridge.sock"
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        try #require(fd >= 0)
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            for (index, byte) in Array(path.utf8).enumerated() {
                raw[index] = byte
            }
            raw[path.utf8.count] = 0
        }
        let result = withUnsafePointer(to: &addr) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size)) }
        }
        try #require(result == 0)
        try #require(listen(fd, 4) == 0)
        return (path, fd, {
            Darwin.close(fd)
            try? FileManager.default.removeItem(atPath: directory)
        })
    }

    private func acceptPeer(on serverFD: Int32) async throws -> Int32 {
        try await Task.detached {
            var descriptor = pollfd(fd: serverFD, events: Int16(POLLIN), revents: 0)
            guard poll(&descriptor, 1, 3000) > 0 else { throw POSIXError(.ETIMEDOUT) }
            let peer = accept(serverFD, nil, nil)
            if peer < 0 { throw POSIXError(.ECONNABORTED) }
            return peer
        }.value
    }

    private func writeJSONLine(_ object: [String: Any], to fd: Int32) throws {
        var data = try JSONSerialization.data(withJSONObject: object)
        data.append(0x0A)
        try data.withUnsafeBytes { raw in
            guard let base = raw.baseAddress else { return }
            var remaining = raw.count
            var offset = 0
            while remaining > 0 {
                let written = Darwin.write(fd, base.advanced(by: offset), remaining)
                if written <= 0 { throw POSIXError(.EPIPE) }
                offset += written
                remaining -= written
            }
        }
    }

    private func waitForWeb(_ web: WKWebView, _ expression: String, equals expected: String) async throws {
        let deadline = ContinuousClock.now + .seconds(10)
        while try await webString(web, "return \(expression)") != expected {
            if ContinuousClock.now >= deadline { throw POSIXError(.ETIMEDOUT) }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func webString(_ web: WKWebView, _ script: String) async throws -> String {
        try await withCheckedThrowingContinuation { continuation in
            web.callAsyncJavaScript(script, arguments: [:], in: nil, in: .page) { result in
                switch result {
                case let .success(value): continuation.resume(returning: value as? String ?? "")
                case let .failure(error): continuation.resume(throwing: error)
                }
            }
        }
    }

    private func waitUntil(timeout: Duration = .seconds(3), condition: @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            if clock.now >= deadline { throw POSIXError(.ETIMEDOUT) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
