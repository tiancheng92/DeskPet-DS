import AppKit
import UniformTypeIdentifiers

/// Compact native AppKit Bilibili video card rendered inside chat bubbles (shares BiliCoverCache thumbnails).
@MainActor
final class ChatBiliVideoCardView: NSView {
    private let video: BiliSeenVideo
    private let thumbView = NSImageView()
    private let placeholderIcon = NSImageView()
    private var tracking: NSTrackingArea?
    private var hovered = false
    private var coverRequested = false
    private let thumbBox = NSView()
    /// Pills keep their dynamic colors so layer colors can be re-resolved when the appearance changes.
    private var pills: [(view: NSView, color: NSColor)] = []

    init(video: BiliSeenVideo) {
        self.video = video
        super.init(frame: .zero)
        wantsLayer = true
        layer?.cornerRadius = DeskPetTheme.Radius.sm
        layer?.cornerCurve = .continuous
        layer?.borderWidth = 1
        setupUI()
        setupAccessibility()
        updateColors()
    }

    required init?(coder: NSCoder) { nil }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        updateColors()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        // Only fetch the cover once the card is actually on screen (history pages build many cards at once).
        if window != nil { loadCover() }
    }

    private func updateColors() {
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layer?.backgroundColor = NSColor.controlBackgroundColor.withAlphaComponent(0.72).cgColor
            layer?.borderColor = (hovered ? ChatPalette.ink.withAlphaComponent(0.65) : DeskPetTheme.Palette.border).cgColor
            thumbBox.layer?.backgroundColor = NSColor.labelColor.withAlphaComponent(0.08).cgColor
            for pill in pills { pill.view.layer?.backgroundColor = pill.color.cgColor }
        }
    }

    private func setupAccessibility() {
        setAccessibilityElement(true)
        setAccessibilityRole(.button)
        var parts = ["B 站视频：\(video.title)", video.tier.rawValue]
        if !video.upName.isEmpty { parts.append("UP 主 \(video.upName)") }
        if !video.durationText.isEmpty { parts.append("时长 \(video.durationText)") }
        setAccessibilityLabel(parts.joined(separator: "，"))
        setAccessibilityHelp("在浏览器打开")
    }

    private func open() {
        guard let url = video.webURL else { return }
        NSWorkspace.shared.open(url)
    }

    override func accessibilityPerformPress() -> Bool {
        guard video.webURL != nil else { return false }
        open()
        return true
    }

    // Keyboard: focusable with Full Keyboard Access (like native buttons); Space / Return opens.
    override var acceptsFirstResponder: Bool { NSApp.isFullKeyboardAccessEnabled }
    override var canBecomeKeyView: Bool { NSApp.isFullKeyboardAccessEnabled }

    override func keyDown(with event: NSEvent) {
        if event.modifierFlags.intersection([.command, .control, .option]).isEmpty, [49, 36, 76].contains(event.keyCode) {
            open()
        } else {
            super.keyDown(with: event)
        }
    }

    override var focusRingMaskBounds: NSRect { bounds }

    override func drawFocusRingMask() {
        NSBezierPath(roundedRect: bounds, xRadius: DeskPetTheme.Radius.sm, yRadius: DeskPetTheme.Radius.sm).fill()
    }

    private func setupUI() {
        thumbBox.wantsLayer = true
        thumbBox.layer?.cornerRadius = DeskPetTheme.Radius.xs
        thumbBox.layer?.cornerCurve = .continuous
        thumbBox.layer?.masksToBounds = true
        thumbBox.translatesAutoresizingMaskIntoConstraints = false

        thumbView.imageScaling = .scaleProportionallyUpOrDown
        thumbView.translatesAutoresizingMaskIntoConstraints = false
        thumbBox.addSubview(thumbView)

        placeholderIcon.image = NSImage(systemSymbolName: "play.rectangle.fill", accessibilityDescription: nil)
        placeholderIcon.contentTintColor = .secondaryLabelColor
        placeholderIcon.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 18, weight: .regular)
        placeholderIcon.translatesAutoresizingMaskIntoConstraints = false
        thumbBox.addSubview(placeholderIcon)
        for view in [thumbView, placeholderIcon] { view.setAccessibilityElement(false) }

        let tierLabel = makePill(text: video.tier.rawValue, bg: DeskPetTheme.Palette.tier(video.tier))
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
        box.translatesAutoresizingMaskIntoConstraints = false
        pills.append((box, bg))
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

    private func loadCover() {
        guard !coverRequested, !video.coverURL.isEmpty else { return }
        coverRequested = true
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
        // Render once into a 2x bitmap: a drawing-handler NSImage re-crops and resamples the cover on every redraw.
        let scaleFactor: CGFloat = 2
        let pixelW = max(1, Int((targetSize.width * scaleFactor).rounded())), pixelH = max(1, Int((targetSize.height * scaleFactor).rounded()))
        guard let cg = source.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let ctx = CGContext(data: nil, width: pixelW, height: pixelH, bitsPerComponent: 8, bytesPerRow: 0,
                                  space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(),
                                  bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        else { return source }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: drawRect.minX * scaleFactor, y: drawRect.minY * scaleFactor,
                                width: drawRect.width * scaleFactor, height: drawRect.height * scaleFactor))
        guard let rendered = ctx.makeImage() else { return source }
        return NSImage(cgImage: rendered, size: targetSize)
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
        hovered = true
        updateColors()
    }

    override func mouseExited(with event: NSEvent) {
        hovered = false
        updateColors()
    }

    override func mouseUp(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)
        guard bounds.contains(point) else { return }
        open()
    }
}
