import AppKit
import CoreVideo
import QuartzCore

/// Shows decoded movie frames by handing their IOSurfaces straight to Core Animation, which the window server
/// composites. Nothing is rendered in-process: drawing the character with Metal kept ~180 MB of GPU driver working
/// memory alive for as long as the pet animated, and `nextDrawable()` could block the main thread.
///
/// Frames must be premultiplied 32BGRA with clean edges; the movies are defringed offline (`Scripts/interpolate-mov.swift`),
/// so no per-pixel shader is needed. Each surface is tagged with the colour space of the screen the pet is on, so the
/// window server's colour matching is an identity and values reach the display exactly as decoded — what the previous
/// Metal layer (no colour space = no matching) did. Untagged surfaces would be treated as sRGB and converted.
@MainActor
final class PetFrameView: NSView {
    struct Transform: Equatable {
        var panelSize: CGSize
        var canvasRect: CGRect
        var canvasSize: CGSize
        var position: CGPoint
        var xScale: CGFloat
        var yScale: CGFloat
        var rotation: CGFloat
        var alpha: CGFloat = 1.0
        var hydroGlow: CGFloat = 0.0
    }

    /// One placed frame: a container carrying the geometry, the image, and the hydro-blink tint masked by the image.
    private final class FrameStack {
        let container = CALayer()
        let image = CALayer()
        let glow = CALayer()
        let glowMask = CALayer()
        /// Geometry last applied, so steady playback (most frames) only swaps `contents` in the commit.
        var placed: (transform: Transform, opacity: CGFloat)?

        init() {
            for layer in [container, image, glow, glowMask] {
                layer.actions = PetFrameView.noActions
                layer.contentsGravity = .resize
            }
            container.allowsGroupOpacity = true
            container.addSublayer(image)
            container.addSublayer(glow)
            glow.backgroundColor = CGColor(srgbRed: 0.54, green: 0.90, blue: 1.0, alpha: 1)
            glow.mask = glowMask
            glow.isHidden = true
        }

        func clear() {
            image.contents = nil
            glowMask.contents = nil
            container.isHidden = true
            placed = nil
        }
    }

    nonisolated(unsafe) static let noActions: [String: any CAAction] = [
        "contents": NSNull(), "bounds": NSNull(), "position": NSNull(), "anchorPoint": NSNull(), "transform": NSNull(),
        "opacity": NSNull(), "hidden": NSNull(), "frame": NSNull(), "sublayers": NSNull(), "backgroundColor": NSNull()
    ]

    private let current = FrameStack()
    private let outgoing = FrameStack()
    /// The window server may still be compositing the previous commits; holding the last few pixel buffers keeps their
    /// decoder pools from recycling a surface that is on screen.
    private var onScreen: [CVPixelBuffer] = []
    private static let retainedBuffers = 3

    /// Property list of the current screen's colour space (see `surface(of:)`); nil until the view is on a screen.
    private var screenColorSpace: CFPropertyList?
    private var screenObservers: [NSObjectProtocol] = []

    static func make() -> PetFrameView? { PetFrameView(frame: .zero) }

    override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        let root = CALayer()
        root.actions = Self.noActions
        layer = root
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        root.addSublayer(outgoing.container)
        root.addSublayer(current.container)
        outgoing.clear()
        current.clear()
    }

    required init?(coder: NSCoder) { nil }

    override var isFlipped: Bool { false }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        for observer in screenObservers { NotificationCenter.default.removeObserver(observer) }
        screenObservers.removeAll()
        refreshScreenColorSpace()
        guard let window else { return }
        let refresh: @Sendable (Notification) -> Void = { [weak self] _ in
            MainActor.assumeIsolated { self?.refreshScreenColorSpace() }
        }
        screenObservers = [
            NotificationCenter.default.addObserver(forName: NSWindow.didChangeScreenNotification, object: window, queue: .main, using: refresh),
            NotificationCenter.default.addObserver(forName: NSScreen.colorSpaceDidChangeNotification, object: nil, queue: .main, using: refresh),
            NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main, using: refresh)
        ]
    }

    private func refreshScreenColorSpace() {
        screenColorSpace = (window?.screen ?? NSScreen.main)?.colorSpace?.cgColorSpace?.copyPropertyList()
    }
    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Releases everything but the frame on screen.
    func flushCache() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        outgoing.clear()
        CATransaction.commit()
        if onScreen.count > 1 { onScreen = Array(onScreen.suffix(1)) }
    }

    @discardableResult
    func draw(
        pixelBuffer: CVPixelBuffer,
        transform: Transform,
        blendFrom: (pixelBuffer: CVPixelBuffer, transform: Transform, weight: Float)? = nil
    ) -> Bool {
        guard transform.panelSize.width > 0, transform.panelSize.height > 0,
              let surface = taggedSurface(of: pixelBuffer) else { return false }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        place(current, contents: surface, transform: transform, opacity: transform.alpha, glow: transform.hydroGlow)
        // Crossfade: the outgoing frame fades out *underneath* the incoming one, which is fully opaque from the first
        // frame, so overlapping opaque areas never dip in alpha and only the parts the new pose no longer covers fade.
        if let blendFrom, blendFrom.weight > 0.001, let fromSurface = taggedSurface(of: blendFrom.pixelBuffer) {
            place(outgoing, contents: fromSurface, transform: blendFrom.transform,
                  opacity: blendFrom.transform.alpha * CGFloat(blendFrom.weight), glow: 0)
            retain(blendFrom.pixelBuffer)
        } else if !outgoing.container.isHidden {
            outgoing.clear()
        }
        retain(pixelBuffer)
        return true
    }

    private func retain(_ buffer: CVPixelBuffer) {
        if onScreen.last === buffer { return }
        onScreen.append(buffer)
        if onScreen.count > Self.retainedBuffers { onScreen.removeFirst(onScreen.count - Self.retainedBuffers) }
    }

    /// Same placement as the former Metal vertex math: the canvas rect is laid out around the sprite position, then
    /// scaled (x/y) and rotated about that position.
    private func place(_ stack: FrameStack, contents: IOSurface, transform t: Transform, opacity: CGFloat, glow: CGFloat) {
        if let placed = stack.placed, placed.transform == t, placed.opacity == opacity, !stack.container.isHidden {
            // Same placement as the previous frame: only the image changes (the common case while a clip plays).
            if stack.image.contents as AnyObject? !== contents { stack.image.contents = contents }
            if glow > 0.001, stack.glowMask.contents as AnyObject? !== contents { stack.glowMask.contents = contents }
            return
        }
        let pw = t.panelSize.width, ph = t.panelSize.height
        let cw = t.canvasSize.width, ch = t.canvasSize.height
        let rect = t.canvasRect
        let x0 = (rect.minX - cw * 0.5) * (pw / cw), x1 = (rect.maxX - cw * 0.5) * (pw / cw)
        let y0 = (rect.minY - ch * 0.5) * (ph / ch), y1 = (rect.maxY - ch * 0.5) * (ph / ch)
        let width = x1 - x0, height = y1 - y0
        guard width > 0, height > 0 else { stack.clear(); return }
        let container = stack.container
        container.isHidden = false
        container.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        container.anchorPoint = CGPoint(x: -x0 / width, y: -y0 / height)
        container.position = t.position
        container.setAffineTransform(CGAffineTransform(rotationAngle: t.rotation).scaledBy(x: t.xScale, y: t.yScale))
        container.opacity = Float(max(0, min(1, opacity)))
        stack.image.frame = container.bounds
        stack.image.contents = contents
        stack.placed = (t, opacity)
        if glow > 0.001 {
            stack.glow.isHidden = false
            stack.glow.frame = container.bounds
            stack.glowMask.frame = stack.glow.bounds
            stack.glowMask.contents = contents
            stack.glow.opacity = Float(min(1, glow))
        } else if !stack.glow.isHidden {
            stack.glow.isHidden = true
            stack.glowMask.contents = nil
        }
    }

    /// The buffer's IOSurface tagged with the screen's colour space. Decoded frames arrive tagged "Composite NTSC" (and
    /// the decoder re-tags pooled surfaces on every frame); cropped cache copies are untagged. Either way Core Animation
    /// would colour-match them — NTSC→display shifts values by ~9/255, untagged is treated as sRGB→display — whereas the
    /// app has always shown the decoded values unmatched.
    private func taggedSurface(of buffer: CVPixelBuffer) -> IOSurface? {
        guard let surface = CVPixelBufferGetIOSurface(buffer)?.takeUnretainedValue() else { return nil }
        if CVBufferCopyAttachment(buffer, kCVImageBufferCGColorSpaceKey, nil) != nil {
            CVBufferRemoveAllAttachments(buffer)
            IOSurfaceRemoveAllValues(surface)
        }
        if let screenColorSpace { IOSurfaceSetValue(surface, kIOSurfaceColorSpace, screenColorSpace) }
        return surface
    }
}
