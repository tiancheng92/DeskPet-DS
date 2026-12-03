import AppKit
import UniformTypeIdentifiers

enum ChatPalette {
    static let paper = color(0xF0F6F9, 0x192533)
    static let rice = color(0xFFFEFA, 0x253645)
    static let sky = color(0xD8E9FF, 0x294669)
    static let seam = color(0xBED1DE, 0x536879)
    static let ocean = color(0x38598D, 0x2A4469)
    static let ink = color(0x30578B, 0xA8CCFA)
    static let balloonPaper = color(0xFFF9E6, 0x1C2D42)
    static let balloonText = color(0x293B61, 0xFFF7E8)
    static let codePaper = color(0xE8F0F7, 0x1E2F42)

    private static func color(_ light: Int, _ dark: Int) -> NSColor {
        NSColor(name: nil) { appearance in
            let rgb = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }
}

private final class MessageList: NSStackView {
    override var isFlipped: Bool { true }
}

private final class AttachmentDropView: NSView {
    var onAppearanceChanged: (() -> Void)?

    override func draw(_ dirtyRect: NSRect) {
        let translucent = window?.isKeyWindow == true && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        ChatPalette.paper.withAlphaComponent(translucent ? 0.88 : 1).setFill()
        dirtyRect.fill(using: .copy)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = ChatPalette.seam.withAlphaComponent(0.9).cgColor
        }
        onAppearanceChanged?()
        needsDisplay = true
    }

    var accept: ((NSPasteboard) -> Bool)?
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation { .copy }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        accept?(sender.draggingPasteboard) == true
    }
}

final class MessageInput: NSTextView {
    var accept: ((NSPasteboard) -> Bool)?
    static let attachmentTypes: [NSPasteboard.PasteboardType] = [.fileURL, .png, .tiff]
    override func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(paste(_:)), NSPasteboard.general.availableType(from: Self.attachmentTypes) != nil { return true }
        return super.validateMenuItem(menuItem)
    }
    override func paste(_ sender: Any?) {
        if accept?(.general) != true { super.paste(sender) }
    }
    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: Self.attachmentTypes) != nil { return .copy }
        return super.draggingEntered(sender)
    }
    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        if sender.draggingPasteboard.availableType(from: Self.attachmentTypes) != nil { return .copy }
        return super.draggingUpdated(sender)
    }
    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        if accept?(sender.draggingPasteboard) == true { return true }
        return super.performDragOperation(sender)
    }
    var onReturn: (() -> Void)?
    var onHistoryStep: ((Int) -> Bool)?
    override func keyDown(with event: NSEvent) {
        if !hasMarkedText(), event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            if event.keyCode == 126, onHistoryStep?(-1) == true { return }
            if event.keyCode == 125, onHistoryStep?(1) == true { return }
        }
        // Let the input method commit its candidate before Return can send a message.
        guard (event.keyCode == 36 || event.keyCode == 76), !hasMarkedText() else {
            super.keyDown(with: event)
            return
        }
        if !event.modifierFlags.intersection([.shift, .option]).isEmpty {
            insertNewline(nil)
        } else { onReturn?() }
    }
}

final class ReplyCopyButton: NSButton {
    var reply: String
    private var resetWork: DispatchWorkItem?
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    init(reply: String) {
        self.reply = reply
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = .secondaryLabelColor
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 11.5, weight: .medium)
        resetAppearance()
        target = self
        action = #selector(copyReply)
    }

    required init?(coder: NSCoder) { nil }

    private func resetAppearance() {
        image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: "复制整条回复")
        toolTip = "复制整条回复"
        setAccessibilityLabel("复制整条回复")
    }

    @objc private func copyReply() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(reply, forType: .string)
        image = NSImage(systemSymbolName: "checkmark", accessibilityDescription: "已复制")
        toolTip = "已复制到剪贴板"
        resetWork?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in self?.resetAppearance() }
        }
        resetWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6, execute: work)
    }
}

final class ReplyVoiceButton: NSButton {
    var reply: String
    override var alignmentRectInsets: NSEdgeInsets { NSEdgeInsets() }

    init(reply: String) {
        self.reply = reply
        super.init(frame: .zero)
        isBordered = false
        imagePosition = .imageOnly
        contentTintColor = .secondaryLabelColor
        symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 12, weight: .medium)
        show("speaker.wave.2", "用海星朗读这条回复")
    }

    required init?(coder: NSCoder) { nil }

    func show(_ symbol: String, _ hint: String) {
        image = NSImage(systemSymbolName: symbol, accessibilityDescription: hint)
        toolTip = hint
        setAccessibilityLabel(hint)
    }
}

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

struct ChatQuickAction: Sendable {
    let title: String
    let symbol: String
    let toolTip: String
    let requiresIdleChat: Bool
    let action: @MainActor () -> Void
}

@MainActor
private final class ChatQuickActionChip: NSButton {
    let requiresIdleChat: Bool
    private let handler: @MainActor () -> Void
    private var tracking: NSTrackingArea?

    init(spec: ChatQuickAction) {
        self.requiresIdleChat = spec.requiresIdleChat
        self.handler = spec.action
        super.init(frame: .zero)
        title = spec.title
        image = NSImage(systemSymbolName: spec.symbol, accessibilityDescription: spec.title)?
            .withSymbolConfiguration(NSImage.SymbolConfiguration(pointSize: 11, weight: .medium))
        imagePosition = .imageLeading
        imageHugsTitle = true
        isBordered = false
        font = .systemFont(ofSize: 11.5, weight: .medium)
        contentTintColor = ChatPalette.ink
        toolTip = spec.toolTip
        setAccessibilityLabel(spec.title)
        wantsLayer = true
        layer?.cornerRadius = 12.5
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        target = self
        action = #selector(fire)
        updateStyle(hovered: false)
    }

    required init?(coder: NSCoder) { nil }

    override var intrinsicContentSize: NSSize {
        let base = super.intrinsicContentSize
        return NSSize(width: base.width + 18, height: 25)
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateStyle(hovered: false)
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        if isEnabled { addCursorRect(bounds, cursor: .pointingHand) }
    }

    override func mouseEntered(with event: NSEvent) {
        if isEnabled { updateStyle(hovered: true) }
    }

    override func mouseExited(with event: NSEvent) {
        updateStyle(hovered: false)
    }

    private func updateStyle(hovered: Bool) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = (hovered ? ChatPalette.ocean.withAlphaComponent(0.28) : ChatPalette.codePaper).cgColor
            layer?.borderColor = (hovered ? ChatPalette.ink.withAlphaComponent(0.65) : ChatPalette.seam.withAlphaComponent(0.75)).cgColor
            attributedTitle = NSAttributedString(
                string: title,
                attributes: [
                    .font: font ?? .systemFont(ofSize: 11.5, weight: .medium),
                    .foregroundColor: isEnabled ? NSColor.labelColor : NSColor.tertiaryLabelColor
                ]
            )
        }
    }

    override var isEnabled: Bool {
        didSet { updateStyle(hovered: false) }
    }

    @objc private func fire() {
        handler()
    }
}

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
    private var latencyTask: Task<Void, Never>?
    let retry = NSButton(title: "重试", target: nil, action: nil)
    let errorText = NSTextField(wrappingLabelWithString: "")
    let portrait = NSImageView()
    let scroll = NSScrollView()
    private let messages = MessageList()
    private let welcome = NSStackView()
    private let placeholder = NSTextField(labelWithString: "跟大肥鱼说句话…")
    private let errorRow = NSStackView()
    private let attachmentBar = NSScrollView()
    private let attachmentButtons = NSStackView()
    private let quickActionBar = NSScrollView()
    private let quickActionButtons = NSStackView()
    var attachments: [ChatAttachment] = [] { didSet { refreshAttachments() } }
    var submit: ((String) -> Void)?
    private static let messageFont: NSFont = NSTextField(labelWithString: "").font ?? .deskPetUI
    private var pendingStreamText: String?
    private var lastStreamFlush: TimeInterval = 0
    private var streamFlushWork: DispatchWorkItem?
    var synthesize: ((String) async throws -> Data)?
    private var speechTask: Task<Void, Never>?
    private weak var voiceButton: ReplyVoiceButton?
    private var sound: NSSound?
    private var statusBeforeVoiceError: String?
    private let voiceCache = NSCache<NSString, NSData>()
    var configure: (() -> Void)?
    var stop: (() -> Void)?
    var pickExtensions: (() -> Void)?
    var retryLast: (() -> Void)?
    var captureScreenshot: (() -> Void)?
    var searchHistory: ((String) -> [SavedMessage])?
    var exportHistory: (() -> Void)?
    var clearHistory: (() -> Void)?
    var lookupBiliVideo: ((String) -> BiliSeenVideo?)?
    private let searchBar = NSStackView()
    private let searchField = NSSearchField()
    let bondBadge = NSTextField(labelWithString: "")
    private(set) var lastInputAt = ProcessInfo.processInfo.systemUptime
    private var composerHeight: NSLayoutConstraint?
    private var streamingRow: (row: NSView, label: NSTextField, cards: NSStackView, cardsGap: NSLayoutConstraint, voice: ReplyVoiceButton, copy: ReplyCopyButton)?
    private var thinkingRow: (row: NSView, label: NSTextField)?
    private var thinkingBaseText = "正在思考"
    private var thinkingDotCount = 1
    private var thinkingTimer: Timer?
    private let scrollBottomButton = NSButton()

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
        root.layer?.cornerRadius = 16
        root.layer?.cornerCurve = .continuous
        root.layer?.masksToBounds = true
        root.layer?.borderWidth = 1
        root.layer?.borderColor = ChatPalette.seam.withAlphaComponent(0.9).cgColor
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

        let key = NSButton(image: NSImage(systemSymbolName: "key", accessibilityDescription: "设置 DeepSeek 密钥")!,
                           target: self, action: #selector(openKey))
        key.isBordered = false
        key.contentTintColor = .secondaryLabelColor
        key.toolTip = "设置 DeepSeek 密钥"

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
        let waveDepth: CGFloat = 6
        let tide = RollingTide(wavelength: 220, depth: waveDepth, period: 6)
        header.orientation = .horizontal
        header.heightAnchor.constraint(equalToConstant: 50).isActive = true
        header.spacing = 7
        header.edgeInsets = NSEdgeInsets(top: 6, left: 12, bottom: 10, right: 14)
        avatar.widthAnchor.constraint(equalToConstant: 32).isActive = true
        avatar.heightAnchor.constraint(equalToConstant: 32).isActive = true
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

        let footerDivider = NSBox()
        footerDivider.boxType = .custom
        footerDivider.borderWidth = 0
        footerDivider.fillColor = ChatPalette.seam.withAlphaComponent(0.45)

        let controls = NSStackView(views: [attach, shot, searchToggle, status, NSView(), olderButton, extensionsButton, key])
        let footer = NSStackView(views: [searchBar, errorRow, attachmentBar, quickActionBar, composer, controls])
        footer.orientation = .vertical
        footer.alignment = .leading
        footer.spacing = 7
        footer.edgeInsets = NSEdgeInsets(top: 8, left: 12, bottom: 9, right: 12)
        footer.setContentHuggingPriority(.required, for: .vertical)
        footer.setContentCompressionResistancePriority(.required, for: .vertical)
        for v in [body, tide, header, footerDivider, footer] { v.translatesAutoresizingMaskIntoConstraints = false; root.addSubview(v) }
        let heightConstraint = composer.heightAnchor.constraint(equalToConstant: 68)
        composerHeight = heightConstraint
        NSLayoutConstraint.activate([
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
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc private func chooseAttachments() {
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

    private func refreshQuickActionState() {
        for case let chip as ChatQuickActionChip in quickActionButtons.arrangedSubviews {
            chip.isEnabled = !(waiting && chip.requiresIdleChat)
        }
    }

    private func refreshAttachments() {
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

    func fit(to desktop: CGSize) {
        let preferred = preferredSize ?? frame.size
        let size = CGSize(width: min(desktop.width, max(contentMinSize.width, preferred.width)),
                          height: min(desktop.height, max(contentMinSize.height, preferred.height)))
        if frame.size != size { setContentSize(size) }
    }

    @objc private func refreshBackdrop() { contentView?.needsDisplay = true }

    func windowDidBecomeKey(_ notification: Notification) { refreshBackdrop() }
    func windowDidResignKey(_ notification: Notification) { refreshBackdrop() }

    func windowDidEndLiveResize(_ notification: Notification) {
        preferredSize = frame.size
        sizeChanged?(frame.size)
    }

    override func makeKeyAndOrderFront(_ sender: Any?) {
        lastInputAt = ProcessInfo.processInfo.systemUptime
        super.makeKeyAndOrderFront(sender)
        guard latencyTimer == nil, latencySession != nil else { return }
        latency.stringValue = "DeepSeek · 测量中"
        measureLatency()
        let timer = Timer(timeInterval: latencyInterval, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.measureLatency() }
        }
        latencyTimer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    private func measureLatency() {
        guard let session = latencySession else { return }
        if let latencyTask {
            latencyTask.cancel()
            latency.stringValue = "DeepSeek · 超时"
        }
        var request = URLRequest(url: DeepSeekConfig.pingURL, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 2)
        request.httpMethod = "HEAD"
        request.httpShouldHandleCookies = false
        latencyTask = Task { @MainActor [weak self] in
            let start = ProcessInfo.processInfo.systemUptime
            let value: String
            do {
                let (_, response) = try await session.data(for: request)
                guard response is HTTPURLResponse else { throw URLError(.badServerResponse) }
                let ms = Int(((ProcessInfo.processInfo.systemUptime - start) * 1000).rounded())
                value = "\(ms) ms"
            } catch {
                value = (error as? URLError)?.code == .timedOut ? "超时" : "未连接"
            }
            guard !Task.isCancelled else { return }
            self?.latency.stringValue = "DeepSeek · " + value
            self?.latencyTask = nil
        }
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
        return super.performKeyEquivalent(with: event)
    }

    @objc private func closeChatPanel() {
        if input.hasMarkedText() { input.unmarkText() }
        orderOut(nil)
    }

    private func refreshInput() {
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

    private var sentHistory: [String] = []
    private var historyCursor: Int?
    private var historyDraftBackup = ""
    private var applyingHistoryRecall = false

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

    private func stepInputHistory(_ delta: Int) -> Bool {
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
    @objc private func triggerScreenshot() { captureScreenshot?() }
    @objc private func triggerExport() { exportHistory?() }
    @objc private func triggerClear() { clearHistory?() }

    @objc private func toggleSearchBar() {
        if searchBar.isHidden {
            searchBar.isHidden = false
            makeFirstResponder(searchField)
        } else {
            closeSearchBar()
        }
    }

    @objc private func closeSearchBar() {
        searchField.stringValue = ""
        searchBar.isHidden = true
        if let results = searchHistory?("") {
            replaceMessages(with: results)
        }
        makeFirstResponder(input)
    }

    @objc private func runSearch() {
        guard let results = searchHistory?(searchField.stringValue) else { return }
        replaceMessages(with: results)
    }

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

    private func refreshWelcome() {
        welcome.isHidden = !messages.arrangedSubviews.isEmpty || !attachments.isEmpty || !errorRow.isHidden
    }

    override func orderOut(_ sender: Any?) {
        latencyTimer?.invalidate()
        latencyTimer = nil
        latencyTask?.cancel()
        latencyTask = nil
        stopVoice()
        super.orderOut(sender)
    }

    private func stopVoice() {
        speechTask?.cancel()
        speechTask = nil
        sound?.delegate = nil
        sound?.stop()
        sound = nil
        voiceButton?.show("speaker.wave.2", "用海星朗读这条回复")
        voiceButton = nil
    }

    func sound(_ sound: NSSound, didFinishPlaying finished: Bool) {
        guard self.sound === sound else { return }
        let button = voiceButton
        stopVoice()
        if !finished { button?.show("exclamationmark.circle", "播放中断，点击重试") }
    }

    @objc private func toggleVoice(_ button: ReplyVoiceButton) {
        let wasActive = voiceButton === button
        stopVoice()
        guard !wasActive, let synthesize else { return }
        if let previous = statusBeforeVoiceError, status.stringValue.hasPrefix("朗读失败 · ") {
            status.stringValue = previous
        }
        statusBeforeVoiceError = nil
        voiceButton = button
        button.show("xmark.circle", "正在合成，点击取消")
        speechTask = Task { @MainActor in
            do {
                let key = button.reply as NSString
                let data: Data
                if let cached = voiceCache.object(forKey: key) { data = cached as Data }
                else { data = try await synthesize(button.reply) }
                try Task.checkCancellation()
                guard let audio = NSSound(data: data) else { throw ExtensionError("无法读取这段语音。") }
                sound = audio
                audio.delegate = self
                guard audio.play() else { throw ExtensionError("无法播放，请检查音频输出设备。") }
                voiceCache.setObject(data as NSData, forKey: key, cost: data.count)
                button.show("stop.circle.fill", "停止朗读")
                speechTask = nil
            } catch {
                guard !Task.isCancelled else { return }
                stopVoice()
                let reason = error.localizedDescription
                button.show("exclamationmark.circle", reason + " 点击重试朗读。")
                statusBeforeVoiceError = status.stringValue
                status.stringValue = "朗读失败 · " + reason
            }
        }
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

    // MARK: - Streaming Reply Support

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

    private func showThinkingBubble(_ base: String) {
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

    private func hideThinkingBubble() {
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

    private func applyText(_ text: String, to label: NSTextField, isUser: Bool) {
        let baseFont = Self.messageFont
        if isUser {
            label.font = baseFont
            label.stringValue = text
        } else {
            label.font = baseFont
            label.allowsEditingTextAttributes = true
            label.attributedStringValue = MarkdownRenderer.render(text, baseFont: baseFont)
        }
        label.setAccessibilityLabel((isUser ? "你" : "大肥鱼") + "：" + text)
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
            button.layer?.cornerRadius = 7
            button.layer?.cornerCurve = .continuous
            button.layer?.backgroundColor = ChatPalette.codePaper.cgColor
            button.layer?.borderWidth = 1
            button.layer?.borderColor = ChatPalette.seam.cgColor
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
                button.layer?.borderColor = ChatPalette.seam.cgColor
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

    private func populateBiliCards(in stack: NSStackView, gap: NSLayoutConstraint, from text: String) {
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
    private func buildRow(
        name: String,
        text: String,
        prepend: Bool,
        showVoice: Bool,
        attachCards: Bool = true
    ) -> (row: NSView, label: NSTextField, cards: NSStackView, cardsGap: NSLayoutConstraint, voice: ReplyVoiceButton?, copy: ReplyCopyButton?) {
        let user = name == "你"
        welcome.isHidden = true
        let label = NSTextField(wrappingLabelWithString: "")
        label.isSelectable = true
        label.lineBreakMode = .byCharWrapping
        applyText(text, to: label, isUser: user)
        label.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        label.translatesAutoresizingMaskIntoConstraints = false

        let cards = NSStackView()
        cards.orientation = .vertical
        cards.alignment = .leading
        cards.spacing = 6
        cards.isHidden = true
        cards.translatesAutoresizingMaskIntoConstraints = false

        let bubble = NSBox()
        bubble.boxType = .custom
        bubble.borderWidth = 1
        bubble.borderColor = ChatPalette.seam
        bubble.fillColor = user ? ChatPalette.sky : ChatPalette.rice
        bubble.cornerRadius = 11
        let row = NSView()
        bubble.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(bubble)
        bubble.contentView!.addSubview(label)
        bubble.contentView!.addSubview(cards)
        bubble.contentViewMargins = .zero
        if prepend { messages.insertArrangedSubview(row, at: 0) } else { messages.addArrangedSubview(row) }
        let cardsGap = cards.topAnchor.constraint(equalTo: label.bottomAnchor, constant: 0)
        NSLayoutConstraint.activate([
            row.widthAnchor.constraint(equalTo: messages.widthAnchor, constant: -28),
            bubble.widthAnchor.constraint(lessThanOrEqualTo: row.widthAnchor, multiplier: 0.86),
            user ? bubble.trailingAnchor.constraint(equalTo: row.trailingAnchor) : bubble.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            bubble.topAnchor.constraint(equalTo: row.topAnchor),
            bubble.bottomAnchor.constraint(equalTo: row.bottomAnchor),
            label.leadingAnchor.constraint(equalTo: bubble.leadingAnchor, constant: 11),
            label.trailingAnchor.constraint(equalTo: bubble.trailingAnchor, constant: -11),
            label.topAnchor.constraint(equalTo: bubble.topAnchor, constant: 8),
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

    private func scrollToBottom() {
        let h = messages.bounds.height
        guard h > 0 else { return }
        messages.scrollToVisible(CGRect(x: 0, y: max(0, h - 1), width: 1, height: 1))
        updateScrollBottomButton()
    }

    @objc private func jumpToBottom() {
        scrollToBottom()
    }

    @objc private func handleScrollBoundsChanged() {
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

/// Compact native AppKit Bilibili video card rendered inside chat bubbles (shares BiliCoverCache thumbnails).
@MainActor
private final class ChatBiliVideoCardView: NSView {
    private let video: BiliSeenVideo
    private let thumbView = NSImageView()
    private let placeholderIcon = NSImageView()
    private var tracking: NSTrackingArea?

    init(video: BiliSeenVideo) {
        self.video = video
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = 9
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        updateColors()
        setupUI()
        loadCover()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.72).cgColor
            layer?.borderColor = ChatPalette.seam.cgColor
        }
    }

    private func setupUI() {
        let thumbBox = NSView()
        thumbBox.wantsLayer = true
        thumbBox.layer?.cornerRadius = 6
        thumbBox.layer?.cornerCurve = .continuous
        thumbBox.layer?.masksToBounds = true
        thumbBox.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
        thumbBox.translatesAutoresizingMaskIntoConstraints = false

        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        thumbBox.addSubview(thumbView)

        placeholderIcon.image = NSImage(systemSymbolName: "play.rectangle.fill", accessibilityDescription: nil)
        placeholderIcon.contentTintColor = .secondaryLabelColor
        placeholderIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        placeholderIcon.translatesAutoresizingMaskIntoConstraints = false
        thumbBox.addSubview(placeholderIcon)

        let tierLabel = makePill(
            text: video.tier.rawValue,
            bg: Self.tierColor(video.tier).withAlphaComponent(0.92)
        )
        thumbBox.addSubview(tierLabel)

        var constraints: [NSLayoutConstraint] = [
            thumbBox.widthAnchor.constraint(equalToConstant: 112),
            thumbBox.heightAnchor.constraint(equalToConstant: 68),
            thumbView.leadingAnchor.constraint(equalTo: thumbBox.leadingAnchor),
            thumbView.trailingAnchor.constraint(equalTo: thumbBox.trailingAnchor),
            thumbView.topAnchor.constraint(equalTo: thumbBox.topAnchor),
            thumbView.bottomAnchor.constraint(equalTo: thumbBox.bottomAnchor),
            placeholderIcon.centerXAnchor.constraint(equalTo: thumbBox.centerXAnchor),
            placeholderIcon.centerYAnchor.constraint(equalTo: thumbBox.centerYAnchor),
            tierLabel.leadingAnchor.constraint(equalTo: thumbBox.leadingAnchor, constant: 4),
            tierLabel.topAnchor.constraint(equalTo: thumbBox.topAnchor, constant: 4)
        ]

        if !video.durationText.isEmpty {
            let durLabel = makePill(text: video.durationText, bg: NSColor.black.withAlphaComponent(0.68))
            thumbBox.addSubview(durLabel)
            constraints += [
                durLabel.trailingAnchor.constraint(equalTo: thumbBox.trailingAnchor, constant: -4),
                durLabel.bottomAnchor.constraint(equalTo: thumbBox.bottomAnchor, constant: -4)
            ]
        }

        let titleField = NSTextField(wrappingLabelWithString: video.title)
        titleField.font = .systemFont(ofSize: 12, weight: .semibold)
        titleField.textColor = .labelColor
        titleField.maximumNumberOfLines = 2
        titleField.lineBreakMode = .byTruncatingTail
        titleField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        var metaParts: [String] = []
        if !video.upName.isEmpty { metaParts.append(video.upName) }
        if video.playCount > 0 { metaParts.append(BiliMarkdownExporter.formatPlayCount(video.playCount) + "播放") }
        let metaField = NSTextField(labelWithString: metaParts.joined(separator: " · "))
        metaField.font = .systemFont(ofSize: 10.5)
        metaField.textColor = .secondaryLabelColor
        metaField.lineBreakMode = .byTruncatingTail
        metaField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let snippetText = !video.oneLiner.isEmpty ? video.oneLiner : video.reason
        let snippetField = NSTextField(wrappingLabelWithString: snippetText)
        snippetField.font = .systemFont(ofSize: 10.5)
        snippetField.textColor = .secondaryLabelColor
        snippetField.maximumNumberOfLines = 1
        snippetField.lineBreakMode = .byTruncatingTail
        snippetField.isHidden = snippetText.isEmpty
        snippetField.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)

        let textStack = NSStackView(views: [titleField, metaField, snippetField])
        textStack.orientation = .vertical
        textStack.alignment = .leading
        textStack.spacing = 2
        textStack.translatesAutoresizingMaskIntoConstraints = false

        addSubview(thumbBox)
        addSubview(textStack)
        translatesAutoresizingMaskIntoConstraints = false

        constraints += [
            thumbBox.leadingAnchor.constraint(equalTo: leadingAnchor, constant: 6),
            thumbBox.topAnchor.constraint(equalTo: topAnchor, constant: 6),
            thumbBox.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6),
            textStack.leadingAnchor.constraint(equalTo: thumbBox.trailingAnchor, constant: 8),
            textStack.trailingAnchor.constraint(equalTo: trailingAnchor, constant: -8),
            textStack.centerYAnchor.constraint(equalTo: centerYAnchor),
            textStack.topAnchor.constraint(greaterThanOrEqualTo: topAnchor, constant: 6),
            textStack.bottomAnchor.constraint(lessThanOrEqualTo: bottomAnchor, constant: -6),
            heightAnchor.constraint(greaterThanOrEqualToConstant: 80)
        ]
        NSLayoutConstraint.activate(constraints)
        toolTip = "点击在浏览器打开：\(video.title)"
    }

    private func makePill(text: String, bg: NSColor) -> NSView {
        let box = NSView()
        box.wantsLayer = true
        box.layer?.cornerRadius = 4
        box.layer?.backgroundColor = bg.cgColor
        box.translatesAutoresizingMaskIntoConstraints = false
        let label = NSTextField(labelWithString: text)
        label.font = .systemFont(ofSize: 9.5, weight: .semibold)
        label.textColor = .white
        label.translatesAutoresizingMaskIntoConstraints = false
        box.addSubview(label)
        NSLayoutConstraint.activate([
            label.leadingAnchor.constraint(equalTo: box.leadingAnchor, constant: 4),
            label.trailingAnchor.constraint(equalTo: box.trailingAnchor, constant: -4),
            label.topAnchor.constraint(equalTo: box.topAnchor, constant: 1.5),
            label.bottomAnchor.constraint(equalTo: box.bottomAnchor, constant: -1.5)
        ])
        return box
    }

    private static func tierColor(_ tier: BiliVideoTier) -> NSColor {
        switch tier {
        case .worthWatching: return NSColor(red: 0.12, green: 0.62, blue: 0.36, alpha: 1)
        case .okay: return NSColor(red: 0.18, green: 0.48, blue: 0.78, alpha: 1)
        case .notWorth: return NSColor.secondaryLabelColor
        }
    }

    private func loadCover() {
        guard !video.coverURL.isEmpty else { return }
        BiliCoverCache.shared.fetchThumbnail(for: video.coverURL) { [weak self] image in
            guard let self, let image else { return }
            self.thumbView.image = Self.centerCropped(image, targetSize: NSSize(width: 224, height: 136))
            self.placeholderIcon.isHidden = true
        }
    }

    private static func centerCropped(_ source: NSImage, targetSize: NSSize) -> NSImage {
        let srcSize = source.size
        guard srcSize.width > 0, srcSize.height > 0 else { return source }
        let scale = max(targetSize.width / srcSize.width, targetSize.height / srcSize.height)
        let drawW = srcSize.width * scale
        let drawH = srcSize.height * scale
        let drawRect = NSRect(
            x: (targetSize.width - drawW) / 2,
            y: (targetSize.height - drawH) / 2,
            width: drawW,
            height: drawH
        )
        let result = NSImage(size: targetSize)
        result.lockFocus()
        NSGraphicsContext.current?.imageInterpolation = .high
        source.draw(in: drawRect, from: NSRect(origin: .zero, size: srcSize), operation: .copy, fraction: 1.0)
        result.unlockFocus()
        return result
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func resetCursorRects() {
        addCursorRect(bounds, cursor: .pointingHand)
    }

    override func mouseEntered(with event: NSEvent) {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = ChatPalette.ink.withAlphaComponent(0.65).cgColor
        }
    }

    override func mouseExited(with event: NSEvent) {
        updateColors()
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point), let url = video.webURL else { return }
        NSWorkspace.shared.open(url)
    }
}

func beside(_ pet: CGRect, size: CGSize, desktop: CGRect) -> CGPoint {
    let x = pet.midX > desktop.midX ? pet.midX - size.width : pet.midX
    let y = pet.maxY + size.height + 4 <= desktop.maxY ? pet.maxY + 4 : pet.minY - size.height - 4
    return bounded(CGPoint(x: x, y: y), size: size, area: desktop)
}
