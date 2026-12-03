import AppKit

final class RollingTide: NSView {
    private let wave = CAShapeLayer()
    private let wavelength: CGFloat
    private let depth: CGFloat
    private let period: TimeInterval

    init(wavelength: CGFloat, depth: CGFloat, period: TimeInterval) {
        self.wavelength = wavelength
        self.depth = depth
        self.period = period
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        setAccessibilityElement(false)
        NSWorkspace.shared.notificationCenter.addObserver(self, selector: #selector(updateMotion),
                                                          name: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification, object: nil)
    }

    required init?(coder: NSCoder) { nil }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
        NotificationCenter.default.removeObserver(self)
    }

    override func hitTest(_ point: NSPoint) -> NSView? { nil }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        let center = NotificationCenter.default
        center.removeObserver(self, name: NSWindow.didChangeOcclusionStateNotification, object: nil)
        if let window {
            center.addObserver(self, selector: #selector(updateMotion), name: NSWindow.didChangeOcclusionStateNotification, object: window)
        }
        updateMotion()
    }

    override func layout() {
        super.layout()
        guard let layer, bounds.width > 0 else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if wave.superlayer == nil {
            layer.insertSublayer(wave, at: 0)
        }
        // One extra wavelength on the left keeps the edge covered throughout the loop.
        wave.frame = bounds
        let path = CGMutablePath()
        var x = -wavelength
        path.move(to: CGPoint(x: x, y: bounds.height))
        path.addLine(to: CGPoint(x: x, y: depth))
        while x < bounds.width {
            for height in [depth * 2, 0] {
                path.addCurve(to: CGPoint(x: x + wavelength / 2, y: depth),
                              control1: CGPoint(x: x + wavelength / 6, y: height),
                              control2: CGPoint(x: x + wavelength / 3, y: height))
                x += wavelength / 2
            }
        }
        path.addLine(to: CGPoint(x: x, y: bounds.height))
        path.closeSubpath()
        wave.path = path
        effectiveAppearance.performAsCurrentDrawingAppearance { wave.fillColor = ChatPalette.ocean.cgColor }
        CATransaction.commit()
        updateMotion()
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsLayout = true
    }

    @objc private func updateMotion() {
        guard window?.occlusionState.contains(.visible) == true,
              !NSWorkspace.shared.accessibilityDisplayShouldReduceMotion else {
            wave.removeAnimation(forKey: "tide")
            return
        }
        guard wave.animation(forKey: "tide") == nil else { return }
        let roll = CABasicAnimation(keyPath: "transform.translation.x")
        roll.fromValue = 0
        roll.toValue = wavelength
        roll.duration = period
        roll.timingFunction = CAMediaTimingFunction(name: .linear)
        roll.repeatCount = .infinity
        wave.add(roll, forKey: "tide")
    }
}
