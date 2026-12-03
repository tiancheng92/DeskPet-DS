import AppKit

/// The main text of a chat bubble. It holds the reply's leading prose; any fenced code blocks and the prose
/// after them live in `blocks`, a sibling view laid out directly below the label.
@MainActor
final class ChatMessageLabel: NSTextField {
    /// The raw message text (used to re-render when the chat font size changes).
    var sourceText = ""
    var isUser = false
    let blocks = ChatMessageBlocks()
    /// Space between the label and `blocks`; zero when either is empty.
    var blocksGap: NSLayoutConstraint?
    fileprivate var renderedLead: (text: String, font: NSFont)?

    static func make() -> ChatMessageLabel {
        let label = ChatMessageLabel(wrappingLabelWithString: "")
        label.isSelectable = true
        // Word wrapping keeps English words whole; CJK text still breaks between any two characters.
        label.lineBreakMode = .byWordWrapping
        label.preferWidestSibling()
        return label
    }

    override var intrinsicContentSize: NSSize {
        // A reply that opens with a code block has no leading prose: collapse instead of reserving a blank line.
        if attributedStringValue.length == 0 { return NSSize(width: NSView.noIntrinsicMetric, height: 0) }
        return super.intrinsicContentSize
    }

    /// Renders `text` (Markdown for replies, plain for the user) at `font`. Unchanged parts are not re-rendered,
    /// which keeps 20 Hz streaming updates cheap.
    func show(_ text: String, isUser: Bool, font: NSFont) {
        sourceText = text
        self.isUser = isUser
        self.font = font
        if isUser {
            renderedLead = nil
            stringValue = text
            blocks.update([], font: font)
            blocksGap?.constant = 0
            return
        }
        var segments = MarkdownRenderer.segments(of: text)
        var lead = ""
        if case .markdown(let markdown)? = segments.first {
            lead = markdown
            segments.removeFirst()
        }
        if renderedLead?.text != lead || renderedLead?.font != font {
            allowsEditingTextAttributes = true
            attributedStringValue = lead.isEmpty ? NSAttributedString() : MarkdownRenderer.renderProse(lead, baseFont: font)
            renderedLead = (lead, font)
            invalidateIntrinsicContentSize()
        }
        blocks.update(segments, font: font)
        blocksGap?.constant = lead.isEmpty || segments.isEmpty ? 0 : DeskPetTheme.Spacing.sm
    }
}

/// Vertical run of code blocks and prose paragraphs that follow a reply's leading prose.
@MainActor
final class ChatMessageBlocks: NSView {
    private var views: [NSView] = []
    private var links: [NSLayoutConstraint] = []
    private lazy var emptyHeight = heightAnchor.constraint(equalToConstant: 0)

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        translatesAutoresizingMaskIntoConstraints = false
        emptyHeight.isActive = true
    }

    required init?(coder: NSCoder) { nil }

    var isEmpty: Bool { views.isEmpty }

    func update(_ segments: [MarkdownRenderer.Segment], font: NSFont) {
        var changedStructure = segments.count != views.count
        for (index, segment) in segments.enumerated() {
            switch segment {
            case .markdown(let markdown):
                let field: ChatProseField
                if index < views.count, let existing = views[index] as? ChatProseField {
                    field = existing
                } else {
                    field = ChatProseField.make()
                    replace(at: index, with: field)
                    changedStructure = true
                }
                field.show(markdown, font: font)
            case .code(let language, let code):
                let block: ChatCodeBlockView
                if index < views.count, let existing = views[index] as? ChatCodeBlockView {
                    block = existing
                } else {
                    block = ChatCodeBlockView()
                    replace(at: index, with: block)
                    changedStructure = true
                }
                block.show(language: language, code: code, font: font)
            }
        }
        while views.count > segments.count { views.removeLast().removeFromSuperview() }
        if changedStructure { relink() }
    }

    private func replace(at index: Int, with view: NSView) {
        view.translatesAutoresizingMaskIntoConstraints = false
        if index < views.count {
            views[index].removeFromSuperview()
            views[index] = view
        } else {
            views.append(view)
        }
        addSubview(view)
    }

    /// Chains the views top to bottom, each spanning the full width.
    private func relink() {
        NSLayoutConstraint.deactivate(links)
        links.removeAll()
        emptyHeight.isActive = views.isEmpty
        var previous: NSView?
        for view in views {
            links += [
                view.leadingAnchor.constraint(equalTo: leadingAnchor),
                view.trailingAnchor.constraint(equalTo: trailingAnchor),
                view.topAnchor.constraint(equalTo: previous?.bottomAnchor ?? topAnchor, constant: previous == nil ? 0 : DeskPetTheme.Spacing.sm)
            ]
            previous = view
        }
        if let previous { links.append(previous.bottomAnchor.constraint(equalTo: bottomAnchor)) }
        NSLayoutConstraint.activate(links)
    }
}

/// A prose paragraph group that follows a code block.
@MainActor
final class ChatProseField: NSTextField {
    private var rendered: (text: String, font: NSFont)?

    static func make() -> ChatProseField {
        let field = ChatProseField(wrappingLabelWithString: "")
        field.isSelectable = true
        field.allowsEditingTextAttributes = true
        field.lineBreakMode = .byWordWrapping
        field.preferWidestSibling()
        return field
    }

    func show(_ markdown: String, font: NSFont) {
        guard rendered?.text != markdown || rendered?.font != font else { return }
        self.font = font
        attributedStringValue = MarkdownRenderer.renderProse(markdown, baseFont: font)
        rendered = (markdown, font)
    }
}

/// A fenced code block drawn as one rounded, padded surface (instead of a ragged per-line highlight).
@MainActor
final class ChatCodeBlockView: NSView {
    private let languageLabel = NSTextField(labelWithString: "")
    private let codeField = NSTextField(wrappingLabelWithString: "")
    private var codeTop: NSLayoutConstraint?
    private var rendered: (language: String, code: String, font: NSFont)?

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = DeskPetTheme.Radius.sm
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1

        languageLabel.font = DeskPetTheme.Font.badge
        languageLabel.textColor = .secondaryLabelColor
        languageLabel.setAccessibilityElement(false)
        codeField.isSelectable = true
        codeField.lineBreakMode = .byCharWrapping
        codeField.preferWidestSibling()
        for view in [languageLabel, codeField] {
            view.translatesAutoresizingMaskIntoConstraints = false
            addSubview(view)
        }
        let top = codeField.topAnchor.constraint(equalTo: topAnchor, constant: DeskPetTheme.Spacing.sm)
        codeTop = top
        NSLayoutConstraint.activate([
            languageLabel.topAnchor.constraint(equalTo: topAnchor, constant: DeskPetTheme.Spacing.xs),
            languageLabel.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            languageLabel.trailingAnchor.constraint(lessThanOrEqualTo: trailingAnchor, constant: -10),
            top,
            codeField.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 10),
            codeField.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -10),
            codeField.bottomAnchor.constraint(equalTo: bottomAnchor, constant: -DeskPetTheme.Spacing.sm)
        ])
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        layer?.backgroundColor = ChatPalette.codePaper.cgColor
        layer?.borderColor = DeskPetTheme.Palette.borderSubtle.cgColor
    }

    var code: String { rendered?.code ?? "" }

    func show(language: String, code: String, font: NSFont) {
        guard rendered?.language != language || rendered?.code != code || rendered?.font != font else { return }
        if rendered?.font != font || rendered?.code != code {
            codeField.attributedStringValue = MarkdownRenderer.renderCode(code, baseFont: font)
        }
        languageLabel.stringValue = language
        languageLabel.isHidden = language.isEmpty
        codeTop?.constant = language.isEmpty ? DeskPetTheme.Spacing.sm : DeskPetTheme.Spacing.xs + 15
        setAccessibilityLabel(language.isEmpty ? "代码块" : "\(language) 代码块")
        rendered = (language, code, font)
    }
}

extension NSTextField {
    /// The label, code blocks and trailing prose of one bubble share its width: let the widest one size the
    /// bubble (compression beats hugging) while the bubble's own max-width constraint still wraps long text.
    fileprivate func preferWidestSibling() {
        setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        setContentHuggingPriority(NSLayoutConstraint.Priority(NSLayoutConstraint.Priority.defaultLow.rawValue - 1), for: .horizontal)
    }
}
