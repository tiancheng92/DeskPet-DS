import AppKit

/// Owns the menu-bar status item, its context menu, and the focus/刷B badge shown next to the logo.
/// Menu actions target the `DeskPet` delegate; this type only builds and updates the AppKit objects.
@MainActor
final class StatusMenuController {
    let menu = NSMenu()
    private(set) var statusItem: NSStatusItem!
    var pauseItem: NSMenuItem!
    var sleepItem: NSMenuItem!
    var hidePetItem: NSMenuItem!
    var focusMenuItem: NSMenuItem!
    var stopFocusItem: NSMenuItem!
    var windowPerchItem: NSMenuItem!
    var biliRunItem: NSMenuItem!
    var agendaItem: NSMenuItem!
    var watchItem: NSMenuItem!
    var subtitlesItem: NSMenuItem!
    private let actions = NSMenu(title: "动作")

    static func installMainMenu() {
        let mainMenu = NSMenu()
        mainMenu.addItem(withTitle: "蓝色大肥鱼", action: nil, keyEquivalent: "").submenu = NSMenu(title: "蓝色大肥鱼")
        let edit = NSMenu(title: "编辑")
        mainMenu.addItem(withTitle: "编辑", action: nil, keyEquivalent: "").submenu = edit
        edit.addItem(withTitle: "撤销", action: Selector(("undo:")), keyEquivalent: "z")
        edit.addItem(withTitle: "重做", action: Selector(("redo:")), keyEquivalent: "Z")
        edit.addItem(.separator())
        edit.addItem(withTitle: "剪切", action: #selector(NSText.cut(_:)), keyEquivalent: "x")
        edit.addItem(withTitle: "复制", action: #selector(NSText.copy(_:)), keyEquivalent: "c")
        edit.addItem(withTitle: "粘贴", action: #selector(NSText.paste(_:)), keyEquivalent: "v")
        edit.addItem(withTitle: "全选", action: #selector(NSText.selectAll(_:)), keyEquivalent: "a")
        NSApp.mainMenu = mainMenu
    }

    /// Plain template symbols so AppKit inverts them with the highlighted row (palette-tinted symbols stay blue on blue).
    static func menuSymbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)
        image?.isTemplate = true
        return image
    }

    private static func decorate(_ item: NSMenuItem, with name: String) {
        item.image = menuSymbol(name)
        if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
    }

    func build(for app: DeskPet) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let logo = Bundle.main.image(forResource: "DeepSeekTemplate")
        logo?.size = NSSize(width: 19, height: 14)
        logo?.isTemplate = true
        statusItem.button?.image = logo
        statusItem.button?.setAccessibilityLabel("蓝色大肥鱼")
        statusItem.button?.toolTip = "蓝色大肥鱼"

        let decorate = Self.decorate
        @discardableResult func entry(in menu: NSMenu, _ title: String, _ symbol: String?, _ action: Selector?) -> NSMenuItem {
            let result = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            if action != nil { result.target = app }
            if let symbol { decorate(result, symbol) }
            return result
        }
        @discardableResult func item(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
            entry(in: menu, title, symbol, action)
        }

        item("跟大肥鱼聊天", "bubble.left.and.bubble.right", #selector(DeskPet.showChat))
        item("投喂大肥鱼", "fork.knife", #selector(DeskPet.toggleFeedingTray))
        item("截屏问大肥鱼…", "camera.viewfinder", #selector(DeskPet.screenshotAndAsk))

        let games = NSMenu(title: "小游戏")
        for (id, title) in [
            ("shore", "米饭海岸"),
            ("tic", "井字棋"),
            ("snake", "贪吃鲸"),
            ("reversi", "黑白棋"),
            ("gomoku", "五子棋"),
            ("flight", "飞行棋"),
            ("eightBall", "台球 · 黑八"),
            ("nineBall", "台球 · 九球")
        ] {
            entry(in: games, title, nil, #selector(DeskPet.openMiniGame(_:))).representedObject = id
        }
        let arcade = menu.addItem(withTitle: "小游戏", action: nil, keyEquivalent: "")
        decorate(arcade, "gamecontroller")
        arcade.submenu = games

        let focusSubmenu = NSMenu(title: "专注番茄钟")
        focusSubmenu.autoenablesItems = false
        for (mins, label) in [(25, "25 分钟番茄"), (45, "45 分钟深度专注")] {
            entry(in: focusSubmenu, label, nil, #selector(DeskPet.startFocusPreset(_:))).tag = mins
        }
        entry(in: focusSubmenu, "休息 5 分钟", nil, #selector(DeskPet.startFocusBreak))
        entry(in: focusSubmenu, "自定义时长…", nil, #selector(DeskPet.startCustomFocus))
        focusSubmenu.addItem(.separator())
        stopFocusItem = entry(in: focusSubmenu, "结束当前计时", nil, #selector(DeskPet.stopFocus))
        stopFocusItem.isEnabled = false
        focusMenuItem = menu.addItem(withTitle: "专注番茄钟", action: nil, keyEquivalent: "")
        decorate(focusMenuItem, "timer")
        focusMenuItem.submenu = focusSubmenu

        let biliSubmenu = NSMenu(title: "刷 B 站")
        biliRunItem = entry(in: biliSubmenu, "现在刷一轮 B 站", nil, #selector(DeskPet.toggleBiliScrollRun))
        entry(in: biliSubmenu, "查看刷过的视频墙…", nil, #selector(DeskPet.showBiliWall))
        entry(in: biliSubmenu, "刷 B 站设置…", nil, #selector(DeskPet.showBiliSettings))
        let biliMenuItem = menu.addItem(withTitle: "刷 B 站", action: nil, keyEquivalent: "")
        decorate(biliMenuItem, "play.tv")
        biliMenuItem.submenu = biliSubmenu

        item(DeskPet.accountQuery, "creditcard", #selector(DeskPet.showAccount))
        item("桌宠设置…", "slider.horizontal.3", #selector(DeskPet.showExtensions))
        menu.addItem(.separator())
        sleepItem = item("让她睡觉", "moon.stars", #selector(DeskPet.toggleSleep))
        windowPerchItem = item("趴在当前窗口上", "macwindow.on.rectangle", #selector(DeskPet.toggleWindowPerch))
        hidePetItem = item("隐藏大肥鱼", "eye.slash", #selector(DeskPet.togglePetVisibility))

        let moreToggles = NSMenu(title: "更多开关")
        @discardableResult func moreItem(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
            entry(in: moreToggles, title, symbol, action)
        }
        watchItem = moreItem("陪看 Chrome 画中画", "pip", #selector(DeskPet.toggleWatch))
        subtitlesItem = moreItem("读取 B 站字幕并自动总结", "captions.bubble", #selector(DeskPet.toggleSubtitles))
        agendaItem = moreItem("日历和待办气泡提醒", "calendar", #selector(DeskPet.toggleAgenda))
        pauseItem = moreItem("暂停主动搭话", "bell.slash", #selector(DeskPet.togglePause))
        moreToggles.addItem(.separator())
        moreItem("召回大肥鱼到主屏右下角", "location.viewfinder", #selector(DeskPet.recallPetHome))
        moreItem("设置 DeepSeek 密钥…", "key", #selector(DeskPet.setKey))
        let moreMenuItem = menu.addItem(withTitle: "更多开关", action: nil, keyEquivalent: "")
        decorate(moreMenuItem, "switch.2")
        moreMenuItem.submenu = moreToggles
        menu.addItem(.separator())
        // Submenus are either fully decorated (更多开关) or plain text; 动作 stays plain like its group rows.
        entry(in: actions, "随机整活", nil, #selector(DeskPet.performRandomAction))
        actions.addItem(.separator())
        for group in Activity.groups {
            let submenu = NSMenu(title: group)
            for action in Activity.members[group] ?? [] {
                entry(in: submenu, action.title, nil, #selector(DeskPet.performAction(_:))).representedObject = action.file
            }
            actions.addItem(withTitle: group, action: nil, keyEquivalent: "").submenu = submenu
        }
        let actionItem = menu.addItem(withTitle: "动作", action: nil, keyEquivalent: "")
        decorate(actionItem, "figure.dance")
        actionItem.submenu = actions
        menu.addItem(.separator())
        item("素材署名", "paintpalette", #selector(DeskPet.credits))
        item("退出蓝色大肥鱼", "power", #selector(DeskPet.quit))
        actions.autoenablesItems = false
        statusItem.menu = menu
    }

    func setSleeping(_ sleeping: Bool) {
        if let sleepItem {
            Self.decorate(sleepItem, with: sleeping ? "sun.max" : "moon.stars")
            sleepItem.title = sleeping ? "叫醒大肥鱼" : "让她睡觉"
        }
        actions.items.forEach { $0.isEnabled = !sleeping }
    }

    func setPetHidden(_ hidden: Bool) {
        guard let hidePetItem else { return }
        hidePetItem.title = hidden ? "显示大肥鱼" : "隐藏大肥鱼"
        Self.decorate(hidePetItem, with: hidden ? "eye" : "eye.slash")
    }

    func setFocusRemaining(_ remaining: String?, isBreak: Bool) {
        let title = remaining.map { (isBreak ? "休息中 · " : "专注中 · ") + $0 } ?? "专注番茄钟"
        if let focusMenuItem, focusMenuItem.title != title { focusMenuItem.title = title }
        if let stopFocusItem, stopFocusItem.isEnabled != (remaining != nil) { stopFocusItem.isEnabled = remaining != nil }
    }

    func updateWindowPerch(following: Bool) {
        windowPerchItem?.title = following ? "停止跟随当前窗口" : "趴在当前窗口上"
        windowPerchItem?.state = following ? .on : .off
    }

    private enum Badge: Equatable {
        case logo(petHidden: Bool)
        case focus(String, isBreak: Bool)
        case bili

        var showsText: Bool {
            if case .logo = self { return false }
            return true
        }
    }

    private var badge: Badge?
    private static let focusAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
        .foregroundColor: NSColor.labelColor
    ]
    private static let biliAttributes: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 11, weight: .medium),
        .foregroundColor: NSColor.labelColor
    ]

    /// Called every second while a focus timer runs; touches the status item only when the visible badge changes.
    func updateBadge(focusRemaining: String?, isBreak: Bool, biliRunning: Bool, petHidden: Bool) {
        guard let button = statusItem?.button else { return }
        let next: Badge = if let focusRemaining { .focus(focusRemaining, isBreak: isBreak) }
            else if biliRunning { .bili }
            else { .logo(petHidden: petHidden) }
        guard next != badge else { return }
        let layoutChanged = badge?.showsText != next.showsText
        badge = next
        if layoutChanged {
            statusItem.length = next.showsText ? NSStatusItem.variableLength : NSStatusItem.squareLength
            button.imagePosition = next.showsText ? .imageLeading : .imageOnly
        }
        switch next {
        case .focus(let remaining, let isBreak):
            button.attributedTitle = NSAttributedString(string: (isBreak ? " 休 " : " ") + remaining, attributes: Self.focusAttributes)
            button.toolTip = isBreak ? "蓝色大肥鱼 · 休息剩余 \(remaining)" : "蓝色大肥鱼 · 专注剩余 \(remaining)"
        case .bili:
            button.attributedTitle = NSAttributedString(string: " 刷B", attributes: Self.biliAttributes)
            button.toolTip = "蓝色大肥鱼 · 正在后台刷 B 站"
        case .logo(let petHidden):
            if layoutChanged {
                button.title = ""
                button.attributedTitle = NSAttributedString(string: "")
            }
            button.toolTip = petHidden ? "蓝色大肥鱼（已隐藏）" : "蓝色大肥鱼"
        }
    }
}
