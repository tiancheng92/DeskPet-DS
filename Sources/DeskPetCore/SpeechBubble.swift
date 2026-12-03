import AppKit

final class SpeechBubble: NSButton {
    var sourceIcon: NSImage?
    /// Tallest text block before the bubble stops growing and truncates with an ellipsis.
    static let maxTextHeight: CGFloat = 216
    /// True when the last `fit` could not show the whole text (the bubble then ends with "…").
    private(set) var isTruncated = false
    private let padding: CGFloat = 46
    private static let sharedParagraph: NSParagraphStyle = {
        let style = NSMutableParagraphStyle()
        style.lineSpacing = 2
        style.lineBreakMode = .byWordWrapping
        return style
    }()
    private var attributes: [NSAttributedString.Key: Any] {
        [.font: NSFont.speechBubbleText, .foregroundColor: ChatPalette.balloonText, .paragraphStyle: Self.sharedParagraph]
    }
    private var tipX: CGFloat = 20
    private var above = true

    private func textHeight(_ text: String, width: CGFloat) -> CGFloat {
        ceil((text as NSString).boundingRect(with:CGSize(width:width,height:1000),options:[.usesLineFragmentOrigin,.usesFontLeading],attributes:attributes).height)
    }

    func fit(_ text: String, within desktop: CGSize) -> CGSize {
        title = text
        toolTip = text
        setAccessibilityLabel(text)
        let width = min(desktop.width, min(390,max(84,ceil((text as NSString).size(withAttributes:attributes).width)+padding)))
        let height = textHeight(text,width:max(1,width-padding))
        let shown = min(Self.maxTextHeight,height)
        let size = CGSize(width:width,height:min(desktop.height,shown+34))
        isTruncated = height > size.height-34+0.5
        return size
    }

    func show(_ text: String, in panel: NSPanel, near pet: CGRect, desktop: CGRect) {
        panel.setContentSize(fit(text,within:desktop.size))
        position(panel,near:pet,desktop:desktop)
        needsDisplay = true
    }

    func position(_ panel: NSPanel, near pet: CGRect, desktop: CGRect) {
        let size = panel.frame.size
        let anchor = CGPoint(x:pet.midX,y:pet.minY+pet.height*0.78)
        let above = anchor.y + size.height <= desktop.maxY
        let point = bounded(CGPoint(x:anchor.x-size.width*0.48,y:above ? anchor.y : pet.minY+pet.height*0.24-size.height),size:size,area:desktop)
        pointTip(at:anchor.x-point.x,above:above)
        if panel.frame.origin != point { panel.setFrameOrigin(point) }
    }

    func pointTip(at x: CGFloat, above: Bool) {
        let x = max(18,min(bounds.width-18,x))
        if self.above != above || tipX != x {
            self.above = above
            tipX = x
            needsDisplay = true
        }
    }

    override func viewDidChangeEffectiveAppearance() {
        super.viewDidChangeEffectiveAppearance()
        needsDisplay = true
    }

    override func rightMouseDown(with event: NSEvent) {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let menu = NSMenu()
        let copy = menu.addItem(withTitle: "复制气泡文案", action: #selector(copyBubbleText), keyEquivalent: "")
        copy.target = self
        copy.image = NSImage(systemSymbolName: "doc.on.doc", accessibilityDescription: nil)
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    @objc private func copyBubbleText() {
        let text = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        PetToast.shared.show("已复制气泡文案", symbol: "doc.on.doc")
    }

    override func draw(_ dirtyRect: NSRect) {
        // NSButton uses a flipped coordinate system on some AppKit versions.
        let tailAtMin = above != isFlipped
        let body = bounds.insetBy(dx:2,dy:2)
        let box = CGRect(x:body.minX,y:body.minY+(tailAtMin ? 8 : 0),width:body.width,height:body.height-8)
        let outline = CGPath(roundedRect:box,cornerWidth:DeskPetTheme.Radius.lg,cornerHeight:DeskPetTheme.Radius.lg,transform:nil)
        let y = tailAtMin ? box.minY : box.maxY
        let tip = CGMutablePath()
        tip.move(to:CGPoint(x:tipX-8,y:y+(tailAtMin ? 2 : -2)))
        tip.addLine(to:CGPoint(x:tipX,y:y+(tailAtMin ? -8 : 8)))
        tip.addLine(to:CGPoint(x:tipX+8,y:y+(tailAtMin ? 2 : -2)))
        tip.closeSubpath()
        let balloon = NSBezierPath(cgPath:outline.union(tip))
        ChatPalette.balloonPaper.setFill()
        balloon.fill()
        ChatPalette.ink.setStroke()
        balloon.lineWidth = 2
        balloon.lineJoinStyle = .round
        balloon.stroke()

        if let sourceIcon {
            sourceIcon.draw(in:CGRect(x:box.minX+4,y:box.midY-11,width:22,height:22),from:.zero,operation:.sourceOver,fraction:1,respectFlipped:true,hints:nil)
        } else {
            // Draw the little flukes upright in either AppKit coordinate system.
            let x = box.minX+15, mid = box.midY
            func point(_ dx: CGFloat, _ dy: CGFloat) -> CGPoint {
                CGPoint(x:x+dx,y:mid+(isFlipped ? -dy : dy))
            }
            let tail = NSBezierPath()
            tail.move(to:point(0,-5))
            tail.curve(to:point(-8,4),controlPoint1:point(-6,-4),controlPoint2:point(-8,0))
            tail.curve(to:point(0,0),controlPoint1:point(-4,5),controlPoint2:point(-1,3))
            tail.curve(to:point(8,5),controlPoint1:point(2,3),controlPoint2:point(4,5))
            tail.curve(to:point(0,-5),controlPoint1:point(8,0),controlPoint2:point(5,-4))
            tail.close()
            ChatPalette.ink.withAlphaComponent(0.85).setFill()
            tail.fill()
        }

        let width = max(1,bounds.width-padding)
        let available = max(1,box.height-16)
        let height = sourceIcon == nil ? available : min(available,textHeight(title,width:width))
        let textBox = CGRect(x:box.minX+29,y:box.midY-height/2,width:width,height:height)
        (title as NSString).draw(with:textBox,options:[.usesLineFragmentOrigin,.usesFontLeading,.truncatesLastVisibleLine],attributes:attributes)
    }
}
