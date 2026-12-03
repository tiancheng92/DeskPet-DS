import AppKit
import Testing
@testable import DeskPetCore

@Suite("Markdown renderer")
@MainActor
struct MarkdownRendererTests {
    private let base = NSFont.systemFont(ofSize: 13)

    private func paragraphStyle(_ string: NSAttributedString, containing needle: String) -> NSParagraphStyle? {
        let range = (string.string as NSString).range(of: needle)
        guard range.location != NSNotFound else { return nil }
        return string.attribute(.paragraphStyle, at: range.location, effectiveRange: nil) as? NSParagraphStyle
    }

    private func font(_ string: NSAttributedString, at needle: String) -> NSFont? {
        let range = (string.string as NSString).range(of: needle)
        guard range.location != NSNotFound else { return nil }
        return string.attribute(.font, at: range.location, effectiveRange: nil) as? NSFont
    }

    @Test func splitsProseAndFencedCode() {
        let text = "\n介绍一下：\n\n```swift\nlet whale = \"蓝色大肥鱼\"\r\nprint(whale)\n```\n\n然后运行。\n"
        let segments = MarkdownRenderer.segments(of: text)
        #expect(segments == [
            .markdown("介绍一下："),
            .code(language: "swift", code: "let whale = \"蓝色大肥鱼\"\nprint(whale)"),
            .markdown("然后运行。")
        ])
        // The copy bars still see the same blocks.
        #expect(MarkdownRenderer.extractCodeBlocks(from: text).map(\.language) == ["swift"])
    }

    @Test func unterminatedFenceStreamsAsCode() {
        #expect(MarkdownRenderer.segments(of: "先看：\n```bash\necho ok") == [.markdown("先看："), .code(language: "bash", code: "echo ok")])
        // A fence that was just opened has no code yet and is not shown.
        #expect(MarkdownRenderer.segments(of: "先看：\n```") == [.markdown("先看：")])
        #expect(MarkdownRenderer.segments(of: "```\nonly code\n```") == [.code(language: "", code: "only code")])
    }

    @Test func headingsAreBoldAndLarger() throws {
        let rendered = MarkdownRenderer.renderProse("# 一级标题\n## Second level\n### 三级\n#没有空格", baseFont: base)
        #expect(rendered.string == "一级标题\nSecond level\n三级\n#没有空格")
        let h1 = try #require(font(rendered, at: "一级标题"))
        let h2 = try #require(font(rendered, at: "Second"))
        let h3 = try #require(font(rendered, at: "三级"))
        #expect(h1.pointSize > h2.pointSize && h2.pointSize > h3.pointSize && h3.pointSize > base.pointSize)
        #expect([h1, h2, h3].allSatisfy { $0.fontDescriptor.symbolicTraits.contains(.bold) })
        let plain = try #require(font(rendered, at: "#没有空格"))
        #expect(plain.pointSize == base.pointSize && !plain.fontDescriptor.symbolicTraits.contains(.bold))
    }

    @Test func listsUseHangingIndents() throws {
        let rendered = MarkdownRenderer.renderProse("- 苹果 apple\n  - nested item\n1. 第一步\n12) second\n- [ ] 待办\n- [x] done\n**不是列表**", baseFont: base)
        let lines = rendered.string.components(separatedBy: "\n")
        #expect(lines[0] == "•\t苹果 apple")
        #expect(lines[1] == "◦\tnested item")
        #expect(lines[2] == "1.\t第一步")
        #expect(lines[3] == "12.\tsecond")
        #expect(lines[4] == "☐\t待办")
        #expect(lines[5] == "☑\tdone")
        #expect(lines[6] == "不是列表")
        let top = try #require(paragraphStyle(rendered, containing: "苹果"))
        let nested = try #require(paragraphStyle(rendered, containing: "nested"))
        #expect(top.headIndent > top.firstLineHeadIndent)
        #expect(top.tabStops.first?.location == top.headIndent)
        #expect(nested.firstLineHeadIndent > top.firstLineHeadIndent && nested.headIndent > top.headIndent)
        #expect(top.lineBreakMode == .byWordWrapping)
        #expect(MarkdownRenderer.listItem("*斜体*") == nil && MarkdownRenderer.listItem("2024年") == nil)
    }

    @Test func blockQuotesIndentWrappedLines() throws {
        let rendered = MarkdownRenderer.renderProse("> 引用 quote", baseFont: base)
        #expect(rendered.string == "▎ 引用 quote")
        let style = try #require(paragraphStyle(rendered, containing: "引用"))
        #expect(style.headIndent > 0)
        let color = rendered.attribute(.foregroundColor, at: (rendered.string as NSString).range(of: "引用").location, effectiveRange: nil) as? NSColor
        #expect(color == .secondaryLabelColor)
    }

    @Test func inlineStylesAndLinks() throws {
        let rendered = MarkdownRenderer.renderProse("**粗体** and *italic* `code` [文档](https://example.com/docs) 见 https://bilibili.com/video/BV1xx411c7mD 吧", baseFont: base)
        #expect(rendered.string == "粗体 and italic code 文档 见 https://bilibili.com/video/BV1xx411c7mD 吧")
        #expect(try #require(font(rendered, at: "粗体")).fontDescriptor.symbolicTraits.contains(.bold))
        #expect(try #require(font(rendered, at: "italic")).fontDescriptor.symbolicTraits.contains(.italic))
        #expect(try #require(font(rendered, at: "code")).fontDescriptor.symbolicTraits.contains(.monoSpace))
        let ns = rendered.string as NSString
        #expect(rendered.attribute(.link, at: ns.range(of: "文档").location, effectiveRange: nil) as? URL == URL(string: "https://example.com/docs"))
        let bare = rendered.attribute(.link, at: ns.range(of: "bilibili").location, effectiveRange: nil) as? URL
        #expect(bare?.host == "bilibili.com")
        #expect(rendered.attribute(.link, at: ns.range(of: "吧").location, effectiveRange: nil) == nil)
    }

    @Test func mixedChineseAndEnglishSurviveIntact() {
        let text = "今天学习 SwiftUI 和 AppKit，顺便看了 B站 video。\n\n第二段：hello 世界"
        let rendered = MarkdownRenderer.render(text, baseFont: base)
        #expect(rendered.string == "今天学习 SwiftUI 和 AppKit，顺便看了 B站 video。\n\n第二段：hello 世界")
        // Repeated renders (streaming) hit the inline cache and stay identical.
        #expect(MarkdownRenderer.render(text, baseFont: base).isEqual(to: rendered))
    }

    @Test func fullRenderKeepsCodeAsMonospacedParagraphs() throws {
        let rendered = MarkdownRenderer.render("运行：\n```sh\nmake unit-test\n```", baseFont: base)
        #expect(rendered.string == "运行：\nmake unit-test")
        #expect(try #require(font(rendered, at: "make")).fontDescriptor.symbolicTraits.contains(.monoSpace))
        #expect(rendered.attribute(.backgroundColor, at: (rendered.string as NSString).range(of: "make").location, effectiveRange: nil) == nil)
    }

    @Test func chatLabelSplitsCodeIntoBlocks() {
        let label = ChatMessageLabel.make()
        label.show("前言 intro\n```swift\nlet a = 1\n```\n后记 outro", isUser: false, font: base)
        #expect(label.stringValue == "前言 intro")
        #expect(label.lineBreakMode == .byWordWrapping)
        let code = label.blocks.subviews.compactMap { $0 as? ChatCodeBlockView }
        let prose = label.blocks.subviews.compactMap { $0 as? ChatProseField }
        #expect(code.map(\.code) == ["let a = 1"] && prose.map(\.stringValue) == ["后记 outro"])
        // Streaming more text reuses the existing views.
        label.show("前言 intro\n```swift\nlet a = 1\n```\n后记 outro，更多", isUser: false, font: base)
        #expect(label.blocks.subviews.compactMap { $0 as? ChatCodeBlockView }.first === code.first)
        #expect(label.blocks.subviews.compactMap { $0 as? ChatProseField }.first?.stringValue == "后记 outro，更多")
        // A reply that starts with code leaves the label empty (and collapsed).
        label.show("```\nx\n```", isUser: false, font: base)
        #expect(label.stringValue.isEmpty && label.intrinsicContentSize.height == 0 && label.blocks.subviews.count == 1)
        // User text is plain.
        label.show("**不渲染**", isUser: true, font: base)
        #expect(label.stringValue == "**不渲染**" && label.blocks.isEmpty)
    }

    @Test func paletteHasIncreaseContrastVariants() {
        let ink: ChatPalette.Variants = (0x30578B, 0xA8CCFA, (0x1B3B66, 0xD3E6FF))
        #expect(ChatPalette.rgb(ink, for: .aqua) == 0x30578B)
        #expect(ChatPalette.rgb(ink, for: .darkAqua) == 0xA8CCFA)
        #expect(ChatPalette.rgb(ink, for: .accessibilityHighContrastAqua) == 0x1B3B66)
        #expect(ChatPalette.rgb(ink, for: .accessibilityHighContrastDarkAqua) == 0xD3E6FF)
        let paper: ChatPalette.Variants = (0xF0F6F9, 0x192533, nil)
        #expect(ChatPalette.rgb(paper, for: .accessibilityHighContrastDarkAqua) == 0x192533)
        #expect(ChatPalette.rgb(paper, for: nil) == 0xF0F6F9)
    }
}
