import AppKit
import UniformTypeIdentifiers

// Transcript: message rows, Bilibili cards, code copy bars, restoring history and scrolling.
extension ChatPanel {
    func clearDisplayedMessages() {
        hideThinkingBubble()
        streamingRow = nil
        for view in messages.arrangedSubviews { view.removeFromSuperview() }
        olderButton.isHidden = true
        refreshWelcome()
        updateScrollBottomButton()
    }

    func replaceMessages(with items: [SavedMessage]) {
        streamingRow = nil
        for view in messages.arrangedSubviews { view.removeFromSuperview() }
        for message in items {
            let name = message.turn.role == "user" ? "你" : "大肥鱼"
            append(name, message.turn.content, prepend: false, layout: false)
        }
        refreshWelcome()
        contentView?.layoutSubtreeIfNeeded()
        if let last = messages.arrangedSubviews.last {
            messages.scrollToVisible(last.frame)
        }
    }

    func showError(_ message: String?) {
        errorText.stringValue = message ?? ""
        errorRow.isHidden = message == nil
        refreshWelcome()
    }

    func refreshWelcome() {
        welcome.isHidden = !messages.arrangedSubviews.isEmpty || !attachments.isEmpty || !errorRow.isHidden
    }

    func restore(_ page: [SavedMessage], older: Bool) {
        guard !page.isEmpty else { return }
        let offset = scroll.documentVisibleRect.minY, height = messages.frame.height
        for message in page.reversed() {
            let name = message.turn.role == "user" ? "你" : "大肥鱼"
            append(name, message.turn.content, prepend: true, layout: false)
        }
        contentView?.layoutSubtreeIfNeeded()
        let clip = scroll.contentView
        var visible = clip.bounds
        visible.origin.y = older ? offset + messages.frame.height - height : messages.frame.height - visible.height
        clip.scroll(to: clip.constrainBoundsRect(visible).origin)
        scroll.reflectScrolledClipView(clip)
    }

    func applyText(_ text: String, to label: NSTextField, isUser: Bool) {
        let baseFont = scaledMessageFont
        if let label = label as? ChatMessageLabel {
            label.show(text, isUser: isUser, font: baseFont)
        } else if isUser {
            label.font = baseFont
            label.stringValue = text
        } else {
            label.font = baseFont
            label.allowsEditingTextAttributes = true
            label.attributedStringValue = MarkdownRenderer.render(text, baseFont: baseFont)
        }
        label.setAccessibilityLabel((isUser ? "你" : "大肥鱼") + "：" + text)
    }

    /// Message labels currently in the transcript (for re-rendering at a new font size).
    var messageLabels: [ChatMessageLabel] {
        messages.arrangedSubviews.compactMap { row in
            row.subviews.compactMap { $0 as? NSBox }.first?.contentView?.subviews.compactMap { $0 as? ChatMessageLabel }.first
        }
    }

    /// Shows chat scrolled to `text` if it is already a displayed reply, otherwise appends it as a reply row.
    func revealReply(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        contentView?.layoutSubtreeIfNeeded()
        if let label = messageLabels.suffix(30).last(where: { !$0.isUser && $0.sourceText.trimmingCharacters(in: .whitespacesAndNewlines) == trimmed }),
           let row = label.superview?.superview?.superview {
            messages.scrollToVisible(row.frame)
            return
        }
        append("大肥鱼", trimmed)
    }

    @MainActor
    private final class ChatCodeCopyBar: NSView {
        private let code: String
        private let button = NSButton()
        private let defaultTitle: String
        private var resetWork: DispatchWorkItem?

        init(language: String, code: String, index: Int, total: Int) {
            self.code = code
            let langPart = language.isEmpty ? "" : " \(language)"
            let idxPart = total > 1 ? " #\(index + 1)" : ""
            self.defaultTitle = "复制\(langPart)代码\(idxPart)"
            super.init(frame: .zero)
            translatesAutoresizingMaskIntoConstraints = false

            button.title = defaultTitle
            button.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "复制代码")
            button.imagePosition = .imageLeading
            button.isBordered = false
            button.font = .systemFont(ofSize: 11, weight: .medium)
            button.contentTintColor = ChatPalette.ink
            button.wantsLayer = true
            button.layer?.cornerRadius = DeskPetTheme.Radius.xs
            button.layer?.cornerCurve = .continuous
            button.layer?.backgroundColor = ChatPalette.codePaper.cgColor
            button.layer?.borderWidth = 1
            button.layer?.borderColor = DeskPetTheme.Palette.border.cgColor
            button.target = self
            button.action = #selector(copyCode)
            button.translatesAutoresizingMaskIntoConstraints = false
            addSubview(button)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: leadingAnchor),
                button.trailingAnchor.constraint(equalTo: trailingAnchor),
                button.topAnchor.constraint(equalTo: topAnchor),
                button.bottomAnchor.constraint(equalTo: bottomAnchor),
                button.heightAnchor.constraint(equalToConstant: 24),
                button.widthAnchor.constraint(greaterThanOrEqualToConstant: 96)
            ])
        }

        required init?(coder: NSCoder) { nil }

        override func viewDidChangeEffectiveAppearance() {
            super.viewDidChangeEffectiveAppearance()
            effectiveAppearance.performAsCurrentDrawingAppearance {
                button.layer?.backgroundColor = ChatPalette.codePaper.cgColor
                button.layer?.borderColor = DeskPetTheme.Palette.border.cgColor
            }
        }

        @objc private func copyCode() {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(code, forType: .string)
            button.title = "已复制"
            button.image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "已复制")
            resetWork?.cancel()
            let work = DispatchWorkItem { [weak self] in
                Task { @MainActor in
                    guard let self else { return }
                    self.button.title = self.defaultTitle
                    self.button.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "复制代码")
                }
            }
            resetWork = work
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8, execute: work)
        }
    }

    func populateBiliCards(in stack: NSStackView, gap: NSLayoutConstraint, from text: String) {
        for view in stack.arrangedSubviews { view.removeFromSuperview() }
        var hasContent = false

        let codeBlocks = MarkdownRenderer.extractCodeBlocks(from: text)
        if !codeBlocks.isEmpty {
            let barRow = NSStackView()
            barRow.orientation = .horizontal
            barRow.spacing = 6
            barRow.alignment = .centerY
            for (idx, block) in codeBlocks.prefix(4).enumerated() {
                barRow.addArrangedSubview(ChatCodeCopyBar(language: block.language, code: block.code, index: idx, total: codeBlocks.count))
            }
            stack.addArrangedSubview(barRow)
            hasContent = true
        }

        if let lookup = lookupBiliVideo {
            let bvids = BiliURLHelper.extractAllBVIDs(from: text).prefix(8)
            let videos = bvids.compactMap(lookup)
            for video in videos {
                let card = ChatBiliVideoCardView(video: video)
                stack.addArrangedSubview(card)
                card.widthAnchor.constraint(equalTo: stack.widthAnchor).isActive = true
                hasContent = true
            }
        }

        stack.isHidden = !hasContent
        gap.constant = hasContent ? 8 : 0
    }

    @discardableResult
    func buildRow(
        name: String,
        text: String,
        prepend: Bool,
        showVoice: Bool,
        attachCards: Bool = true
    ) -> (row: NSView, label: NSTextField, cards: NSStackView, cardsGap: NSLayoutConstraint, voice: ReplyVoiceButton?, copy: ReplyCopyButton?) {
        let user = name == "你"
        welcome.isHidden = true
        let label = ChatMessageLabel.make()
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false
        let blocks = label.blocks

        let cards = NSStackView()
        cards.orientation = .vertical
        cards.alignment = .leading
        cards.spacing = 6
        cards.isHidden = true
        cards.translatesAutoresizingMaskIntoConstraints = false

        let bubble = NSBox()
        bubble.boxType = .custom
        bubble.borderWidth = 1
        bubble.borderColor = DeskPetTheme.Palette.border
        bubble.fillColor = user ? ChatPalette.sky : ChatPalette.rice
        bubble.cornerRadius = DeskPetTheme.Radius.md
        let row = NSView()
        bubble.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(bubble)
        bubble.contentView!.addSubview(label)
        bubble.contentView!.addSubview(blocks)
        bubble.contentView!.addSubview(cards)
        bubble.contentViewMargins = .zero
        if prepend { messages.insertArrangedSubview(row, at: 0) } else { messages.addArrangedSubview(row) }
        let blocksGap = blocks.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 0)
        label.blocksGap = blocksGap
        applyText(text, to: label, isUser: user)
        let cardsGap = cards.topAnchor.constraint(equalTo: blocks.bottomAnchor, constant: 0)
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalTo: messages.widthAnchor, constant: -28),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor, multiplier: 0.86),
            user ? bubble.trailingAnchor.constraint(equalTo: row.trailingAnchor) : bubble.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            bubble.topAnchor.constraint(equalTo: row.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 11),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -11),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 8),
            blocksGap,
            blocks.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 11),
            blocks.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -11),
            cardsGap,
            cards.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 11),
            cards.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -11),
            cards.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -8)
        ])
        if !user && attachCards {
            populateBiliCards(in: cards, gap: cardsGap, from: text)
        }
        var voice: ReplyVoiceButton?
        var copy: ReplyCopyButton?
        if !user {
            let button = ReplyVoiceButton(reply: text)
            button.target = self
            button.action = #selector(toggleVoice(_:))
            button.isHidden = !showVoice
            button.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(button)
            let copyBtn = ReplyCopyButton(reply: text)
            copyBtn.isHidden = !showVoice
            copyBtn.translatesAutoresizingMaskIntoConstraints = false
            row.addSubview(copyBtn)
            NSLayoutConstraint.activate([
                button.leadingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: 4),
                button.bottomAnchor.constraint(equalTo: bubble.bottomAnchor),
                button.widthAnchor.constraint(equalToConstant: 24), button.heightAnchor.constraint(equalToConstant: 22),
                copyBtn.leadingAnchor.constraint(equalTo: button.trailingAnchor, constant: 1),
                copyBtn.trailingAnchor.constraint(lessThanOrEqualTo: row.trailingAnchor),
                copyBtn.bottomAnchor.constraint(equalTo: bubble.bottomAnchor),
                copyBtn.widthAnchor.constraint(equalToConstant: 22), copyBtn.heightAnchor.constraint(equalToConstant: 22)
            ])
            voice = button
            copy = copyBtn
        }
        return (row, label, cards, cardsGap, voice, copy)
    }

    func scrollToBottom() {
        let h = messages.bounds.height
        guard h > 0 else { return }
        messages.scrollToVisible(CGRect(x: 0, y: max(0, h - 1), width: 1, height: 1))
        updateScrollBottomButton()
    }

    @objc func jumpToBottom() {
        scrollToBottom()
    }

    @objc func handleScrollBoundsChanged() {
        updateScrollBottomButton()
    }

    private func updateScrollBottomButton() {
        let contentH = messages.bounds.height
        let visibleRect = scroll.documentVisibleRect
        let scrolledUp = contentH > visibleRect.height + 40 && visibleRect.maxY < contentH - 48
        if scrollBottomButton.isHidden == scrolledUp {
            scrollBottomButton.isHidden = !scrolledUp
        }
    }

    func append(_ name: String, _ text: String, prepend: Bool = false, layout: Bool = true) {
        let user = name == "你"
        if user {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if prepend {
                    if sentHistory.first != trimmed {
                        sentHistory.insert(trimmed, at: 0)
                        if sentHistory.count > 50 { sentHistory.removeLast(sentHistory.count - 50) }
                    }
                } else if sentHistory.last != trimmed {
                    sentHistory.append(trimmed)
                    if sentHistory.count > 50 { sentHistory.removeFirst(sentHistory.count - 50) }
                }
            }
        }
        let follow = user || scroll.documentVisibleRect.maxY >= messages.bounds.maxY - 24
        let created = buildRow(name: name, text: text, prepend: prepend, showVoice: true)
        if layout {
            contentView?.layoutSubtreeIfNeeded()
            if !prepend && follow {
                messages.scrollToVisible(created.row.frame)
                scrollToBottom()
            }
        }
    }
}
