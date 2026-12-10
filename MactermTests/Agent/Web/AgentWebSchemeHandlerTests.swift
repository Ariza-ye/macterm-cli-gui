import Darwin
import Foundation
@testable import Macterm
import Testing

@MainActor
struct AgentWebSchemeHandlerTests {
    @Test
    func static_files_reject_traversal_unknown_types_and_symlinks() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = folder.appendingPathComponent("web")
        let assets = root.appendingPathComponent("assets")
        try FileManager.default.createDirectory(at: assets, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        try Data("index".utf8).write(to: root.appendingPathComponent("index.html"))
        try Data("export {}".utf8).write(to: assets.appendingPathComponent("main.js"))
        try Data("png".utf8).write(to: assets.appendingPathComponent("icon.PNG"))
        try Data("woff2".utf8).write(to: assets.appendingPathComponent("KaTeX_Main-Regular.woff2"))
        let outside = folder.appendingPathComponent("secret.js")
        try Data("secret".utf8).write(to: outside)
        try FileManager.default.createSymbolicLink(at: assets.appendingPathComponent("escape.js"), withDestinationURL: outside)
        try Data("secret".utf8).write(to: assets.appendingPathComponent("private.txt"))
        let handler = AgentWebSchemeHandler(resourceRoot: root)
        #expect(handler.resource(for: AgentWebSchemeHandler.indexURL)?.data == Data("index".utf8))
        #expect(try handler.resource(for: #require(URL(string: "macterm-agent://app/assets/main.js")))?.mime == "text/javascript")
        #expect(try handler.resource(for: #require(URL(string: "macterm-agent://app/assets/icon.PNG")))?.mime == "image/png")
        #expect(try handler.resource(for: #require(URL(string: "macterm-agent://app/assets/KaTeX_Main-Regular.woff2")))?
            .mime == "font/woff2")
        for raw in [
            "macterm-agent://app/assets/escape.js", "macterm-agent://app/assets/private.txt",
            "macterm-agent://app/%2e%2e/secret.js", "macterm-agent://app/assets/%2e%2e/%2e%2e/secret.js",
            "macterm-agent://app/assets%2Fescape.js", "macterm-agent://other/index.html",
            "macterm-agent://app:80/index.html", "macterm-agent://app/index.html?path=secret",
            "macterm-agent://attachment/expired/row/image", "https://app/index.html",
        ] {
            #expect(try handler.resource(for: #require(URL(string: raw))) == nil, "\(raw)")
        }
    }

    @Test
    func attachments_enforce_token_generation_and_mime_allowlist() async throws {
        let (path, serverFD, cleanup) = try makeSocket(prefix: "scheme")
        defer { cleanup() }

        let registry = AgentRegistry()
        let token = UUID()
        let bridge = AgentBridge(
            provider: .antigravity,
            path: path,
            conversation: "conv-scheme-1",
            token: token,
            windowID: UUID(),
            registry: registry
        )
        registry.bind(bridge, toSession: "scheme-\(UUID().uuidString)")
        defer { bridge.close() }

        let peer = try await acceptPeer(on: serverFD)
        defer { Darwin.close(peer) }
        try writeJSONLine(["type": "snapshot", "conversation": "conv-scheme-1"], to: peer)
        try writeJSONLine([
            "type": "row",
            "row": [
                "id": "r1",
                "kind": "user",
                "text": "check attachments",
                "attachments": [
                    [
                        "id": "img",
                        "kind": "image",
                        "name": "a.png",
                        "mimeType": "image/png",
                        "data": Data("pngdata".utf8).base64EncodedString(),
                    ],
                    ["id": "txt", "kind": "text", "name": "note.txt", "mimeType": "text/plain", "text": "plain text"],
                    [
                        "id": "svg",
                        "kind": "image",
                        "name": "evil.svg",
                        "mimeType": "image/svg+xml",
                        "data": Data("<svg/>".utf8).base64EncodedString(),
                    ],
                ],
            ],
        ], to: peer)
        try writeJSONLine(["type": "snapshotEnd", "busy": false, "waiting": false], to: peer)

        try await waitUntil { bridge.isReady && bridge.rows.count == 1 }

        let handler = AgentWebSchemeHandler(resourceRoot: nil)
        let sessionToken = handler.authorize(bridge, generation: bridge.sessionGeneration)

        let pngURL = try #require(URL(string: "macterm-agent://attachment/\(sessionToken)/r1/img"))
        let txtURL = try #require(URL(string: "macterm-agent://attachment/\(sessionToken)/r1/txt"))
        let svgURL = try #require(URL(string: "macterm-agent://attachment/\(sessionToken)/r1/svg"))
        let wrongTokenURL = try #require(URL(string: "macterm-agent://attachment/wrong-token/r1/img"))

        #expect(handler.resource(for: pngURL)?.data == Data("pngdata".utf8))
        #expect(handler.resource(for: pngURL)?.mime == "image/png")
        #expect(handler.resource(for: txtURL)?.data == Data("plain text".utf8))
        #expect(handler.resource(for: txtURL)?.mime == "text/plain")
        #expect(handler.resource(for: svgURL) == nil)
        #expect(handler.resource(for: wrongTokenURL) == nil)

        // Starting a new snapshot revokes attachment reads immediately.
        try writeJSONLine(["type": "snapshot", "conversation": "conv-scheme-2"], to: peer)
        try await waitUntil { bridge.isReceivingSnapshot }
        #expect(handler.resource(for: pngURL) == nil)

        try writeJSONLine(["type": "snapshotEnd", "busy": false, "waiting": false], to: peer)
        try await waitUntil { !bridge.isReceivingSnapshot && bridge.conversation == "conv-scheme-2" }
        #expect(handler.resource(for: pngURL) == nil)

        handler.invalidate()
        #expect(handler.sessionToken == nil)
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

    private func waitUntil(timeout: Duration = .seconds(3), condition: @MainActor () -> Bool) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now + timeout
        while !condition() {
            if clock.now >= deadline { throw POSIXError(.ETIMEDOUT) }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
}
