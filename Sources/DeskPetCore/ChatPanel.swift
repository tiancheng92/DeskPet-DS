import AppKit
import UniformTypeIdentifiers

final class ChatPanel: NSPanel, NSTextViewDelegate, NSWindowDelegate, NSSoundDelegate {
    var preferredSize: CGSize?
    var sizeChanged: ((CGSize) -> Void)?
    let input = MessageInput()
    let send = NSButton()
    let olderButton = NSButton(title: "更早消息", target: nil, action: nil)
    var olderMessages: (() -> Void)?
    let extensionsButton = NSButton(title: "扩展", target: nil, action: nil)
    let status = NSTextField(labelWithString: "")
    let latency = NSTextField(labelWithString: "DeepSeek · 测量中")
    var latencySession: URLSession?
    var latencyInterval: TimeInterval = 15
    private var latencyTimer: Timer?
    var latencyTask: Task<Void, Never>?
    let retry = NSButton(title: "重试", target: nil, action: nil)
    let errorText = NSTextField(wrappingLabelWithString: "")
    let portrait = NSImageView()
    let scroll = NSScrollView()
    let messages = MessageList()
    let welcome = NSStackView()
    let placeholder = NSTextField(labelWithString: "跟大肥鱼说句话…")
    let errorRow = NSStackView()
    let attachmentBar = NSScrollView()
    let attachmentButtons = NSStackView()
    let quickActionBar = NSScrollView()
    let quickActionButtons = NSStackView()
    var attachments: [ChatAttachment] = [] { didSet { refreshAttachments() } }
    var submit: ((String) -> Void)?
    static let messageFont: NSFont = NSTextField(labelWithString: "").font ?? .deskPetUI
    static let fontScaleRange: ClosedRange<CGFloat> = 0.85...1.4
    /// Text size multiplier for messages and the input (⌘+ / ⌘− / ⌘0). Set it to restore a saved value;
    /// keyboard changes are reported through `fontScaleChanged` so the app can persist them.
    var chatFontScale: CGFloat = 1 {
        didSet {
            let clamped = min(Self.fontScaleRange.upperBound, max(Self.fontScaleRange.lowerBound, chatFontScale))
            if clamped != chatFontScale { chatFontScale = clamped } // (no re-entrant didSet)
            if oldValue != chatFontScale { applyFontScale() }
        }
    }
    var fontScaleChanged: ((CGFloat) -> Void)?
    let backdrop = ChatBackdropView()
    var pendingStreamText: String?
    var lastStreamFlush: TimeInterval = 0
    var streamFlushWork: DispatchWorkItem?
    var synthesize: ((String) async throws -> Data)?
    var speechTask: Task<Void, Never>?
    weak var voiceButton: ReplyVoiceButton?
    var sound: NSSound?
    var statusBeforeVoiceError: String?
    let voiceCache = NSCache<NSString, NSData>()
    var configure: (() -> Void)?
    var stop: (() -> Void)?
    var pickExtensions: (() -> Void)?
    var retryLast: (() -> Void)?
    var captureScreenshot: (() -> Void)?
    var searchHistory: ((String) -> [SavedMessage])?
    var exportHistory: (() -> Void)?
    var clearHistory: (() -> Void)?
    var lookupBiliVideo: ((String) -> BiliSeenVideo?)?
    let searchBar = NSStackView()
    let searchField = NSSearchField()
    let bondBadge = NSTextField(labelWithString: "")
    var lastInputAt = ProcessInfo.processInfo.systemUptime
    var composerHeight: NSLayoutConstraint?
    var streamingRow: (row: NSView, label: NSTextField, cards: NSStackView, cardsGap: NSLayoutConstraint, voice: ReplyVoiceButton, copy: ReplyCopyButton)?
    var thinkingRow: (row: NSView, label: NSTextField)?
    var thinkingBaseText = "正在思考"
    var thinkingDotCount = 1
    var thinkingTimer: Timer?
    let scrollBottomButton = NSButton()

    var waiting = false {
        didSet {
            refreshInput()
            refreshQuickActionState()
            send.image = NSImage(systemSymbolName: waiting ? "stop.circle.fill" : "arrow.up.circle.fill", accessibilityDescription: waiting ? "停止回复" : "发送消息")
            send.toolTip = waiting ? "停止回复" : "发送消息（回车）"
            if waiting {
                showThinkingBubble("正在思考")
            } else {
                hideThinkingBubble()
            }
        }
    }
    override var canBecomeKey: Bool { true }

    init() {
        super.init(contentRect: CGRect(x: 0, y: 0, width: 384, height: 340),
                   styleMask: [.borderless, .resizable], backing: .buffered, defer: false)
        title = "蓝色大肥鱼"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        let root = AttachmentDropView()
        root.registerForDraggedTypes(MessageInput.attachmentTypes)
        root.accept = { [weak self] board in self?.acceptAttachments(board) == true }
        input.accept = root.accept
        root.wantsLayer = true
        root.layer?.cornerRadius = DeskPetTheme.Radius.window
        root.layer?.cornerCurve = .continuous
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1
        root.layer?.borderColor = DeskPetTheme.Palette.border.cgColor
        root.onAppearanceChanged = { [weak self] in
            guard let self else { return }
            self.scrollBottomButton.effectiveAppearance.performAsCurrentDrawingAppearance {
                self.scrollBottomButton.layer?.backgroundColor = ChatPalette.ocean.withAlphaComponent(0.92).cgColor
            }
        }
        contentView = root
        contentMinSize = NSSize(width: 304, height: 260)
        isReleasedWhenClosed = false
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]

        let header = makeHeader()
        let waveDepth: CGFloat = 6
        let tide = RollingTide(wavelength: 220, depth: waveDepth, period: 6)
        let body = makeTranscriptBody(waveDepth: waveDepth)
        let composer = makeComposer()
        let (footer, controls) = makeFooter(composer: composer)
        let footerDivider = NSBox()
        footerDivider.boxType = .custom
        footerDivider.borderWidth = 0
        footerDivider.fillColor = DeskPetTheme.Palette.borderSubtle
        for v in [backdrop, body, tide, header, footerDivider, footer] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        let heightConstraint = composer.heightAnchor.constraint(equalToConstant: 68)
        composerHeight = heightConstraint
        NSLayoutConstraint.activate([
            backdrop.leadingAnchor.constraint(equalTo: root.leadingAnchor), backdrop.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            backdrop.topAnchor.constraint(equalTo: root.topAnchor), backdrop.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            tide.topAnchor.constraint(equalTo: header.topAnchor), tide.bottomAnchor.constraint(equalTo: header.bottomAnchor),
            tide.leadingAnchor.constraint(equalTo: header.leadingAnchor), tide.trailingAnchor.constraint(equalTo: header.trailingAnchor),
            header.topAnchor.constraint(equalTo: root.topAnchor),
            header.leadingAnchor.constraint(equalTo: root.leadingAnchor), header.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.leadingAnchor.constraint(equalTo: root.leadingAnchor), body.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            body.topAnchor.constraint(equalTo: header.bottomAnchor, constant: -2 * waveDepth),
            body.bottomAnchor.constraint(equalTo: footerDivider.topAnchor),
            footerDivider.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            footerDivider.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footerDivider.heightAnchor.constraint(equalToConstant: 1),
            footerDivider.bottomAnchor.constraint(equalTo: footer.topAnchor),
            footer.leadingAnchor.constraint(equalTo: root.leadingAnchor), footer.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            footer.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            composer.widthAnchor.constraint(equalTo: footer.widthAnchor, constant: -24),
            searchBar.widthAnchor.constraint(equalTo: composer.widthAnchor),
            attachmentBar.widthAnchor.constraint(equalTo: composer.widthAnchor),
            attachmentBar.heightAnchor.constraint(equalToConstant: 26),
            quickActionBar.widthAnchor.constraint(equalTo: composer.widthAnchor),
            quickActionBar.heightAnchor.constraint(equalToConstant: 28),
            controls.widthAnchor.constraint(equalTo: composer.widthAnchor),
            errorRow.widthAnchor.constraint(lessThanOrEqualTo: composer.widthAnchor),
            heightConstraint
        ])
        voiceCache.totalCostLimit = 16 * 1024 * 1024
        delegate = self
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(refreshBackdrop),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
        refreshInput()
        refreshBackdrop()
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func fit(to desktop: CGSize) {
        let preferred = preferredSize ?? frame.size
        let size = CGSize(width: min(desktop.width, max(contentMinSize.width, preferred.width)),
                          height: min(desktop.height, max(contentMinSize.height, preferred.height)))
        if frame.size != size { setContentSize(size) }
    }

    @objc private func refreshBackdrop() {
        backdrop.refresh(translucent: isKeyWindow && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency)
    }

    func windowDidBecomeKey(_ notification: Notification) { refreshBackdrop() }
    func windowDidResignKey(_ notification: Notification) { refreshBackdrop() }

    func windowDidEndLiveResize(_ notification: Notification) {
        preferredSize = frame.size
        sizeChanged?(frame.size)
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        lastInputAt = ProcessInfo.processInfo.systemUptime
        deskPetFadeIn { super.makeKeyAndOrderFront(sender) }
        guard latencyTimer == nil, latencySession != nil else { return }
        latency.stringValue = "DeepSeek · 测量中"
        measureLatency()
        let timer = Timer(timeInterval: latencyInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.measureLatency() }
        }
        latencyTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func hideIfIdle(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard isVisible, now - lastInputAt >= 120 else { return }
        if input.hasMarkedText() { input.unmarkText() }
        orderOut(nil)
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && firstResponder === input {
            lastInputAt = ProcessInfo.processInfo.systemUptime
        }
        if event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty,
           (firstResponder as? NSTextInputClient)?.hasMarkedText() != true {
            orderOut(nil)
            return
        }
        if event.type == .keyDown {
            let mods = event.modifierFlags.intersection([.command, .control, .option, .shift])
            if mods == [.command, .shift], event.charactersIgnoringModifiers?.lowercased() == "c" {
                copyLatestAssistantReply()
                return
            }
            if mods == .command, event.charactersIgnoringModifiers?.lowercased() == "k" {
                makeFirstResponder(input)
                return
            }
        }
        super.sendEvent(event)
    }

    private func copyLatestAssistantReply() {
        for row in messages.arrangedSubviews.reversed() {
            if let copy = row.subviews.compactMap({ $0 as? ReplyCopyButton }).first,
               !copy.reply.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(copy.reply, forType: .string)
                PetToast.shared.show("已复制最新一条回复", symbol: "doc.on.doc")
                return
            }
        }
    }

    var draft: String {
        get { input.string }
        set { input.string = newValue; refreshInput() }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        if flags == .command, let ch = event.charactersIgnoringModifiers?.lowercased() {
            if ch == "f" {
                toggleSearchBar()
                return true
            }
            if ch == "w" {
                closeChatPanel()
                return true
            }
        }
        if flags == .command || flags == [.command, .shift], let ch = event.charactersIgnoringModifiers {
            switch ch {
            case "=", "+": stepFontScale(1); return true
            case "-", "_": stepFontScale(-1); return true
            case "0" where flags == .command: stepFontScale(0); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    /// ⌘+ / ⌘− change the chat text size by one step, ⌘0 (`direction == 0`) resets it.
    func stepFontScale(_ direction: Int) {
        let step: CGFloat = 0.1
        let next = direction == 0 ? 1 : ((chatFontScale + CGFloat(direction) * step) * 100).rounded() / 100
        let previous = chatFontScale
        chatFontScale = next
        if chatFontScale != previous {
            fontScaleChanged?(chatFontScale)
        } else if direction != 0 {
            NSSound.beep()
        }
    }

    /// Message font at the current `chatFontScale` (exactly `messageFont` at 100%).
    var scaledMessageFont: NSFont {
        chatFontScale == 1 ? Self.messageFont : Self.messageFont.withSize((Self.messageFont.pointSize * chatFontScale * 2).rounded() / 2)
    }

    private func applyFontScale() {
        let follow = scroll.documentVisibleRect.maxY >= messages.bounds.maxY - 24
        let font = scaledMessageFont
        input.font = chatFontScale == 1 ? .deskPetUI : NSFont.deskPetUI.withSize((NSFont.deskPetUI.pointSize * chatFontScale * 2).rounded() / 2)
        placeholder.font = input.font
        placeholder.sizeToFit()
        for label in messageLabels {
            applyText(label.sourceText, to: label, isUser: label.isUser)
        }
        thinkingRow?.label.font = font
        refreshInput()
        contentView?.layoutSubtreeIfNeeded()
        if follow { scrollToBottom() }
    }

    @objc func closeChatPanel() {
        if input.hasMarkedText() { input.unmarkText() }
        orderOut(nil)
    }

    var sentHistory: [String] = []
    var historyCursor: Int?
    var historyDraftBackup = ""
    var applyingHistoryRecall = false

    override func orderOut(_ sender: Any?) {
        latencyTimer?.invalidate()
        latencyTimer = nil
        latencyTask?.cancel()
        latencyTask = nil
        stopVoice()
        if isVisible {
            // Hide at once (callers check `isVisible` synchronously) and let a snapshot fade out in its place.
            backdrop.withOpaqueTint { deskPetBeginFadeGhost() }
        }
        super.orderOut(sender)
    }
}

func beside(_ pet: CGRect, size: CGSize, desktop: CGRect) -> CGPoint {
    let x = pet.midX > desktop.midX ? pet.midX - size.width : pet.midX
    let y = pet.maxY + size.height + 4 <= desktop.maxY ? pet.maxY + 4 : pet.minY - size.height - 4
    return bounded(CGPoint(x: x, y: y), size: size, area: desktop)
}
