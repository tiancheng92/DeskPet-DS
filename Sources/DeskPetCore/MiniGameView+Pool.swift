import AppKit
import CoreGraphics

private typealias HUD = MiniGamePalette.HUD

/// Pool table drawing: a cached table (rails, cloth, pockets, sights), software-rendered balls with shadows, the aim
/// assist, the cue stick, and a side panel with the cue-tip picker, the power bar and the ball trays.
extension MiniGameView {
    struct PoolLayout {
        let outer: CGRect
        let felt: CGRect
        /// Points per millimetre.
        let scale: CGFloat
        let panel: CGRect
        let spin: CGRect
        let power: CGRect
        let trays: CGRect
        let spec: PoolTableSpec
    }

    func poolLayout() -> PoolLayout {
        let stage = stageRect.insetBy(dx: 8, dy: 6)
        let panelW: CGFloat = 118, gap: CGFloat = 12
        let spec = owner?.pool?.physics.spec ?? .american
        let outerMM = CGSize(width: spec.width + 2 * spec.railWidth, height: spec.height + 2 * spec.railWidth)
        let scale = max(0.05, min(stage.height / outerMM.height, (stage.width - panelW - gap) / outerMM.width))
        let outerSize = CGSize(width: outerMM.width * scale, height: outerMM.height * scale)
        let totalW = outerSize.width + gap + panelW
        let origin = CGPoint(x: round(stage.midX - totalW / 2), y: round(stage.midY - outerSize.height / 2))
        let outer = CGRect(origin: origin, size: outerSize)
        let rail = CGFloat(spec.railWidth) * scale
        let felt = outer.insetBy(dx: rail, dy: rail)
        let panel = CGRect(x: outer.maxX + gap, y: outer.minY, width: panelW, height: outer.height)
        let spinSize = min(panelW - 26, panel.height * 0.36)
        let spin = CGRect(x: panel.midX - spinSize / 2, y: panel.minY + 22, width: spinSize, height: spinSize)
        let powerTop = spin.maxY + 30
        let trays = CGRect(x: panel.minX + 6, y: panel.maxY - min(96, panel.height * 0.3), width: panel.width - 12, height: min(96, panel.height * 0.3))
        let power = CGRect(x: panel.midX - 11, y: powerTop, width: 22, height: max(30, trays.minY - powerTop - 22))
        return PoolLayout(outer: outer, felt: felt, scale: scale, panel: panel, spin: spin, power: power, trays: trays, spec: spec)
    }

    func poolViewPoint(_ p: Vec2, in layout: PoolLayout? = nil) -> CGPoint {
        let l = layout ?? poolLayout()
        return CGPoint(x: l.felt.minX + CGFloat(p.x) * l.scale, y: l.felt.minY + CGFloat(p.y) * l.scale)
    }

    func poolTablePoint(fromView point: CGPoint) -> Vec2 {
        let l = poolLayout()
        return Vec2(x: Double((point.x - l.felt.minX) / l.scale), y: Double((point.y - l.felt.minY) / l.scale))
    }

    /// Cue tip for a press in the spin picker (screen up = top spin).
    func poolTip(at point: CGPoint) -> CueTip {
        let s = poolLayout().spin
        let r = s.width / 2
        return CueTip(x: Double((point.x - s.midX) / r), y: Double(-(point.y - s.midY) / r)).clamped
    }

    // MARK: Drawing

    func drawPool(ctx: CGContext, owner: MiniGames) {
        guard let pool = owner.pool else { return }
        let layout = poolLayout()
        guard layout.felt.width > 10 else { return }
        let backing = window?.backingScaleFactor ?? 2
        if let table = PoolTableArt.shared.image(layout: layout, backing: backing) {
            ctx.saveGState()
            ctx.translateBy(x: layout.outer.minX, y: layout.outer.maxY)
            ctx.scaleBy(x: 1, y: -1)
            ctx.draw(table, in: CGRect(origin: .zero, size: layout.outer.size))
            ctx.restoreGState()
        }

        let r = CGFloat(layout.spec.ballRadius) * layout.scale
        let aiming = (pool.isPlayersTurn && (pool.phase == .aiming || pool.phase == .charging)) || pool.phase == .whaleAiming
        if aiming { drawPoolAim(ctx: ctx, pool: pool, layout: layout, radius: r) }

        // Shadows first, then the balls (while they roll they are layers instead, see `syncPoolBallLayers`).
        let live = pool.phase == .rolling ? [] : pool.physics.balls.filter { !$0.pocketed }
        for ball in live {
            let p = poolViewPoint(ball.position, in: layout)
            ctx.setFillColor(NSColor.black.withAlphaComponent(0.32).cgColor)
            ctx.fillEllipse(in: CGRect(x: p.x - r * 0.95 + r * 0.32, y: p.y - r * 0.85 + r * 0.42, width: r * 1.9, height: r * 1.7))
        }
        let pixels = max(4, Int((r * backing).rounded()))
        for ball in live {
            drawPoolBall(ctx: ctx, number: ball.number, orientation: ball.orientation, at: poolViewPoint(ball.position, in: layout), radius: r, pixels: pixels)
        }

        if pool.phase != .rolling {
            for fall in pool.fallingBalls(at: ProcessInfo.processInfo.systemUptime) {
                guard let ball = pool.physics.ball(fall.number) else { continue }
                ctx.saveGState()
                ctx.setAlpha(CGFloat(fall.alpha))
                drawPoolBall(ctx: ctx, number: fall.number, orientation: ball.orientation, at: poolViewPoint(fall.position, in: layout),
                             radius: r * CGFloat(fall.scale), pixels: pixels)
                ctx.restoreGState()
            }
        }

        if pool.phase == .placing && pool.isPlayersTurn {
            if let spot = pool.placingPoint {
                ctx.setAlpha(0.8)
                drawPoolBall(ctx: ctx, number: 0, orientation: .identity, at: poolViewPoint(spot, in: layout), radius: r, pixels: pixels)
                ctx.setAlpha(1)
            } else if let pointer = pool.lastPlacingPointer {
                let p = poolViewPoint(pointer, in: layout)
                ctx.setStrokeColor(NSColor.systemRed.cgColor)
                ctx.setLineWidth(2)
                ctx.strokeEllipse(in: CGRect(x: p.x - r, y: p.y - r, width: 2 * r, height: 2 * r))
            }
        }
        if aiming { drawPoolCue(ctx: ctx, pool: pool, layout: layout, radius: r) }
        if needsToDraw(layout.panel) { drawPoolPanel(ctx: ctx, pool: pool, layout: layout, backing: backing) }
    }

    /// While the balls roll they are moved as layers (GPU-composited) over a ball-less table; otherwise hidden.
    func syncPoolBallLayers() {
        guard let host = layer else { return }
        let rolling = owner?.pool?.phase == .rolling
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        guard rolling, let pool = owner?.pool else {
            for (_, pair) in poolBallLayers where !pair.ball.isHidden || !pair.shadow.isHidden {
                pair.ball.isHidden = true
                pair.shadow.isHidden = true
            }
            return
        }
        let layout = poolLayout()
        let r = CGFloat(layout.spec.ballRadius) * layout.scale
        let backing = window?.backingScaleFactor ?? 2
        let pixels = max(4, Int((r * backing).rounded()))
        let flipped = host.isGeometryFlipped
        func layerPoint(_ p: CGPoint) -> CGPoint { flipped ? p : CGPoint(x: p.x, y: host.bounds.height - p.y) }
        let falls = Dictionary(uniqueKeysWithValues: pool.fallingBalls(at: ProcessInfo.processInfo.systemUptime).map { ($0.number, $0) })
        for ball in pool.physics.balls {
            var pair = poolBallLayers[ball.number]
            if pair == nil {
                let shadow = CALayer()
                shadow.backgroundColor = NSColor.black.withAlphaComponent(0.32).cgColor
                let sprite = CALayer()
                sprite.contentsGravity = .resize
                sprite.magnificationFilter = .linear
                host.addSublayer(shadow)
                host.addSublayer(sprite)
                pair = (sprite, shadow)
                poolBallLayers[ball.number] = pair
            }
            guard let pair else { continue }
            let fall = ball.pocketed ? falls[ball.number] : nil
            pair.ball.isHidden = ball.pocketed && fall == nil
            pair.shadow.isHidden = ball.pocketed
            guard !ball.pocketed || fall != nil else { continue }
            let p = poolViewPoint(fall?.position ?? ball.position, in: layout)
            pair.ball.opacity = Float(fall?.alpha ?? 1)
            if let image = PoolBallArt.shared.image(number: ball.number, orientation: ball.orientation, pixels: pixels) {
                let size = r * CGFloat(image.width) / CGFloat(pixels) * CGFloat(fall?.scale ?? 1)
                pair.ball.contents = image
                pair.ball.contentsScale = backing
                // Images are top-down; un-flip them when the host layer isn't flipped.
                pair.ball.setAffineTransform(flipped ? CGAffineTransform(scaleX: 1, y: -1) : .identity)
                pair.ball.bounds = CGRect(x: 0, y: 0, width: size, height: size)
                pair.ball.position = layerPoint(p)
            }
            pair.shadow.bounds = CGRect(x: 0, y: 0, width: r * 1.9, height: r * 1.7)
            pair.shadow.cornerRadius = r * 0.85
            pair.shadow.position = layerPoint(CGPoint(x: p.x + r * 0.32, y: p.y + r * 0.42))
        }
    }

    func removePoolBallLayers() {
        for (_, pair) in poolBallLayers { pair.ball.removeFromSuperlayer(); pair.shadow.removeFromSuperlayer() }
        poolBallLayers.removeAll()
    }

    private func drawPoolBall(ctx: CGContext, number: Int, orientation: Quat, at p: CGPoint, radius r: CGFloat, pixels: Int) {
        guard let image = PoolBallArt.shared.image(number: number, orientation: orientation, pixels: pixels) else { return }
        let size = r * CGFloat(image.width) / CGFloat(pixels)
        ctx.saveGState()
        ctx.translateBy(x: p.x - size / 2, y: p.y + size / 2)
        ctx.scaleBy(x: 1, y: -1)
        ctx.interpolationQuality = .high
        ctx.draw(image, in: CGRect(x: 0, y: 0, width: size, height: size))
        ctx.restoreGState()
    }

    private func drawPoolAim(ctx: CGContext, pool: PoolSession, layout: PoolLayout, radius r: CGFloat) {
        guard let cue = pool.cuePosition, let prediction = pool.predictAim() else { return }
        ctx.saveGState()
        let cushion = CGFloat(layout.spec.cushionDepth) * layout.scale
        ctx.clip(to: layout.felt.insetBy(dx: -cushion, dy: -cushion))
        defer { ctx.restoreGState() }
        let hint = pool.hintShot != nil
        let lineColor = hint ? NSColor(srgbRed: 0.45, green: 0.95, blue: 0.6, alpha: 0.9) : NSColor.white.withAlphaComponent(0.78)
        let start = poolViewPoint(cue, in: layout), ghost = poolViewPoint(prediction.ghost, in: layout)
        ctx.saveGState()
        ctx.setStrokeColor(lineColor.cgColor)
        ctx.setLineWidth(1.4)
        ctx.setLineDash(phase: 0, lengths: [5, 4])
        ctx.move(to: start)
        ctx.addLine(to: ghost)
        ctx.strokePath()
        ctx.setLineDash(phase: 0, lengths: [])
        ctx.strokeEllipse(in: CGRect(x: ghost.x - r, y: ghost.y - r, width: 2 * r, height: 2 * r))
        if let target = prediction.target, let object = prediction.objectDirection, let ball = pool.physics.ball(target) {
            let from = poolViewPoint(ball.position, in: layout)
            let length = CGFloat(layout.spec.width * 0.28) * layout.scale
            ctx.setStrokeColor(lineColor.withAlphaComponent(0.9).cgColor)
            ctx.setLineWidth(2)
            ctx.move(to: from)
            ctx.addLine(to: CGPoint(x: from.x + CGFloat(object.x) * length, y: from.y + CGFloat(object.y) * length))
            ctx.strokePath()
            if let tangent = prediction.cueDirection {
                ctx.setStrokeColor(lineColor.withAlphaComponent(0.45).cgColor)
                ctx.setLineWidth(1)
                ctx.setLineDash(phase: 0, lengths: [3, 3])
                ctx.move(to: ghost)
                ctx.addLine(to: CGPoint(x: ghost.x + CGFloat(tangent.x) * length * 0.45, y: ghost.y + CGFloat(tangent.y) * length * 0.45))
                ctx.strokePath()
            }
        }
        ctx.restoreGState()
    }

    private func drawPoolCue(ctx: CGContext, pool: PoolSession, layout: PoolLayout, radius r: CGFloat) {
        guard let cue = pool.cuePosition else { return }
        let d = pool.aimDirection
        let s = layout.scale
        let center = poolViewPoint(cue, in: layout)
        let back = CGPoint(x: -CGFloat(d.x), y: -CGFloat(d.y))
        let normal = CGPoint(x: -back.y, y: back.x)
        let gap = r + CGFloat(10 + pool.power * 230) * s
        let tip = CGPoint(x: center.x + back.x * gap, y: center.y + back.y * gap)
        // Sections from the tip back: chalked tip, ferrule, maple shaft, joint, dark butt.
        let sections: [(length: Double, width0: Double, width1: Double, color: NSColor)] = [
            (12, 10.5, 10.5, NSColor(srgbRed: 0.27, green: 0.47, blue: 0.82, alpha: 1)),
            (22, 10.8, 11.2, NSColor(srgbRed: 0.97, green: 0.96, blue: 0.92, alpha: 1)),
            (680, 11.2, 19, NSColor(srgbRed: 0.93, green: 0.82, blue: 0.62, alpha: 1)),
            (14, 19, 19.5, NSColor(srgbRed: 0.85, green: 0.86, blue: 0.9, alpha: 1)),
            (720, 19.5, 29, NSColor(srgbRed: 0.33, green: 0.18, blue: 0.11, alpha: 1))
        ]
        ctx.saveGState()
        ctx.setShadow(offset: CGSize(width: 3, height: 4), blur: 6, color: NSColor.black.withAlphaComponent(0.35).cgColor)
        var distance = 0.0
        for section in sections {
            let a = CGFloat(distance) * s, b = CGFloat(distance + section.length) * s
            let w0 = CGFloat(section.width0) * s / 2, w1 = CGFloat(section.width1) * s / 2
            let p0 = CGPoint(x: tip.x + back.x * a, y: tip.y + back.y * a)
            let p1 = CGPoint(x: tip.x + back.x * b, y: tip.y + back.y * b)
            ctx.beginPath()
            ctx.move(to: CGPoint(x: p0.x + normal.x * w0, y: p0.y + normal.y * w0))
            ctx.addLine(to: CGPoint(x: p1.x + normal.x * w1, y: p1.y + normal.y * w1))
            ctx.addLine(to: CGPoint(x: p1.x - normal.x * w1, y: p1.y - normal.y * w1))
            ctx.addLine(to: CGPoint(x: p0.x - normal.x * w0, y: p0.y - normal.y * w0))
            ctx.closePath()
            ctx.setFillColor(section.color.cgColor)
            ctx.fillPath()
            distance += section.length
        }
        ctx.restoreGState()
        // A highlight along the shaft.
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(max(1, 2 * s * 2))
        let h0 = CGPoint(x: tip.x + back.x * 40 * s + normal.x * 2.5 * s, y: tip.y + back.y * 40 * s + normal.y * 2.5 * s)
        let h1 = CGPoint(x: tip.x + back.x * 700 * s + normal.x * 4.5 * s, y: tip.y + back.y * 700 * s + normal.y * 4.5 * s)
        ctx.move(to: h0)
        ctx.addLine(to: h1)
        ctx.strokePath()
    }

    private func drawPoolPanel(ctx: CGContext, pool: PoolSession, layout: PoolLayout, backing: CGFloat) {
        let font = gameFont(size: 12)
        drawPill(ctx: ctx, rect: layout.panel, radius: 14, fill: HUD.fill, stroke: HUD.border, shadow: HUD.shadow)

        // Cue tip picker: the cue ball's face with the contact point.
        let s = layout.spin
        drawCenteredText("击球点 · " + pool.tipText, in: CGRect(x: layout.panel.minX, y: layout.panel.minY + 4, width: layout.panel.width, height: 16), font: font, color: HUD.text)
        let faceColors = [NSColor(srgbRed: 1, green: 1, blue: 0.98, alpha: 1).cgColor, NSColor(srgbRed: 0.78, green: 0.78, blue: 0.74, alpha: 1).cgColor]
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: faceColors as CFArray, locations: [0, 1]) {
            ctx.saveGState()
            ctx.addEllipse(in: s)
            ctx.clip()
            ctx.drawRadialGradient(gradient, startCenter: CGPoint(x: s.midX - s.width * 0.18, y: s.midY - s.height * 0.2), startRadius: 0,
                                   endCenter: CGPoint(x: s.midX, y: s.midY), endRadius: s.width * 0.56, options: [.drawsAfterEndLocation])
            ctx.restoreGState()
        }
        ctx.setStrokeColor(MiniGameView.inkColor.withAlphaComponent(0.35).cgColor)
        ctx.setLineWidth(1)
        ctx.move(to: CGPoint(x: s.midX, y: s.minY + 6)); ctx.addLine(to: CGPoint(x: s.midX, y: s.maxY - 6))
        ctx.move(to: CGPoint(x: s.minX + 6, y: s.midY)); ctx.addLine(to: CGPoint(x: s.maxX - 6, y: s.midY))
        ctx.strokePath()
        let dot = CGPoint(x: s.midX + CGFloat(pool.tip.x) * s.width / 2 * 0.9, y: s.midY - CGFloat(pool.tip.y) * s.height / 2 * 0.9)
        ctx.setFillColor(NSColor(srgbRed: 0.27, green: 0.47, blue: 0.82, alpha: 1).cgColor)
        ctx.fillEllipse(in: CGRect(x: dot.x - 5, y: dot.y - 5, width: 10, height: 10))
        ctx.setStrokeColor(NSColor.white.cgColor)
        ctx.setLineWidth(1.5)
        ctx.strokeEllipse(in: CGRect(x: dot.x - 5, y: dot.y - 5, width: 10, height: 10))
        if hovered == .spin {
            ctx.setStrokeColor(HUD.border.cgColor)
            ctx.setLineWidth(2)
            ctx.strokeEllipse(in: s.insetBy(dx: -3, dy: -3))
        }

        // Power bar.
        let bar = layout.power
        drawCenteredText("力度", in: CGRect(x: layout.panel.minX, y: bar.minY - 18, width: layout.panel.width, height: 16), font: font, color: HUD.text)
        roundBox(ctx, bar.minX, bar.minY, bar.width, bar.height, 8, fill: HUD.toolsFill)
        let fill = bar.height * CGFloat(pool.power)
        if fill > 1 {
            let level = CGRect(x: bar.minX + 3, y: bar.maxY - 3 - (fill - 6).clamped(0, bar.height - 6), width: bar.width - 6, height: (fill - 6).clamped(0, bar.height - 6))
            let hue = 0.33 - 0.33 * pool.power
            roundBox(ctx, level.minX, level.minY, level.width, level.height, 5, fill: NSColor(hue: hue, saturation: 0.75, brightness: 0.92, alpha: 1), stroke: nil)
        }

        // Ball trays: what each side still has to pot.
        let trayFont = gameFont(size: 11)
        let tray = layout.trays
        let mini = CGFloat(8)
        let pixels = Int(mini * backing)
        func row(_ label: String, _ numbers: [Int], y: CGFloat) {
            drawCenteredText(label, in: CGRect(x: tray.minX, y: y, width: tray.width, height: 14), font: trayFont, color: HUD.text)
            let perRow = Int((tray.width - 4) / (mini * 2 + 2))
            for (i, n) in numbers.enumerated() {
                let col = i % max(1, perRow), line = i / max(1, perRow)
                let x = tray.minX + 2 + mini + CGFloat(col) * (mini * 2 + 2)
                let cy = y + 16 + mini + CGFloat(line) * (mini * 2 + 2)
                drawPoolBall(ctx: ctx, number: n, orientation: .showingNumber(twist: 0), at: CGPoint(x: x, y: cy), radius: mini, pixels: pixels)
            }
        }
        let live = pool.physics.balls.filter { !$0.pocketed && $0.number != 0 }.map(\.number).sorted()
        switch pool.variant {
        case .eightBall:
            if let mine = pool.rules.groups[PoolRules.player], let theirs = pool.rules.groups[PoolRules.whale] {
                row("你 · " + mine.title, live.filter(mine.contains), y: tray.minY)
                row("大肥鱼 · " + theirs.title, live.filter(theirs.contains), y: tray.minY + tray.height / 2)
            } else {
                row("开放球局", live.filter { $0 != 8 }, y: tray.minY)
            }
        case .nineBall:
            row("台面上的球", live, y: tray.minY)
        }
    }
}

private extension CGFloat {
    func clamped(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat { Swift.min(Swift.max(self, lo), hi) }
}

/// The table drawn once per size and appearance (wood rails, cushions, cloth, pockets, sights).
@MainActor
final class PoolTableArt {
    static let shared = PoolTableArt()
    private var cached: (size: CGSize, backing: CGFloat, dark: Bool, table: String, image: CGImage)?

    func image(layout: MiniGameView.PoolLayout, backing: CGFloat) -> CGImage? {
        let dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        if let cached, cached.size == layout.outer.size, cached.backing == backing, cached.dark == dark, cached.table == layout.spec.name {
            return cached.image
        }
        let w = Int(layout.outer.width * backing), h = Int(layout.outer.height * backing)
        guard w > 0, h > 0, let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0,
                                                space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        // Draw in points with y down, like the view.
        ctx.scaleBy(x: backing, y: backing)
        ctx.translateBy(x: 0, y: layout.outer.height)
        ctx.scaleBy(x: 1, y: -1)
        let s = layout.scale
        let outer = CGRect(origin: .zero, size: layout.outer.size)
        let spec = layout.spec
        let rail = CGFloat(spec.railWidth) * s
        let felt = outer.insetBy(dx: rail, dy: rail)

        // Wood rails.
        let woodPath = CGPath(roundedRect: outer.insetBy(dx: 1, dy: 1), cornerWidth: rail * 0.8, cornerHeight: rail * 0.8, transform: nil)
        ctx.addPath(woodPath)
        ctx.clip()
        let wood = [NSColor(srgbRed: 0.47, green: 0.28, blue: 0.15, alpha: 1).cgColor, NSColor(srgbRed: 0.29, green: 0.16, blue: 0.08, alpha: 1).cgColor]
        if let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: wood as CFArray, locations: [0, 1]) {
            ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 0), end: CGPoint(x: 0, y: outer.height), options: [])
        }
        ctx.resetClip()
        ctx.setStrokeColor(NSColor(srgbRed: 0.65, green: 0.45, blue: 0.28, alpha: 0.6).cgColor)
        ctx.setLineWidth(1.5)
        ctx.addPath(CGPath(roundedRect: outer.insetBy(dx: rail * 0.22, dy: rail * 0.22), cornerWidth: rail * 0.6, cornerHeight: rail * 0.6, transform: nil))
        ctx.strokePath()

        // Sights on the rails.
        ctx.setFillColor(NSColor(srgbRed: 0.95, green: 0.92, blue: 0.84, alpha: 0.9).cgColor)
        let sightOffset = rail * 0.55
        for k in 1..<8 where k != 4 {
            let x = felt.minX + felt.width * CGFloat(k) / 8
            for y in [felt.minY - sightOffset, felt.maxY + sightOffset] { diamond(ctx, CGPoint(x: x, y: y), 3.2) }
        }
        for k in 1..<4 {
            let y = felt.minY + felt.height * CGFloat(k) / 4
            for x in [felt.minX - sightOffset, felt.maxX + sightOffset] { diamond(ctx, CGPoint(x: x, y: y), 3.2) }
        }

        func view(_ p: Vec2) -> CGPoint { CGPoint(x: felt.minX + CGFloat(p.x) * s, y: felt.minY + CGFloat(p.y) * s) }
        let space = CGColorSpace(name: CGColorSpace.sRGB)
        func color(_ c: (Double, Double, Double), _ k: Double, alpha: CGFloat = 1) -> CGColor {
            NSColor(srgbRed: c.0 * k, green: c.1 * k, blue: c.2 * k, alpha: alpha).cgColor
        }
        let r = spec.ballRadius

        // Leather pocket liners set into the wood around each hole (the cloth and cushions cover their inner half).
        for pocket in spec.pockets {
            let c = view(pocket.holeCenter)
            let outer = CGFloat(pocket.holeRadius + 0.45 * r) * s
            let liner = [NSColor(srgbRed: 0.34, green: 0.22, blue: 0.14, alpha: 1).cgColor, NSColor(srgbRed: 0.12, green: 0.07, blue: 0.04, alpha: 1).cgColor]
            if let gradient = CGGradient(colorsSpace: space, colors: liner as CFArray, locations: [0, 1]) {
                ctx.saveGState()
                ctx.addEllipse(in: CGRect(x: c.x - outer, y: c.y - outer, width: outer * 2, height: outer * 2))
                ctx.clip()
                ctx.drawRadialGradient(gradient, startCenter: CGPoint(x: c.x - outer * 0.3, y: c.y - outer * 0.35), startRadius: 0,
                                       endCenter: c, endRadius: outer, options: [])
                ctx.restoreGState()
            }
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
            ctx.setLineWidth(1)
            ctx.strokeEllipse(in: CGRect(x: c.x - outer + 0.5, y: c.y - outer + 0.5, width: outer * 2 - 1, height: outer * 2 - 1))
        }

        // Cloth with a soft pool of lamp light.
        ctx.setFillColor(color(spec.cloth, 1))
        ctx.fill(felt)
        let lamp = [NSColor.white.withAlphaComponent(0.14).cgColor, NSColor.white.withAlphaComponent(0).cgColor]
        if let gradient = CGGradient(colorsSpace: space, colors: lamp as CFArray, locations: [0, 1]) {
            ctx.saveGState()
            ctx.clip(to: felt)
            ctx.drawRadialGradient(gradient, startCenter: CGPoint(x: felt.midX, y: felt.midY), startRadius: 0,
                                   endCenter: CGPoint(x: felt.midX, y: felt.midY), endRadius: felt.width * 0.55, options: [])
            ctx.restoreGState()
        }
        // Head string and foot spot.
        ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.12).cgColor)
        ctx.setLineWidth(1)
        let headX = felt.minX + felt.width * 0.25
        ctx.move(to: CGPoint(x: headX, y: felt.minY)); ctx.addLine(to: CGPoint(x: headX, y: felt.maxY))
        ctx.strokePath()
        ctx.setFillColor(NSColor.white.withAlphaComponent(0.3).cgColor)
        let foot = CGPoint(x: felt.minX + felt.width * 0.75, y: felt.midY)
        ctx.fillEllipse(in: CGRect(x: foot.x - 2, y: foot.y - 2, width: 4, height: 4))

        // Pocket openings: the mouth between the cushion points and the hole behind it are one funnel, shaded from
        // the hole outward — black where the ball drops, easing back to cloth at the cushion points.
        for pocket in spec.pockets {
            let c = view(pocket.holeCenter)
            let hr = CGFloat(pocket.holeRadius) * s
            let reach = CGFloat(max((pocket.mouthA - pocket.holeCenter).length, (pocket.mouthB - pocket.holeCenter).length)) * s
            let funnel = [NSColor.black.cgColor, NSColor.black.cgColor,
                          NSColor(srgbRed: 0.05, green: 0.045, blue: 0.045, alpha: 1).cgColor,
                          color(spec.cloth, 0.3), color(spec.cloth, 0.68)]
            let rim = min(0.99, hr / max(reach, 1))
            guard let gradient = CGGradient(colorsSpace: space, colors: funnel as CFArray,
                                            locations: [0, rim * 0.62, rim * 0.97, min(0.995, rim + (1 - rim) * 0.45), 1]) else { continue }
            // Mouth and hole filled separately with the same gradient (one combined clip path would cancel their overlap).
            let mouth = CGMutablePath()
            mouth.addLines(between: [view(pocket.mouthA), view(pocket.jawA), view(pocket.jawB), view(pocket.mouthB)])
            mouth.closeSubpath()
            for shape in [mouth, CGPath(ellipseIn: CGRect(x: c.x - hr, y: c.y - hr, width: hr * 2, height: hr * 2), transform: nil)] {
                ctx.saveGState()
                ctx.addPath(shape)
                ctx.clip()
                ctx.drawRadialGradient(gradient, startCenter: c, startRadius: 0, endCenter: c, endRadius: reach,
                                       options: [.drawsAfterEndLocation])
                ctx.restoreGState()
            }
        }

        // Cushions: each rail's rubber runs nose to back and ends in the jaw faces cut at the pocket angle.
        let p = spec.pockets // top-left, top-side, top-right, bottom-left, bottom-side, bottom-right
        let rails: [(Vec2, Vec2, Vec2, Vec2)] = [
            (p[0].mouthA, p[1].mouthA, p[1].jawA, p[0].jawA), (p[1].mouthB, p[2].mouthA, p[2].jawA, p[1].jawB),
            (p[3].mouthA, p[4].mouthA, p[4].jawA, p[3].jawA), (p[4].mouthB, p[5].mouthA, p[5].jawA, p[4].jawB),
            (p[0].mouthB, p[3].mouthB, p[3].jawB, p[0].jawB), (p[2].mouthB, p[5].mouthB, p[5].jawB, p[2].jawB)
        ]
        let rubber = [color(spec.cloth, 0.95), color(spec.cloth, 0.62)]
        for (a, b, backB, backA) in rails {
            let pa = view(a), pb = view(b), qa = view(backA), qb = view(backB)
            ctx.saveGState()
            ctx.beginPath()
            ctx.move(to: pa); ctx.addLine(to: pb); ctx.addLine(to: qb); ctx.addLine(to: qa)
            ctx.closePath()
            ctx.clip()
            if let gradient = CGGradient(colorsSpace: space, colors: rubber as CFArray, locations: [0, 1]) {
                let nose = CGPoint(x: (pa.x + pb.x) / 2, y: (pa.y + pb.y) / 2)
                let back = CGPoint(x: (qa.x + qb.x) / 2, y: (qa.y + qb.y) / 2)
                ctx.drawLinearGradient(gradient, start: nose, end: back, options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
            }
            ctx.restoreGState()
            // A lit edge along the nose and a thin shadow on the cloth beside it.
            ctx.setStrokeColor(NSColor.white.withAlphaComponent(0.16).cgColor)
            ctx.setLineWidth(1)
            ctx.move(to: pa); ctx.addLine(to: pb)
            ctx.strokePath()
        }
        ctx.saveGState()
        ctx.clip(to: felt)
        ctx.setStrokeColor(NSColor.black.withAlphaComponent(0.18).cgColor)
        ctx.setLineWidth(3)
        ctx.stroke(felt.insetBy(dx: 1.5, dy: 1.5))
        ctx.restoreGState()
        guard let image = ctx.makeImage() else { return nil }
        cached = (layout.outer.size, backing, dark, spec.name, image)
        return image
    }

    private func diamond(_ ctx: CGContext, _ c: CGPoint, _ r: CGFloat) {
        ctx.beginPath()
        ctx.move(to: CGPoint(x: c.x, y: c.y - r))
        ctx.addLine(to: CGPoint(x: c.x + r * 0.7, y: c.y))
        ctx.addLine(to: CGPoint(x: c.x, y: c.y + r))
        ctx.addLine(to: CGPoint(x: c.x - r * 0.7, y: c.y))
        ctx.closePath()
        ctx.fillPath()
    }
}
