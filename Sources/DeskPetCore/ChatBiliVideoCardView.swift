import AppKit
import UniformTypeIdentifiers

/// Compact native AppKit Bilibili video card rendered inside chat bubbles (shares BiliCoverCache thumbnails).
@MainActor
final class ChatBiliVideoCardView: NSView {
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
