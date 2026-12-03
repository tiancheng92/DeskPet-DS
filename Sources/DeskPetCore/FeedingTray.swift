import AppKit

@MainActor
private final class ThemedLayerView: NSView {
    private let style: () -> (fill: NSColor, border: NSColor, radius: CGFloat, borderWidth: CGFloat)

    init(frame: NSRect = .zero, style: @escaping () -> (fill: NSColor, border: NSColor, radius: CGFloat, borderWidth: CGFloat)) {
        self.style = style
        super.init(frame: frame)
        wantsLayer = true
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }

    override func updateLayer() {
        let s = style()
        layer?.cornerRadius = s.radius
        layer?.cornerCurve = .continuous
        layer?.backgroundColor = s.fill.cgColor
        layer?.borderWidth = s.borderWidth
        layer?.borderColor = s.border.cgColor
    }
}

@MainActor
private final class DragGhostPanel: NSPanel {
    private let badge = NSTextField(labelWithString: "")

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 64, height: 64),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        ignoresMouseEvents = true
        level = .screenSaver
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = ThemedLayerView(frame: NSRect(x: 0, y: 0, width: 64, height: 64)) {
            (ChatPalette.balloonPaper.withAlphaComponent(0.95), ChatPalette.ink, 32, 2)
        }
        badge.font = .systemFont(ofSize: 34)
        badge.alignment = .center
        badge.frame = NSRect(x: 0, y: 12, width: 64, height: 42)
        root.addSubview(badge)
        contentView = root
    }

    func show(_ snack: SnackItem, at screenPoint: CGPoint) {
        badge.stringValue = snack.emoji
        setFrameOrigin(CGPoint(x: screenPoint.x - 32, y: screenPoint.y - 32))
        orderFrontRegardless()
    }
}

@MainActor
private final class SnackCardView: NSView {
    let snack: SnackItem
    var onQuickFeed: ((SnackItem) -> Void)?
    var onDragStart: ((SnackItem, CGPoint) -> Void)?
    var onDragMove: ((SnackItem, CGPoint) -> Void)?
    var onDragEnd: ((SnackItem, CGPoint) -> Void)?
    private var dragging = false
    private var hovered = false
    private var tracking: NSTrackingArea?

    init(snack: SnackItem) {
        self.snack = snack
        super.init(frame: .zero)
        wantsLayer = true

        let emoji = NSTextField(labelWithString: snack.emoji)
        emoji.font = .systemFont(ofSize: 28)
        emoji.alignment = .center
        let title = NSTextField(labelWithString: snack.title)
        title.font = .systemFont(ofSize: 12, weight: .medium)
        title.textColor = ChatPalette.ink
        title.alignment = .center

        let stack = NSStackView(views: [emoji, title])
        stack.orientation = .vertical
        stack.spacing = 2
        stack.translatesAutoresizingMaskIntoConstraints = false
        addSubview(stack)
        NSLayoutConstraint.activate([
            stack.centerXAnchor.constraint(equalTo: centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: centerYAnchor),
            widthAnchor.constraint(equalToConstant: 72),
            heightAnchor.constraint(equalToConstant: 72)
        ])
        toolTip = "点击直接投喂「\(snack.title)」，或拖到大肥鱼身上（亲密度 +1）"
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        setAccessibilityLabel("投喂" + snack.title)
        setAccessibilityHelp("亲密度 +1；也可以拖到大肥鱼身上")
    }

    // Keyboard & VoiceOver: Tab focuses a card (with Full Keyboard Access, like native buttons),
    // Space / Return feeds, VoiceOver "press" feeds.
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }

    override func becomeFirstResponder() -> Bool {
        needsDisplay = true
        return super.becomeFirstResponder()
    }

    override func resignFirstResponder() -> Bool {
        needsDisplay = true
        return super.resignFirstResponder()
    }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty,
           [49, 36, 76].contains(event.keyCode) { // Space, Return, keypad Enter
            onQuickFeed?(snack)
        } else {
            super.keyDown(with: event)
        }
    }

    override func accessibilityPerformPress() -> Bool {
        onQuickFeed?(snack)
        return true
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: DeskPetTheme.Radius.md, yRadius: DeskPetTheme.Radius.md).fill()
    }

    required init?(coder: NSCoder) { nil }

    override var wantsUpdateLayer: Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? {
        let local = convert(point, from: superview)
        return bounds.contains(local) ? self : nil
    }

    override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let tracking { removeTrackingArea(tracking) }
        let area = NSTrackingArea(rect: bounds, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self, userInfo: nil)
        addTrackingArea(area)
        tracking = area
    }

    override func mouseEntered(with event: NSEvent) {
        hovered = true
        needsDisplay = true
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        needsDisplay = true
    }

    override func updateLayer() {
        layer?.cornerRadius = DeskPetTheme.Radius.md
        layer?.cornerCurve = .continuous
        layer?.borderWidth = hovered ? 1.8 : 1.5
        layer?.borderColor = (hovered ? ChatPalette.ocean : DeskPetTheme.Palette.border).cgColor
        layer?.backgroundColor = (hovered ? DeskPetTheme.Palette.fillSubtle : ChatPalette.rice).cgColor
    }

    override func mouseDown(with event: NSEvent) {
        dragging = true
        let startLocation = NSEvent.mouseLocation
        var startedDrag = false
        alphaValue = 0.72
        guard let window else { return }
        while dragging {
            guard let next = window.nextEvent(matching: [.leftMouseDragged, .leftMouseUp, .keyDown]) else { continue }
            switch next.type {
            case .leftMouseDragged:
                let current = NSEvent.mouseLocation
                if !startedDrag && hypot(current.x - startLocation.x, current.y - startLocation.y) >= 6 {
                    startedDrag = true
                    alphaValue = 0.50
                    onDragStart?(snack, current)
                }
                if startedDrag {
                    onDragMove?(snack, current)
                }
            case .leftMouseUp:
                dragging = false
                alphaValue = 1
                let current = NSEvent.mouseLocation
                if startedDrag {
                    onDragEnd?(snack, current)
                } else {
                    let local = convert(next.locationInWindow, from: nil)
                    if bounds.insetBy(dx: -8, dy: -8).contains(local) {
                        onQuickFeed?(snack)
                    }
                }
            case .keyDown where next.keyCode == 53:
                dragging = false
                alphaValue = 1
                if startedDrag {
                    onDragEnd?(snack, CGPoint(x: -10000, y: -10000))
                }
            default:
                break
            }
        }
    }
}

@MainActor
final class FeedingTrayPanel: NSPanel {
    var onQuickFeed: ((SnackItem) -> Void)?
    var onDragMove: ((SnackItem, CGPoint) -> Void)?
    var onDragCancel: (() -> Void)?
    var onDropOnPet: ((SnackItem, CGPoint) -> Bool)?
    private let ghost = DragGhostPanel()
    private let titleLabel = NSTextField(labelWithString: "点击或拖拽投喂大肥鱼")
    private let bondLabel = NSTextField(labelWithString: "")
    private let bondTrack = ThemedLayerView { (DeskPetTheme.Palette.borderSubtle, .clear, 2.5, 0) }
    private let bondFill = ThemedLayerView { (ChatPalette.ocean, .clear, 2.5, 0) }
    private var bondFillWidth: NSLayoutConstraint?

    override var canBecomeKey: Bool { true }

    init() {
        super.init(contentRect: NSRect(x: 0, y: 0, width: 500, height: 148),
                   styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        title = "投喂大肥鱼"
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        isMovableByWindowBackground = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]

        let root = ThemedLayerView {
            (ChatPalette.balloonPaper, ChatPalette.ink, DeskPetTheme.Radius.lg, 1.5)
        }

        titleLabel.font = DeskPetTheme.Font.sectionTitle
        titleLabel.textColor = ChatPalette.ink
        bondLabel.font = DeskPetTheme.Font.caption
        bondLabel.textColor = .secondaryLabelColor

        let close = PetCloseButton(style: .surface, label: "关闭投喂托盘", target: self, action: #selector(dismissTray))
        close.toolTip = "关闭投喂托盘（Esc）"

        let header = NSStackView(views: [titleLabel, NSView(), bondLabel, close])
        header.orientation = .horizontal
        header.alignment = .centerY
        header.spacing = 6

        let cards = SnackItem.allCases.map { snack -> SnackCardView in
            let card = SnackCardView(snack: snack)
            card.onQuickFeed = { [weak self] item in
                self?.onQuickFeed?(item)
            }
            card.onDragStart = { [weak self] item, point in
                self?.ghost.show(item, at: point)
            }
            card.onDragMove = { [weak self] item, point in
                guard let self else { return }
                ghost.show(item, at: point)
                onDragMove?(item, point)
            }
            card.onDragEnd = { [weak self] item, point in
                guard let self else { return }
                ghost.orderOut(nil)
                onDragCancel?()
                _ = onDropOnPet?(item, point)
            }
            return card
        }

        let row = NSStackView(views: cards)
        row.orientation = .horizontal
        row.spacing = 8

        bondTrack.translatesAutoresizingMaskIntoConstraints = false
        bondFill.translatesAutoresizingMaskIntoConstraints = false
        bondTrack.addSubview(bondFill)
        let fillW = bondFill.widthAnchor.constraint(equalToConstant: 24)
        bondFillWidth = fillW
        NSLayoutConstraint.activate([
            bondTrack.heightAnchor.constraint(equalToConstant: 5),
            bondFill.leadingAnchor.constraint(equalTo: bondTrack.leadingAnchor),
            bondFill.topAnchor.constraint(equalTo: bondTrack.topAnchor),
            bondFill.bottomAnchor.constraint(equalTo: bondTrack.bottomAnchor),
            fillW
        ])

        let stack = NSStackView(views: [header, bondTrack, row])
        stack.orientation = .vertical
        stack.alignment = .leading
        stack.spacing = 9
        stack.edgeInsets = NSEdgeInsets(top: 12, left: 14, bottom: 14, right: 14)
        stack.translatesAutoresizingMaskIntoConstraints = false
        root.addSubview(stack)
        NSLayoutConstraint.activate([
            stack.leadingAnchor.constraint(equalTo: root.leadingAnchor),
            stack.trailingAnchor.constraint(equalTo: root.trailingAnchor),
            stack.topAnchor.constraint(equalTo: root.topAnchor),
            stack.bottomAnchor.constraint(equalTo: root.bottomAnchor),
            header.widthAnchor.constraint(equalTo: row.widthAnchor),
            bondTrack.widthAnchor.constraint(equalTo: row.widthAnchor)
        ])
        contentView = root
        autorecalculatesKeyViewLoop = true
    }

    func update(affection: AffectionState) {
        let tier = affection.tier
        if let next = tier.nextPoints {
            bondLabel.stringValue = "Lv.\(tier.level) \(tier.title) · ♥\(affection.points)/\(next)"
            let frac = min(1, max(0.06, CGFloat(affection.points - tier.minPoints) / CGFloat(max(1, next - tier.minPoints))))
            let fullWidth = max(240, bondTrack.bounds.width > 10 ? bondTrack.bounds.width : CGFloat(SnackItem.allCases.count * 72 + (SnackItem.allCases.count - 1) * 8))
            bondFillWidth?.constant = (fullWidth * frac).rounded()
        } else {
            bondLabel.stringValue = "Lv.\(tier.level) \(tier.title) · ♥\(affection.points) 已满级"
            let fullWidth = max(240, bondTrack.bounds.width > 10 ? bondTrack.bounds.width : CGFloat(SnackItem.allCases.count * 72 + (SnackItem.allCases.count - 1) * 8))
            bondFillWidth?.constant = fullWidth
        }
    }

    @discardableResult
    func present(on desktop: CGRect, affection: AffectionState) -> CGRect {
        update(affection: affection)
        contentView?.layoutSubtreeIfNeeded()
        if let fit = contentView?.fittingSize, fit.width > 0, fit.height > 0 {
            setContentSize(fit)
            update(affection: affection)
        }
        let size = frame.size
        let origin = bounded(CGPoint(x: desktop.maxX - size.width - 18, y: desktop.minY + 18), size: size, area: desktop)
        setFrameOrigin(origin)
        deskPetFadeIn()
        return CGRect(origin: origin, size: size)
    }

    @objc func dismissTray() {
        ghost.orderOut(nil)
        onDragCancel?()
        deskPetFadeOut()
    }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53 {
            dismissTray()
            return
        }
        super.sendEvent(event)
    }
}
