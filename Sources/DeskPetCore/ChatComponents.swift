import AppKit
import UniformTypeIdentifiers

enum ChatPalette {
    static let paper = color(0xF0F6F9, 0x192533)
    static let rice = color(0xFFFEFA, 0x253645)
    static let sky = color(0xD8E9FF, 0x294669, contrast: (0xC4DCFA, 0x31527A))
    static let seam = color(0xBED1DE, 0x536879, contrast: (0x6F8597, 0x9AB0C2))
    static let ocean = color(0x38598D, 0x2A4469, contrast: (0x24426F, 0x1D3354))
    static let ink = color(0x30578B, 0xA8CCFA, contrast: (0x1B3B66, 0xD3E6FF))
    static let balloonPaper = color(0xFFF9E6, 0x1C2D42)
    static let balloonText = color(0x293B61, 0xFFF7E8, contrast: (0x101C36, 0xFFFFFF))
    static let codePaper = color(0xE8F0F7, 0x1E2F42, contrast: (0xDCE7F1, 0x23374D))

    typealias Variants = (light: Int, dark: Int, contrast: (light: Int, dark: Int)?)

    /// Light/dark pair, plus optional stronger variants used when the user turns on Increase Contrast.
    private static func color(_ light: Int, _ dark: Int, contrast: (light: Int, dark: Int)? = nil) -> NSColor {
        let variants: Variants = (light, dark, contrast)
        return NSColor(name: nil) { appearance in
            let match = appearance.bestMatch(from: [.aqua, .darkAqua, .accessibilityHighContrastAqua, .accessibilityHighContrastDarkAqua])
            let rgb = rgb(variants, for: match)
            return NSColor(srgbRed: CGFloat(rgb >> 16) / 255, green: CGFloat(rgb >> 8 & 255) / 255,
                           blue: CGFloat(rgb & 255) / 255, alpha: 1)
        }
    }

    static func rgb(_ variants: Variants, for appearance: NSAppearance.Name?) -> Int {
        switch appearance {
        case .accessibilityHighContrastDarkAqua: return variants.contrast?.dark ?? variants.dark
        case .accessibilityHighContrastAqua: return variants.contrast?.light ?? variants.light
        case .darkAqua: return variants.dark
        default: return variants.light
        }
    }
}

final class MessageList: NSStackView {
    override var isFlipped: Bool { true }
}

/// Frosted backdrop behind the chat: a behind-window blur tinted with `paper`. Opaque paper when the window
/// is inactive or the user turned on Reduce Transparency.
final class ChatBackdropView: NSVisualEffectView {
    private let tint = NSView()
    private var translucent = false

    init() {
        super.init(frame: .zero)
        material = .popover
        blendingMode = .behindWindow
        state = .active
        maskImage = Self.roundedMask(radius: DeskPetTheme.Radius.window)
        tint.wantsLayer = true
        tint.autoresizingMask = [.width, .height]
        addSubview(tint)
        setAccessibilityElement(false)
        refreshTint()
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func layout() {
        super.layout()
        tint.frame = bounds
    }

    func refresh(translucent: Bool) {
        self.translucent = translucent
        state = translucent ? .active : .inactive
        refreshTint()
    }

    /// Runs `body` with the tint fully opaque (window snapshots can't capture the live blur).
    func withOpaqueTint(_ body: () -> Void) {
        let saved = translucent
        translucent = false
        refreshTint()
        body()
        translucent = saved
        refreshTint()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        refreshTint()
    }

    private func refreshTint() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            tint.layer?.backgroundColor = ChatPalette.paper.withAlphaComponent(translucent ? 0.8 : 1).cgColor
        }
    }

    private static func roundedMask(radius: CGFloat) -> NSImage {
        let edge = radius * 2 + 1
        let image = NSImage(size: NSSize(width: edge, height: edge), flipped: false) { rect in
            NSColor.black.setFill()
            NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
            return true
        }
        image.capInsets = NSEdgeInsets(top: radius, left: radius, bottom: radius, right: radius)
        image.resizingMode = .stretch
        return image
    }
}

final class AttachmentDropView: NSView {
    var onAppearanceChanged: (() -> Void)?

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.borderColor = DeskPetTheme.Palette.border.cgColor
        }
        onAppearanceChanged?()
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

struct ChatQuickAction: Sendable {
    let title: String
    let symbol: String
    let toolTip: String
    let requiresIdleChat: Bool
    let action: @MainActor () -> Void
}

@MainActor
final class ChatQuickActionChip: NSButton {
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
        layer?.cornerRadius = 12.5 // capsule: half of the 25 pt chip height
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
            layer?.borderColor = (hovered ? ChatPalette.ink.withAlphaComponent(0.65) : DeskPetTheme.Palette.border).cgColor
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
