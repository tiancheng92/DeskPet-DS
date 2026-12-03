import AppKit
import UniformTypeIdentifiers

// Streaming replies and the animated "thinking" bubble.
extension ChatPanel {
    func updateStreamingReply(_ text: String) {
        pendingStreamText = text
        let now = ProcessInfo.processInfo.systemUptime
        // Render first chunk immediately; coalesce subsequent high-frequency tokens to ~20Hz to avoid Auto Layout thrashing.
        if streamingRow == nil || now - lastStreamFlush >= 0.05 {
            flushStreamingReply()
            return
        }
        guard streamFlushWork == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            MainActor.assumeIsolated { self?.flushStreamingReply() }
        }
        streamFlushWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.05, execute: work)
    }

    private func flushStreamingReply() {
        streamFlushWork?.cancel()
        streamFlushWork = nil
        guard let text = pendingStreamText else { return }
        pendingStreamText = nil
        lastStreamFlush = ProcessInfo.processInfo.systemUptime
        let follow = scroll.documentVisibleRect.maxY >= messages.bounds.maxY - 24
        if let existing = streamingRow {
            applyText(text, to: existing.label, isUser: false)
            existing.voice.reply = text
            existing.copy.reply = text
            contentView?.layoutSubtreeIfNeeded()
            if follow { scrollToBottom() }
            return
        }
        let created = buildRow(name: "大肥鱼", text: text, prepend: false, showVoice: false, attachCards: false)
        hideThinkingBubble()
        if let voice = created.voice, let copy = created.copy {
            streamingRow = (created.row, created.label, created.cards, created.cardsGap, voice, copy)
        }
        contentView?.layoutSubtreeIfNeeded()
        if follow { scrollToBottom() }
    }

    func updateThinkingStatus(_ text: String) {
        guard waiting, streamingRow == nil else { return }
        let cleaned = text.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: "…", with: "")
        guard !cleaned.isEmpty else { return }
        thinkingBaseText = cleaned
        if let existing = thinkingRow {
            existing.label.stringValue = thinkingBaseText + String(repeating: " ·", count: thinkingDotCount)
        } else {
            showThinkingBubble(cleaned)
        }
    }

    func showThinkingBubble(_ base: String) {
        guard streamingRow == nil else { return }
        thinkingBaseText = base
        if let existing = thinkingRow {
            existing.label.stringValue = thinkingBaseText + String(repeating: " ·", count: thinkingDotCount)
            return
        }
        let follow = scroll.documentVisibleRect.maxY >= messages.bounds.maxY - 24
        welcome.isHidden = true
        let label = NSTextField(labelWithString: "\(thinkingBaseText) ·")
        label.font = Self.messageFont
        label.textColor = .secondaryLabelColor
        label.translatesAutoresizingMaskIntoConstraints = false

        let bubble = NSBox()
        bubble.boxType = .custom
        bubble.borderWidth = 1
        bubble.borderColor = ChatPalette.seam
        bubble.fillColor = ChatPalette.rice
        bubble.cornerRadius = 11
        bubble.contentViewMargins = .zero
        bubble.translatesAutoresizingMaskIntoConstraints = false
        bubble.contentView?.addSubview(label)

        let row = NSView()
        row.addSubview(bubble)
        messages.addArrangedSubview(row)
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalTo: messages.widthAnchor, constant: -28),
            bubble.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            bubble.topAnchor.constraint(equalTo: row.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 11),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -11),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 7),
            label.bottomAnchor.constraint(equalTo: bubble.bottomAnchor, constant: -7)
        ])
        thinkingRow = (row, label)
        thinkingDotCount = 1
        thinkingTimer?.invalidate()
        let timer = Timer(timeInterval: 0.38, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, let existing = self.thinkingRow else { return }
                self.thinkingDotCount = (self.thinkingDotCount % 3) + 1
                existing.label.stringValue = self.thinkingBaseText + String(repeating: " ·", count: self.thinkingDotCount)
            }
        }
        thinkingTimer = timer
        RunLoop.main.add(timer, forMode: .common)
        contentView?.layoutSubtreeIfNeeded()
        if follow { scrollToBottom() }
    }

    func hideThinkingBubble() {
        thinkingTimer?.invalidate()
        thinkingTimer = nil
        guard let existing = thinkingRow else { return }
        thinkingRow = nil
        existing.row.removeFromSuperview()
        refreshWelcome()
    }

    func finishStreamingReply(_ finalText: String) {
        hideThinkingBubble()
        streamFlushWork?.cancel()
        streamFlushWork = nil
        pendingStreamText = nil
        guard let existing = streamingRow else {
            append("大肥鱼", finalText)
            return
        }
        let follow = scroll.documentVisibleRect.maxY >= messages.bounds.maxY - 24
        streamingRow = nil
        applyText(finalText, to: existing.label, isUser: false)
        populateBiliCards(in: existing.cards, gap: existing.cardsGap, from: finalText)
        existing.voice.reply = finalText
        existing.voice.isHidden = false
        existing.copy.reply = finalText
        existing.copy.isHidden = false
        contentView?.layoutSubtreeIfNeeded()
        if follow { scrollToBottom() }
    }

    func cancelStreamingReply() {
        hideThinkingBubble()
        streamFlushWork?.cancel()
        streamFlushWork = nil
        pendingStreamText = nil
        guard let existing = streamingRow else { return }
        streamingRow = nil
        existing.row.removeFromSuperview()
        refreshWelcome()
    }
}
