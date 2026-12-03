import AppKit
import CoreGraphics

// MARK: - ShoreRun & WhaleTrain Drawing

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

        drawBanner(ctx, 1090, 218, game.checkpoint ? NSColor(hex: 0xe77753) : NSColor(hex: 0xf8ebbd))
        drawBanner(ctx, CGFloat(ShoreRun.flag), 129, NSColor(hex: 0xe67651))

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
                fillOval(ctx, CGFloat(center), CGFloat(landing + 2), CGFloat(rx), 2, NSColor(hex: 0x405175, alpha: 0.6))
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
                fillOval(ctx, x + side * 11, y - 2, 4, 3, NSColor(hex: 0xce6952))
                fillRect(ctx, x + side * 8, y + 3, 3, 4, NSColor(hex: 0xa25144))
                fillOval(ctx, x + side * 5, y - 6, 2, 3, NSColor(hex: 0x874f49))
            }
            fillOval(ctx, x, y, 10, 6, NSColor(hex: 0xdc7960))
            fillOval(ctx, x - 4, y - 5, 1, 1, NSColor(hex: 0x362f39))
            fillOval(ctx, x + 4, y - 5, 1, 1, NSColor(hex: 0x362f39))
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

        roundBox(ctx, left - 4, top - 4, CGFloat(WhaleTrain.cols) * cell + 8, CGFloat(WhaleTrain.rows) * cell + 8, 8, fill: NSColor(hex: 0xaccfe3))
        for y in 0..<WhaleTrain.rows {
            for x in 0..<WhaleTrain.cols {
                let color = (x + y) % 2 == 1 ? NSColor(hex: 0x253c58) : NSColor(hex: 0x2b4460)
                fillRect(ctx, left + CGFloat(x) * cell, top + CGFloat(y) * cell, cell, cell, color)
            }
        }

        if let food = game.food {
            drawRice(ctx, left + (CGFloat(food.x) + 0.5) * cell, top + (CGFloat(food.y) + 0.5) * cell, 1.52, bowl: NSColor(hex: 0xff994a))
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
}
