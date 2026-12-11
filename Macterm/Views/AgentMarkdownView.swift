import AppKit
import SwiftStreamingMarkdown
import SwiftUI

struct AgentMarkdownView: View {
    let source: String
    var appearance: AgentAppearance = .default
    var isStreaming = false

    @State private var document = RenderableDocument.empty
    @State private var updates: AsyncStream<String>.Continuation?

    /// 显示最新的 Markdown 内容，并沿用 Agent 的外观和链接规则。
    var body: some View {
        let config = renderConfig
        DocumentView(renderableDocument: document, config: config.withShouldAnimateText(value: isStreaming))
            .frame(maxWidth: .infinity, alignment: .leading)
            .textSelection(.enabled)
            .environment(\.openURL, OpenURLAction { url in
                guard let target = AgentTranscriptController.safeOpenTarget(for: url) else { return .discarded }
                if target != url {
                    NSWorkspace.shared.open(target)
                    return .handled
                }
                return .systemAction
            })
            .task(id: config) {
                await renderSnapshots(config: config)
            }
            .onChange(of: source) { _, snapshot in
                updates?.yield(snapshot)
            }
    }

    /// 按顺序解析消息快照，只保留最新的待处理更新。
    private func renderSnapshots(config: MarkdownRenderConfig) async {
        let (snapshots, continuation) = AsyncStream<String>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { continuation.finish() }
        updates = continuation
        continuation.yield(source)

        let parser = MarkdownParserImpl()
        for await snapshot in snapshots {
            let rendered = await parser.parse(text: snapshot, config: config)
            guard !Task.isCancelled else { return }
            document = rendered
        }
    }

    /// 将 Agent 的主题色和字体设置传给 Markdown 渲染器。
    private var renderConfig: MarkdownRenderConfig {
        let palette = appearance.palette
        let bodyFonts = textFonts()
        let headingFonts = textFonts(size: appearance.headingSize, weight: .semibold)
        let subheadingFonts = textFonts(size: appearance.subheadingSize, weight: .semibold)
        let codeFont = appearance.codeNSFont()
        let codeBlockTheme: CodeBlockConfig.Theme = if appearance.theme == .terminal {
            .xcode
        } else {
            .custom(lightCSS: palette.highlightCSS, darkCSS: palette.highlightCSS)
        }
        return MarkdownRenderConfig(
            blockQuoteStyle: .init(textFonts: bodyFonts, textColor: palette.fgMuted),
            headingStyle: .init(
                h1Font: headingFonts,
                h2Font: headingFonts,
                h3Font: subheadingFonts,
                h4Font: subheadingFonts,
                h5Font: subheadingFonts,
                h6Font: subheadingFonts,
                textColor: palette.fg
            ),
            orderedListStyle: .init(textFonts: bodyFonts, textColor: palette.fgMuted),
            paragraphStyle: .init(textFonts: bodyFonts, textColor: palette.fg),
            tableStyle: .init(
                textFonts: bodyFonts,
                headerTextColor: palette.fg,
                regularTextColor: palette.fg,
                headerBackgroundColor: palette.surface,
                borderColor: palette.border,
                actionButtonColor: palette.accent
            ),
            inlineStyle: .init(
                boldTextColor: palette.fg,
                linkTextFont: bodyFonts.normal,
                linkTextColor: palette.accent,
                codeTextFont: appearance.codeNSFont(size: appearance.bodySize),
                codeTextColor: palette.fg,
                codeBackgroundColor: palette.surface,
                codeUnderlineColor: palette.border
            ),
            codeBlockConfig: .init(
                theme: codeBlockTheme,
                backgroundColor: palette.surface,
                foregroundColor: palette.fgMuted,
                codeTextFonts: .init(
                    normal: codeFont,
                    italic: nil,
                    bold: nil,
                    boldItalic: nil,
                    preferredLetterSpacing: nil,
                    preferredLineHeight: lineHeight(for: codeFont, spacing: max(1, appearance.lineSpacingPoints * 0.75))
                ),
                chromeTextFonts: textFonts(size: appearance.captionSize)
            ),
            blockSpacing: 10,
            textSelectionConfig: .init(isEnabled: false),
            thematicBreakColor: palette.border,
            imageConfig: .disabled
        )
    }

    /// 生成正文所需的字体变体，并应用设置中的行距。
    private func textFonts(size: CGFloat? = nil, weight: NSFont.Weight = .regular) -> TextFonts {
        let normal = appearance.bodyNSFont(size: size, weight: weight)
        return TextFonts(
            normal: normal,
            italic: appearance.bodyNSFont(size: size, weight: weight, italic: true),
            bold: appearance.bodyNSFont(size: size, weight: .bold),
            boldItalic: appearance.bodyNSFont(size: size, weight: .bold, italic: true),
            preferredLetterSpacing: nil,
            preferredLineHeight: lineHeight(for: normal, spacing: appearance.lineSpacingPoints)
        )
    }

    /// 根据字体的度量和额外行距计算行高。
    private func lineHeight(for font: NSFont, spacing: CGFloat) -> CGFloat {
        ceil(font.ascender - font.descender + font.leading) + spacing
    }
}

/// 将 Agent 消息文本拷贝到系统剪贴板。
@MainActor
func copyAgentText(_ text: String) {
    let pasteboard = NSPasteboard.general
    pasteboard.clearContents()
    pasteboard.setString(text, forType: .string)
}
