import AppKit
import SpriteKit

// SpriteKit particle effects: stroke hearts, affection sparkles and the hydro-blink portal.
extension Pet {
    func stroke(now: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard case .desktop = mode, !activity.isSleeping, !motion.active, !view.pressed,
              now - lastStroke >= 0.8, let scene = view.scene else { return false }
        lastStroke = now
        markUserActivity(now: now)
        view.isPaused = false
        if !perchState.perchedPose && perchState.windowTravel == nil && reaction != .shy { react(.shy, now: now) }
        let r = panel.frame.height * 0.053
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: -r))
        path.addCurve(to: CGPoint(x: 0, y: r * 0.5), control1: CGPoint(x: -2 * r, y: r * 0.3), control2: CGPoint(x: -r * 0.7, y: r * 1.7))
        path.addCurve(to: CGPoint(x: 0, y: -r), control1: CGPoint(x: r * 0.7, y: r * 1.7), control2: CGPoint(x: 2 * r, y: r * 0.3))
        path.closeSubpath()
        let heart = SKShapeNode(path: path)
        heart.fillColor = NSColor(srgbRed: 1, green: 0.74, blue: 0.86, alpha: 1)
        heart.strokeColor = NSColor(srgbRed: 0.75, green: 0.47, blue: 0.64, alpha: 1)
        heart.lineWidth = max(0.75, r * 0.1)
        heart.position = CGPoint(x: panel.frame.width * 0.61, y: panel.frame.height * 0.71)
        heart.zPosition = 2
        scene.addChild(heart)

        let fade = SKAction.sequence([.wait(forDuration: 0.42), .fadeOut(withDuration: 0.46)])
        if reduceMotionEnabled {
            heart.run(.sequence([fade, .removeFromParent()]))
        } else {
            heart.setScale(0.55)
            let pop = SKAction.scale(to: 1.15, duration: 0.16)
            pop.timingMode = .easeOut
            let drift = SKAction.moveBy(x: r * 0.9, y: r * 2.8, duration: 0.88)
            drift.timingMode = .easeOut
            heart.run(.sequence([.group([.sequence([pop, .scale(to: 1, duration: 0.16)]), drift, fade]), .removeFromParent()]))
            // Lv.2+ bond unlocks a second sparkling heart on gentle strokes.
            if dailyContext().bondLevel >= 2 {
                let extra = SKShapeNode(path: path)
                extra.fillColor = NSColor(srgbRed: 1, green: 0.85, blue: 0.92, alpha: 1)
                extra.strokeColor = heart.strokeColor
                extra.lineWidth = heart.lineWidth
                extra.position = CGPoint(x: panel.frame.width * 0.44, y: panel.frame.height * 0.74)
                extra.zPosition = 2
                extra.setScale(0.42)
                scene.addChild(extra)
                let extraDrift = SKAction.moveBy(x: -r * 1.1, y: r * 3.1, duration: 0.92)
                extraDrift.timingMode = .easeOut
                extra.run(.sequence([.wait(forDuration: 0.08), .group([.scale(to: 0.88, duration: 0.18), extraDrift, fade]), .removeFromParent()]))
            }
        }
        return true
    }

    func spawnAffectionSparkle(text: String = "+1 ♥") {
        guard let scene = view.scene else { return }
        view.isPaused = false
        let label = SKLabelNode(text: text)
        label.fontName = NSFont.speechBubbleText.fontName
        label.fontSize = 18
        label.fontColor = NSColor(srgbRed: 1, green: 0.48, blue: 0.68, alpha: 1)
        label.position = CGPoint(x: panel.frame.width / 2, y: panel.frame.height * 0.78)
        label.zPosition = 3
        scene.addChild(label)
        let rise = SKAction.moveBy(x: 0, y: 28, duration: 1.0)
        rise.timingMode = .easeOut
        label.run(.sequence([.group([rise, .sequence([.wait(forDuration: 0.45), .fadeOut(withDuration: 0.55)])]), .removeFromParent()]))
    }

    func spawnBlinkEffect(arriving: Bool) {
        guard let scene = view.scene else { return }
        view.isPaused = false
        let w = panel.frame.width
        let h = panel.frame.height
        let footCenter = CGPoint(x: w * 0.5, y: h * 0.21)
        let bodyCenter = CGPoint(x: w * 0.5, y: h * 0.48)
        let reduceMotion = reduceMotionEnabled

        // Grounded perspective water-ripple portal right beneath her feet.
        let baseRx = max(24, w * 0.20)
        let baseRy = max(9, h * 0.085)
        let ellipsePath = CGPath(ellipseIn: CGRect(x: -baseRx, y: -baseRy, width: baseRx * 2, height: baseRy * 2), transform: nil)

        let outerRing = SKShapeNode(path: ellipsePath)
        outerRing.position = footCenter
        outerRing.zPosition = 2
        outerRing.fillColor = NSColor(srgbRed: 0.36, green: 0.78, blue: 1.0, alpha: arriving ? 0.22 : 0.16)
        outerRing.strokeColor = NSColor(srgbRed: 0.52, green: 0.88, blue: 1.0, alpha: 0.94)
        outerRing.lineWidth = max(1.6, h * 0.012)
        outerRing.glowWidth = max(2.2, h * 0.018)
        scene.addChild(outerRing)

        if reduceMotion {
            outerRing.run(.sequence([.fadeOut(withDuration: 0.26), .removeFromParent()]))
            return
        }

        outerRing.setScale(arriving ? 0.38 : 0.58)
        let outerGrow = SKAction.scale(to: arriving ? 1.55 : 1.32, duration: arriving ? 0.38 : 0.26)
        outerGrow.timingMode = .easeOut
        let outerFade = SKAction.sequence([.wait(forDuration: arriving ? 0.08 : 0.04), .fadeOut(withDuration: arriving ? 0.30 : 0.22)])
        outerRing.run(.sequence([.group([outerGrow, outerFade]), .removeFromParent()]))

        // Second staggered foam ripple for layered ocean depth.
        let innerRing = SKShapeNode(path: ellipsePath)
        innerRing.position = footCenter
        innerRing.zPosition = 2
        innerRing.fillColor = .clear
        innerRing.strokeColor = NSColor(srgbRed: 0.84, green: 0.96, blue: 1.0, alpha: 0.92)
        innerRing.lineWidth = max(1.1, h * 0.008)
        innerRing.glowWidth = 1.4
        innerRing.setScale(arriving ? 0.24 : 0.42)
        innerRing.alpha = 0
        scene.addChild(innerRing)
        let innerGrow = SKAction.scale(to: arriving ? 1.38 : 1.16, duration: arriving ? 0.34 : 0.24)
        innerGrow.timingMode = .easeOut
        innerRing.run(.sequence([
            .wait(forDuration: 0.05),
            .fadeAlpha(to: 0.92, duration: 0.04),
            .group([innerGrow, .fadeOut(withDuration: arriving ? 0.30 : 0.20)]),
            .removeFromParent()
        ]))

        // Translucent vertical hydro-light veil linking the ground portal to the dissolving silhouette.
        let beamW = max(18, w * 0.14)
        let beamH = max(56, h * 0.52)
        let beam = SKShapeNode(rectOf: CGSize(width: beamW, height: beamH), cornerRadius: beamW * 0.5)
        beam.position = CGPoint(x: w * 0.5, y: h * 0.46)
        beam.zPosition = 2
        beam.fillColor = NSColor(srgbRed: 0.62, green: 0.92, blue: 1.0, alpha: arriving ? 0.34 : 0.28)
        beam.strokeColor = .clear
        beam.glowWidth = max(4, w * 0.025)
        beam.xScale = arriving ? 0.45 : 1.0
        beam.yScale = arriving ? 1.15 : 0.65
        scene.addChild(beam)
        let beamStretch = SKAction.scaleX(to: arriving ? 1.25 : 0.22, duration: arriving ? 0.26 : 0.20)
        beamStretch.timingMode = .easeOut
        let beamVert = SKAction.scaleY(to: arriving ? 0.55 : 1.30, duration: arriving ? 0.26 : 0.20)
        beamVert.timingMode = .easeOut
        beam.run(.sequence([.group([beamStretch, beamVert, .fadeOut(withDuration: arriving ? 0.26 : 0.20)]), .removeFromParent()]))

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
            let bubble = SKShapeNode(circleOfRadius: r)
            bubble.fillColor = NSColor(srgbRed: 0.72, green: 0.94, blue: 1.0, alpha: 0.24)
            bubble.strokeColor = NSColor(srgbRed: 0.84, green: 0.97, blue: 1.0, alpha: 0.92)
            bubble.lineWidth = 1.0
            bubble.position = CGPoint(x: w * (0.5 + spec.0 * (arriving ? 0.7 : 1.0)), y: h * spec.1)
            bubble.zPosition = 3
            bubble.setScale(0.4)
            scene.addChild(bubble)
            let dur = arriving ? 0.40 : 0.28
            let driftX = w * spec.0 * (arriving ? 0.65 : -0.35)
            let driftY = h * (arriving ? 0.34 : 0.40)
            let move = SKAction.moveBy(x: driftX, y: driftY, duration: dur)
            move.timingMode = .easeOut
            let pop = SKAction.sequence([.scale(to: 1.1, duration: dur * 0.35), .scale(to: 0.2, duration: dur * 0.65)])
            let fade = SKAction.sequence([.wait(forDuration: dur * 0.35), .fadeOut(withDuration: dur * 0.65)])
            bubble.run(.sequence([.wait(forDuration: spec.3 + Double(idx % 2) * 0.02), .group([move, pop, fade]), .removeFromParent()]))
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
            let star = SKShapeNode(path: starPath)
            star.fillColor = idx.isMultiple(of: 2)
                ? NSColor(srgbRed: 0.90, green: 0.98, blue: 1.0, alpha: 0.98)
                : NSColor(srgbRed: 0.54, green: 0.88, blue: 1.0, alpha: 0.96)
            star.strokeColor = .clear
            star.glowWidth = 1.6
            star.position = CGPoint(x: bodyCenter.x + w * coord.0 * 0.55, y: bodyCenter.y + h * coord.1 * 0.55)
            star.zPosition = 3
            star.setScale(0.2)
            scene.addChild(star)
            let dur = arriving ? 0.36 : 0.24
            let move = SKAction.moveBy(x: w * coord.0 * (arriving ? 0.55 : 0.35), y: h * (coord.1 * 0.45 + 0.10), duration: dur)
            move.timingMode = .easeOut
            let twinkle = SKAction.sequence([
                .scale(to: coord.2, duration: dur * 0.35),
                .scale(to: 0.05, duration: dur * 0.65)
            ])
            let spin = SKAction.rotate(byAngle: idx.isMultiple(of: 2) ? .pi * 0.4 : -.pi * 0.4, duration: dur)
            star.run(.sequence([
                .wait(forDuration: Double(idx) * 0.025),
                .group([move, twinkle, spin, .sequence([.wait(forDuration: dur * 0.38), .fadeOut(withDuration: dur * 0.62)])]),
                .removeFromParent()
            ]))
        }
    }
}
