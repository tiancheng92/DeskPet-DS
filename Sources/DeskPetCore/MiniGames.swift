import AppKit
import CoreGraphics

// MARK: - Game Mode & Metadata

enum MiniGameMode: String, CaseIterable, Sendable {
    case shore
    case tic
    case snake
    case reversi
    case gomoku

    var title: String {
        switch self {
        case .shore: return "米饭海岸"
        case .reversi: return "黑白棋"
        case .gomoku: return "五子棋"
        case .tic: return "井字棋"
        case .snake: return "贪吃鲸"
        }
    }

    var defaultHint: String {
        switch self {
        case .shore: return "← → 或 A D 移动，轻点空格小跳，长按高跳。点大肥鱼也能跳。"
        case .reversi: return "你执黑先行。点击带点的空格夹住白子，点大肥鱼可以求提示。"
        case .gomoku: return "你执黑先行，连成五子获胜。点大肥鱼可以求提示。"
        case .tic: return "你用筷子 ×，本鲸用水圈 ○。三子连线获胜。点大肥鱼请她支招。"
        case .snake: return "方向键或 WASD 开游。吃米饭添小鲸，点大肥鱼可暂停。"
        }
    }

    var isBoardGame: Bool {
        self == .tic || self == .reversi || self == .gomoku
    }

    var aspectRatio: CGFloat {
        switch self {
        case .gomoku: return 1.06
        case .reversi: return 1.12
        case .tic: return 1.5
        case .shore: return 720.0 / 224.0
        case .snake: return 720.0 / 400.0
        }
    }

    var preferredWidth: CGFloat {
        switch self {
        case .gomoku: return 540
        case .reversi: return 510
        case .tic: return 370
        case .shore, .snake: return 960
        }
    }
}

// MARK: - Overlay Panel

private final class GameOverlay: NSPanel {
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 { close(); return }
        super.sendEvent(event)
    }
}

// MARK: - Interactive Target

enum GameHitTarget: Equatable {
    case pause
    case restart
    case exit
    case resume
    case cell(Int)
}

// MARK: - Color Helpers

private extension NSColor {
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
    private var hovered: GameHitTarget?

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

    private func gameFont(size: CGFloat) -> NSFont {
        NSFontManager.shared.convert(.speechBubbleText, toSize: size)
    }

    private var isDark: Bool {
        effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
    }

    private struct Palette {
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

    private var palette: Palette {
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

    private struct HeaderLayout {
        let titleRect: CGRect
        let scoreRect: CGRect
        let toolsRect: CGRect
        let pauseRect: CGRect?
        let restartRect: CGRect
        let exitRect: CGRect
    }

    private func textSize(_ string: String, font: NSFont) -> CGSize {
        let s = (string as NSString).size(withAttributes: [.font: font])
        return CGSize(width: ceil(s.width), height: ceil(s.height))
    }

    private func computeHeaderLayout(owner: MiniGames) -> HeaderLayout {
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

    private struct OverlayLayout {
        let cardRect: CGRect
        let resultRect: CGRect
        let resumeRect: CGRect
    }

    private func computeOverlayLayout(owner: MiniGames) -> OverlayLayout {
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

    private func boardFrame(heightRatio: CGFloat) -> CGRect {
        let side = floor(min(stageRect.width - 12, stageRect.height * heightRatio))
        return CGRect(x: round(stageRect.midX - side / 2), y: round(stageRect.midY - side / 2), width: side, height: side)
    }

    private func gridCellRects(in inner: CGRect, count: Int, gap: CGFloat) -> [CGRect] {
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

    private func ticBoardFrame() -> CGRect { boardFrame(heightRatio: 0.90) }
    private func reversiBoardFrame() -> CGRect { boardFrame(heightRatio: 0.96) }
    private func gomokuBoardFrame() -> CGRect { boardFrame(heightRatio: 0.96) }

    private func ticCellRects() -> [CGRect] {
        gridCellRects(in: ticBoardFrame().insetBy(dx: 7, dy: 7), count: 3, gap: 3)
    }

    private func reversiCellRects() -> [CGRect] {
        let board = reversiBoardFrame()
        let inner = CGRect(x: board.minX + 9, y: board.minY + 13, width: board.width - 18, height: board.height - 26)
        return gridCellRects(in: inner, count: 8, gap: 1)
    }

    private func gomokuCellRects() -> [CGRect] {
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

    private func drawPill(ctx: CGContext, rect: CGRect, radius: CGFloat, fill: NSColor, stroke: NSColor, shadow: NSColor, lineWidth: CGFloat = 1.5, shadowY: CGFloat = 2) {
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

    private func drawCenteredText(_ string: String, in rect: CGRect, font: NSFont, color: NSColor) {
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

    private func drawToolButton(ctx: CGContext, title: String, target: GameHitTarget, rect: CGRect, font: NSFont, pal: Palette, disabled: Bool = false) {
        if !disabled && hovered == target {
            let p = CGPath(roundedRect: rect, cornerWidth: 7, cornerHeight: 7, transform: nil)
            ctx.setFillColor(pal.hoverBg.cgColor)
            ctx.addPath(p)
            ctx.fillPath()
        }
        let color = disabled ? pal.pillText.withAlphaComponent(0.42) : pal.pillText
        drawCenteredText(title, in: rect, font: font, color: color)
    }

    private func drawHeader(ctx: CGContext, owner: MiniGames, pal: Palette) {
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

    private func drawFooter(ctx: CGContext, owner: MiniGames, pal: Palette) {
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

    private func drawOverlay(ctx: CGContext, owner: MiniGames, pal: Palette) {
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

    private static let inkColor = NSColor(hex: 0x374e7d)
    private static let laceColor = NSColor(hex: 0xfff8e7)

    private func fillRect(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ color: NSColor) {
        ctx.setFillColor(color.cgColor)
        ctx.fill(CGRect(x: x, y: y, width: w, height: h))
    }

    private func fillOval(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ rx: CGFloat, _ ry: CGFloat, _ color: NSColor) {
        ctx.setFillColor(color.cgColor)
        ctx.fillEllipse(in: CGRect(x: x - rx, y: y - ry, width: rx * 2, height: ry * 2))
    }

    private func fillShape(_ ctx: CGContext, _ points: [(CGFloat, CGFloat)], _ color: NSColor) {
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

    private func roundBox(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ r: CGFloat, fill: NSColor, stroke: NSColor? = MiniGameView.inkColor) {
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

    private func drawRibbon(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ s: CGFloat = 1) {
        ctx.saveGState()
        ctx.translateBy(x: x, y: y)
        ctx.scaleBy(x: s, y: s)
        fillShape(ctx, [(-11, -5), (-1, -2), (0, 3), (-9, 6)], NSColor(hex: 0x4e77b4))
        fillShape(ctx, [(1, -2), (11, -5), (9, 6), (0, 3)], NSColor(hex: 0x7396cd))
        fillOval(ctx, 0, 0, 2.8, 3.3, NSColor(hex: 0xcde4fa))
        ctx.restoreGState()
    }

    private func drawRice(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ s: CGFloat = 1, bowl: NSColor = NSColor(hex: 0xa8cef0)) {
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

    private func drawLittleWhale(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ dx: CGFloat, _ dy: CGFloat) {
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

    private func drawPlatform(_ ctx: CGContext, _ p: ShoreRun.Platform, opened: Bool) {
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

    private func drawBanner(_ ctx: CGContext, _ x: CGFloat, _ y: CGFloat, _ color: NSColor) {
        let floorY = CGFloat(ShoreRun.floor)
        roundBox(ctx, x, y, 3, floorY - y, 1.4, fill: NSColor(hex: 0xc7d4ec))
        fillOval(ctx, x + 1.5, y, 3.5, 3.5, Self.laceColor)
        fillShape(ctx, [(x + 3, y + 2), (x + 34, y + 5), (x + 27, y + 12), (x + 34, y + 20), (x + 3, y + 19)], Self.inkColor)
        fillShape(ctx, [(x + 4, y + 4), (x + 30, y + 6), (x + 24, y + 12), (x + 30, y + 18), (x + 4, y + 17)], color)
        drawRice(ctx, x + 14, y + 11, 0.41)
    }

    // MARK: - ShoreRun & WhaleTrain Drawing

    private func drawShore(ctx: CGContext, owner: MiniGames) {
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

    private func drawSnake(ctx: CGContext, owner: MiniGames) {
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

    // MARK: - TicTacToe Drawing

    private func drawTic(ctx: CGContext, owner: MiniGames) {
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

    private func drawChopsticks(ctx: CGContext, in rect: CGRect) {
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

    private func drawWaterRing(ctx: CGContext, in rect: CGRect) {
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

    private func drawReversi(ctx: CGContext, owner: MiniGames) {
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

    private func drawGomoku(ctx: CGContext, owner: MiniGames) {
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

    private func drawDisc(ctx: CGContext, in cell: CGRect, isBlack: Bool, scaleX: CGFloat, ratio: CGFloat, shadow: Bool) {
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

    private func drawRadialDisc(ctx: CGContext, rect: CGRect, colors: [NSColor], border: NSColor) {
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

// MARK: - MiniGames Controller

@MainActor
final class MiniGames: NSWindowController, NSWindowDelegate {
    private weak var deskPet: DeskPet?
    let canvasView = MiniGameView()
    private let home: CGRect
    private let desktop: CGRect

    private(set) var mode: MiniGameMode = .shore
    private(set) var shore = ShoreRun()
    private(set) var train = WhaleTrain()
    private(set) var ticBoard: [TicTacToe.Mark?] = Array(repeating: nil, count: 9)
    private(set) var ticThinking = false
    private(set) var ticHint: Int?
    private(set) var reversi = ReversiGame()
    private(set) var reversiHint: Int?
    private(set) var gomoku = GomokuGame()
    private(set) var gomokuHint: Int?
    private(set) var paused = false

    private(set) var hintText = ""
    private(set) var clock: TimeInterval = 0
    private(set) var stepElapsed: TimeInterval = 0
    private var lastFrameTime: TimeInterval = 0
    private var heldKeys: Set<String> = []
    private var replyTask: Task<Void, Never>?
    private var speechTask: Task<Void, Never>?
    private var reversiFlipStarted: TimeInterval = -1
    private var lastPoseStamp: String = ""

    var reversiFlipProgress: CGFloat {
        guard reversiFlipStarted >= 0 else { return 1.0 }
        let dt = ProcessInfo.processInfo.systemUptime - reversiFlipStarted
        return CGFloat(min(1.0, max(0.0, dt / 0.24)))
    }

    var isActionGameEnded: Bool {
        switch mode {
        case .shore: return shore.status == .won || shore.status == .lost
        case .snake: return train.status == .won || train.status == .lost
        case .tic, .reversi, .gomoku: return false
        }
    }

    var showsOverlay: Bool {
        !mode.isBoardGame && (paused || isActionGameEnded)
    }

    var scoreText: String {
        let base: String
        switch mode {
        case .shore:
            base = "米饭 \(shore.rice) 碗" + (shore.checkpoint ? " · 已到中途码头" : "")
        case .snake:
            base = "跟游小鲸 \(train.body.count - 1) 只"
        case .tic:
            if let win = TicTacToe.winningLine(ticBoard) {
                base = ticBoard[win[0]] == .x ? "你赢了！" : "大肥鱼赢了！"
            } else if ticBoard.allSatisfy({ $0 != nil }) {
                base = "平局，再来一盘？"
            } else {
                base = ticThinking ? "大肥鱼在想…" : "轮到你落子"
            }
        case .reversi:
            let black = reversi.cells.filter { $0 == 1 }.count
            let white = reversi.cells.filter { $0 == -1 }.count
            let turn: String
            if reversi.turn == 1 { turn = "轮到你" }
            else if reversi.turn == -1 { turn = "大肥鱼落子" }
            else if black > white { turn = "你赢了" }
            else if white > black { turn = "大肥鱼赢了" }
            else { turn = "平局" }
            base = "黑 \(black) · 白 \(white)　\(turn)"
        case .gomoku:
            let black = gomoku.cells.filter { $0 == 1 }.count
            let white = gomoku.cells.filter { $0 == -1 }.count
            let status: String
            if gomoku.winner == 1 { status = "五子连珠，你赢了！" }
            else if gomoku.winner == -1 { status = "本鲸五连胜！" }
            else if gomoku.turn == 0 { status = "平局，棋盘下满啦！" }
            else if gomoku.turn == 1 { status = "轮到你落黑子" }
            else { status = "大肥鱼落子中…" }
            base = "黑 \(black) · 白 \(white)　\(status)"
        }
        if let badge = deskPet?.library?.miniGameStats.hudBadge(for: mode) {
            return "\(base) · \(badge)"
        }
        return base
    }

    private func notifyGameReward(_ outcome: (leveledUp: Bool, tier: BondTier, grantedBond: Bool)) {
        guard outcome.grantedBond, let deskPet else { return }
        deskPet.pet.spawnAffectionSparkle(text: outcome.leveledUp ? "Lv.\(outcome.tier.level) 升级!" : "+1 ♥")
        if outcome.leveledUp && !deskPet.testing {
            PetToast.shared.show("小游戏战绩解锁亲密度升级：Lv.\(outcome.tier.level)「\(outcome.tier.title)」！", symbol: "heart.fill")
        }
    }

    var overlayResultText: String {
        if paused { return "游戏已暂停" }
        switch mode {
        case .shore:
            if shore.status == .won { return "通关啦！" }
            return shore.y > 340 ? "大肥鱼掉进海里了" : "被螃蟹夹到了"
        case .snake:
            return train.status == .won ? "鲸群排满了海湾！" : "鲸群撞到了！"
        default:
            return ""
        }
    }

    var overlayResumeText: String {
        if paused { return "继续游戏" }
        if mode == .shore && shore.status == .lost {
            return shore.checkpoint ? "从中途码头继续" : "再试一次"
        }
        return "再来一局"
    }

    init(deskPet: DeskPet, desktop: CGRect) {
        self.deskPet = deskPet
        self.desktop = desktop
        home = deskPet.pet.characterFrame
        let panel = GameOverlay(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "大肥鱼的小游戏"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.contentView = canvasView
        super.init(window: panel)
        canvasView.owner = self
        panel.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    // MARK: - Open & Choose

    func open(_ name: String) {
        guard let panel = window, let deskPet else { return }
        let selected = MiniGameMode(rawValue: name) ?? .shore
        deskPet.pet.endGamePose()
        deskPet.endGameSpeech()

        let ratio = selected.aspectRatio
        let width = min(selected.preferredWidth, desktop.width, (desktop.height - 92) * ratio)
        let size = CGSize(width: width, height: ceil(width / ratio) + 92)
        let left = home.minX - size.width - 12
        let right = home.maxX + 12
        let beside = right + size.width <= desktop.maxX || left < desktop.minX ? right : left
        let origin = selected == .shore
            ? CGPoint(x: home.midX - width / 2, y: desktop.minY)
            : CGPoint(x: beside, y: home.midY - size.height / 2)
        panel.setFrame(CGRect(origin: bounded(origin, size: size, area: desktop), size: size), display: true)

        choose(selected)

        panel.ignoresMouseEvents = false
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        panel.makeFirstResponder(canvasView)
        deskPet.pet.panel.order(.above, relativeTo: panel.windowNumber)
        updateMouse()
    }

    private func choose(_ nextMode: MiniGameMode) {
        mode = nextMode
        replyTask?.cancel(); replyTask = nil
        speechTask?.cancel(); speechTask = nil
        ticThinking = false
        ticHint = nil
        reversiHint = nil
        gomokuHint = nil
        reversiFlipStarted = -1
        paused = false
        clock = 0
        stepElapsed = 0
        lastFrameTime = 0
        lastPoseStamp = ""
        heldKeys.removeAll()
        hintText = nextMode.defaultHint

        switch nextMode {
        case .shore:
            shore = ShoreRun()
            canvasView.rebuildLayout()
            syncPetPose()
        case .snake:
            train = WhaleTrain()
            canvasView.rebuildLayout()
            syncPetPose()
        case .tic:
            ticBoard = Array(repeating: nil, count: 9)
            canvasView.rebuildLayout()
            speak("你先下，我执圆圈。", action: "think")
        case .reversi:
            reversi = ReversiGame()
            updateReversiHintText()
            canvasView.rebuildLayout()
        case .gomoku:
            gomoku = GomokuGame()
            updateGomokuHintText()
            canvasView.rebuildLayout()
            emitLine("五子棋开局！你先下。", action: "gomoku")
        }
        canvasView.needsDisplay = true
        updateMouse()
    }

    // MARK: - Mouse & Hit-Testing

    func updateMouse(at screenPoint: CGPoint = NSEvent.mouseLocation) {
        guard let panel = window, panel.isVisible else { return }
        let point = canvasView.convert(panel.convertPoint(fromScreen: screenPoint), from: nil)
        let overInteractive = canvasView.updateHover(at: point)
        let ignores = !overInteractive
        if panel.ignoresMouseEvents != ignores {
            panel.ignoresMouseEvents = ignores
        }
    }

    func cellPointInWindow(index: Int) -> CGPoint? {
        guard let rect = canvasView.rect(for: .cell(index)) else { return nil }
        return canvasView.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
    }

    // MARK: - Frame Stepping (Driven by DeskPetApp's CADisplayLink)

    func tickFrame(at now: TimeInterval) {
        guard let panel = window, panel.isVisible else { return }

        if mode == .reversi {
            if reversiFlipStarted >= 0 {
                if now - reversiFlipStarted >= 0.24 {
                    reversiFlipStarted = -1
                }
                canvasView.needsDisplay = true
            }
            return
        }

        guard !mode.isBoardGame, !paused else {
            lastFrameTime = 0
            return
        }

        let isPlaying = (mode == .shore && shore.status == .play) || (mode == .snake && train.status == .play)
        guard isPlaying else {
            lastFrameTime = 0
            return
        }

        let delta = lastFrameTime > 0 ? min(max(0, now - lastFrameTime), 0.09) : 0
        lastFrameTime = now
        clock += delta
        stepElapsed += delta

        let step = mode == .shore ? (1.0 / 60.0) : train.stepInterval
        var stateChanged = false
        while stepElapsed >= step {
            if mode == .shore {
                guard shore.status == .play else { break }
                let bowls = shore.rice
                let openedBricks = shore.opened.count
                let wasCheckpoint = shore.checkpoint
                let axis = (heldKeys.contains("right") ? 1 : 0) - (heldKeys.contains("left") ? 1 : 0)
                shore.step(axis: axis)
                if shore.status == .won {
                    speak("到旗子啦！本鲸先盛饭！", action: "jump")
                    if let lib = deskPet?.library {
                        notifyGameReward(lib.updateMiniGameStats { $0.recordShore(rice: shore.rice, won: true).grantBond })
                    }
                    stateChanged = true
                } else if shore.status == .lost {
                    if let lib = deskPet?.library {
                        notifyGameReward(lib.updateMiniGameStats { $0.recordShore(rice: shore.rice, won: false).grantBond })
                    }
                    stateChanged = true
                } else if !wasCheckpoint && shore.checkpoint {
                    speak("码头记住啦，掉下去可以从这里再来。", action: "jump")
                    stateChanged = true
                } else if shore.opened.count > openedBricks {
                    deskPet?.pet.react(.overheadSmash)
                    stateChanged = true
                    if shore.rice > bowls && bowls == 0 { speak("第一碗，归本鲸！", action: "rice") }
                } else if shore.rice > bowls {
                    stateChanged = true
                    if bowls == 0 { speak("第一碗，归本鲸！", action: "rice") }
                }
            } else {
                guard train.status == .play else { break }
                let count = train.body.count
                train.step()
                if train.body.count > count {
                    speak("吃饱啦！又来了一只小鲸。", action: "rice")
                    stateChanged = true
                } else if train.status != .play {
                    if let lib = deskPet?.library {
                        let len = max(0, train.body.count - 1)
                        let won = train.status == .won
                        notifyGameReward(lib.updateMiniGameStats { $0.recordSnake(length: len, won: won).grantBond })
                    }
                    stateChanged = true
                }
            }
            stepElapsed -= step
        }

        if stateChanged {
            canvasView.rebuildLayout()
            updateMouse()
        }
        syncPetPose()
        canvasView.needsDisplay = true
    }

    private func syncPetPose() {
        guard !mode.isBoardGame, let deskPet, let panel = window, panel.isVisible else { return }
        let stage = canvasView.stageRect
        guard stage.width > 0, stage.height > 0 else { return }

        let scale = stage.width / 720.0
        let x: CGFloat
        let y: CGFloat
        let height: CGFloat
        let moving: Bool
        let right: Bool

        if mode == .shore {
            let cam = max(0, min(2122.0 - 720.0, shore.x - 720.0 * 0.30))
            let footY = min(318.0, shore.y + 35.0)
            x = stage.minX + CGFloat(shore.x + 11.0 - cam) * scale
            y = stage.minY + CGFloat(footY - 96.0) * scale
            height = 38.0 * scale
            moving = !paused && shore.status == .play && (!heldKeys.isEmpty || !shore.grounded)
            right = shore.facing > 0
        } else {
            let cell: CGFloat = 38
            let left = (720.0 - CGFloat(WhaleTrain.cols) * cell) / 2
            let top = (400.0 - CGFloat(WhaleTrain.rows) * cell) / 2
            let progress = train.status == .play ? min(1.0, stepElapsed / train.stepInterval) : 1.0
            let head = train.interpolatedPosition(index: 0, progress: progress)
            let hx = left + (CGFloat(head.x) + 0.5) * cell
            let hy = top + (CGFloat(head.y) + 0.5) * cell + cell / 2
            x = stage.minX + hx * scale
            y = stage.minY + hy * scale
            height = (cell - 1) * scale
            moving = !paused && train.status == .play && train.dir.x != 0
            right = train.dir.x > 0
        }

        guard (8...150).contains(height) else { return }
        let stamp = "\(Int(x.rounded())):\(Int(y.rounded())):\(Int(height.rounded())):\(moving):\(right)"
        if stamp != lastPoseStamp {
            lastPoseStamp = stamp
            deskPet.pet.placeInGame(
                foot: CGPoint(x: panel.frame.minX + x, y: panel.frame.maxY - y),
                height: height,
                moving: moving,
                right: right
            )
        }
    }

    // MARK: - Actions & Input

    func pat() {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvasView)
        if let deskPet, let window {
            deskPet.pet.panel.order(.above, relativeTo: window.windowNumber)
        }
        switch mode {
        case .reversi:
            hintReversi()
        case .gomoku:
            hintGomoku()
        case .tic:
            guard !ticThinking, TicTacToe.winningLine(ticBoard) == nil, !ticBoard.allSatisfy({ $0 != nil }) else { return }
            let reversed: [TicTacToe.Mark?] = ticBoard.map { $0 == .o ? .x : ($0 == .x ? .o : nil) }
            ticHint = TicTacToe.whaleMove(reversed)
            canvasView.needsDisplay = true
            speak("本鲸会看这格，你来决定。", action: "think")
        case .shore:
            if paused || isActionGameEnded { resume() }
            else { shore.jump() }
        case .snake:
            if paused || isActionGameEnded { resume() }
            else if train.status == .ready { steerTrain(x: 1, y: 0) }
            else { pause(true) }
        }
    }

    func handleClick(_ target: GameHitTarget) {
        switch target {
        case .pause:
            pause(!paused)
        case .restart:
            choose(mode)
        case .exit:
            close()
        case .resume:
            resume()
        case .cell(let idx):
            switch mode {
            case .tic: placeTic(idx)
            case .reversi: if reversi.turn == 1 { playReversi(idx) }
            case .gomoku: if gomoku.turn == 1 { playGomoku(idx) }
            case .shore, .snake: break
            }
        }
    }

    private func direction(for keyCode: UInt16) -> String? {
        switch keyCode {
        case 123, 0: return "left"   // ArrowLeft, A
        case 124, 2: return "right"  // ArrowRight, D
        case 126, 13: return "up"    // ArrowUp, W
        case 125, 1: return "down"   // ArrowDown, S
        default: return nil
        }
    }

    func handleKeyDown(_ event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        guard mods.isEmpty else { return }
        if event.keyCode == 53 { close(); return }
        guard !mode.isBoardGame else { return }
        if event.keyCode == 35 { // P
            if !event.isARepeat { pause(!paused) }
            return
        }
        let isSpace = event.keyCode == 49
        let dir = direction(for: event.keyCode)
        guard dir != nil || isSpace else { return }

        if paused || isActionGameEnded {
            if !event.isARepeat && isSpace { resume() }
            return
        }

        if mode == .shore {
            if dir == "left" || dir == "right", let d = dir { heldKeys.insert(d) }
            if !event.isARepeat && (isSpace || dir == "up") { shore.jump() }
        } else if let dir, !event.isARepeat {
            switch dir {
            case "left": steerTrain(x: -1, y: 0)
            case "right": steerTrain(x: 1, y: 0)
            case "up": steerTrain(x: 0, y: -1)
            case "down": steerTrain(x: 0, y: 1)
            default: break
            }
        }
    }

    func handleKeyUp(_ event: NSEvent) {
        if let dir = direction(for: event.keyCode) {
            heldKeys.remove(dir)
        }
        if mode == .shore && !paused && (event.keyCode == 49 || direction(for: event.keyCode) == "up") {
            shore.releaseJump()
        }
    }

    private func steerTrain(x: Int, y: Int) {
        let starting = train.status == .ready
        train.turn(x: x, y: y)
        if starting && train.status == .play {
            let count = train.body.count
            train.step()
            if train.body.count > count {
                speak("吃饱啦！又来了一只小鲸。", action: "rice")
            }
            stepElapsed = 0
            lastFrameTime = ProcessInfo.processInfo.systemUptime
            canvasView.rebuildLayout()
            syncPetPose()
            canvasView.needsDisplay = true
        }
    }

    func pause(_ value: Bool) {
        guard !mode.isBoardGame, !isActionGameEnded, paused != value else { return }
        paused = value
        heldKeys.removeAll()
        lastFrameTime = 0
        canvasView.rebuildLayout()
        syncPetPose()
        canvasView.needsDisplay = true
        updateMouse()
    }

    private func resume() {
        if paused { pause(false); return }
        if mode == .shore && shore.status == .lost {
            shore.restartAtPier()
            lastFrameTime = 0
            stepElapsed = 0
            heldKeys.removeAll()
            canvasView.rebuildLayout()
            syncPetPose()
            canvasView.needsDisplay = true
            updateMouse()
        } else {
            choose(mode)
        }
    }

    // MARK: - Board Game Turns

    private func placeTic(_ i: Int) {
        guard mode == .tic, !ticThinking, ticBoard[i] == nil, TicTacToe.winningLine(ticBoard) == nil else { return }
        ticHint = nil
        ticBoard[i] = .x
        if TicTacToe.winningLine(ticBoard) != nil {
            if let lib = deskPet?.library {
                notifyGameReward(lib.updateMiniGameStats { $0.recordBoard(.tic, playerWon: true, draw: false) })
            }
            canvasView.rebuildLayout()
            canvasView.needsDisplay = true
            speak("哼，这步算你厉害！你赢啦。", action: "frustrated")
            return
        }
        if ticBoard.allSatisfy({ $0 != nil }) {
            if let lib = deskPet?.library {
                _ = lib.updateMiniGameStats { $0.recordBoard(.tic, playerWon: false, draw: true) }
            }
            canvasView.rebuildLayout()
            canvasView.needsDisplay = true
            speak("平局！再来一盘？", action: "jump")
            return
        }
        ticThinking = true
        canvasView.rebuildLayout()
        canvasView.needsDisplay = true
        speak("轮到本鲸了。", action: "think")

        replyTask?.cancel()
        replyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard let self, !Task.isCancelled, self.mode == .tic else { return }
            if let cell = TicTacToe.whaleMove(self.ticBoard) {
                self.ticBoard[cell] = .o
                self.ticThinking = false
                self.canvasView.rebuildLayout()
                self.canvasView.needsDisplay = true
                if TicTacToe.winningLine(self.ticBoard) != nil {
                    if let lib = self.deskPet?.library {
                        _ = lib.updateMiniGameStats { $0.recordBoard(.tic, playerWon: false, draw: false) }
                    }
                    self.speak("本鲸连成三个啦！", action: "celebrate")
                } else if self.ticBoard.allSatisfy({ $0 != nil }) {
                    if let lib = self.deskPet?.library {
                        _ = lib.updateMiniGameStats { $0.recordBoard(.tic, playerWon: false, draw: true) }
                    }
                    self.speak("平局！再来一盘？", action: "jump")
                } else {
                    self.speak(cell == 4 ? "中间这格，本鲸占啦。" : "我放好了，到你啦。", action: "")
                }
            } else {
                self.ticThinking = false
                self.canvasView.needsDisplay = true
            }
        }
    }

    private func updateReversiHintText() {
        let g = reversi
        if g.turn == 0 {
            hintText = "双方都无棋可下，对局结束。"
        } else if g.passed == 1 {
            hintText = "黑棋无棋可下，大肥鱼继续。"
        } else if g.passed == -1 {
            hintText = "本鲸这一轮没地方下，你再下一手。"
        } else if g.last < 0 {
            hintText = mode.defaultHint
        } else if g.turn == -1 {
            hintText = "大肥鱼 · 让我看看，哪边能围住你的黑子？"
        } else {
            hintText = "大肥鱼 · 本鲸下在第 \(1 + g.last / 8) 行第 \(1 + g.last % 8) 列，翻了 \(g.flipped.count) 枚。到你啦！"
        }
    }

    private func playReversi(_ at: Int) {
        guard reversi.play(at: at) else { return }
        reversiHint = nil
        reversiFlipStarted = ProcessInfo.processInfo.systemUptime
        updateReversiHintText()
        canvasView.rebuildLayout()
        canvasView.needsDisplay = true
        updateMouse()

        if reversi.turn == 0 {
            let black = reversi.cells.filter { $0 == 1 }.count
            let white = reversi.cells.filter { $0 == -1 }.count
            if let lib = deskPet?.library {
                notifyGameReward(lib.updateMiniGameStats { $0.recordBoard(.reversi, playerWon: black > white, draw: black == white) })
            }
            let action = black > white ? "frustrated" : (white > black ? "celebrate" : "jump")
            emitLine(scoreText, action: action)
        } else if reversi.turn == -1 {
            emitLine("本鲸想想这一手。", action: "think")
            replyTask?.cancel()
            replyTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 480_000_000)
                guard let self, !Task.isCancelled, self.mode == .reversi, self.reversi.turn == -1 else { return }
                let move = self.reversi.suggestion()
                if move >= 0 { self.playReversi(move) }
            }
        }
    }

    private func hintReversi() {
        guard reversi.turn == 1 else { return }
        let at = reversi.suggestion()
        guard at >= 0 else { return }
        reversiHint = at
        hintText = "大肥鱼 · 我会下在这里，可以翻 \(reversi.captures(at: at, side: 1).count) 枚白子。"
        canvasView.needsDisplay = true
        emitLine(hintText, action: "think")
    }

    private func updateGomokuHintText() {
        let g = gomoku
        if g.winner == 1 {
            hintText = "大肥鱼 · 居然被你连成五个了，不服再来一盘！"
        } else if g.winner == -1 {
            hintText = "大肥鱼 · 五子连珠！本鲸果然棋艺高超！"
        } else if g.last < 0 {
            hintText = mode.defaultHint
        } else if g.turn == -1 {
            hintText = "大肥鱼 · 让我盯紧你的连子…"
        } else {
            let col = String(UnicodeScalar(65 + g.last % 15)!)
            let row = 1 + g.last / 15
            hintText = "大肥鱼 · 本鲸落在 \(col)\(row)，到你啦！"
        }
    }

    private func playGomoku(_ at: Int) {
        guard gomoku.play(at: at) else { return }
        gomokuHint = nil
        updateGomokuHintText()
        canvasView.rebuildLayout()
        canvasView.needsDisplay = true
        updateMouse()

        if gomoku.turn == 0 {
            if let lib = deskPet?.library {
                notifyGameReward(lib.updateMiniGameStats { $0.recordBoard(.gomoku, playerWon: gomoku.winner == 1, draw: gomoku.winner == 0) })
            }
            if gomoku.winner == 1 { emitLine("居然输给你了，气鼓鼓！", action: "frustrated") }
            else if gomoku.winner == -1 { emitLine("五子连珠，本鲸赢啦！", action: "celebrate") }
            else { emitLine("平局！棋逢对手！", action: "jump") }
        } else if gomoku.turn == -1 {
            emitLine("让本鲸算算这一手。", action: "think")
            replyTask?.cancel()
            replyTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 360_000_000)
                guard let self, !Task.isCancelled, self.mode == .gomoku, self.gomoku.turn == -1 else { return }
                let move = self.gomoku.suggestion(side: -1)
                if move >= 0 { self.playGomoku(move) }
            }
        }
    }

    private func hintGomoku() {
        guard gomoku.turn == 1 else { return }
        let at = gomoku.suggestion(side: 1)
        guard at >= 0 else { return }
        gomokuHint = at
        let col = String(UnicodeScalar(65 + at % 15)!)
        let row = 1 + at / 15
        hintText = "大肥鱼 · 本鲸建议你下在 \(col)\(row)！"
        canvasView.needsDisplay = true
        emitLine(hintText, action: "think")
    }

    // MARK: - Pet Speech & Reactions

    private func speak(_ text: String, action: String) {
        if mode == .snake || mode == .shore {
            hintText = "大肥鱼 · " + text
            canvasView.needsDisplay = true
            speechTask?.cancel()
            let currentMode = mode
            speechTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, !Task.isCancelled, self.mode == currentMode else { return }
                self.hintText = currentMode.defaultHint
                self.canvasView.needsDisplay = true
            }
        }
        emitLine(text, action: action)
    }

    private func emitLine(_ line: String, action: String) {
        guard let deskPet else { return }
        switch action {
        case "rice", "think", "jump": deskPet.pet.react(Activity(action))
        case "frustrated": deskPet.pet.react(.gameFrustrated)
        case "celebrate": deskPet.pet.react(.celebrate)
        case "gomoku": deskPet.pet.react(.playGomoku)
        default: break
        }
        if mode == .tic || mode == .gomoku {
            deskPet.gameSpeech(line)
        }
    }

    // MARK: - Window Delegate

    func windowDidResignKey(_ notification: Notification) {
        pause(true)
    }

    func windowWillClose(_ notification: Notification) {
        replyTask?.cancel(); replyTask = nil
        speechTask?.cancel(); speechTask = nil
        deskPet?.pet.gameClick = nil
        deskPet?.pet.endGamePose()
        deskPet?.endGameSpeech()
        deskPet?.miniGames = nil
    }
}

extension DeskPet {
    @objc func openMiniGame(_ sender: NSMenuItem) {
        guard !pet.systemResting, let game = sender.representedObject as? String,
              let screen = pet.panel.screen ?? NSScreen.main else { return }
        if unprompted { cancelRequest() }
        if pet.activity.isSleeping { pet.play(.wake) }
        if miniGames == nil {
            pet.finishCorner()
            pet.follow(nil, on: .zero)
            pet.settleInPlace()
            miniGames = MiniGames(deskPet: self, desktop: screen.visibleFrame)
        }
        pet.gameClick = { [weak self] in self?.miniGames?.pat() }
        miniGames?.open(game)
    }
}
