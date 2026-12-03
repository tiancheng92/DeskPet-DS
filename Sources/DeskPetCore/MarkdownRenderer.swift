import AppKit
import UniformTypeIdentifiers

/// Lightweight Markdown for chat replies: headings, lists, block quotes, fenced code, inline styles and links.
///
/// A reply is first split into `Segment`s (prose vs. fenced code) so the chat can draw each code block as its
/// own rounded view; prose is then rendered line by line. Parsed inline lines are memoised, so re-rendering a
/// streaming reply only parses the line that is still growing.
enum MarkdownRenderer {
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

    enum Segment: Equatable {
        case markdown(String)
        case code(language: String, code: String)
    }

    static func extractCodeBlocks(from text: String) -> [(language: String, code: String)] {
        let lines = text.components(separatedBy: "\n")
        var blocks: [(String, String)] = []
        var inBlock = false
        var lang = ""
        var buf: [String] = []
        for raw in lines {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inBlock {
                    let code = buf.joined(separator: "\n")
                    if !code.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        blocks.append((lang, code))
                    }
                    buf.removeAll(keepingCapacity: true)
                    lang = ""
                    inBlock = false
                } else {
                    lang = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespacesAndNewlines)
                    inBlock = true
                }
            } else if inBlock {
                buf.append(raw)
            }
        }
        return blocks
    }

    /// Splits a reply into prose and fenced code blocks, in reading order. An unterminated fence (a reply that
    /// is still streaming) runs to the end of the text. Blank lines around prose and empty code blocks are dropped.
    static func segments(of text: String) -> [Segment] {
        var result: [Segment] = []
        var prose: [String] = []
        var code: [String] = []
        var language = ""
        var inBlock = false

        func flushProse() {
            let blank: (String) -> Bool = { $0.trimmingCharacters(in: .whitespaces).isEmpty }
            if let first = prose.firstIndex(where: { !blank($0) }), let last = prose.lastIndex(where: { !blank($0) }) {
                result.append(.markdown(prose[first...last].joined(separator: "\n")))
            }
            prose.removeAll(keepingCapacity: true)
        }
        func flushCode() {
            let body = code.joined(separator: "\n")
            if !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                result.append(.code(language: language, code: body))
            }
            code.removeAll(keepingCapacity: true)
        }

        for var line in text.components(separatedBy: "\n") {
            if line.hasSuffix("\r") { line.removeLast() }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") {
                if inBlock {
                    flushCode()
                    inBlock = false
                } else {
                    flushProse()
                    language = String(trimmed.dropFirst(3)).trimmingCharacters(in: .whitespaces)
                    inBlock = true
                }
            } else if inBlock {
                code.append(line)
            } else {
                prose.append(line)
            }
        }
        if inBlock { flushCode() }
        flushProse()
        return result
    }

    /// The whole reply as one attributed string (code blocks become indented monospaced paragraphs).
    /// The chat itself renders `segments(of:)` so code blocks can get a real rounded background.
    @MainActor
    static func render(_ text: String, baseFont: NSFont) -> NSAttributedString {
        let output = NSMutableAttributedString()
        for segment in segments(of: text) {
            if output.length > 0 {
                output.append(NSAttributedString(string: "\n", attributes: [.font: baseFont, .foregroundColor: NSColor.labelColor]))
            }
            switch segment {
            case .markdown(let markdown):
                output.append(renderProse(markdown, baseFont: baseFont))
            case .code(_, let code):
                let block = NSMutableAttributedString(attributedString: renderCode(code, baseFont: baseFont))
                let style = NSMutableParagraphStyle()
                style.firstLineHeadIndent = DeskPetTheme.Spacing.md
                style.headIndent = DeskPetTheme.Spacing.md
                style.lineBreakMode = .byCharWrapping
                block.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: block.length))
                output.append(block)
            }
        }
        return output
    }

    @MainActor
    static func codeFont(for baseFont: NSFont) -> NSFont {
        NSFont.monospacedSystemFont(ofSize: max(11, baseFont.pointSize - 1), weight: .regular)
    }

    /// Code inside a fenced block: monospaced, no Markdown interpretation.
    @MainActor
    static func renderCode(_ code: String, baseFont: NSFont) -> NSAttributedString {
        NSAttributedString(string: code, attributes: [.font: codeFont(for: baseFont), .foregroundColor: NSColor.labelColor])
    }

    /// Prose (no code fences): headings, bullet / numbered / task lists with hanging indents, block quotes,
    /// horizontal rules and inline Markdown.
    @MainActor
    static func renderProse(_ markdown: String, baseFont: NSFont) -> NSAttributedString {
        let output = NSMutableAttributedString()
        let lines = markdown.components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let paragraph = NSMutableAttributedString(attributedString: renderLine(line, baseFont: baseFont))
            if index < lines.count - 1 {
                // The terminator carries the paragraph's own attributes (paragraph style, font for line height).
                var attributes: [NSAttributedString.Key: Any] = [.font: baseFont, .foregroundColor: NSColor.labelColor]
                if paragraph.length > 0 {
                    let last = paragraph.attributes(at: paragraph.length - 1, effectiveRange: nil)
                    attributes[.paragraphStyle] = last[.paragraphStyle]
                    attributes[.font] = last[.font] ?? baseFont
                } else {
                    // Blank lines become a half-height gap instead of a full empty line.
                    attributes[.font] = baseFont.withSize(max(4, baseFont.pointSize * 0.5))
                }
                paragraph.append(NSAttributedString(string: "\n", attributes: attributes))
            }
            output.append(paragraph)
        }
        return output
    }

    // MARK: - Block-level lines

    @MainActor
    private static func renderLine(_ line: String, baseFont: NSFont) -> NSAttributedString {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.isEmpty { return NSAttributedString() }
        if let heading = heading(trimmed) {
            return renderHeading(heading.text, level: heading.level, baseFont: baseFont)
        }
        if isRule(trimmed) {
            return NSAttributedString(string: String(repeating: "─", count: 14), attributes: [
                .font: baseFont, .foregroundColor: NSColor.tertiaryLabelColor
            ])
        }
        if trimmed.hasPrefix(">") {
            return renderQuote(trimmed, baseFont: baseFont)
        }
        if let item = listItem(line) {
            return renderListItem(item, baseFont: baseFont)
        }
        return renderInline(line, baseFont: baseFont)
    }

    private static func heading(_ trimmed: String) -> (level: Int, text: String)? {
        let hashes = trimmed.prefix { $0 == "#" }.count
        guard (1...6).contains(hashes) else { return nil }
        let rest = trimmed.dropFirst(hashes)
        guard let first = rest.first, first == " " || first == "\t" else { return nil }
        var text = rest.trimmingCharacters(in: .whitespaces)
        // Optional closing hashes: "## Title ##".
        while text.hasSuffix("#") { text.removeLast() }
        text = text.trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : (hashes, text)
    }

    private static func isRule(_ trimmed: String) -> Bool {
        let compact = trimmed.filter { $0 != " " }
        guard compact.count >= 3, let mark = compact.first, "-*_".contains(mark) else { return false }
        return compact.allSatisfy { $0 == mark }
    }

    @MainActor
    private static func renderHeading(_ text: String, level: Int, baseFont: NSFont) -> NSAttributedString {
        let growth: CGFloat = level == 1 ? 5 : level == 2 ? 3 : level == 3 ? 1.5 : 0
        let font = NSFontManager.shared.convert(baseFont.withSize(baseFont.pointSize + growth), toHaveTrait: .boldFontMask)
        let heading = NSMutableAttributedString(attributedString: renderInline(text, baseFont: font))
        let style = NSMutableParagraphStyle()
        style.paragraphSpacingBefore = level <= 2 ? 4 : 2
        style.paragraphSpacing = 2
        heading.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: heading.length))
        return heading
    }

    @MainActor
    private static func renderQuote(_ trimmed: String, baseFont: NSFont) -> NSAttributedString {
        var body = Substring(trimmed)
        var depth = 0
        while body.hasPrefix(">") {
            depth += 1
            body = body.dropFirst()
            if body.hasPrefix(" ") { body = body.dropFirst() }
        }
        let barAttributes: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: baseFont.pointSize, weight: .bold),
            .foregroundColor: ChatPalette.ink
        ]
        let bar = String(repeating: "▎", count: depth) + " "
        let quote = NSMutableAttributedString(string: bar, attributes: barAttributes)
        let inner = NSMutableAttributedString(attributedString: renderInline(String(body), baseFont: baseFont))
        inner.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: inner.length))
        quote.append(inner)
        let style = NSMutableParagraphStyle()
        style.headIndent = ceil((bar as NSString).size(withAttributes: barAttributes).width)
        quote.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: quote.length))
        return quote
    }

    struct ListItem: Equatable {
        let level: Int
        let marker: String
        let text: String
    }

    /// Recognises `- item`, `* item`, `+ item`, `1. item`, `1) item` and task items `- [ ] todo` / `- [x] done`.
    static func listItem(_ line: String) -> ListItem? {
        var indent = 0
        for ch in line {
            if ch == " " { indent += 1 } else if ch == "\t" { indent += 4 } else { break }
        }
        let body = line.drop { $0 == " " || $0 == "\t" }
        let level = min(3, indent / 2)
        var marker: String
        var rest: Substring
        if let first = body.first, "-*+".contains(first), body.dropFirst().first == " " {
            marker = ["•", "◦", "▪︎", "▪︎"][level]
            rest = body.dropFirst(2)
        } else {
            let digits = body.prefix { $0.isASCII && $0.isNumber }
            let afterDigits = body.dropFirst(digits.count)
            guard (1...9).contains(digits.count), let punct = afterDigits.first, punct == "." || punct == ")",
                  afterDigits.dropFirst().first == " " else { return nil }
            marker = digits + "."
            rest = afterDigits.dropFirst(2)
        }
        rest = rest.drop { $0 == " " }
        if marker.count == 1 || marker.hasPrefix("▪") {
            if rest.hasPrefix("[ ] ") { marker = "☐"; rest = rest.dropFirst(4) }
            else if rest.lowercased().hasPrefix("[x] ") { marker = "☑"; rest = rest.dropFirst(4) }
        }
        return ListItem(level: level, marker: marker, text: String(rest))
    }

    @MainActor
    private static func renderListItem(_ item: ListItem, baseFont: NSFont) -> NSAttributedString {
        let attributes: [NSAttributedString.Key: Any] = [.font: baseFont, .foregroundColor: NSColor.secondaryLabelColor]
        let unit = ceil(baseFont.pointSize * 1.25)
        let markerWidth = ceil((item.marker as NSString).size(withAttributes: attributes).width)
        let start = CGFloat(item.level) * unit
        let textStart = start + max(unit, markerWidth + 6)
        let style = NSMutableParagraphStyle()
        style.firstLineHeadIndent = start
        style.headIndent = textStart
        style.tabStops = [NSTextTab(textAlignment: .left, location: textStart)]
        style.defaultTabInterval = unit
        style.paragraphSpacing = 2
        style.lineBreakMode = .byWordWrapping
        let line = NSMutableAttributedString(string: item.marker + "\t", attributes: attributes)
        line.append(renderInline(item.text, baseFont: baseFont))
        line.addAttribute(.paragraphStyle, value: style, range: NSRange(location: 0, length: line.length))
        return line
    }

    // MARK: - Inline

    @MainActor private static var inlineCache: [String: NSAttributedString] = [:]

    @MainActor
    private static func renderInline(_ line: String, baseFont: NSFont) -> NSAttributedString {
        let key = "\(baseFont.fontName)\u{1}\(baseFont.pointSize)\u{1}\(line)"
        if let cached = inlineCache[key] { return cached }
        let rendered = parseInline(line, baseFont: baseFont)
        if inlineCache.count >= 1500 { inlineCache.removeAll(keepingCapacity: true) }
        inlineCache[key] = rendered
        return rendered
    }

    @MainActor
    private static func parseInline(_ line: String, baseFont: NSFont) -> NSAttributedString {
        let monoFont = codeFont(for: baseFont)
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let styled = NSMutableAttributedString()
        if let parsed = try? AttributedString(markdown: line, options: options) {
            for run in parsed.runs {
                let intent = run.inlinePresentationIntent ?? []
                var attributes: [NSAttributedString.Key: Any] = [.foregroundColor: NSColor.labelColor]
                var font = baseFont
                if intent.contains(.code) {
                    font = monoFont
                    attributes[.backgroundColor] = ChatPalette.codePaper
                } else {
                    if intent.contains(.stronglyEmphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .boldFontMask) }
                    if intent.contains(.emphasized) { font = NSFontManager.shared.convert(font, toHaveTrait: .italicFontMask) }
                }
                if intent.contains(.strikethrough) { attributes[.strikethroughStyle] = NSUnderlineStyle.single.rawValue }
                if let link = run.link, ["https", "http", "mailto"].contains(link.scheme?.lowercased() ?? "") {
                    attributes[.link] = link
                }
                attributes[.font] = font
                styled.append(NSAttributedString(string: String(parsed[run.range].characters), attributes: attributes))
            }
        } else {
            styled.append(NSAttributedString(string: line, attributes: [.font: baseFont, .foregroundColor: NSColor.labelColor]))
        }

        let plain = styled.string
        if plain.contains("://"), let detector = linkDetector {
            for match in detector.matches(in: plain, range: NSRange(location: 0, length: styled.length)) {
                if let url = match.url, ["https", "http"].contains(url.scheme?.lowercased() ?? "") {
                    styled.addAttribute(.link, value: url, range: match.range)
                }
            }
        }
        return styled
    }
}
