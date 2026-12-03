import AppKit
import CoreGraphics

// MARK: - ShoreRun & WhaleTrain Drawing

private typealias Shore = MiniGamePalette.Shore
private typealias Snake = MiniGamePalette.Snake

extension MiniGameView {
    func drawShore(ctx: CGContext, owner: MiniGames) {
        guard stageRect.width > 0, stageRect.height > 0 else { return }
        let game = owner.shore
        let W: CGFloat = 720
        let shoreTop: CGFloat = 96
        let cam = max(0, min(2122 - Double(W), game.x - Double(W) * 0.30))

        ctx.saveGState()
        ctx.clip(to: stageRect)
        ctx.translateBy(x: stageRect.minX, y: stageRect.minY)
        ctx.scaleBy(x: stageRect.width / W, y: stageRect.height / (320 - shoreTop))
        ctx.translateBy(x: CGFloat(-cam), y: -shoreTop)

        drawBanner(ctx, 1090, 218, game.checkpoint ? Shore.checkpointReached : Shore.checkpointWaiting)
        drawBanner(ctx, CGFloat(ShoreRun.flag), 129, Shore.goalFlag)

        for (i, p) in ShoreRun.platforms.enumerated() {
            if p.x + p.width >= cam && p.x <= cam + Double(W) {
                drawPlatform(ctx, p, opened: game.opened.contains(i))
            }
        }

        if let pop = game.ricePop {
            let phase = Double(26 - pop.frames) / 26.0
            ctx.saveGState()
            ctx.setAlpha(CGFloat(min(1.0, Double(pop.frames) / 7.0)))
            drawRice(ctx, CGFloat(pop.x), CGFloat(pop.y - sin(phase * .pi) * 18), 0.75)
            ctx.restoreGState()
        }

        if !game.grounded && game.status == .play {
            let foot = game.y + 35
            let center = game.x + 11
            let below = ShoreRun.platforms.filter { center >= $0.x && center <= $0.x + $0.width && $0.y >= foot - 0.5 }
            if let landing = below.map(\.y).min() {
                let rx = max(4, 11 - (landing - foot) * 0.045)
                fillOval(ctx, CGFloat(center), CGFloat(landing + 2), CGFloat(rx), 2, Shore.landingShadow)
            }
        }

        let t = owner.clock
        for (i, pos) in ShoreRun.ricePositions.enumerated() where !game.collected.contains(i) {
            drawRice(ctx, CGFloat(pos.x), CGFloat(pos.y + sin(t * 3 + Double(i)) * 1.5), 0.85)
        }

        for crab in game.crabs where crab.alive {
            let x = CGFloat(crab.x)
            let y = CGFloat(ShoreRun.floor - 8)
            for side in [-1.0, 1.0] as [CGFloat] {
                fillOval(ctx, x + side * 11, y - 2, 4, 3, Shore.crabClaw)
                fillRect(ctx, x + side * 8, y + 3, 3, 4, Shore.crabLeg)
                fillOval(ctx, x + side * 5, y - 6, 2, 3, Shore.crabEyeStalk)
            }
            fillOval(ctx, x, y, 10, 6, Shore.crabShell)
            fillOval(ctx, x - 4, y - 5, 1, 1, Shore.crabEye)
            fillOval(ctx, x + 4, y - 5, 1, 1, Shore.crabEye)
        }

        ctx.restoreGState()
    }

    func drawSnake(ctx: CGContext, owner: MiniGames) {
        guard stageRect.width > 0, stageRect.height > 0 else { return }
        let game = owner.train
        let W: CGFloat = 720
        let seaHeight: CGFloat = 400
        let cell: CGFloat = 38
        let left = (W - CGFloat(WhaleTrain.cols) * cell) / 2
        let top = (seaHeight - CGFloat(WhaleTrain.rows) * cell) / 2
        let progress = game.status == .play ? min(1.0, owner.stepElapsed / game.stepInterval) : 1.0

        ctx.saveGState()
        ctx.clip(to: stageRect)
        ctx.translateBy(x: stageRect.minX, y: stageRect.minY)
        ctx.scaleBy(x: stageRect.width / W, y: stageRect.height / seaHeight)

        roundBox(ctx, left - 4, top - 4, CGFloat(WhaleTrain.cols) * cell + 8, CGFloat(WhaleTrain.rows) * cell + 8, 8, fill: Snake.seaRim)
        for y in 0..<WhaleTrain.rows {
            for x in 0..<WhaleTrain.cols {
                let color = (x + y) % 2 == 1 ? Snake.tileDark : Snake.tileLight
                fillRect(ctx, left + CGFloat(x) * cell, top + CGFloat(y) * cell, cell, cell, color)
            }
        }

        if let food = game.food {
            drawRice(ctx, left + (CGFloat(food.x) + 0.5) * cell, top + (CGFloat(food.y) + 0.5) * cell, 1.52, bowl: Snake.foodBowl)
        }

        for i in stride(from: game.body.count - 1, through: 1, by: -1) {
            let p = game.body[i]
            let toward = game.body[i - 1]
            let pos = game.interpolatedPosition(index: i, progress: progress)
            drawLittleWhale(
                ctx,
                left + (CGFloat(pos.x) + 0.5) * cell,
                top + (CGFloat(pos.y) + 0.5) * cell,
                CGFloat(toward.x - p.x),
                CGFloat(toward.y - p.y)
            )
        }

        ctx.restoreGState()
    }

    // MARK: - Shore Scenery

    func drawPlatform(_ ctx: CGContext, _ p: ShoreRun.Platform, opened: Bool) {
        let x = CGFloat(p.x), y = CGFloat(p.y), w = CGFloat(p.width), h = CGFloat(p.height)
        switch p.kind {
        case .shore:
            roundBox(ctx, x + 1, y + 1, w - 2, min(43, h), 8, fill: Shore.sand)
            var i: CGFloat = 10
            while i < w - 8 {
                fillOval(ctx, x + i, y + 11, 10, 6, Self.inkColor)
                fillOval(ctx, x + i, y + 9.5, 10, 6, Self.laceColor)
                fillOval(ctx, x + i, y + 28, 1.5, 1.5, Shore.sandDot)
                i += 22
            }
            roundBox(ctx, x + 1, y + 1, w - 2, 10, 4, fill: Self.laceColor)
            var r: CGFloat = 39
            while r < w - 12 {
                drawRibbon(ctx, x + r, y + 23, 0.63)
                r += 115
            }
        case .pipe:
            roundBox(ctx, x + 4, y + 3, w - 8, h - 3, 5, fill: Shore.pipe)
            fillRect(ctx, x + 8, y + 12, 3, h - 17, Shore.pipeHighlight)
            roundBox(ctx, x + 1, y + 1, w - 2, 9, 3, fill: Shore.pipeCap)
            drawRibbon(ctx, x + w / 2, y + h * 0.57, 0.7)
        case .dock:
            let floorY = CGFloat(ShoreRun.floor)
            roundBox(ctx, x + 7, y + 4, 5, floorY - y - 4, 2, fill: Shore.dockPost)
            roundBox(ctx, x + w - 12, y + 4, 5, floorY - y - 4, 2, fill: Shore.dockPost)
            roundBox(ctx, x + 1, y + 1, w - 2, h - 2, 5, fill: Shore.dockDeck)
            roundBox(ctx, x + 1, y + 1, w - 2, 7, 3, fill: Self.laceColor)
            drawRibbon(ctx, x + w / 2, y + h / 2 + 2, 0.6)
        case .rice, .brick:
            let isClosedRice = p.kind == .rice && !opened
            roundBox(ctx, x + 0.8, y + 0.8, w - 1.6, h - 1.6, 4, fill: isClosedRice ? Shore.riceBlock : Shore.brick)
            if isClosedRice {
                drawRice(ctx, x + w / 2, y + h / 2, 0.82)
            } else {
                roundBox(ctx, x + 3, y + 3, w - 6, 5, 2, fill: Self.laceColor, stroke: nil)
                drawRibbon(ctx, x + w / 2, y + h / 2 + 2, 0.56)
            }
        }
    }

    func drawBanner(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ color: NSColor) {
        let floorY = CGFloat(ShoreRun.floor)
        roundBox(ctx, x, y, 3, floorY - y, 1.4, fill: Shore.flagPole)
        fillOval(ctx, x + 1.5, y, 3.5, 3.5, Self.laceColor)
        fillShape(ctx, [(x + 3, y + 2), (x + 34, y + 5), (x + 27, y + 12), (x + 34, y + 20), (x + 3, y + 19)], Self.inkColor)
        fillShape(ctx, [(x + 4, y + 4), (x + 30, y + 6), (x + 24, y + 12), (x + 30, y + 18), (x + 4, y + 17)], color)
        drawRice(ctx, x + 14, y + 11, 0.41)
    }
}
