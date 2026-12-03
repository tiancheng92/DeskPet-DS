import AppKit
import UniformTypeIdentifiers

// Building the chat window's view hierarchy. Called once from `ChatPanel.init`.
extension ChatPanel {
    func makeHeader() -> NSStackView {
        let avatar = NSImageView(image: Bundle.main.image(forResource: "AppIcon") ?? NSApp.applicationIconImage)
        avatar.imageScaling = .scaleProportionallyUpOrDown
        avatar.setAccessibilityElement(false)
        let heading = NSTextField(labelWithString: "大肥鱼的聊天框")
        heading.font = NSFontManager.shared.convert(.speechBubbleText, toSize: 16)
        heading.textColor = .white
        bondBadge.font = .systemFont(ofSize: 11, weight: .medium)
        bondBadge.textColor = NSColor(white: 1, alpha: 0.85)
        bondBadge.isHidden = true
        latency.textColor = NSColor(white: 1, alpha: 0.9)
        latency.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        latency.alignment = .right
        latency.toolTip = "到 DeepSeek API 的 HTTPS 往返时间，每 15 秒刷新"
        let closeBtn = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭聊天框")!,
                                target: self, action: #selector(closeChatPanel))
        closeBtn.isBordered = false
        closeBtn.contentTintColor = NSColor(white: 1, alpha: 0.88)
        closeBtn.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11, weight: .semibold)
        closeBtn.toolTip = "收起聊天框（Esc / ⌘W）"
        closeBtn.wantsLayer = true
        closeBtn.layer?.cornerRadius = 11
        closeBtn.layer?.backgroundColor = NSColor(white: 1, alpha: 0.16).cgColor
        closeBtn.widthAnchor.constraint(equalToConstant: 22).isActive = true
        closeBtn.heightAnchor.constraint(equalToConstant: 22).isActive = true
        let header = NSStackView(views: [avatar, heading, bondBadge, NSView(), latency, closeBtn])
        header.orientation = .horizontal
        header.heightAnchor.constraint(equalToConstant: 50).isActive = true
        header.spacing = 7
        header.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 10, right: 14)
        avatar.widthAnchor.constraint(equalToConstant: 32).isActive = true
        avatar.heightAnchor.constraint(equalToConstant: 32).isActive = true
        return header
    }

    func makeTranscriptBody(waveDepth: CGFloat) -> NSView {
        let body = NSView()
        body.wantsLayer = true
        body.clipsToBounds = true
        body.layer?.masksToBounds = true
        scroll.hasVerticalScroller = true
        scroll.autohidesScrollers = true
        scroll.drawsBackground = false
        scroll.automaticallyAdjustsContentInsets = false
        scroll.clipsToBounds = true
        scroll.contentView.clipsToBounds = true
        scroll.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(handleScrollBoundsChanged), name: NSView.boundsDidChangeNotification, object: scroll.contentView)
        scroll.scrollerStyle = .overlay
        messages.orientation = .vertical
        messages.alignment = .leading
        messages.spacing = 10
        messages.edgeInsets = NSEdgeInsets(top: 14 + 2 * waveDepth, left: 14, bottom: 12, right: 14)
        scroll.documentView = messages
        messages.translatesAutoresizingMaskIntoConstraints = false
        let clip = scroll.contentView
        NSLayoutConstraint.activate([messages.leadingAnchor.constraint(equalTo: clip.leadingAnchor),
                                     messages.topAnchor.constraint(equalTo: clip.topAnchor),
                                     messages.widthAnchor.constraint(equalTo: clip.widthAnchor)])
        scroll.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(scroll)
        welcome.orientation = .vertical
        welcome.spacing = 8
        portrait.imageScaling = .scaleProportionallyUpOrDown
        welcome.addArrangedSubview(portrait)
        let greeting = NSTextField(labelWithString: "碗放下了，说吧，本鲸听着呢。")
        greeting.textColor = ChatPalette.ink
        welcome.addArrangedSubview(greeting)
        welcome.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(welcome)
        scrollBottomButton.image = NSImage(systemSymbolName: "arrow.down", accessibilityDescription: "回到底部")
        scrollBottomButton.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .bold)
        scrollBottomButton.isBordered = false
        scrollBottomButton.contentTintColor = .white
        scrollBottomButton.toolTip = "回到最新消息"
        scrollBottomButton.target = self
        scrollBottomButton.action = #selector(jumpToBottom)
        scrollBottomButton.wantsLayer = true
        scrollBottomButton.layer?.cornerRadius = 15
        scrollBottomButton.layer?.backgroundColor = ChatPalette.ocean.withAlphaComponent(0.92).cgColor
        scrollBottomButton.layer?.borderWidth = 1
        scrollBottomButton.layer?.borderColor = NSColor.white.withAlphaComponent(0.25).cgColor
        scrollBottomButton.isHidden = true
        scrollBottomButton.translatesAutoresizingMaskIntoConstraints = false
        body.addSubview(scrollBottomButton)
        NSLayoutConstraint.activate([scroll.leadingAnchor.constraint(equalTo: body.leadingAnchor),
                                     scroll.trailingAnchor.constraint(equalTo: body.trailingAnchor),
                                     scroll.topAnchor.constraint(equalTo: body.topAnchor),
                                     scroll.bottomAnchor.constraint(equalTo: body.bottomAnchor),
                                     welcome.centerXAnchor.constraint(equalTo: body.centerXAnchor),
                                     welcome.centerYAnchor.constraint(equalTo: body.centerYAnchor),
                                     portrait.widthAnchor.constraint(equalToConstant: 100),
                                     portrait.heightAnchor.constraint(equalToConstant: 78),
                                     scrollBottomButton.trailingAnchor.constraint(equalTo: body.trailingAnchor, constant: -14),
                                     scrollBottomButton.bottomAnchor.constraint(equalTo: body.bottomAnchor, constant: -10),
                                     scrollBottomButton.widthAnchor.constraint(equalToConstant: 30),
                                     scrollBottomButton.heightAnchor.constraint(equalToConstant: 30)])
        return body
    }

    func makeComposer() -> NSBox {
        let editor = NSScrollView()
        editor.drawsBackground = false
        editor.hasVerticalScroller = true
        editor.autohidesScrollers = true
        editor.scrollerStyle = .overlay
        editor.documentView = input
        input.isRichText = false
        input.registerForDraggedTypes(input.registeredDraggedTypes + MessageInput.attachmentTypes)
        input.allowsUndo = true
        input.isVerticallyResizable = true
        input.autoresizingMask = [.width]
        input.textContainer?.widthTracksTextView = true
        input.font = .deskPetUI
        input.textColor = .labelColor
        input.drawsBackground = false
        input.textContainerInset = NSSize(width: 2, height: 4)
        input.setAccessibilityLabel("消息")
        input.toolTip = "回车发送，Shift + 回车换行，↑ / ↓ 回填历史消息；支持 /记住、/忘掉、/记忆"
        input.delegate = self
        input.onReturn = { [weak self] in self?.sendInput() }
        input.onHistoryStep = { [weak self] delta in self?.stepInputHistory(delta) ?? false }
        placeholder.font = input.font
        placeholder.textColor = .placeholderTextColor
        placeholder.setAccessibilityElement(false)
        input.addSubview(placeholder)
        placeholder.sizeToFit()
        placeholder.setFrameOrigin(NSPoint(x: 7, y: 4))

        send.image = NSImage(systemSymbolName: "arrow.up.circle.fill", accessibilityDescription: "发送消息")
        send.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 24, weight: .semibold)
        send.isBordered = false
        send.contentTintColor = ChatPalette.ink
        send.target = self
        send.action = #selector(sendOrStop)
        send.toolTip = "发送消息（回车）"

        let composer = NSBox()
        composer.boxType = .custom
        composer.borderWidth = 1
        composer.borderColor = ChatPalette.seam
        composer.fillColor = ChatPalette.rice
        composer.cornerRadius = 12
        composer.contentViewMargins = .zero
        let field = composer.contentView!
        for view in [editor, send] {
            view.translatesAutoresizingMaskIntoConstraints = false
            field.addSubview(view)
        }
        NSLayoutConstraint.activate([
            editor.leadingAnchor.constraint(equalTo: field.leadingAnchor, constant: 6),
            editor.trailingAnchor.constraint(equalTo: send.leadingAnchor, constant: -5),
            editor.topAnchor.constraint(equalTo: field.topAnchor, constant: 5),
            editor.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -5),
            send.trailingAnchor.constraint(equalTo: field.trailingAnchor, constant: -8),
            send.bottomAnchor.constraint(equalTo: field.bottomAnchor, constant: -6)
        ])
        return composer
    }

    func makeFooter(composer: NSBox) -> (footer: NSStackView, controls: NSStackView) {
        let key = NSButton(image: NSImage(systemSymbolName: "key", accessibilityDescription: "设置 DeepSeek 密钥")!,
                           target: self, action: #selector(openKey))
        key.isBordered = false
        key.contentTintColor = .secondaryLabelColor
        key.toolTip = "设置 DeepSeek 密钥"
        errorText.textColor = .systemRed
        retry.controlSize = .small
        retry.target = self
        retry.action = #selector(retryMessage)
        errorRow.addArrangedSubview(errorText)
        errorRow.addArrangedSubview(retry)
        errorRow.isHidden = true
        status.textColor = .secondaryLabelColor
        status.lineBreakMode = .byTruncatingTail
        status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        extensionsButton.bezelStyle = .inline
        extensionsButton.controlSize = .small
        extensionsButton.target = self
        extensionsButton.action = #selector(openExtensions)
        olderButton.bezelStyle = .inline
        olderButton.controlSize = .small
        olderButton.target = self
        olderButton.action = #selector(openEarlier)
        olderButton.isHidden = true
        let attach = NSButton(image: NSImage(systemSymbolName: "paperclip", accessibilityDescription: "添加附件")!,
                              target: self, action: #selector(chooseAttachments))
        attach.isBordered = false
        attach.contentTintColor = .secondaryLabelColor
        attach.toolTip = "添加文件或图片，也可以拖入文件或粘贴截图"
        let shot = NSButton(image: NSImage(systemSymbolName: "camera.viewfinder", accessibilityDescription: "截屏提问")!,
                            target: self, action: #selector(triggerScreenshot))
        shot.isBordered = false
        shot.contentTintColor = .secondaryLabelColor
        shot.toolTip = "框选截屏并附到聊天框"
        let searchToggle = NSButton(image: NSImage(systemSymbolName: "magnifyingglass", accessibilityDescription: "搜索聊天记录")!,
                                    target: self, action: #selector(toggleSearchBar))
        searchToggle.isBordered = false
        searchToggle.contentTintColor = .secondaryLabelColor
        searchToggle.toolTip = "搜索、导出或清空聊天记录"

        searchField.placeholderString = "搜索聊天记录…"
        searchField.controlSize = .small
        searchField.target = self
        searchField.action = #selector(runSearch)
        let exportBtn = NSButton(title: "导出", target: self, action: #selector(triggerExport))
        exportBtn.bezelStyle = .inline
        exportBtn.controlSize = .small
        exportBtn.toolTip = "导出聊天记录为 Markdown"
        let clearBtn = NSButton(title: "清空", target: self, action: #selector(triggerClear))
        clearBtn.bezelStyle = .inline
        clearBtn.controlSize = .small
        clearBtn.toolTip = "清空全部聊天记录"
        let closeSearch = NSButton(image: NSImage(systemSymbolName: "xmark", accessibilityDescription: "关闭搜索")!,
                                   target: self, action: #selector(closeSearchBar))
        closeSearch.isBordered = false
        closeSearch.contentTintColor = .secondaryLabelColor
        searchBar.addArrangedSubview(searchField)
        searchBar.addArrangedSubview(exportBtn)
        searchBar.addArrangedSubview(clearBtn)
        searchBar.addArrangedSubview(closeSearch)
        searchBar.orientation = .horizontal
        searchBar.spacing = 6
        searchBar.isHidden = true

        attachmentBar.drawsBackground = false
        attachmentBar.hasHorizontalScroller = true
        attachmentBar.scrollerStyle = .overlay
        attachmentBar.autohidesScrollers = true
        attachmentBar.documentView = attachmentButtons
        attachmentBar.isHidden = true

        quickActionButtons.orientation = .horizontal
        quickActionButtons.alignment = .centerY
        quickActionButtons.spacing = 7
        quickActionButtons.edgeInsets = NSEdgeInsets(top: 1, left: 0, bottom: 1, right: 4)
        quickActionBar.drawsBackground = false
        quickActionBar.hasHorizontalScroller = true
        quickActionBar.hasVerticalScroller = false
        quickActionBar.scrollerStyle = .overlay
        quickActionBar.autohidesScrollers = true
        quickActionBar.automaticallyAdjustsContentInsets = false
        quickActionBar.clipsToBounds = true
        quickActionBar.contentView.clipsToBounds = true
        quickActionBar.documentView = quickActionButtons
        quickActionBar.isHidden = true

        let controls = NSStackView(views: [attach, shot, searchToggle, status, NSView(), olderButton, extensionsButton, key])
        let footer = NSStackView(views: [searchBar, errorRow, attachmentBar, quickActionBar, composer, controls])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 7
        footer.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 9, right: 12)
        footer.setContentHuggingPriority(.required, for: .vertical)
        footer.setContentCompressionResistancePriority(.required, for: .vertical)
        return (footer, controls)
    }
}
