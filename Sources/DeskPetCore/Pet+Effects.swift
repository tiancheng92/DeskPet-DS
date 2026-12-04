import AppKit

// Core Animation particle effects (see `PetEffectView`): stroke hearts, affection sparkles and the hydro-blink portal.
// Timelines mirror the SpriteKit actions they replaced; nothing here unpauses or renders through SpriteKit.
extension Pet {
    /// Effect host, (re-)attached on top of the current content view before each effect.
    var effectHost: PetEffectView {
        effects.attach(to: panel.contentView)
        return effects
    }

    func stroke(now: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard case .desktop = mode, !activity.isSleeping, !motion.active, !view.pressed,
              now - lastStroke >= 0.8 else { return false }
        lastStroke = now
        markUserActivity(now: now)
        if !perchState.perchedPose && perchState.windowTravel == nil && reaction != .shy { react(.shy, now: now) }
        let effects = effectHost
        let r = panel.frame.height * 0.053
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: -r))
        path.addCurve(to: CGPoint(x: 0, y: r * 0.5), control1: CGPoint(x: -2 * r, y: r * 0.3), control2: CGPoint(x: -r * 0.7, y: r * 1.7))
        path.addCurve(to: CGPoint(x: 0, y: -r), control1: CGPoint(x: r * 0.7, y: r * 1.7), control2: CGPoint(x: 2 * r, y: r * 0.3))
        path.closeSubpath()
        let strokeColor = NSColor(srgbRed: 0.75, green: 0.47, blue: 0.64, alpha: 1)
        let lineWidth = max(0.75, r * 0.1)
        let heart = PetEffectView.shape(path, fill: NSColor(srgbRed: 1, green: 0.74, blue: 0.86, alpha: 1), stroke: strokeColor, lineWidth: lineWidth)
        let heartAt = CGPoint(x: panel.frame.width * 0.61, y: panel.frame.height * 0.71)

        if reduceMotionEnabled {
            var fx = PetEffect(at: heartAt)
            fx.fade(at: 0.42, over: 0.46)
            effects.add(heart, fx, zPosition: 2)
        } else {
            var fx = PetEffect(at: heartAt, scale: 0.55)
            fx.scale(to: 1.15, over: 0.16, .easeOut)
            fx.scale(to: 1, at: 0.16, over: 0.16)
            fx.move(by: CGVector(dx: r * 0.9, dy: r * 2.8), over: 0.88, .easeOut)
            fx.fade(at: 0.42, over: 0.46)
            effects.add(heart, fx, zPosition: 2)
            // Lv.2+ bond unlocks a second sparkling heart on gentle strokes.
            if dailyContext().bondLevel >= 2 {
                let extra = PetEffectView.shape(path, fill: NSColor(srgbRed: 1, green: 0.85, blue: 0.92, alpha: 1), stroke: strokeColor, lineWidth: lineWidth)
                var extraFX = PetEffect(at: CGPoint(x: panel.frame.width * 0.44, y: panel.frame.height * 0.74), scale: 0.42)
                extraFX.scale(to: 0.88, at: 0.08, over: 0.18)
                extraFX.move(by: CGVector(dx: -r * 1.1, dy: r * 3.1), at: 0.08, over: 0.92, .easeOut)
                extraFX.fade(at: 0.08 + 0.42, over: 0.46)
                effects.add(extra, extraFX, zPosition: 2)
            }
        }
        return true
    }

    func spawnAffectionSparkle(text: String = "+1 ♥") {
        let font = NSFont(descriptor: NSFont.speechBubbleText.fontDescriptor, size: 18) ?? .systemFont(ofSize: 18)
        let label = PetEffectView.label(text, font: font, color: NSColor(srgbRed: 1, green: 0.48, blue: 0.68, alpha: 1))
        var fx = PetEffect(at: CGPoint(x: panel.frame.width / 2, y: panel.frame.height * 0.78))
        fx.move(by: CGVector(dx: 0, dy: 28), over: 1.0, .easeOut)
        fx.fade(at: 0.45, over: 0.55)
        effectHost.add(label, fx, zPosition: 3)
    }

    /// "+score" pop when the pet is caught mid-air.
    func spawnCatchScore(_ score: Int) {
        let label = PetEffectView.label("+\(score)", font: .deskPetUI, color: .systemYellow)
        var fx = PetEffect(at: CGPoint(x: panel.frame.width / 2, y: panel.frame.height * 0.76))
        fx.fade(at: 0.4, over: 0.4)
        effectHost.add(label, fx, zPosition: 1)
    }

    func spawnBlinkEffect(arriving: Bool) {
        let effects = effectHost
        let w = panel.frame.width
        let h = panel.frame.height
        let footCenter = CGPoint(x: w * 0.5, y: h * 0.21)
        let bodyCenter = CGPoint(x: w * 0.5, y: h * 0.48)

        // Grounded perspective water-ripple portal right beneath her feet.
        let baseRx = max(24, w * 0.20)
        let baseRy = max(9, h * 0.085)
        let ellipsePath = CGPath(ellipseIn: CGRect(x: -baseRx, y: -baseRy, width: baseRx * 2, height: baseRy * 2), transform: nil)

        let outerRing = PetEffectView.shape(
            ellipsePath,
            fill: NSColor(srgbRed: 0.36, green: 0.78, blue: 1.0, alpha: arriving ? 0.22 : 0.16),
            stroke: NSColor(srgbRed: 0.52, green: 0.88, blue: 1.0, alpha: 0.94),
            lineWidth: max(1.6, h * 0.012),
            glow: max(2.2, h * 0.018)
        )

        if reduceMotionEnabled {
            var fx = PetEffect(at: footCenter)
            fx.fade(over: 0.26)
            effects.add(outerRing, fx, zPosition: 2)
            return
        }

        var outerFX = PetEffect(at: footCenter, scale: arriving ? 0.38 : 0.58)
        outerFX.scale(to: arriving ? 1.55 : 1.32, over: arriving ? 0.38 : 0.26, .easeOut)
        outerFX.fade(at: arriving ? 0.08 : 0.04, over: arriving ? 0.30 : 0.22)
        effects.add(outerRing, outerFX, zPosition: 2)

        // Second staggered foam ripple for layered ocean depth.
        let innerRing = PetEffectView.shape(
            ellipsePath,
            fill: nil,
            stroke: NSColor(srgbRed: 0.84, green: 0.96, blue: 1.0, alpha: 0.92),
            lineWidth: max(1.1, h * 0.008),
            glow: 1.4
        )
        var innerFX = PetEffect(at: footCenter, scale: arriving ? 0.24 : 0.42, alpha: 0)
        innerFX.fade(to: 0.92, at: 0.05, over: 0.04)
        innerFX.scale(to: arriving ? 1.38 : 1.16, at: 0.09, over: arriving ? 0.34 : 0.24, .easeOut)
        innerFX.fade(at: 0.09, over: arriving ? 0.30 : 0.20)
        effects.add(innerRing, innerFX, zPosition: 2)

        // Translucent vertical hydro-light veil linking the ground portal to the dissolving silhouette.
        let beamW = max(18, w * 0.14)
        let beamH = max(56, h * 0.52)
        let beamRect = CGRect(x: -beamW / 2, y: -beamH / 2, width: beamW, height: beamH)
        let beam = PetEffectView.shape(
            CGPath(roundedRect: beamRect, cornerWidth: beamW * 0.5, cornerHeight: min(beamW, beamH) * 0.5, transform: nil),
            fill: NSColor(srgbRed: 0.62, green: 0.92, blue: 1.0, alpha: arriving ? 0.34 : 0.28),
            glow: max(4, w * 0.025)
        )
        let beamDuration = arriving ? 0.26 : 0.20
        var beamFX = PetEffect(at: CGPoint(x: w * 0.5, y: h * 0.46), xScale: arriving ? 0.45 : 1.0, yScale: arriving ? 1.15 : 0.65)
        beamFX.scale(x: arriving ? 1.25 : 0.22, y: arriving ? 0.55 : 1.30, over: beamDuration, .easeOut)
        beamFX.fade(over: beamDuration)
        effects.add(beam, beamFX, zPosition: 2)

        // Hollow translucent whale bubbles rising smoothly within the panel bounds.
        let bubbleOffsets: [(CGFloat, CGFloat, CGFloat, Double)] = [
            (-0.18, 0.24, 4.2, 0.00),
            ( 0.19, 0.26, 3.4, 0.03),
            (-0.10, 0.34, 2.8, 0.06),
            ( 0.12, 0.30, 4.6, 0.02),
            ( 0.00, 0.28, 3.1, 0.05)
        ]
        for (idx, spec) in bubbleOffsets.enumerated() {
            let r = max(2.2, spec.2 * (h / 162.0))
            let bubble = PetEffectView.shape(
                CGPath(ellipseIn: CGRect(x: -r, y: -r, width: r * 2, height: r * 2), transform: nil),
                fill: NSColor(srgbRed: 0.72, green: 0.94, blue: 1.0, alpha: 0.24),
                stroke: NSColor(srgbRed: 0.84, green: 0.97, blue: 1.0, alpha: 0.92),
                lineWidth: 1.0
            )
            let delay = spec.3 + Double(idx % 2) * 0.02
            let dur = arriving ? 0.40 : 0.28
            var fx = PetEffect(at: CGPoint(x: w * (0.5 + spec.0 * (arriving ? 0.7 : 1.0)), y: h * spec.1), scale: 0.4)
            fx.move(by: CGVector(dx: w * spec.0 * (arriving ? 0.65 : -0.35), dy: h * (arriving ? 0.34 : 0.40)), at: delay, over: dur, .easeOut)
            fx.scale(to: 1.1, at: delay, over: dur * 0.35)
            fx.scale(to: 0.2, at: delay + dur * 0.35, over: dur * 0.65)
            fx.fade(at: delay + dur * 0.35, over: dur * 0.65)
            effects.add(bubble, fx, zPosition: 3)
        }

        // Crisp 4-point starlight sparkles around her silhouette (stay strictly inside panel margins).
        let starRadius = max(4.0, h * 0.034)
        let starPath = CGMutablePath()
        starPath.move(to: CGPoint(x: 0, y: starRadius))
        starPath.addQuadCurve(to: CGPoint(x: starRadius, y: 0), control: CGPoint(x: starRadius * 0.22, y: starRadius * 0.22))
        starPath.addQuadCurve(to: CGPoint(x: 0, y: -starRadius), control: CGPoint(x: starRadius * 0.22, y: -starRadius * 0.22))
        starPath.addQuadCurve(to: CGPoint(x: -starRadius, y: 0), control: CGPoint(x: -starRadius * 0.22, y: -starRadius * 0.22))
        starPath.addQuadCurve(to: CGPoint(x: 0, y: starRadius), control: CGPoint(x: -starRadius * 0.22, y: starRadius * 0.22))
        starPath.closeSubpath()

        let starCoords: [(CGFloat, CGFloat, CGFloat)] = [
            (-0.22,  0.16, 1.00),
            ( 0.23,  0.12, 0.85),
            (-0.15, -0.10, 0.72),
            ( 0.17,  0.25, 0.90)
        ]
        for (idx, coord) in starCoords.enumerated() {
            let star = PetEffectView.shape(
                starPath,
                fill: idx.isMultiple(of: 2)
                    ? NSColor(srgbRed: 0.90, green: 0.98, blue: 1.0, alpha: 0.98)
                    : NSColor(srgbRed: 0.54, green: 0.88, blue: 1.0, alpha: 0.96),
                glow: 1.6
            )
            let delay = Double(idx) * 0.025
            let dur = arriving ? 0.36 : 0.24
            var fx = PetEffect(at: CGPoint(x: bodyCenter.x + w * coord.0 * 0.55, y: bodyCenter.y + h * coord.1 * 0.55), scale: 0.2)
            fx.move(by: CGVector(dx: w * coord.0 * (arriving ? 0.55 : 0.35), dy: h * (coord.1 * 0.45 + 0.10)), at: delay, over: dur, .easeOut)
            fx.scale(to: coord.2, at: delay, over: dur * 0.35)
            fx.scale(to: 0.05, at: delay + dur * 0.35, over: dur * 0.65)
            fx.rotate(by: idx.isMultiple(of: 2) ? .pi * 0.4 : -.pi * 0.4, at: delay, over: dur)
            fx.fade(at: delay + dur * 0.38, over: dur * 0.62)
            effects.add(star, fx, zPosition: 3)
        }
    }
}
