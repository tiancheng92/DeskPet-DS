import AppKit
import CoreGraphics

private typealias Flight = MiniGamePalette.Flight
private typealias HUD = MiniGamePalette.HUD

// Flight chess board: a 12-per-side ring, four home lanes into the centre, the player's hangar bottom-right, the
// whale's top-left and the die bottom-left. The view is flipped (y grows downward).
extension MiniGameView {
    // MARK: Geometry

    func flightBoardFrame() -> CGRect { boardFrame(heightRatio: 0.96) }

    /// Distance between neighbouring ring cells.
    var flightStep: CGFloat { flightBoardFrame().width * 0.9 / CGFloat(FlightChess.sideLength) }

    private var flightCenter: CGPoint { CGPoint(x: flightBoardFrame().midX, y: flightBoardFrame().midY) }

    /// Centre of ring cell `index` (0 = bottom-left corner, counter-clockwise on screen).
    func flightRingPoint(_ index: Int) -> CGPoint {
        let step = flightStep, half = step * CGFloat(FlightChess.sideLength) / 2
        let c = flightCenter
        let side = index / FlightChess.sideLength
        let k = CGFloat(index % FlightChess.sideLength) * step
        switch side {
        case 0: return CGPoint(x: c.x - half + k, y: c.y + half)   // bottom, left → right
        case 1: return CGPoint(x: c.x + half, y: c.y + half - k)   // right, upward
        case 2: return CGPoint(x: c.x + half - k, y: c.y - half)   // top, right → left
        default: return CGPoint(x: c.x - half, y: c.y - half + k)  // left, downward
        }
    }

    /// Home lane cell `step` (1…5) of a board colour, or the centre for 6.
    func flightLanePoint(color: Int, step lane: Int) -> CGPoint {
        let mid = flightRingPoint(color * FlightChess.sideLength + FlightChess.sideLength / 2)
        let c = flightCenter
        let t = CGFloat(lane) / CGFloat(FlightChess.sideLength / 2)
        return CGPoint(x: mid.x + (c.x - mid.x) * t, y: mid.y + (c.y - mid.y) * t)
    }

    /// The inner quadrant beside a corner: 0 bottom-left, 1 bottom-right, 2 top-right, 3 top-left.
    private func flightQuadrant(_ corner: Int) -> CGRect {
        let step = flightStep, half = step * CGFloat(FlightChess.sideLength) / 2
        let c = flightCenter, inset = step * 0.85
        let size = half - inset * 2
        let x = corner == 0 || corner == 3 ? c.x - half + inset : c.x + inset
        let y = corner == 2 || corner == 3 ? c.y - half + inset : c.y + inset
        return CGRect(x: x, y: y, width: size, height: size)
    }

    func flightHangarRect(side: Int) -> CGRect { flightQuadrant(side == FlightChess.player ? 1 : 3) }

    func flightDiceRect() -> CGRect {
        let area = flightQuadrant(0)
        let size = min(area.width, area.height) * 0.46
        return CGRect(x: area.midX - size / 2, y: area.midY - size / 2 - size * 0.12, width: size, height: size)
    }

    /// Where a plane is drawn for a progress value (hangar slots keep each plane in its own corner of the hangar).
    func flightPoint(side: Int, plane: Int, progress: Int) -> CGPoint {
        if progress < 0 {
            let hangar = flightHangarRect(side: side).insetBy(dx: flightStep * 0.35, dy: flightStep * 0.35)
            let col = CGFloat(plane % 2), row = CGFloat(plane / 2)
            return CGPoint(x: hangar.minX + hangar.width * (0.25 + 0.5 * col), y: hangar.minY + hangar.height * (0.3 + 0.5 * row))
        }
        if let ring = FlightChess.ringIndex(side: side, progress: progress) { return flightRingPoint(ring) }
        return flightLanePoint(color: FlightChess.colors[side], step: progress - FlightChess.ringSteps)
    }

    var flightPieceRadius: CGFloat { flightStep * 0.4 }

    /// Clickable areas for the player's four planes.
    func flightPieceRects() -> [CGRect] {
        guard let owner else { return [] }
        let r = flightPieceRadius + 2
        return (0..<FlightChess.planeCount).map { plane in
            let p = flightPoint(side: FlightChess.player, plane: plane, progress: owner.flight.progress[FlightChess.player][plane])
            let offset = stackOffset(side: FlightChess.player, plane: plane, game: owner.flight)
            return CGRect(x: p.x + offset.x - r, y: p.y + offset.y - r, width: r * 2, height: r * 2)
        }
    }

    /// Planes sharing a cell fan out slightly so each stays clickable.
    private func stackOffset(side: Int, plane: Int, game: FlightChess) -> CGPoint {
        let p = game.progress[side][plane]
        guard p >= 0 else { return .zero }
        let mates = (0..<FlightChess.planeCount).filter { game.progress[side][$0] == p }
        guard mates.count > 1, let slot = mates.firstIndex(of: plane) else { return .zero }
        let spread = flightStep * 0.18
        let angle = CGFloat(slot) / CGFloat(mates.count) * 2 * .pi + (side == FlightChess.whale ? .pi / 4 : 0)
        return CGPoint(x: cos(angle) * spread, y: sin(angle) * spread)
    }

    // MARK: Drawing

    func drawFlight(ctx: CGContext, owner: MiniGames) {
        let board = flightBoardFrame()
        guard board.width > 0 else { return }
        drawPill(ctx: ctx, rect: board, radius: 16, fill: Flight.frameFill, stroke: MiniGamePalette.boardStroke,
                 shadow: Flight.frameShadow, lineWidth: 2, shadowY: 3)
        let step = flightStep
        let cell = step * 0.86

        // Field, hangars and the decorative quadrant.
        for corner in 0..<4 {
            let area = flightQuadrant(corner)
            let tint: NSColor
            switch corner {
            case 1: tint = Flight.cellsSoft[0]
            case 3: tint = Flight.cellsSoft[2]
            default: tint = Flight.field
            }
            roundBox(ctx, area.minX, area.minY, area.width, area.height, step * 0.45, fill: tint, stroke: MiniGamePalette.boardStroke.withAlphaComponent(0.35))
        }
        let labelFont = gameFont(size: max(9, step * 0.34))
        let playerHangar = flightHangarRect(side: FlightChess.player)
        drawCenteredText("你的机库", in: CGRect(x: playerHangar.minX, y: playerHangar.maxY - step * 0.55, width: playerHangar.width, height: step * 0.5),
                         font: labelFont, color: HUD.text)
        let whaleHangar = flightHangarRect(side: FlightChess.whale)
        drawCenteredText("大肥鱼机库", in: CGRect(x: whaleHangar.minX, y: whaleHangar.maxY - step * 0.55, width: whaleHangar.width, height: step * 0.5),
                         font: labelFont, color: HUD.text)
        let deco = flightQuadrant(2)
        drawRice(ctx, deco.midX, deco.midY - step * 0.35, step / 20)
        drawCenteredText("四架先回家就开饭", in: CGRect(x: deco.minX, y: deco.midY + step * 0.45, width: deco.width, height: step * 0.6),
                         font: labelFont, color: HUD.text)

        // Home lanes and the centre bowl.
        for color in 0..<4 {
            for lane in 1..<(FlightChess.sideLength / 2) {
                let p = flightLanePoint(color: color, step: lane)
                roundBox(ctx, p.x - cell / 2, p.y - cell / 2, cell, cell, cell * 0.28, fill: Flight.cellsSoft[color])
            }
        }
        let c = CGPoint(x: board.midX, y: board.midY)
        fillOval(ctx, c.x, c.y, step * 0.6, step * 0.6, MiniGameView.inkColor)
        fillOval(ctx, c.x, c.y, step * 0.53, step * 0.53, Flight.goal)
        drawRice(ctx, c.x, c.y + step * 0.05, step / 26)

        // Ring.
        for index in 0..<FlightChess.ringCells {
            let p = flightRingPoint(index)
            let color = FlightChess.color(ofRing: index)
            roundBox(ctx, p.x - cell / 2, p.y - cell / 2, cell, cell, cell * 0.28, fill: Flight.cells[color])
        }
        for color in [FlightChess.colors[FlightChess.player], FlightChess.colors[FlightChess.whale]] {
            drawStartArrow(ctx: ctx, at: flightRingPoint(FlightChess.start(ofColor: color)), side: color, size: cell)
        }

        drawFlightDie(ctx: ctx, owner: owner)
        drawFlightPieces(ctx: ctx, owner: owner)
    }

    /// Small chevron on a start cell pointing along the direction of travel.
    private func drawStartArrow(ctx: CGContext, at p: CGPoint, side color: Int, size: CGFloat) {
        let s = size * 0.22
        ctx.saveGState()
        ctx.translateBy(x: p.x, y: p.y)
        // Bottom side travels right (0°); top side travels left (180°).
        ctx.rotate(by: CGFloat(color / 2) * .pi)
        fillShape(ctx, [(-s, -s), (s, 0), (-s, s), (-s * 0.4, 0)], MiniGameView.laceColor)
        ctx.restoreGState()
    }

    private func drawFlightDie(ctx: CGContext, owner: MiniGames) {
        let rect = flightDiceRect()
        let rollable = owner.flight.turn == FlightChess.player && owner.flight.die == nil && !owner.flightBusy
        let fill = rollable && hovered == .dice ? Flight.dieHover : Flight.dieFace
        let shown = owner.flightShownDie
        let tilt: CGFloat = shown?.side == FlightChess.whale ? -0.12 : 0.1
        ctx.saveGState()
        ctx.translateBy(x: rect.midX, y: rect.midY)
        ctx.rotate(by: tilt)
        let face = CGRect(x: -rect.width / 2, y: -rect.height / 2, width: rect.width, height: rect.height)
        roundBox(ctx, face.minX + 1.5, face.minY + 2.5, face.width, face.height, face.width * 0.2, fill: Flight.frameShadow, stroke: nil)
        roundBox(ctx, face.minX, face.minY, face.width, face.height, face.width * 0.2, fill: fill)
        if rollable {
            ctx.setStrokeColor(Flight.selectable.cgColor)
            ctx.setLineWidth(2.5)
            ctx.addPath(CGPath(roundedRect: face.insetBy(dx: -3, dy: -3), cornerWidth: face.width * 0.24, cornerHeight: face.width * 0.24, transform: nil))
            ctx.strokePath()
        }
        let pip = face.width * 0.09
        let q = face.width * 0.26
        let spots: [Int: [(CGFloat, CGFloat)]] = [
            1: [(0, 0)], 2: [(-q, -q), (q, q)], 3: [(-q, -q), (0, 0), (q, q)],
            4: [(-q, -q), (q, -q), (-q, q), (q, q)], 5: [(-q, -q), (q, -q), (0, 0), (-q, q), (q, q)],
            6: [(-q, -q), (q, -q), (-q, 0), (q, 0), (-q, q), (q, q)]
        ]
        let value = shown?.value ?? 6
        let pipColor = shown?.side == FlightChess.whale ? Flight.whale : (shown == nil ? Flight.diePip.withAlphaComponent(0.35) : Flight.diePip)
        for (x, y) in spots[value] ?? [] { fillOval(ctx, x, y, pip, pip, pipColor) }
        ctx.restoreGState()

        let caption: String
        if let winner = owner.flight.winner {
            caption = winner == FlightChess.player ? "你赢了！" : "大肥鱼赢了"
        } else if rollable {
            caption = owner.flight.sixes > 0 ? "再掷一次" : "点我掷骰子"
        } else if let shown {
            caption = (shown.side == FlightChess.player ? "你" : "大肥鱼") + "掷出 \(shown.value)"
        } else {
            caption = ""
        }
        let area = flightQuadrant(0)
        drawCenteredText(caption, in: CGRect(x: area.minX, y: rect.maxY + flightStep * 0.18, width: area.width, height: flightStep * 0.6),
                         font: gameFont(size: max(10, flightStep * 0.38)), color: HUD.text)
    }

    private func drawFlightPieces(ctx: CGContext, owner: MiniGames) {
        let game = owner.flight
        let selectable = owner.flightSelectable
        let now = ProcessInfo.processInfo.systemUptime
        var moving: (side: Int, plane: Int, point: CGPoint)?
        if let animation = owner.flightAnimation, !animation.path.isEmpty {
            let elapsed = max(0, now - animation.started) / MiniGames.flightStepDuration
            let k = min(Int(elapsed), animation.path.count - 1)
            let t = CGFloat(min(1, elapsed - Double(k)))
            let fromProgress = k == 0 ? animation.path[0] - 1 : animation.path[k - 1]
            let a = flightPoint(side: animation.side, plane: animation.plane, progress: fromProgress)
            let b = flightPoint(side: animation.side, plane: animation.plane, progress: animation.path[k])
            let hop = sin(t * .pi) * flightStep * 0.25
            moving = (animation.side, animation.plane, CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t - hop))
        }
        // Whale first so the player's planes stay on top where they share a cell.
        for side in [FlightChess.whale, FlightChess.player] {
            for plane in 0..<FlightChess.planeCount {
                var point: CGPoint
                if let moving, moving.side == side, moving.plane == plane { continue }
                let p = game.progress[side][plane]
                point = flightPoint(side: side, plane: plane, progress: p)
                let offset = stackOffset(side: side, plane: plane, game: game)
                point.x += offset.x; point.y += offset.y
                let ring: NSColor? = side == FlightChess.player && owner.flightHint == plane ? Flight.hint
                    : (side == FlightChess.player && selectable.contains(plane) ? Flight.selectable : nil)
                drawFlightPiece(ctx: ctx, side: side, at: point, ring: ring, hovered: side == FlightChess.player && hovered == .cell(plane) && ring != nil, home: p == FlightChess.goal)
            }
        }
        if let moving { drawFlightPiece(ctx: ctx, side: moving.side, at: moving.point, ring: nil, hovered: false, home: false) }
    }

    private func drawFlightPiece(ctx: CGContext, side: Int, at p: CGPoint, ring: NSColor?, hovered: Bool, home: Bool) {
        let r = flightPieceRadius * (home ? 0.7 : 1)
        if let ring {
            ctx.setStrokeColor(ring.cgColor)
            ctx.setLineWidth(hovered ? 4 : 3)
            ctx.strokeEllipse(in: CGRect(x: p.x - r - 3.5, y: p.y - r - 3.5, width: (r + 3.5) * 2, height: (r + 3.5) * 2))
        }
        fillOval(ctx, p.x, p.y + 1.5, r, r, MiniGamePalette.Flight.frameShadow)
        fillOval(ctx, p.x, p.y, r, r, MiniGameView.inkColor)
        fillOval(ctx, p.x, p.y, r - 1.6, r - 1.6, side == FlightChess.player ? Flight.player : Flight.whale)
        if side == FlightChess.player {
            drawRice(ctx, p.x, p.y + r * 0.05, r / 13)
        } else {
            ctx.saveGState()
            ctx.translateBy(x: p.x, y: p.y)
            ctx.scaleBy(x: r / 20, y: r / 20)
            drawLittleWhale(ctx, 0, 0, 1, 0)
            ctx.restoreGState()
        }
    }
}
