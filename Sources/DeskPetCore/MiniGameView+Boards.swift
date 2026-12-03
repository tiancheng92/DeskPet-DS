import AppKit
import CoreGraphics

private typealias Tic = MiniGamePalette.Tic
private typealias Reversi = MiniGamePalette.Reversi
private typealias Gomoku = MiniGamePalette.Gomoku
private typealias Disc = MiniGamePalette.Disc

extension MiniGameView {
    // MARK: - TicTacToe Drawing

    func drawTic(ctx: CGContext, owner: MiniGames) {
        let board = ticBoardFrame()
        guard board.width > 0 else { return }

        // Outer shadow & frame
        drawPill(
            ctx: ctx, rect: board, radius: 15,
            fill: Tic.frameFill, stroke: MiniGamePalette.boardStroke, shadow: Tic.frameShadow,
            lineWidth: 2, shadowY: 3
        )
        let innerRim = CGPath(roundedRect: board.insetBy(dx: 3, dy: 3), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.setStrokeColor(Tic.innerRim.cgColor)
        ctx.setLineWidth(4)
        ctx.addPath(innerRim)
        ctx.strokePath()

        let win = TicTacToe.winningLine(owner.ticBoard)
        let cells = ticCellRects()
        for (i, r) in cells.enumerated() {
            let mark = owner.ticBoard[i]
            let isWin = win?.contains(i) == true
            let isHint = owner.ticHint == i
            let isHover = hovered == .cell(i) && mark == nil && !owner.ticThinking && win == nil

            let bg: NSColor
            if isWin { bg = Tic.cellWin }
            else if isHint || isHover { bg = Tic.cellHighlight }
            else if i % 2 == 1 { bg = Tic.cellOdd }
            else { bg = Tic.cellEven }

            let cellPath = CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.setFillColor(bg.cgColor)
            ctx.addPath(cellPath)
            ctx.fillPath()

            if isHint {
                ctx.setStrokeColor(Tic.hintStroke.cgColor)
                ctx.setLineWidth(2)
                ctx.addPath(CGPath(roundedRect: r.insetBy(dx: 1, dy: 1), cornerWidth: 4, cornerHeight: 4, transform: nil))
                ctx.strokePath()
            }

            if mark == .x {
                drawChopsticks(ctx: ctx, in: r)
            } else if mark == .o {
                drawWaterRing(ctx: ctx, in: r)
            }
        }
    }

    func drawChopsticks(ctx: CGContext, in rect: CGRect) {
        let len = rect.height * 0.62
        let thick: CGFloat = max(5, rect.width * 0.09)
        for angle in [-43.0, 43.0] as [CGFloat] {
            ctx.saveGState()
            ctx.translateBy(x: rect.midX, y: rect.midY)
            ctx.rotate(by: angle * .pi / 180)
            let stick = CGRect(x: -thick / 2, y: -len / 2, width: thick, height: len)
            let path = CGPath(roundedRect: stick, cornerWidth: thick / 2, cornerHeight: thick / 2, transform: nil)
            ctx.saveGState()
            ctx.addPath(path)
            ctx.clip()
            fillRect(ctx, stick.minX, stick.minY, stick.width, stick.height * 0.16, Tic.chopstickTip)
            fillRect(ctx, stick.minX, stick.minY + stick.height * 0.16, stick.width, stick.height * 0.07, Tic.chopstickBand)
            fillRect(ctx, stick.minX, stick.minY + stick.height * 0.23, stick.width, stick.height * 0.07, Tic.chopstickBandShade)
            fillRect(ctx, stick.minX, stick.minY + stick.height * 0.30, stick.width, stick.height * 0.70, Tic.chopstickWood)
            ctx.restoreGState()
            ctx.setStrokeColor(Tic.chopstickOutline.cgColor)
            ctx.setLineWidth(1.1)
            ctx.addPath(path)
            ctx.strokePath()
            ctx.restoreGState()
        }
    }

    func drawWaterRing(ctx: CGContext, in rect: CGRect) {
        let d = rect.width * 0.48
        let ringRect = CGRect(x: rect.midX - d / 2, y: rect.midY - d / 2, width: d, height: d)
        let strokeW: CGFloat = max(4.5, d * 0.16)
        // Outer ink outline
        ctx.setStrokeColor(Tic.ringOutline.cgColor)
        ctx.setLineWidth(strokeW + 2.8)
        ctx.strokeEllipse(in: ringRect)
        // Blue water ring
        ctx.setStrokeColor(Tic.ringWater.cgColor)
        ctx.setLineWidth(strokeW)
        ctx.strokeEllipse(in: ringRect)
        // Small bow on top-right
        ctx.saveGState()
        ctx.translateBy(x: rect.midX + d * 0.32, y: rect.midY - d * 0.32)
        ctx.rotate(by: 21 * .pi / 180)
        fillShape(ctx, [(-6, -4), (0, -1), (6, -4), (5, 4), (0, 1.5), (-5, 4)], Tic.ringBow)
        ctx.restoreGState()
    }

    // MARK: - Reversi Drawing

    func drawReversi(ctx: CGContext, owner: MiniGames) {
        let board = reversiBoardFrame()
        guard board.width > 0 else { return }

        drawPill(
            ctx: ctx, rect: board, radius: 14,
            fill: Reversi.frameFill, stroke: MiniGamePalette.boardStroke, shadow: Reversi.frameShadow,
            lineWidth: 2, shadowY: 2
        )

        // Scalloped trim top & bottom
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: board.insetBy(dx: 2, dy: 2), cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.clip()
        var sx = board.minX + 7
        let scallopColor = Reversi.scallop
        while sx < board.maxX {
            fillOval(ctx, sx, board.minY + 1, 6.5, 5.5, scallopColor)
            fillOval(ctx, sx, board.maxY - 1, 6.5, 5.5, scallopColor)
            sx += 14
        }
        ctx.restoreGState()

        let rim = CGPath(roundedRect: board.insetBy(dx: 2.5, dy: 2.5), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.setStrokeColor(Reversi.rim.cgColor)
        ctx.setLineWidth(3)
        ctx.addPath(rim)
        ctx.strokePath()

        let game = owner.reversi
        let legal = Set(game.turn == 1 ? game.moves() : [])
        let flippedSet = Set(game.flipped)
        let flipProgress = owner.reversiFlipProgress
        let cells = reversiCellRects()

        for (i, r) in cells.enumerated() {
            let piece = game.cells[i]
            let isLegal = legal.contains(i)
            let isSuggested = owner.reversiHint == i
            let isHover = hovered == .cell(i) && isLegal

            let bg = (isSuggested || isHover) ? Reversi.cellHighlight : Reversi.cell
            let path = CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil)
            ctx.setFillColor(bg.cgColor)
            ctx.addPath(path)
            ctx.fillPath()

            if piece != 0 {
                let scaleX: CGFloat = (flippedSet.contains(i) && flipProgress < 1.0)
                    ? (0.18 + 0.82 * flipProgress) : 1.0
                drawDisc(ctx: ctx, in: r, isBlack: piece == 1, scaleX: scaleX, ratio: 0.77, shadow: true)
            } else if isLegal {
                let d = min(r.width, r.height) * 0.22
                let dot = CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
                drawRadialDisc(ctx: ctx, rect: dot, colors: Reversi.legalDot, border: Reversi.legalDotBorder)
            }

            if game.last == i {
                let d = min(r.width, r.height) * 0.14
                let dot = CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
                ctx.setFillColor(MiniGamePalette.lastMove.cgColor)
                ctx.fillEllipse(in: dot)
                ctx.setStrokeColor(Reversi.lastMoveStroke.cgColor)
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: dot)
            }
        }

        // Top-center decorative ribbon bow
        ctx.saveGState()
        ctx.translateBy(x: board.midX, y: board.minY + 3)
        fillShape(ctx, [(-13, -7), (-1, -2.5), (13, -7), (11, 7), (0, 2.5), (-11, 7)], Reversi.bow)
        fillOval(ctx, 0, 0, 3.2, 3.8, Reversi.bowKnot)
        ctx.restoreGState()
    }

    // MARK: - Gomoku Drawing

    func drawGomoku(ctx: CGContext, owner: MiniGames) {
        let board = gomokuBoardFrame()
        guard board.width > 0 else { return }

        drawPill(
            ctx: ctx, rect: board, radius: 14,
            fill: Gomoku.frameFill, stroke: Gomoku.frameStroke, shadow: Gomoku.frameShadow,
            lineWidth: 2, shadowY: 2
        )
        let rim = CGPath(roundedRect: board.insetBy(dx: 2.5, dy: 2.5), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.setStrokeColor(Gomoku.rim.cgColor)
        ctx.setLineWidth(3)
        ctx.addPath(rim)
        ctx.strokePath()

        let game = owner.gomoku
        let winSet = Set(game.winLine)
        let starCoords: Set<Int> = [3 * 15 + 3, 3 * 15 + 11, 7 * 15 + 7, 11 * 15 + 3, 11 * 15 + 11]
        let cells = gomokuCellRects()

        for (i, r) in cells.enumerated() {
            let piece = game.cells[i]
            let isWin = winSet.contains(i)
            let isSuggested = owner.gomokuHint == i
            let isHover = hovered == .cell(i) && piece == 0 && game.turn == 1

            let bg: NSColor
            if isWin { bg = Gomoku.cellWin }
            else if isSuggested || isHover { bg = Gomoku.cellHighlight }
            else { bg = Gomoku.cell }

            let path = CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil)
            ctx.setFillColor(bg.cgColor)
            ctx.addPath(path)
            ctx.fillPath()

            if piece == 0 && starCoords.contains(i) {
                fillOval(ctx, r.midX, r.midY, 2.2, 2.2, Gomoku.starPoint)
            }

            if piece != 0 {
                drawDisc(ctx: ctx, in: r, isBlack: piece == 1, scaleX: 1.0, ratio: 0.82, shadow: false)
            }

            if game.last == i {
                let d = min(r.width, r.height) * 0.24
                let dot = CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
                ctx.setFillColor(MiniGamePalette.lastMove.cgColor)
                ctx.fillEllipse(in: dot)
            }
        }
    }

    func drawDisc(ctx: CGContext, in cell: CGRect, isBlack: Bool, scaleX: CGFloat, ratio: CGFloat, shadow: Bool) {
        let d = min(cell.width, cell.height) * ratio
        ctx.saveGState()
        ctx.translateBy(x: cell.midX, y: cell.midY)
        if scaleX != 1.0 { ctx.scaleBy(x: scaleX, y: 1.0) }
        let rect = CGRect(x: -d / 2, y: -d / 2, width: d, height: d)
        if shadow {
            ctx.setFillColor(Disc.shadow.cgColor)
            ctx.fillEllipse(in: rect.offsetBy(dx: 0, dy: 1.8))
        }
        if isBlack {
            drawRadialDisc(ctx: ctx, rect: rect, colors: Disc.black, border: Disc.blackBorder)
        } else {
            drawRadialDisc(ctx: ctx, rect: rect, colors: Disc.white, border: Disc.whiteBorder)
        }
        ctx.restoreGState()
    }

    func drawRadialDisc(ctx: CGContext, rect: CGRect, colors: [NSColor], border: NSColor) {
        ctx.saveGState()
        ctx.addEllipse(in: rect)
        ctx.clip()
        let space = CGColorSpaceCreateDeviceRGB()
        let cgColors = colors.map(\.cgColor) as CFArray
        let locs: [CGFloat] = colors.count == 3 ? [0, 0.58, 1.0] : [0, 1.0]
        if let gradient = CGGradient(colorsSpace: space, colors: cgColors, locations: locs) {
            let start = CGPoint(x: rect.minX + rect.width * 0.34, y: rect.minY + rect.height * 0.26)
            let center = CGPoint(x: rect.midX, y: rect.midY)
            ctx.drawRadialGradient(gradient, startCenter: start, startRadius: 0, endCenter: center, endRadius: rect.width * 0.6, options: [.drawsAfterEndLocation])
        }
        ctx.restoreGState()
        ctx.setStrokeColor(border.cgColor)
        ctx.setLineWidth(1.0)
        ctx.strokeEllipse(in: rect)
    }
}
