import Foundation
import WebKit

/// Serves bundle files and attachments authorized for one transcript host.
@MainActor
final class AgentWebSchemeHandler: NSObject, WKURLSchemeHandler {
    nonisolated static let scheme = "macterm-agent"
    nonisolated static let indexURL = URL(string: "macterm-agent://app/index.html")!

    private let resourceRoot: URL?
    private weak var bridge: AgentBridge?
    private var generation: UInt64 = 0
    private var conversation = ""
    private(set) var sessionToken: String?

    init(resourceRoot: URL? = Bundle.main.url(forResource: "agent-web", withExtension: nil)) {
        self.resourceRoot = resourceRoot?.resolvingSymlinksInPath()
    }

    func authorize(_ bridge: AgentBridge, generation: UInt64) -> String {
        self.bridge = bridge
        self.generation = generation
        conversation = bridge.conversation
        let token = UUID().uuidString
        sessionToken = token
        return token
    }

    func invalidate() {
        sessionToken = nil
        bridge = nil
    }

    func resource(for url: URL) -> (data: Data, mime: String)? {
        guard url.scheme == Self.scheme, url.user == nil, url.password == nil,
              url.port == nil, url.query == nil,
              let encoded = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath
        else { return nil }
        let encodedParts = encoded.split(separator: "/")
        let parts = encodedParts.compactMap { String($0).removingPercentEncoding }
        guard parts.count == encodedParts.count else { return nil }
        if url.host == "attachment" {
            return attachment(parts)
        }
        guard !parts.isEmpty, !parts.contains(where: { $0 == ".." || $0 == "." || $0.contains("/") || $0.contains("\\") }) else {
            return nil
        }
        guard url.host == "app", let resourceRoot,
              parts == ["index.html"] || parts.first == "assets"
        else { return nil }
        let file = resourceRoot.appendingPathComponent(parts.joined(separator: "/"))
            .standardizedFileURL.resolvingSymlinksInPath()
        guard file.path.hasPrefix(resourceRoot.path + "/") else { return nil }
        let types = [
            "html": "text/html", "js": "text/javascript", "css": "text/css",
            "png": "image/png", "svg": "image/svg+xml", "woff2": "font/woff2",
        ]
        guard let mime = types[file.pathExtension.lowercased()], let data = try? Data(contentsOf: file) else { return nil }
        return (data, mime)
    }

    private func attachment(_ parts: [String]) -> (data: Data, mime: String)? {
        guard parts.count == 3, let sessionToken, parts[0] == sessionToken,
              let bridge, bridge.isReady, !bridge.isReceivingSnapshot,
              bridge.sessionGeneration == generation, bridge.conversation == conversation,
              let row = bridge.displayRows.first(where: { $0.id == parts[1] }),
              let attachment = row.resolvedAttachments.first(where: { $0.id == parts[2] })
        else { return nil }
        if attachment.isText, let text = attachment.text {
            return (Data(text.utf8), "text/plain")
        }
        guard ["image/png", "image/jpeg", "image/gif", "image/webp"].contains(attachment.mimeType),
              let data = attachment.decodedImageData
        else { return nil }
        return (data, attachment.mimeType)
    }

    func webView(_ webView: WKWebView, start urlSchemeTask: any WKURLSchemeTask) {
        guard let url = urlSchemeTask.request.url else {
            urlSchemeTask.didFailWithError(URLError(.badURL))
            return
        }
        guard let resource = resource(for: url) else {
            let headers = [
                "Cache-Control": "no-store",
                "X-Content-Type-Options": "nosniff",
            ]
            guard let response = HTTPURLResponse(url: url, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: headers) else {
                urlSchemeTask.didFailWithError(URLError(.badServerResponse))
                return
            }
            urlSchemeTask.didReceive(response)
            urlSchemeTask.didFinish()
            return
        }
        let isText = resource.mime.hasPrefix("text/") || resource.mime == "image/svg+xml"
        let contentType = isText ? "\(resource.mime); charset=utf-8" : resource.mime
        let headers = [
            "Content-Type": contentType,
            "Content-Length": "\(resource.data.count)",
            "Cache-Control": "no-store",
            "X-Content-Type-Options": "nosniff",
        ]
        guard let response = HTTPURLResponse(url: url, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: headers) else {
            urlSchemeTask.didFailWithError(URLError(.badServerResponse))
            return
        }
        urlSchemeTask.didReceive(response)
        urlSchemeTask.didReceive(resource.data)
        urlSchemeTask.didFinish()
    }

    func webView(_ webView: WKWebView, stop urlSchemeTask: any WKURLSchemeTask) {}
}
