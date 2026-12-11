import AppKit
import SwiftUI

struct AgentTranscriptHostKey: Hashable {
    let host: SurfaceHost
    let paneID: UUID
}

struct AgentWebViewState: Codable, Equatable {
    var followsBottom = true
    var anchorRowId: String?
    var anchorOffsetPx: Double = 0
    var expandedToolGroupIds: [String] = []
}

struct AgentWebStatus: Encodable, Equatable {
    let isPendingSend: Bool
    let isBusy: Bool
    let isWaiting: Bool
    let hasPendingPermission: Bool
}

struct AgentWebInitPayload: Encodable {
    let theme: [String: String]
    let strings: [String: String]
}

struct AgentWebThemePayload: Encodable {
    let theme: [String: String]
}

struct AgentWebSnapshotPayload: Encodable {
    let conversationId: String
    let agentName: String
    let rows: [AgentWebRow]
    let hiddenCount: Int
    let status: AgentWebStatus
    let restoreState: AgentWebViewState
}

struct AgentWebRowUpsertPayload: Encodable {
    let rows: [AgentWebRow]
    let removedRowIds: [String]
    let order: [String]
    let hiddenCount: Int
    let status: AgentWebStatus
}

struct AgentWebStatusPayload: Encodable {
    let status: AgentWebStatus
}

struct AgentWebEmptyPayload: Encodable {}

struct AgentWebEnvelope<Payload: Encodable>: Encodable {
    let type: String
    let instanceId: String
    let sessionGeneration: UInt64
    let seq: UInt64
    let payload: Payload
}

enum AgentWebMessage: Encodable {
    case initialize(AgentWebEnvelope<AgentWebInitPayload>)
    case themeUpdate(AgentWebEnvelope<AgentWebThemePayload>)
    case snapshot(AgentWebEnvelope<AgentWebSnapshotPayload>)
    case rowUpsert(AgentWebEnvelope<AgentWebRowUpsertPayload>)
    case statusUpdate(AgentWebEnvelope<AgentWebStatusPayload>)
    case scrollToBottom(AgentWebEnvelope<AgentWebEmptyPayload>)

    func encode(to encoder: any Encoder) throws {
        switch self {
        case let .initialize(value): try value.encode(to: encoder)
        case let .themeUpdate(value): try value.encode(to: encoder)
        case let .snapshot(value): try value.encode(to: encoder)
        case let .rowUpsert(value): try value.encode(to: encoder)
        case let .statusUpdate(value): try value.encode(to: encoder)
        case let .scrollToBottom(value): try value.encode(to: encoder)
        }
    }
}

struct AgentWebInput {
    let conversation: String
    let generation: UInt64
    let isReady: Bool
    let isReceivingSnapshot: Bool
    let rows: [AgentBridge.Row]
    let revisions: [String: UInt64]
    let agentName: String
    let status: AgentWebStatus
    let theme: [String: String]

    @MainActor
    init(bridge: AgentBridge, appearance: AgentAppearance) {
        conversation = bridge.conversation
        generation = bridge.sessionGeneration
        isReady = bridge.isReady
        isReceivingSnapshot = bridge.isReceivingSnapshot
        rows = bridge.displayRows
        revisions = bridge.rowRevisions
        agentName = bridge.provider.displayName
        status = AgentWebStatus(
            isPendingSend: bridge.pendingSend != nil,
            isBusy: bridge.isBusy,
            isWaiting: bridge.isWaiting,
            hasPendingPermission: !bridge.pendingPermissions.isEmpty
        )
        theme = AgentWebTheme.variables(appearance: appearance)
    }
}

struct AgentWebRow: Encodable, Equatable {
    struct Attachment: Encodable, Equatable {
        let id: String
        let name: String
        let kind: String
        let size: String
        let url: String
    }

    let id: String
    let kind: String
    let text: String
    let name: String?
    let status: String?
    let revision: UInt64
    let attachments: [Attachment]

    init(row: AgentBridge.Row, revision: UInt64, token: String) {
        id = row.id
        kind = row.kind.rawValue
        text = row.text
        name = row.name
        status = row.status?.rawValue
        self.revision = revision
        attachments = row.resolvedAttachments.map { attachment in
            var components = URLComponents()
            components.scheme = AgentWebSchemeHandler.scheme
            components.host = "attachment"
            let allowed = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/?#%"))
            components.percentEncodedPath = "/" + [token, row.id, attachment.id].map {
                $0.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
            }.joined(separator: "/")
            return Attachment(
                id: attachment.id,
                name: attachment.name,
                kind: attachment.kind.rawValue,
                size: attachment.formattedByteCount,
                url: components.url?.absoluteString ?? ""
            )
        }
    }
}

enum AgentTranscriptStrings {
    static var values: [String: String] {
        [
            "emptyTitle": String(localized: "Start a conversation"),
            "emptyDescription": String(localized: "Ask a question or describe a task."),
            "you": String(localized: "You"),
            "copy": String(localized: "Copy"),
            "copyMessage": String(localized: "Copy Message"),
            "loadMore": String(localized: "Load More"),
            "latest": String(localized: "Jump to Latest"),
            "jumpToQuestion": String(localized: "Jump to Question"),
            "showMore": String(localized: "Show More"),
            "showLess": String(localized: "Show Less"),
            "tools": String(localized: "Tool Activity"),
            "working": String(localized: "Agent is working"),
            "sending": String(localized: "Sending…"),
            "waiting": String(localized: "Continue in Terminal"),
            "permission": String(localized: "Permission Required"),
            "running": String(localized: "Running"),
            "completed": String(localized: "Completed"),
            "failed": String(localized: "Failed"),
        ]
    }
}

enum AgentWebTheme {
    @MainActor
    static func variables(appearance: AgentAppearance) -> [String: String] {
        let palette = appearance.palette
        let colorAppearance = palette.nsAppearance
        let surfaceValue = palette.usesTerminalFallbackSurfaceCSS
            ? "color-mix(in srgb, var(--fg) 4%, var(--bg))"
            : css(palette.nsSurface, appearance: colorAppearance)
        let hoverValue = palette.usesTerminalFallbackSurfaceCSS
            ? "color-mix(in srgb, var(--fg) 7%, var(--bg))"
            : css(palette.nsHover, appearance: colorAppearance)
        return [
            "--bg": css(palette.nsBg, appearance: colorAppearance),
            "--fg": css(palette.nsFg, appearance: colorAppearance),
            "--muted": css(palette.nsFgMuted, appearance: colorAppearance),
            "--border": css(palette.nsBorder, appearance: colorAppearance),
            "--surface": surfaceValue,
            "--hover": hoverValue,
            "--accent": css(palette.nsAccent, appearance: colorAppearance),
            "--accent-soft": css(palette.nsAccentSoft, appearance: colorAppearance),
            "--success": css(palette.nsSuccess, appearance: colorAppearance),
            "--warning": css(palette.nsWarning, appearance: colorAppearance),
            "--failure": css(palette.nsFailure, appearance: colorAppearance),
            "--syntax-keyword": css(palette.nsSyntaxKeyword, appearance: colorAppearance),
            "--syntax-string": css(palette.nsSyntaxString, appearance: colorAppearance),
            "--syntax-number": css(palette.nsSyntaxNumber, appearance: colorAppearance),
            "--syntax-function": css(palette.nsSyntaxFunction, appearance: colorAppearance),
            "--syntax-type": css(palette.nsSyntaxType, appearance: colorAppearance),
            "--syntax-comment": css(palette.nsSyntaxComment, appearance: colorAppearance),
            "--syntax-deletion": css(palette.nsSyntaxDeletion, appearance: colorAppearance),
            "--body-font": bodyFontFamily(appearance: appearance),
            "--code-font": codeFontFamily(appearance: appearance),
            "--font-size": "\(appearance.fontSize)px",
            "--line-spacing": "\(appearance.lineSpacing)px",
            "--content-width": appearance.contentWidth.maxWidth.map { "\($0)px" } ?? "100%",
            "color-scheme": palette.colorScheme == .dark ? "dark" : "light",
        ]
    }

    private static let defaultBodyFallback = #"-apple-system, BlinkMacSystemFont, "PingFang SC", "Hiragino Sans GB", sans-serif"#
    private static let defaultCodeFallback = #"ui-monospace, "SF Mono", Menlo, monospace"#

    private static func bodyFontFamily(appearance: AgentAppearance) -> String {
        let configured = appearance.fontFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !configured.isEmpty else { return defaultBodyFallback }
        return fontFamily(appearance.bodyNSFont().familyName ?? configured, fallback: defaultBodyFallback)
    }

    private static func codeFontFamily(appearance: AgentAppearance) -> String {
        let configured = appearance.codeFontFamily.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !configured.isEmpty else { return defaultCodeFallback }
        return fontFamily(appearance.codeNSFont().familyName ?? configured, fallback: defaultCodeFallback)
    }

    private static func fontFamily(_ name: String?, fallback: String = defaultBodyFallback) -> String {
        let trimmed = (name ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix(".") else { return fallback }
        let value = trimmed.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "\\\"")
        return "\"\(value)\", \(fallback)"
    }

    static func css(_ color: NSColor, appearance: NSAppearance? = nil) -> String {
        let resolve = {
            color.usingColorSpace(.sRGB) ?? color.usingColorSpace(.deviceRGB)
        }
        let resolved: NSColor?
        if let appearance {
            var value: NSColor?
            appearance.performAsCurrentDrawingAppearance {
                value = resolve()
            }
            resolved = value
        } else {
            resolved = resolve()
        }
        guard let rgb = resolved else { return "rgba(128, 128, 128, 1)" }
        let red = Int((rgb.redComponent * 255).rounded())
        let green = Int((rgb.greenComponent * 255).rounded())
        let blue = Int((rgb.blueComponent * 255).rounded())
        return "rgba(\(red), \(green), \(blue), \(rgb.alphaComponent))"
    }
}
