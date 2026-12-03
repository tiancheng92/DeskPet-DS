import AppKit
import CoreGraphics

extension MiniGameView {
    // MARK: - TicTacToe Drawing

    func drawTic(ctx: CGContext, owner: MiniGames) {
        let board = ticBoardFrame()
        guard board.width > 0 else { return }

        // Outer shadow & frame
        let dark = isDark
        drawPill(
            ctx: ctx, rect: board, radius: 15,
            fill: dark ? NSColor(hex: 0x24364e) : NSColor(hex: 0x8c9dc5),
            stroke: dark ? NSColor(hex: 0x7ba4d8) : NSColor(hex: 0x354978),
            shadow: dark ? NSColor(hex: 0x111c2b) : NSColor(hex: 0x7886ad),
            lineWidth: 2, shadowY: 3
        )
        let innerRim = CGPath(roundedRect: board.insetBy(dx: 3, dy: 3), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.setStrokeColor((dark ? NSColor(hex: 0x3c587c) : NSColor(hex: 0xcfdef6)).cgColor)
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
            if dark {
                if isWin { bg = NSColor(hex: 0x5c4b24) }
                else if isHint || isHover { bg = NSColor(hex: 0x354d6d) }
                else if i % 2 == 1 { bg = NSColor(hex: 0x1e2e42) }
                else { bg = NSColor(hex: 0x243850) }
            } else {
                if isWin { bg = NSColor(hex: 0xffe097) }
                else if isHint || isHover { bg = NSColor(hex: 0xffedb9) }
                else if i % 2 == 1 { bg = NSColor(hex: 0xf3ecdf) }
                else { bg = NSColor(hex: 0xfff7e3) }
            }

            let cellPath = CGPath(roundedRect: r, cornerWidth: 5, cornerHeight: 5, transform: nil)
            ctx.setFillColor(bg.cgColor)
            ctx.addPath(cellPath)
            ctx.fillPath()

            if isHint {
                ctx.setStrokeColor((dark ? NSColor(hex: 0xf0b86c) : NSColor(hex: 0xbb7b42)).cgColor)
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
            fillRect(ctx, stick.minX, stick.minY, stick.width, stick.height * 0.16, NSColor(hex: 0xe5ada4))
            fillRect(ctx, stick.minX, stick.minY + stick.height * 0.16, stick.width, stick.height * 0.07, NSColor(hex: 0xfff0d1))
            fillRect(ctx, stick.minX, stick.minY + stick.height * 0.23, stick.width, stick.height * 0.07, NSColor(hex: 0xd8947a))
            fillRect(ctx, stick.minX, stick.minY + stick.height * 0.30, stick.width, stick.height * 0.70, NSColor(hex: 0xf2c69c))
            ctx.restoreGState()
            ctx.setStrokeColor(NSColor(hex: 0x81564e).cgColor)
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
        ctx.setStrokeColor(NSColor(hex: 0x354978).cgColor)
        ctx.setLineWidth(strokeW + 2.8)
        ctx.strokeEllipse(in: ringRect)
        // Blue water ring
        ctx.setStrokeColor(NSColor(hex: 0x7ea5d6).cgColor)
        ctx.setLineWidth(strokeW)
        ctx.strokeEllipse(in: ringRect)
        // Small bow on top-right
        ctx.saveGState()
        ctx.translateBy(x: rect.midX + d * 0.32, y: rect.midY - d * 0.32)
        ctx.rotate(by: 21 * .pi / 180)
        fillShape(ctx, [(-6, -4), (0, -1), (6, -4), (5, 4), (0, 1.5), (-5, 4)], NSColor(hex: 0x6b88bb))
        ctx.restoreGState()
    }

    // MARK: - Reversi Drawing

    func drawReversi(ctx: CGContext, owner: MiniGames) {
        let board = reversiBoardFrame()
        guard board.width > 0 else { return }

        let dark = isDark
        drawPill(
            ctx: ctx, rect: board, radius: 14,
            fill: dark ? NSColor(hex: 0x22344a) : NSColor(hex: 0x7e96b8),
            stroke: dark ? NSColor(hex: 0x7ba4d8) : NSColor(hex: 0x354978),
            shadow: dark ? NSColor(hex: 0x101a28) : NSColor(hex: 0x354978),
            lineWidth: 2, shadowY: 2
        )

        // Scalloped trim top & bottom
        ctx.saveGState()
        ctx.addPath(CGPath(roundedRect: board.insetBy(dx: 2, dy: 2), cornerWidth: 12, cornerHeight: 12, transform: nil))
        ctx.clip()
        var sx = board.minX + 7
        let scallopColor = dark ? NSColor(hex: 0x3f5b7f) : NSColor(hex: 0xfff7e4)
        while sx < board.maxX {
            fillOval(ctx, sx, board.minY + 1, 6.5, 5.5, scallopColor)
            fillOval(ctx, sx, board.maxY - 1, 6.5, 5.5, scallopColor)
            sx += 14
        }
        ctx.restoreGState()

        let rim = CGPath(roundedRect: board.insetBy(dx: 2.5, dy: 2.5), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.setStrokeColor((dark ? NSColor(hex: 0x48698f) : NSColor(hex: 0xb7cdef)).cgColor)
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

            let bg: NSColor
            if dark {
                bg = (isSuggested || isHover) ? NSColor(hex: 0x564829) : NSColor(hex: 0x264458)
            } else {
                bg = (isSuggested || isHover) ? NSColor(hex: 0xffdda0) : NSColor(hex: 0xa8c4d5)
            }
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
                drawRadialDisc(ctx: ctx, rect: dot, colors: [NSColor(hex: 0xfff8e9), NSColor(hex: 0x50769b)], border: NSColor(hex: 0x355675))
            }

            if game.last == i {
                let d = min(r.width, r.height) * 0.14
                let dot = CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
                ctx.setFillColor(NSColor(hex: 0xe6924a).cgColor)
                ctx.fillEllipse(in: dot)
                ctx.setStrokeColor(NSColor(hex: 0x824f33).cgColor)
                ctx.setLineWidth(1)
                ctx.strokeEllipse(in: dot)
            }
        }

        // Top-center decorative ribbon bow
        ctx.saveGState()
        ctx.translateBy(x: board.midX, y: board.minY + 3)
        fillShape(ctx, [(-13, -7), (-1, -2.5), (13, -7), (11, 7), (0, 2.5), (-11, 7)], NSColor(hex: 0x5578a9))
        fillOval(ctx, 0, 0, 3.2, 3.8, NSColor(hex: 0xcce3f5))
        ctx.restoreGState()
    }

    // MARK: - Gomoku Drawing

    func drawGomoku(ctx: CGContext, owner: MiniGames) {
        let board = gomokuBoardFrame()
        guard board.width > 0 else { return }

        let dark = isDark
        drawPill(
            ctx: ctx, rect: board, radius: 14,
            fill: dark ? NSColor(hex: 0x423325) : NSColor(hex: 0xd8b784),
            stroke: dark ? NSColor(hex: 0x9b8266) : NSColor(hex: 0x354978),
            shadow: dark ? NSColor(hex: 0x16110c) : NSColor(hex: 0x354978),
            lineWidth: 2, shadowY: 2
        )
        let rim = CGPath(roundedRect: board.insetBy(dx: 2.5, dy: 2.5), cornerWidth: 12, cornerHeight: 12, transform: nil)
        ctx.setStrokeColor((dark ? NSColor(hex: 0x6b543d) : NSColor(hex: 0xefd9b2)).cgColor)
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
            if dark {
                if isWin { bg = NSColor(hex: 0x7b5c26) }
                else if isSuggested || isHover { bg = NSColor(hex: 0x674e34) }
                else { bg = NSColor(hex: 0x523f2e) }
            } else {
                if isWin { bg = NSColor(hex: 0xffd27a) }
                else if isSuggested || isHover { bg = NSColor(hex: 0xffe5a8) }
                else { bg = NSColor(hex: 0xe8cda0) }
            }

            let path = CGPath(roundedRect: r, cornerWidth: 2, cornerHeight: 2, transform: nil)
            ctx.setFillColor(bg.cgColor)
            ctx.addPath(path)
            ctx.fillPath()

            if piece == 0 && starCoords.contains(i) {
                fillOval(ctx, r.midX, r.midY, 2.2, 2.2, dark ? NSColor(hex: 0xc2a37c) : NSColor(hex: 0x9b794a))
            }

            if piece != 0 {
                drawDisc(ctx: ctx, in: r, isBlack: piece == 1, scaleX: 1.0, ratio: 0.82, shadow: false)
            }

            if game.last == i {
                let d = min(r.width, r.height) * 0.24
                let dot = CGRect(x: r.midX - d / 2, y: r.midY - d / 2, width: d, height: d)
                ctx.setFillColor(NSColor(hex: 0xe6924a).cgColor)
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
            ctx.setFillColor(NSColor(hex: 0x436c6b, alpha: 0.45).cgColor)
            ctx.fillEllipse(in: rect.offsetBy(dx: 0, dy: 1.8))
        }
        if isBlack {
            drawRadialDisc(ctx: ctx, rect: rect, colors: [NSColor(hex: 0x52617a), NSColor(hex: 0x182436)], border: NSColor(hex: 0x152030))
        } else {
            drawRadialDisc(ctx: ctx, rect: rect, colors: [.white, NSColor(hex: 0xfff8e0), NSColor(hex: 0xd8d3c2)], border: NSColor(hex: 0x748589))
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
