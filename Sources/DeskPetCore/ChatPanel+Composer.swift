import AppKit
import UniformTypeIdentifiers

// Composer: attachments, quick actions, input history, toolbar actions and history search.
extension ChatPanel {
    @objc func chooseAttachments() {
        let picker = NSOpenPanel()
        picker.allowsMultipleSelection = true
        picker.canChooseDirectories = false
        picker.allowedContentTypes = ChatAttachment.extensions.compactMap { UTType(filenameExtension: $0) }
        picker.beginSheetModal(for: self) { [weak self] result in
            if result == .OK { self?.addFiles(picker.urls) }
        }
    }

    private func addFiles(_ urls: [URL]) {
        do { attachments += try urls.map(ChatAttachment.init(url:)) }
        catch { status.stringValue = error.localizedDescription }
    }

    func acceptAttachments(_ board: NSPasteboard) -> Bool {
        if let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            addFiles(urls)
            return true
        }
        guard board.availableType(from: [.png, .tiff]) != nil else { return false }
        do {
            guard let data = board.data(forType: .png) ?? board.data(forType: .tiff).flatMap({
                NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:])
            }) else { throw ExtensionError("无法读取剪贴板图片。") }
            attachments.append(try ChatAttachment(png: data))
        } catch { status.stringValue = error.localizedDescription }
        return true
    }

    func setQuickActions(_ specs: [ChatQuickAction]) {
        let wasAtBottom = scroll.documentVisibleRect.maxY >= messages.bounds.maxY - 24
        for view in quickActionButtons.arrangedSubviews { view.removeFromSuperview() }
        for spec in specs {
            let chip = ChatQuickActionChip(spec: spec)
            chip.isEnabled = !(waiting && spec.requiresIdleChat)
            quickActionButtons.addArrangedSubview(chip)
        }
        let fit = quickActionButtons.fittingSize
        quickActionButtons.setFrameSize(NSSize(width: fit.width, height: 27))
        quickActionBar.isHidden = specs.isEmpty
        if wasAtBottom {
            contentView?.layoutSubtreeIfNeeded()
            scrollToBottom()
        }
    }

    func refreshQuickActionState() {
        for case let chip as ChatQuickActionChip in quickActionButtons.arrangedSubviews {
            chip.isEnabled = !(waiting && chip.requiresIdleChat)
        }
    }

    func refreshAttachments() {
        for view in attachmentButtons.arrangedSubviews { view.removeFromSuperview() }
        for (index, file) in attachments.enumerated() {
            let button = NSButton(title: file.name + " ×", target: self, action: #selector(removeAttachment(_:)))
            button.controlSize = .small
            button.bezelStyle = .roundRect
            button.tag = index
            button.toolTip = "移除 " + file.name
            button.setAccessibilityLabel("移除 " + file.name)
            attachmentButtons.addArrangedSubview(button)
        }
        attachmentButtons.setFrameSize(attachmentButtons.fittingSize)
        attachmentBar.isHidden = attachments.isEmpty
        refreshWelcome()
        lastInputAt = ProcessInfo.processInfo.systemUptime
        refreshInput()
    }

    @objc private func removeAttachment(_ sender: NSButton) {
        guard attachments.indices.contains(sender.tag) else { return }
        attachments.remove(at: sender.tag)
    }

    func refreshInput() {
        placeholder.isHidden = !input.string.isEmpty
        send.isEnabled = waiting || !attachments.isEmpty || !input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if let composerHeight, let layoutManager = input.layoutManager, let container = input.textContainer {
            layoutManager.ensureLayout(for: container)
            let used = layoutManager.usedRect(for: container).height + 18
            let target = min(128, max(68, ceil(used)))
            if abs(composerHeight.constant - target) >= 2 {
                composerHeight.constant = target
            }
        }
    }

    func textDidChange(_ notification: Notification) {
        lastInputAt = ProcessInfo.processInfo.systemUptime
        if !applyingHistoryRecall {
            historyCursor = nil
        }
        refreshInput()
    }

    private func recordSentPrompt(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        if sentHistory.last != trimmed {
            sentHistory.append(trimmed)
            if sentHistory.count > 50 { sentHistory.removeFirst(sentHistory.count - 50) }
        }
        historyCursor = nil
        historyDraftBackup = ""
    }

    func stepInputHistory(_ delta: Int) -> Bool {
        guard !sentHistory.isEmpty else { return false }
        if delta < 0 {
            if historyCursor == nil {
                guard input.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                historyDraftBackup = input.string
                historyCursor = sentHistory.count - 1
            } else if let idx = historyCursor, idx > 0 {
                historyCursor = idx - 1
            } else {
                return true
            }
        } else {
            guard let idx = historyCursor else { return false }
            if idx + 1 < sentHistory.count {
                historyCursor = idx + 1
            } else {
                historyCursor = nil
                applyingHistoryRecall = true
                draft = historyDraftBackup
                applyingHistoryRecall = false
                input.setSelectedRange(NSRange(location: (input.string as NSString).length, length: 0))
                return true
            }
        }
        if let idx = historyCursor, sentHistory.indices.contains(idx) {
            applyingHistoryRecall = true
            draft = sentHistory[idx]
            applyingHistoryRecall = false
            input.setSelectedRange(NSRange(location: (input.string as NSString).length, length: 0))
            return true
        }
        return false
    }

    @objc func sendInput() {
        guard !waiting, send.isEnabled else { return }
        let trimmed = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        recordSentPrompt(trimmed)
        submit?(trimmed)
    }

    @objc func sendOrStop() { if waiting { stop?() } else { sendInput() } }

    @objc func openExtensions() { pickExtensions?() }

    @objc func openEarlier() { olderMessages?() }

    @objc func openKey() { configure?() }

    @objc func retryMessage() { retryLast?() }

    @objc func triggerScreenshot() { captureScreenshot?() }

    @objc func triggerExport() { exportHistory?() }

    @objc func triggerClear() { clearHistory?() }

    @objc func toggleSearchBar() {
        if searchBar.isHidden {
            searchBar.isHidden = false
            makeFirstResponder(searchField)
        } else {
            closeSearchBar()
        }
    }

    @objc func closeSearchBar() {
        searchField.stringValue = ""
        searchBar.isHidden = true
        if let results = searchHistory?("") {
            replaceMessages(with: results)
        }
        makeFirstResponder(input)
    }

    @objc func runSearch() {
        guard let results = searchHistory?(searchField.stringValue) else { return }
        replaceMessages(with: results)
    }
}
