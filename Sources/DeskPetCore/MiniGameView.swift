import AppKit
import CoreGraphics


// MARK: - Color Helpers

extension NSColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1.0) {
        let r = CGFloat((hex >> 16) & 0xFF) / 255.0
        let g = CGFloat((hex >> 8) & 0xFF) / 255.0
        let b = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: r, green: g, blue: b, alpha: alpha)
    }
}


// MARK: - Native AppKit Mini-Game View

@MainActor
final class MiniGameView: NSView {
    weak var owner: MiniGames?
    private(set) var targets: [(id: GameHitTarget, rect: CGRect)] = []
    private(set) var stageRect: CGRect = .zero
    private(set) var headerRect: CGRect = .zero
    private(set) var footerRect: CGRect = .zero
    private(set) var hovered: GameHitTarget?

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override var isOpaque: Bool { false }

    func targetAt(_ point: CGPoint) -> GameHitTarget? {
        targets.first(where: { $0.rect.contains(point) })?.id
    }

    func rect(for target: GameHitTarget) -> CGRect? {
        targets.first(where: { $0.id == target })?.rect
    }

    func updateHover(at point: CGPoint) -> Bool {
        let hit = targetAt(point)
        if hit != hovered {
            hovered = hit
            needsDisplay = true
        }
        return hit != nil
    }

    override func keyDown(with event: NSEvent) {
        owner?.handleKeyDown(event)
    }

    override func keyUp(with event: NSEvent) {
        owner?.handleKeyUp(event)
    }

    override func mouseDown(with event: NSEvent) {
        let pt = convert(event.locationInWindow, from: nil)
        if let hit = targetAt(pt) {
            owner?.handleClick(hit)
        }
    }

    override func setFrameSize(_ newSize: NSSize) {
        super.setFrameSize(newSize)
        rebuildLayout()
        needsDisplay = true
    }

    func rebuildLayout() {
        guard let owner else {
            targets = []
            return
        }
        let w = bounds.width
        let h = bounds.height
        let headerH: CGFloat = 42
        let footerH: CGFloat = 48
        let stageH = max(0, h - headerH - footerH - 2)

        if owner.mode == .shore {
            stageRect = CGRect(x: 0, y: 0, width: w, height: stageH)
            headerRect = CGRect(x: 0, y: stageRect.maxY + 1, width: w, height: headerH)
            footerRect = CGRect(x: 0, y: headerRect.maxY + 1, width: w, height: footerH)
        } else {
            headerRect = CGRect(x: 0, y: 0, width: w, height: headerH)
            stageRect = CGRect(x: 0, y: headerH + 1, width: w, height: stageH)
            footerRect = CGRect(x: 0, y: stageRect.maxY + 1, width: w, height: footerH)
        }

        var next: [(GameHitTarget, CGRect)] = []

        // Header pill metrics (needed for exact button rects)
        let headerLayout = computeHeaderLayout(owner: owner)
        if let r = headerLayout.pauseRect, !owner.isActionGameEnded {
            next.append((.pause, r))
        }
        next.append((.restart, headerLayout.restartRect))
        next.append((.exit, headerLayout.exitRect))

        // Overlay resume button
        if owner.showsOverlay {
            let overlay = computeOverlayLayout(owner: owner)
            next.append((.resume, overlay.resumeRect))
        }

        // Board game cells
        switch owner.mode {
        case .tic:
            for (i, r) in ticCellRects().enumerated() {
                next.append((.cell(i), r))
            }
        case .reversi:
            for (i, r) in reversiCellRects().enumerated() {
                next.append((.cell(i), r))
            }
        case .gomoku:
            for (i, r) in gomokuCellRects().enumerated() {
                next.append((.cell(i), r))
            }
        case .shore, .snake:
            break
        }

        targets = next
    }

    // MARK: - Fonts & Theme

    func gameFont(size: CGFloat) -> NSFont {
        NSFontManager.shared.convert(.speechBubbleText, toSize: size)
    }

    var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    struct Palette {
        let rim: NSColor
        let pillBg: NSColor
        let pillText: NSColor
        let pillBorder: NSColor
        let pillShadow: NSColor
        let toolsBg: NSColor
        let hoverBg: NSColor
        let resumeBg: NSColor
        let resumeBorder: NSColor
    }

    var palette: Palette {
        if isDark {
            return Palette(
                rim: NSColor(hex: 0x98bbe4),
                pillBg: NSColor(hex: 0x1c2d42),
                pillText: NSColor(hex: 0xfff7e8),
                pillBorder: NSColor(hex: 0xa8ccfa),
                pillShadow: NSColor(hex: 0x344e70),
                toolsBg: NSColor(hex: 0x1c2d42),
                hoverBg: NSColor(hex: 0x304b6b),
                resumeBg: NSColor(hex: 0x304b6b),
                resumeBorder: NSColor(hex: 0xa8ccfa)
            )
        } else {
            return Palette(
                rim: NSColor(hex: 0x98bbe4),
                pillBg: NSColor(hex: 0xfff7e4),
                pillText: NSColor(hex: 0x354978),
                pillBorder: NSColor(hex: 0x354978),
                pillShadow: NSColor(hex: 0x91aad0),
                toolsBg: NSColor(hex: 0xf0f5ff),
                hoverBg: NSColor(hex: 0xdde8fb),
                resumeBg: NSColor(hex: 0xd7e6fa),
                resumeBorder: NSColor(hex: 0x354978)
            )
        }
    }

    struct HeaderLayout {
        let titleRect: CGRect
        let scoreRect: CGRect
        let toolsRect: CGRect
        let pauseRect: CGRect?
        let restartRect: CGRect
        let exitRect: CGRect
    }

    func textSize(_ string: String, font: NSFont) -> CGSize {
        let s = (string as NSString).size(withAttributes: [.font: font])
        return CGSize(width: ceil(s.width), height: ceil(s.height))
    }

    func computeHeaderLayout(owner: MiniGames) -> HeaderLayout {
        let titleFont = gameFont(size: 16)
        let scoreFont = gameFont(size: 13)
        let btnFont = gameFont(size: 14)

        let titleSz = textSize(owner.mode.title, font: titleFont)
        let scoreSz = textSize(owner.scoreText, font: scoreFont)
        let pauseTitle = owner.paused ? "继续" : "暂停"
        let pauseSz = textSize(pauseTitle, font: btnFont)
        let restartSz = textSize("重开", font: btnFont)
        let exitSz = textSize("退出", font: btnFont)

        let titleW = titleSz.width + 18
        let titleH = max(28, titleSz.height + 8)
        let scoreW = scoreSz.width + 16
        let scoreH = max(26, scoreSz.height + 8)

        let showPause = !owner.mode.isBoardGame
        let pauseBtnW = showPause ? pauseSz.width + 14 : 0
        let restartBtnW = restartSz.width + 14
        let exitBtnW = exitSz.width + 14
        let btnH: CGFloat = max(24, restartSz.height + 6)
        let toolsW = 4 + (showPause ? pauseBtnW + 2 : 0) + restartBtnW + 2 + exitBtnW
        let toolsH = btnH + 4

        let gap: CGFloat = 5
        let totalW = titleW + gap + scoreW + gap + toolsW
        let startX = round((headerRect.width - totalW) / 2)
        let midY = headerRect.midY

        let titleRect = CGRect(x: startX, y: round(midY - titleH / 2), width: titleW, height: titleH)
        let scoreRect = CGRect(x: titleRect.maxX + gap, y: round(midY - scoreH / 2), width: scoreW, height: scoreH)
        let toolsRect = CGRect(x: scoreRect.maxX + gap, y: round(midY - toolsH / 2), width: toolsW, height: toolsH)

        var bx = toolsRect.minX + 2
        let by = round(toolsRect.midY - btnH / 2)
        let pauseRect: CGRect?
        if showPause {
            pauseRect = CGRect(x: bx, y: by, width: pauseBtnW, height: btnH)
            bx += pauseBtnW + 2
        } else {
            pauseRect = nil
        }
        let restartRect = CGRect(x: bx, y: by, width: restartBtnW, height: btnH)
        bx += restartBtnW + 2
        let exitRect = CGRect(x: bx, y: by, width: exitBtnW, height: btnH)

        return HeaderLayout(
            titleRect: titleRect,
            scoreRect: scoreRect,
            toolsRect: toolsRect,
            pauseRect: pauseRect,
            restartRect: restartRect,
            exitRect: exitRect
        )
    }

    struct OverlayLayout {
        let cardRect: CGRect
        let resultRect: CGRect
        let resumeRect: CGRect
    }

    func computeOverlayLayout(owner: MiniGames) -> OverlayLayout {
        let resFont = gameFont(size: 19)
        let btnFont = gameFont(size: 15)
        let resSz = textSize(owner.overlayResultText, font: resFont)
        let btnSz = textSize(owner.overlayResumeText, font: btnFont)
        let btnW = max(92, btnSz.width + 20)
        let btnH = max(28, btnSz.height + 8)
        let cardW = max(resSz.width, btnW) + 36
        let cardH = resSz.height + 10 + btnH + 26
        let cardRect = CGRect(
            x: round(stageRect.midX - cardW / 2),
            y: round(stageRect.midY - cardH / 2),
            width: cardW,
            height: cardH
        )
        let resultRect = CGRect(x: cardRect.minX + 18, y: cardRect.minY + 13, width: cardW - 36, height: resSz.height)
        let resumeRect = CGRect(x: round(cardRect.midX - btnW / 2), y: resultRect.maxY + 10, width: btnW, height: btnH)
        return OverlayLayout(cardRect: cardRect, resultRect: resultRect, resumeRect: resumeRect)
    }

    // MARK: - Board Rects

    func boardFrame(heightRatio: CGFloat) -> CGRect {
        let side = floor(min(stageRect.width - 12, stageRect.height * heightRatio))
        return CGRect(x: round(stageRect.midX - side / 2), y: round(stageRect.midY - side / 2), width: side, height: side)
    }

    func gridCellRects(in inner: CGRect, count: Int, gap: CGFloat) -> [CGRect] {
        let n = CGFloat(count)
        let cellW = (inner.width - gap * (n - 1)) / n
        let cellH = (inner.height - gap * (n - 1)) / n
        var out: [CGRect] = []
        out.reserveCapacity(count * count)
        for i in 0..<(count * count) {
            let r = CGFloat(i / count)
            let c = CGFloat(i % count)
            out.append(CGRect(x: inner.minX + c * (cellW + gap), y: inner.minY + r * (cellH + gap), width: cellW, height: cellH))
        }
        return out
    }

    func ticBoardFrame() -> CGRect { boardFrame(heightRatio: 0.90) }
    func reversiBoardFrame() -> CGRect { boardFrame(heightRatio: 0.96) }
    func gomokuBoardFrame() -> CGRect { boardFrame(heightRatio: 0.96) }

    func ticCellRects() -> [CGRect] {
        gridCellRects(in: ticBoardFrame().insetBy(dx: 7, dy: 7), count: 3, gap: 3)
    }

    func reversiCellRects() -> [CGRect] {
        let board = reversiBoardFrame()
        let inner = CGRect(x: board.minX + 9, y: board.minY + 13, width: board.width - 18, height: board.height - 26)
        return gridCellRects(in: inner, count: 8, gap: 1)
    }

    func gomokuCellRects() -> [CGRect] {
        gridCellRects(in: gomokuBoardFrame().insetBy(dx: 10, dy: 10), count: 15, gap: 1)
    }

    // MARK: - Main Draw

    override func draw(_ dirtyRect: NSRect) {
        guard let owner, let ctx = NSGraphicsContext.current?.cgContext else { return }
        ctx.clear(bounds)
        let pal = palette

        switch owner.mode {
        case .shore:
            drawShore(ctx: ctx, owner: owner)
        case .snake:
            drawSnake(ctx: ctx, owner: owner)
        case .tic:
            drawTic(ctx: ctx, owner: owner)
        case .reversi:
            drawReversi(ctx: ctx, owner: owner)
        case .gomoku:
            drawGomoku(ctx: ctx, owner: owner)
        }

        drawHeader(ctx: ctx, owner: owner, pal: pal)
        drawFooter(ctx: ctx, owner: owner, pal: pal)
        if owner.showsOverlay {
            drawOverlay(ctx: ctx, owner: owner, pal: pal)
        }
    }

    // MARK: - HUD Drawing

    func drawPill(ctx: CGContext, rect: CGRect, radius: CGFloat, fill: NSColor, stroke: NSColor, shadow: NSColor, lineWidth: CGFloat = 1.5, shadowY: CGFloat = 2) {
        let shadowRect = rect.offsetBy(dx: 0, dy: shadowY)
        let sp = CGPath(roundedRect: shadowRect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.setFillColor(shadow.cgColor)
        ctx.addPath(sp)
        ctx.fillPath()

        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        ctx.setFillColor(fill.cgColor)
        ctx.addPath(path)
        ctx.fillPath()

        ctx.setStrokeColor(stroke.cgColor)
        ctx.setLineWidth(lineWidth)
        ctx.addPath(path)
        ctx.strokePath()
    }

    func drawCenteredText(_ string: String, in rect: CGRect, font: NSFont, color: NSColor) {
        let style = NSMutableParagraphStyle()
        style.alignment = .center
        style.lineBreakMode = .byTruncatingTail
        let attrs: [NSAttributedString.Key: Any] = [
            .font: font,
            .foregroundColor: color,
            .paragraphStyle: style
        ]
        let sz = (string as NSString).size(withAttributes: attrs)
        let y = rect.minY + (rect.height - sz.height) / 2
        (string as NSString).draw(in: CGRect(x: rect.minX, y: y, width: rect.width, height: sz.height + 2), withAttributes: attrs)
    }

    func drawToolButton(ctx: CGContext, title: String, target: GameHitTarget, rect: CGRect, font: NSFont, pal: Palette, disabled: Bool = false) {
        if !disabled && hovered == target {
            let p = CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil)
            ctx.setFillColor(pal.hoverBg.cgColor)
            ctx.addPath(p)
            ctx.fillPath()
        }
        let color = disabled ? pal.pillText.withAlphaComponent(0.42) : pal.pillText
        drawCenteredText(title, in: rect, font: font, color: color)
    }

    func drawHeader(ctx: CGContext, owner: MiniGames, pal: Palette) {
        let layout = computeHeaderLayout(owner: owner)
        drawPill(ctx: ctx, rect: layout.titleRect, radius: 12, fill: pal.pillBg, stroke: pal.pillBorder, shadow: pal.pillShadow)
        drawCenteredText(owner.mode.title, in: layout.titleRect, font: gameFont(size: 16), color: pal.pillText)

        drawPill(ctx: ctx, rect: layout.scoreRect, radius: 12, fill: pal.pillBg, stroke: pal.pillBorder, shadow: pal.pillShadow)
        drawCenteredText(owner.scoreText, in: layout.scoreRect, font: gameFont(size: 13), color: pal.pillText)

        drawPill(ctx: ctx, rect: layout.toolsRect, radius: 12, fill: pal.toolsBg, stroke: pal.pillBorder, shadow: pal.pillShadow)
        let btnFont = gameFont(size: 14)

        if let pauseRect = layout.pauseRect {
            drawToolButton(ctx: ctx, title: owner.paused ? "继续" : "暂停", target: .pause, rect: pauseRect, font: btnFont, pal: pal, disabled: owner.isActionGameEnded)
        }
        drawToolButton(ctx: ctx, title: "重开", target: .restart, rect: layout.restartRect, font: btnFont, pal: pal)
        drawToolButton(ctx: ctx, title: "退出", target: .exit, rect: layout.exitRect, font: btnFont, pal: pal)
    }

    func drawFooter(ctx: CGContext, owner: MiniGames, pal: Palette) {
        let font = gameFont(size: 13)
        let maxW = max(120, footerRect.width - 24)
        let sz = textSize(owner.hintText, font: font)
        let pillW = min(maxW, sz.width + 20)
        let pillH = max(26, sz.height + 10)
        let rect = CGRect(
            x: round((footerRect.width - pillW) / 2),
            y: round(footerRect.midY - pillH / 2),
            width: pillW,
            height: pillH
        )
        drawPill(ctx: ctx, rect: rect, radius: 12, fill: pal.pillBg, stroke: pal.pillBorder, shadow: pal.pillShadow)
        drawCenteredText(owner.hintText, in: rect.insetBy(dx: 8, dy: 0), font: font, color: pal.pillText)
    }

    func drawOverlay(ctx: CGContext, owner: MiniGames, pal: Palette) {
        let layout = computeOverlayLayout(owner: owner)
        drawPill(ctx: ctx, rect: layout.cardRect, radius: 15, fill: pal.pillBg, stroke: pal.pillBorder, shadow: pal.rim, lineWidth: 2, shadowY: 3)
        drawCenteredText(owner.overlayResultText, in: layout.resultRect, font: gameFont(size: 19), color: pal.pillText)

        let btnFill = hovered == .resume ? pal.hoverBg : pal.resumeBg
        let path = CGPath(roundedRect: layout.resumeRect, cornerWidth: 7, cornerHeight: 7, transform: nil)
        ctx.setFillColor(btnFill.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        ctx.setStrokeColor(pal.resumeBorder.cgColor)
        ctx.setLineWidth(1.2)
        ctx.addPath(path)
        ctx.strokePath()
        drawCenteredText(owner.overlayResumeText, in: layout.resumeRect, font: gameFont(size: 15), color: pal.pillText)
    }

    // MARK: - Primitive Drawing Helpers (Port of paint.js)

    static let inkColor = NSColor(hex: 0x374e7d)
    static let laceColor = NSColor(hex: 0xfff8e7)

    func fillRect(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor) {
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: x, y: y, width: w, height: h))
    }

    func fillOval(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ color: NSColor) {
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
    }

    func fillShape(_ ctx: CGContext, _ points: [(CGFloat, CGFloat)], _ color: NSColor) {
        guard let first = points.first else { return }
        ctx.beginPath()
        ctx.move(to: CGPoint(x: first.0, y: first.1))
        for p in points.dropFirst() {
            ctx.addLine(to: CGPoint(x: p.0, y: p.1))
        }
        ctx.closePath()
        ctx.setFillColor(color.cgColor)
        ctx.fillPath()
    }

    func roundBox(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, fill: NSColor, stroke: NSColor? = MiniGameView.inkColor) {
        let clampedR = min(r, min(w, h) / 2)
        let path = CGPath(roundedRect: CGRect(x: x, y: y, width: w, height: h), cornerWidth: clampedR, cornerHeight: clampedR, transform: nil)
        ctx.setFillColor(fill.cgColor)
        ctx.addPath(path)
        ctx.fillPath()
        if let stroke {
            ctx.setStrokeColor(stroke.cgColor)
            ctx.setLineWidth(1.6)
            ctx.addPath(path)
            ctx.strokePath()
        }
    }

    func drawRibbon(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ s: CGFloat = 1) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        ctx.scaleBy(x: s, y: s)
        fillShape(ctx, [(-11, -5), (-1, -2), (0, 3), (-9, 6)], NSColor(hex: 0x4e77b4))
        fillShape(ctx, [(1, -2), (11, -5), (9, 6), (0, 3)], NSColor(hex: 0x7396cd))
        fillOval(ctx, 0, 0, 2.8, 3.3, NSColor(hex: 0xcde4fa))
        ctx.restoreGState()
    }

    func drawRice(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ s: CGFloat = 1, bowl: NSColor = NSColor(hex: 0xa8cef0)) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        ctx.scaleBy(x: s, y: s)
        roundBox(ctx, -4, 7, 8, 3, 1.3, fill: NSColor(hex: 0xaec6e8))
        fillOval(ctx, 0, 2, 10.5, 6.8, Self.inkColor)
        fillOval(ctx, 0, 1.5, 9, 5.6, bowl)
        fillOval(ctx, 0, -1.4, 10.4, 4.6, Self.inkColor)
        fillOval(ctx, 0, -2, 9.3, 3.7, Self.laceColor)
        fillOval(ctx, -3, -4, 4, 3.1, Self.laceColor)
        fillOval(ctx, 1, -5, 3.8, 3, Self.laceColor)
        fillOval(ctx, 4, -3.5, 3.8, 2.8, Self.laceColor)
        fillOval(ctx, -3, -4, 1, 0.6, NSColor(hex: 0xe7cfa9))
        fillOval(ctx, 3, -3.7, 1, 0.6, NSColor(hex: 0xe7cfa9))
        drawRibbon(ctx, 0, 3.8, 0.32)
        ctx.restoreGState()
    }

    func drawLittleWhale(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        if dy != 0 {
            ctx.rotate(by: dy * .pi / 2)
        } else {
            ctx.scaleBy(x: dx == 0 ? 1 : dx, y: 1)
        }
        ctx.scaleBy(x: 1.28, y: 1.28)
        fillShape(ctx, [(-6, 1), (-14, -6), (-13, 0), (-15, 4), (-7, 4)], Self.inkColor)
        fillShape(ctx, [(-6, 1), (-12, -3), (-11, 1), (-13, 2), (-7, 3)], NSColor(hex: 0x44d8cb))
        fillOval(ctx, 1, 1, 10, 7, Self.inkColor)
        fillOval(ctx, 1, 0.5, 8.7, 5.9, NSColor(hex: 0x4ce2cf))
        fillOval(ctx, 3, 3, 5.8, 2.6, NSColor(hex: 0xf0fff2))
        fillOval(ctx, 6, -0.8, 1.3, 1.5, Self.inkColor)
        fillOval(ctx, 6.3, -1.2, 0.45, 0.5, .white)
        fillOval(ctx, 6.8, 1.8, 1.7, 0.8, NSColor(hex: 0xe5b1bc))
        fillOval(ctx, -1, 3, 3, 1.8, NSColor(hex: 0x198b8d))
        for i in 0..<3 {
            fillOval(ctx, -4 + CGFloat(i) * 2.6, -5 - CGFloat(i % 2), 1.7, 1.8, Self.laceColor)
        }
        ctx.restoreGState()
    }

    func drawPlatform(_ ctx: CGContext, _ p: ShoreRun.Platform, opened: Bool) {
        let x = CGFloat(p.x), y = CGFloat(p.y), w = CGFloat(p.width), h = CGFloat(p.height)
        switch p.kind {
        case .shore:
            roundBox(ctx, x + 1, y + 1, w - 2, min(43, h), 8, fill: NSColor(hex: 0xa3bde3))
            var i: CGFloat = 10
            while i < w - 8 {
                fillOval(ctx, x + i, y + 11, 10, 6, Self.inkColor)
                fillOval(ctx, x + i, y + 9.5, 10, 6, Self.laceColor)
                fillOval(ctx, x + i, y + 28, 1.5, 1.5, NSColor(hex: 0xdce8fa))
                i += 22
            }
            roundBox(ctx, x + 1, y + 1, w - 2, 10, 4, fill: Self.laceColor)
            var r: CGFloat = 39
            while r < w - 12 {
                drawRibbon(ctx, x + r, y + 23, 0.63)
                r += 115
            }
        case .pipe:
            roundBox(ctx, x + 4, y + 3, w - 8, h - 3, 5, fill: NSColor(hex: 0x92bedf))
            fillRect(ctx, x + 8, y + 12, 3, h - 17, NSColor(hex: 0xcde4ef))
            roundBox(ctx, x + 1, y + 1, w - 2, 9, 3, fill: NSColor(hex: 0xdceaf5))
            drawRibbon(ctx, x + w / 2, y + h * 0.57, 0.7)
        case .dock:
            let floorY = CGFloat(ShoreRun.floor)
            roundBox(ctx, x + 7, y + 4, 5, floorY - y - 4, 2, fill: NSColor(hex: 0xb4b9d7))
            roundBox(ctx, x + w - 12, y + 4, 5, floorY - y - 4, 2, fill: NSColor(hex: 0xb4b9d7))
            roundBox(ctx, x + 1, y + 1, w - 2, h - 2, 5, fill: NSColor(hex: 0xb6cfe8))
            roundBox(ctx, x + 1, y + 1, w - 2, 7, 3, fill: Self.laceColor)
            drawRibbon(ctx, x + w / 2, y + h / 2 + 2, 0.6)
        case .rice, .brick:
            let isClosedRice = p.kind == .rice && !opened
            roundBox(ctx, x + 0.8, y + 0.8, w - 1.6, h - 1.6, 4, fill: isClosedRice ? NSColor(hex: 0xf8d899) : NSColor(hex: 0xd1c6e4))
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
        roundBox(ctx, x, y, 3, floorY - y, 1.4, fill: NSColor(hex: 0xc7d4ec))
        fillOval(ctx, x + 1.5, y, 3.5, 3.5, Self.laceColor)
        fillShape(ctx, [(x + 3, y + 2), (x + 34, y + 5), (x + 27, y + 12), (x + 34, y + 20), (x + 3, y + 19)], Self.inkColor)
        fillShape(ctx, [(x + 4, y + 4), (x + 30, y + 6), (x + 24, y + 12), (x + 30, y + 18), (x + 4, y + 17)], color)
        drawRice(ctx, x + 14, y + 11, 0.41)
    }
}
