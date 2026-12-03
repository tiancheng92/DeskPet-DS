import AppKit

private final class AgendaRows: NSView {
    override var isFlipped: Bool { true }
}

final class AgendaBubbles: NSPanel {
    private let rows = AgendaRows()
    private var lastPet: CGRect?
    private var lastDesktop = CGRect.zero
    private var lastObstacle: CGRect?
    private let scroll = NSScrollView()
    private static let calendarIcon = NSWorkspace.shared.icon(forFile:"/System/Applications/Calendar.app")
    private static let reminderIcon = NSWorkspace.shared.icon(forFile:"/System/Applications/Reminders.app")
    var buttons: [SpeechBubble] { rows.subviews.compactMap { $0 as? SpeechBubble } }

    init() {
        super.init(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        isOpaque = false
        backgroundColor = .clear
        hidesOnDeactivate = false
        level = .floating
        collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary]
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.scrollerStyle = .overlay
        scroll.autohidesScrollers = true
        scroll.documentView = rows
        contentView = scroll
    }

    func show(_ notices: [AgendaNotice], near pet: CGRect, desktop: CGRect, avoiding: CGRect? = nil, target: AnyObject, action: Selector) {
        lastPet = nil
        let origin = scroll.contentView.bounds.origin
        guard !notices.isEmpty else {
            // Snapshot the last rows for the fade before clearing them.
            deskPetOrderOutFading()
            rows.subviews.forEach { $0.removeFromSuperview() }
            return
        }
        rows.subviews.forEach { $0.removeFromSuperview() }
        var width: CGFloat = 0, height: CGFloat = 0
        for notice in notices {
            let button = SpeechBubble()
            button.identifier = NSUserInterfaceItemIdentifier(notice.key)
            button.sourceIcon = notice.event ? Self.calendarIcon : Self.reminderIcon
            button.setAccessibilityHelp(notice.event ? "点击收起这条日历提醒" : "点击收起这条待办提醒")
            button.target = target
            button.action = action
            button.isBordered = false
            let size = button.fit(notice.text,within:desktop.size)
            button.frame = CGRect(origin:CGPoint(x:0,y:height),size:size)
            rows.addSubview(button)
            width = max(width,size.width)
            height += size.height + 2
        }
        height -= 2
        rows.frame.size = CGSize(width:width,height:height)
        position(near:pet,desktop:desktop,avoiding:avoiding)
        scroll.contentView.scroll(to:scroll.contentView.constrainBoundsRect(CGRect(origin:origin,size:scroll.contentSize)).origin)
        scroll.reflectScrolledClipView(scroll.contentView)
        deskPetDropFadeGhost()
        deskPetFadeIn()
    }

    func position(near pet: CGRect, desktop: CGRect, avoiding other: CGRect? = nil) {
        guard pet != lastPet || desktop != lastDesktop || other != lastObstacle else { return }
        lastPet = pet
        lastDesktop = desktop
        lastObstacle = other
        let width = rows.frame.width
        let x = min(max(pet.midX-width/2,desktop.minX),desktop.maxX-width)
        var top = pet.maxY+2, bottom = pet.minY-2
        if let other, other.maxX > x, other.minX < x+width {
            if other.midY > pet.midY { top = max(top,other.maxY+2) }
            else { bottom = min(bottom,other.minY-2) }
        }
        let upper = desktop.maxY-top, lower = bottom-desktop.minY
        let above = upper >= rows.frame.height || upper >= lower
        let height = min(rows.frame.height,max(1,above ? upper : lower))
        let next = CGRect(x:x,y:above ? top : bottom-height,width:width,height:height)
        if frame.size == next.size {
            if frame.origin != next.origin { setFrameOrigin(next.origin) }
        } else {
            setFrame(next,display:true)
        }
        for button in buttons {
            let rowX = min(max(0,pet.midX-x-button.frame.width/2),width-button.frame.width)
            if button.frame.minX != rowX { button.setFrameOrigin(CGPoint(x:rowX,y:button.frame.minY)) }
            button.pointTip(at:pet.midX-x-rowX,above:above)
        }
    }
}
