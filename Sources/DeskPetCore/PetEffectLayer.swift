import AppKit
import QuartzCore

/// Core Animation host for the pet's transient particle effects (stroke hearts, sparkles, score labels, blink portal).
///
/// Effects are plain `CAShapeLayer` / `CATextLayer` trees animated by keyframe groups, so the window server composites
/// them and nothing renders through Metal in-process. The view sits above the character views, never hit-tests and
/// uses the same bottom-left, panel-local coordinates as the SpriteKit scene.
@MainActor
final class PetEffectView: NSView {
    /// Root layer of every effect still on screen, oldest first.
    private(set) var liveEffects: [CALayer] = []
    /// True while any effect is alive (from `add` until its last keyframe has played and the layer was removed).
    var isAnimating: Bool { !liveEffects.isEmpty }
    /// Called once each time the last live effect is removed.
    var onIdle: (() -> Void)?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layerContentsRedrawPolicy = .never
        autoresizingMask = [.width, .height]
    }

    required init?(coder: NSCoder) { nil }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    /// Puts the view on top of `container`, sized to it. Idempotent; cheap when already attached and topmost.
    func attach(to container: NSView?) {
        guard let container, superview !== container || container.subviews.last !== self else { return }
        frame = container.bounds
        container.addSubview(self, positioned: .above, relativeTo: nil)
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        let scale = backingScale
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for effect in liveEffects { Self.setContentsScale(scale, on: effect) }
        CATransaction.commit()
    }

    private var backingScale: CGFloat { window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2 }

    private static func setContentsScale(_ scale: CGFloat, on layer: CALayer) {
        layer.contentsScale = scale
        for sublayer in layer.sublayers ?? [] { setContentsScale(scale, on: sublayer) }
    }

    /// Plays `effect` on `content` (drawn around its own origin) and removes it once the timeline ends.
    /// `zPosition` orders effects like the old SpriteKit `zPosition`s.
    func add(_ content: CALayer, _ effect: PetEffect, zPosition: CGFloat) {
        guard let root = layer else { return }
        let duration = effect.duration
        // `mover` carries position, opacity and rotation; `content` carries scale, so the transforms never fight.
        let mover = CALayer()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        mover.bounds = .zero
        mover.position = effect.position.initial
        mover.zPosition = zPosition
        mover.opacity = 0 // Every effect ends fully faded; the animation supplies all visible values.
        content.position = .zero
        mover.addSublayer(content)
        Self.setContentsScale(backingScale, on: mover)
        root.addSublayer(mover)
        if let group = Self.group([effect.position.animation(duration: duration),
                                   effect.opacity.animation(duration: duration),
                                   effect.rotation.animation(duration: duration)], duration: duration) {
            mover.add(group, forKey: "effect")
        }
        if let group = Self.group([effect.scale.animation(duration: duration)], duration: duration) {
            content.add(group, forKey: "effect")
        }
        CATransaction.commit()
        liveEffects.append(mover)
        // Removal is time-based rather than delegate-based so it also happens while the panel is hidden/occluded.
        // A run-loop timer in the common modes (not a Task / main-queue job) keeps firing during event tracking and
        // nested run loops.
        let id = ObjectIdentifier(mover)
        let timer = Timer(timeInterval: duration + 0.05, repeats: false) { [weak self] _ in
            MainActor.assumeIsolated { self?.remove(id) }
        }
        RunLoop.main.add(timer, forMode: .common)
    }

    private func remove(_ id: ObjectIdentifier) {
        guard let index = liveEffects.firstIndex(where: { ObjectIdentifier($0) == id }) else { return }
        liveEffects.remove(at: index).removeFromSuperlayer()
        if liveEffects.isEmpty { onIdle?() }
    }

    private static func group(_ animations: [CAAnimation?], duration: Double) -> CAAnimationGroup? {
        let animations = animations.compactMap { $0 }
        guard !animations.isEmpty else { return nil }
        let group = CAAnimationGroup()
        group.animations = animations
        group.duration = duration
        group.fillMode = .both
        group.isRemovedOnCompletion = false
        return group
    }

    // MARK: Content factories

    /// Shape drawn around the origin. `glow` mirrors `SKShapeNode.glowWidth` with a zero-offset shadow in the stroke
    /// colour (or the fill colour when the shape has no stroke).
    static func shape(_ path: CGPath, fill: NSColor?, stroke: NSColor? = nil, lineWidth: CGFloat = 0, glow: CGFloat = 0) -> CAShapeLayer {
        let shape = CAShapeLayer()
        shape.bounds = .zero
        shape.path = path
        shape.fillColor = fill?.cgColor
        shape.strokeColor = lineWidth > 0 ? stroke?.cgColor : nil
        shape.lineWidth = lineWidth
        shape.lineJoin = .round
        if glow > 0, let color = (lineWidth > 0 ? stroke : nil) ?? fill {
            shape.shadowColor = color.withAlphaComponent(1).cgColor
            shape.shadowOpacity = Float(color.alphaComponent)
            shape.shadowRadius = glow
            shape.shadowOffset = .zero
        }
        return shape
    }

    /// Single-line label whose baseline is centred on the origin, like `SKLabelNode`'s default alignment.
    static func label(_ text: String, font: NSFont, color: NSColor) -> CATextLayer {
        let colorKey = NSAttributedString.Key(kCTForegroundColorAttributeName as String)
        let string = NSAttributedString(string: text, attributes: [.font: font, colorKey: color.cgColor])
        let size = string.size()
        let width = ceil(size.width) + 2
        let height = ceil(max(size.height, font.ascender - font.descender + font.leading))
        let label = CATextLayer()
        label.string = string
        label.alignmentMode = .center
        label.isWrapped = false
        label.bounds = CGRect(x: 0, y: 0, width: width, height: height)
        // CATextLayer lays the first line out from the top, so the baseline sits `ascender` below the top edge.
        label.anchorPoint = CGPoint(x: 0.5, y: max(0, min(1, (height - font.ascender) / height)))
        return label
    }
}

/// Keyframe timeline for one effect, written like the SKAction sequences it replaces: each call animates one property
/// from its current value, starting at `at` seconds after the effect begins.
struct PetEffect {
    enum Ease {
        case linear, easeOut
        var function: CAMediaTimingFunction { CAMediaTimingFunction(name: self == .linear ? .linear : .easeOut) }
    }

    struct Track<Value> {
        let keyPath: String
        let initial: Value
        private let encode: (Value) -> Any
        private var keys: [(time: Double, value: Value, ease: Ease)]
        fileprivate(set) var current: Value

        fileprivate init(_ keyPath: String, _ initial: Value, encode: @escaping (Value) -> Any) {
            self.keyPath = keyPath
            self.initial = initial
            self.encode = encode
            keys = [(0, initial, .linear)]
            current = initial
        }

        var end: Double { keys.count > 1 ? keys[keys.count - 1].time : 0 }

        fileprivate mutating func to(_ value: Value, at start: Double, over duration: Double, _ ease: Ease) {
            assert(start >= keys[keys.count - 1].time - 1e-9, "\(keyPath) segments must not overlap")
            if start > keys[keys.count - 1].time + 1e-9 { keys.append((start, current, .linear)) }
            keys.append((start + max(0, duration), value, ease))
            current = value
        }

        func animation(duration total: Double) -> CAKeyframeAnimation? {
            guard keys.count > 1, total > 0 else { return nil }
            var keys = keys
            if keys[keys.count - 1].time < total { keys.append((total, current, .linear)) }
            let animation = CAKeyframeAnimation(keyPath: keyPath)
            animation.values = keys.map { encode($0.value) }
            animation.keyTimes = keys.map { NSNumber(value: min(1, $0.time / total)) }
            animation.timingFunctions = keys.dropFirst().map { $0.ease.function }
            animation.duration = total
            animation.fillMode = .both
            animation.isRemovedOnCompletion = false
            return animation
        }
    }

    private(set) var position: Track<CGPoint>
    private(set) var opacity: Track<CGFloat>
    private(set) var rotation: Track<CGFloat>
    private(set) var scale: Track<CGSize>

    init(at point: CGPoint, scale: CGFloat = 1, xScale: CGFloat? = nil, yScale: CGFloat? = nil, alpha: CGFloat = 1) {
        position = Track("position", point) { NSValue(point: $0) }
        opacity = Track("opacity", alpha) { NSNumber(value: Double($0)) }
        rotation = Track("transform.rotation.z", 0) { NSNumber(value: Double($0)) }
        self.scale = Track("transform", CGSize(width: xScale ?? scale, height: yScale ?? scale)) {
            NSValue(caTransform3D: CATransform3DMakeScale($0.width, $0.height, 1))
        }
    }

    /// Total timeline length: the end of the last keyframe of any property.
    var duration: Double { max(position.end, opacity.end, rotation.end, scale.end) }

    mutating func move(by delta: CGVector, at start: Double = 0, over duration: Double, _ ease: Ease = .linear) {
        position.to(CGPoint(x: position.current.x + delta.dx, y: position.current.y + delta.dy), at: start, over: duration, ease)
    }

    mutating func scale(to value: CGFloat, at start: Double = 0, over duration: Double, _ ease: Ease = .linear) {
        scale.to(CGSize(width: value, height: value), at: start, over: duration, ease)
    }

    mutating func scale(x: CGFloat, y: CGFloat, at start: Double = 0, over duration: Double, _ ease: Ease = .linear) {
        scale.to(CGSize(width: x, height: y), at: start, over: duration, ease)
    }

    mutating func fade(to alpha: CGFloat = 0, at start: Double = 0, over duration: Double) {
        opacity.to(alpha, at: start, over: duration, .linear)
    }

    mutating func rotate(by angle: CGFloat, at start: Double = 0, over duration: Double) {
        rotation.to(rotation.current + angle, at: start, over: duration, .linear)
    }
}
