import AppKit
import UniformTypeIdentifiers

enum MarkdownRenderer {
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)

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

    @MainActor
    static func render(_ text: String, baseFont: NSFont) -> NSAttributedString {
        let baseSize = baseFont.pointSize
        let monoFont = NSFont.monospacedSystemFont(ofSize: max(11, baseSize - 1), weight: .regular)
        let lines = text.components(separatedBy: "\n")
        let output = NSMutableAttributedString()
        var inCodeBlock = false
        var codeLines: [String] = []

        func appendNewlineIfNeeded() {
            if output.length > 0 {
                output.append(NSAttributedString(string: "\n", attributes: [.font: baseFont, .foregroundColor: NSColor.labelColor]))
            }
        }

        func flushCodeBlock() {
            guard !codeLines.isEmpty else { return }
            appendNewlineIfNeeded()
            let block = codeLines.joined(separator: "\n")
            output.append(NSAttributedString(string: block, attributes: [
                .font: monoFont,
                .foregroundColor: NSColor.labelColor,
                .backgroundColor: ChatPalette.codePaper
            ]))
            codeLines.removeAll(keepingCapacity: true)
        }

        for line in lines {
            if line.trimmingCharacters(in: .whitespaces).hasPrefix("```") {
                if inCodeBlock {
                    flushCodeBlock()
                    inCodeBlock = false
                } else {
                    inCodeBlock = true
                }
                continue
            }
            if inCodeBlock {
                codeLines.append(line)
                continue
            }
            appendNewlineIfNeeded()
            let trimmedLine = line.trimmingCharacters(in: .whitespaces)
            if trimmedLine.hasPrefix(">") {
                let quoteBody = String(trimmedLine.dropFirst()).trimmingCharacters(in: .whitespaces)
                let bar = NSAttributedString(string: "▎ ", attributes: [
                    .font: NSFont.systemFont(ofSize: baseSize, weight: .bold),
                    .foregroundColor: ChatPalette.ocean
                ])
                let quote = NSMutableAttributedString(attributedString: bar)
                let inner = NSMutableAttributedString(attributedString: renderInline(quoteBody, baseFont: baseFont, monoFont: monoFont))
                inner.addAttribute(.foregroundColor, value: NSColor.secondaryLabelColor, range: NSRange(location: 0, length: inner.length))
                quote.append(inner)
                quote.addAttribute(.backgroundColor, value: ChatPalette.codePaper.withAlphaComponent(0.65), range: NSRange(location: 0, length: quote.length))
                output.append(quote)
            } else {
                output.append(renderInline(line, baseFont: baseFont, monoFont: monoFont))
            }
        }
        if inCodeBlock { flushCodeBlock() }
        return output
    }

    @MainActor
    private static func renderInline(_ line: String, baseFont: NSFont, monoFont: NSFont) -> NSAttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        let styled: NSMutableAttributedString
        if let parsed = try? AttributedString(markdown: line, options: options) {
            let mutable = NSMutableAttributedString(attributedString: NSAttributedString(parsed))
            let fullRange = NSRange(location: 0, length: mutable.length)
            mutable.addAttribute(.foregroundColor, value: NSColor.labelColor, range: fullRange)
            mutable.enumerateAttribute(.font, in: fullRange, options: []) { value, range, _ in
                guard let font = value as? NSFont else {
                    mutable.addAttribute(.font, value: baseFont, range: range)
                    return
                }
                let traits = font.fontDescriptor.symbolicTraits
                if traits.contains(.monoSpace) {
                    mutable.addAttribute(.font, value: monoFont, range: range)
                    mutable.addAttribute(.backgroundColor, value: ChatPalette.codePaper, range: range)
                } else {
                    var target = baseFont
                    if traits.contains(.bold) { target = NSFontManager.shared.convert(target, toHaveTrait: .boldFontMask) }
                    if traits.contains(.italic) { target = NSFontManager.shared.convert(target, toHaveTrait: .italicFontMask) }
                    mutable.addAttribute(.font, value: target, range: range)
                }
            }
            styled = mutable
        } else {
            styled = NSMutableAttributedString(string: line, attributes: [.font: baseFont, .foregroundColor: NSColor.labelColor])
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
