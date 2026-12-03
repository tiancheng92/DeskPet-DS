import AppKit
import UniformTypeIdentifiers

public enum DeskPetLauncher {
    @MainActor
    public static func run() {
        run(testing: false, onLaunch: nil)
    }

    @MainActor
    static func run(testing: Bool, onLaunch: (@MainActor (DeskPet) -> Void)?) {
        let app = NSApplication.shared
        let delegate = DeskPet(testing: testing, onLaunch: onLaunch)
        app.setActivationPolicy(.accessory)
        app.delegate = delegate
        app.run()
    }
}

@MainActor
final class DeskPet: NSObject, NSApplicationDelegate {
    let testing: Bool
    private let onLaunch: (@MainActor (DeskPet) -> Void)?
    var pet: Pet!
    let chat = ChatPanel()
    let menu = NSMenu()
    var statusItem: NSStatusItem!
    var systemRestReasons = Set<Notification.Name>()
    var restObserverTokens: [NSObjectProtocol] = []
    var pauseItem: NSMenuItem!
    var sleepItem: NSMenuItem!
    var hidePetItem: NSMenuItem!
    var focusMenuItem: NSMenuItem!
    var stopFocusItem: NSMenuItem!
    var windowPerchItem: NSMenuItem!
    let bubble = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 245, height: 54), styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let bubbleButton = SpeechBubble()
    let feedingTray = FeedingTrayPanel()
    let hotKeys = HotKeyManager()
    let powerMonitor = PowerMonitor()
    let weatherWatch = WeatherWatch()
    let focusTimer = FocusTimer()
    let windowPerch = WindowPerch()
    var history: [Turn] = []
    var store: ChatStore?
    var userMessageID: Int64?
    var oldestMessage: Int64?
    var storeError: String?
    var failedInput: String?
    var requestAttachments: [ChatAttachment] = []
    var key: String?
    var task: Task<Void, Never>?
    var activeInput: String?
    var library: ExtensionLibrary?
    var settingsPanel: NSPanel?
    var creditsPanel: NSPanel?
    var biliWallPanel: NSPanel?
    let biliWallState = BiliWallState()
    var biliRunItem: NSMenuItem!
    var miniGames: MiniGames?
    var selectedServer: MCPServer?
    var selectedSkill: LocalSkill?
    var generation = 0
    var unprompted = false
    var ignored = 0
    private var fullScreenOwner: pid_t?
    private var nextFullScreenCheck = 0.0
    var nextGreeting = Date.distantFuture
    var bubbleDeadline = Date.distantFuture
    enum BubbleKind { case message, greeting, videoSummary, game }
    var gameBubbleVisible = false
    var pendingPerchBubble: (text: String, kind: BubbleKind)?
    var paused = false
    var requestSession = URLSession(configuration: .ephemeral)
    let watch = ChromeWatch()
    let agendaMonitor = AgendaMonitor()
    var agendaItem: NSMenuItem!
    let agendaBubbles = AgendaBubbles()
    var agendaInbox = AgendaInbox()
    var watchItem: NSMenuItem!
    var subtitlesItem: NSMenuItem!
    var nextCatchRemark = Date.distantPast
    var completedVideo: String?
    var failedVideo: String?
    var retryVideoAt = Date.distantPast
    private var displayLink: CADisplayLink?
    private var feedingHoveringPet = false
    private var lastSmoothWindowTrack: TimeInterval = 0
    private var cachedScreenMaxFPS: Int = Pet.motionFPS
    private var cachedScreenFrames: [CGRect] = []
    var lastAgendaPositionAt: TimeInterval = 0
    var petHidden = false
    private var focusRemainingText: String?
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var biliCoverTrimWorkItem: DispatchWorkItem?
    private var savePositionWorkItem: DispatchWorkItem?
    private var desktopClickMonitor: Any?
    private var desktopSummon = DesktopSummonTracker()

    init(testing: Bool = CommandLine.arguments.contains("--self-test"), onLaunch: (@MainActor (DeskPet) -> Void)? = nil) {
        self.testing = testing
        self.onLaunch = onLaunch
        super.init()
    }

    var canGreet: Bool {
        !focusTimer.isActive && miniGames == nil && !pet.peeking && !pet.activity.isSleeping && !paused && ignored < 2 && !chat.isVisible && task == nil && key != nil && store != nil && !bubble.isVisible
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        do { pet = try Pet() }
        catch {
            if testing { fatalError(error.localizedDescription) }
            NSAlert(error: error).runModal()
            NSApp.terminate(nil)
            return
        }
        setupMenus()
        wirePetAndChat()
        wireCompanionsAndTray()
        restoreDatabase()
        configureBubble()
        if !testing {
            observeSystemRest(workspace: NSWorkspace.shared.notificationCenter, screenLock: DistributedNotificationCenter.default())
            if screenIsLocked {
                setSystemRest(reason: Self.screenLocked, active: true, immediate: true)
            }
            if CGDisplayIsAsleep(CGMainDisplayID()) != 0 {
                setSystemRest(reason: NSWorkspace.screensDidSleepNotification, active: true, immediate: true)
            }
            powerMonitor.start()
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(handleCompanionNotification(_:)),
                name: Notification.Name("lab.deskpet.whale.notify"), object: nil, suspensionBehavior: .deliverImmediately
            )
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(handleActiveAppChanged(_:)),
                name: NSWorkspace.didActivateApplicationNotification, object: nil
            )
            let memSource = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: .main)
            memSource.setEventHandler { [weak self] in
                MainActor.assumeIsolated {
                    self?.pet?.handleMemoryPressure()
                    BiliCoverCache.shared.trim(to: 0)
                }
            }
            memSource.resume()
            memoryPressureSource = memSource
            desktopClickMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.handleGlobalLeftClick(at: NSEvent.mouseLocation)
                }
            }
        }
        NotificationCenter.default.addObserver(self, selector: #selector(refreshAttendance), name: .NSSystemClockDidChange, object: nil)
        pet.panel.orderFrontRegardless()
        NotificationCenter.default.addObserver(self, selector: #selector(handlePetMoved), name: NSWindow.didMoveNotification, object: pet.panel)
        NotificationCenter.default.addObserver(self, selector: #selector(handlePetScreenChanged), name: NSWindow.didChangeScreenNotification, object: pet.panel)
        refreshCachedScreens()
        refreshAgendaBubbles()
        scheduleGreeting()

        let link = pet.view.displayLink(target: self, selector: #selector(refreshMotion(_:)))
        updateMotionRate(link)
        link.add(to: .main, forMode: .common)
        displayLink = link

        let ticker = Timer(timeInterval: 0.25, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        ticker.tolerance = 0.08
        RunLoop.main.add(ticker, forMode: .common)

        if let onLaunch {
            onLaunch(self)
        } else if !testing {
            let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated {
                    self?.checkAgenda()
                    self?.checkBirthday()
                    if let enabled = self?.library?.weatherEnabled {
                        self?.weatherWatch.refreshIfNeeded(enabled: enabled)
                    }
                    if let lib = self?.library {
                        lib.biliScroll.checkScheduleIfNeeded(apiKey: self?.key, memories: lib.memories)
                        lib.biliScroll.pollDMIfNeeded(apiKey: self?.key)
                    }
                }
            }
            timer.tolerance = 3
            RunLoop.main.add(timer, forMode: .common)
            checkAgenda()
            checkBirthday()
            if let enabled = library?.weatherEnabled {
                weatherWatch.refreshIfNeeded(enabled: enabled)
            }
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let event = CompanionHookEvent.parse(url: url) {
                handleCompanionEvent(event)
            }
        }
    }

    private func setupMenus() {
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
        key = testing ? "fixture" : ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"]

        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let logo = Bundle.main.image(forResource: "DeepSeekTemplate")
        logo?.size = NSSize(width: 19, height: 14)
        logo?.isTemplate = true
        statusItem.button?.image = logo
        statusItem.button?.setAccessibilityLabel("蓝色大肥鱼")
        statusItem.button?.toolTip = "蓝色大肥鱼"

        func decorate(_ item: NSMenuItem, with name: String) {
            item.image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?.withSymbolConfiguration(
                NSImage.SymbolConfiguration(paletteColors: [ChatPalette.ink]))
            if #available(macOS 27, *) { item.preferredImageVisibility = .visible }
        }
        @discardableResult func item(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
            let result = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
            result.target = self
            decorate(result, with: symbol)
            return result
        }

        item("跟大肥鱼聊天", "bubble.left.and.bubble.right", #selector(showChat))
        item("投喂大肥鱼", "fork.knife", #selector(toggleFeedingTray))
        item("截屏问大肥鱼…", "camera.viewfinder", #selector(screenshotAndAsk))

        let games = NSMenu(title: "小游戏")
        for (id, title) in [
            ("shore", "米饭海岸"),
            ("tic", "井字棋"),
            ("snake", "贪吃鲸"),
            ("reversi", "黑白棋"),
            ("gomoku", "五子棋")
        ] {
            let entry = games.addItem(withTitle: title, action: #selector(openMiniGame(_:)), keyEquivalent: "")
            entry.target = self
            entry.representedObject = id
        }
        let arcade = menu.addItem(withTitle: "小游戏", action: nil, keyEquivalent: "")
        decorate(arcade, with: "gamecontroller")
        arcade.submenu = games

        let focusSubmenu = NSMenu(title: "专注番茄钟")
        focusSubmenu.autoenablesItems = false
        for (mins, label) in [(25, "25 分钟番茄"), (45, "45 分钟深度专注")] {
            let entry = focusSubmenu.addItem(withTitle: label, action: #selector(startFocusPreset(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = mins
        }
        let breakItem = focusSubmenu.addItem(withTitle: "休息 5 分钟", action: #selector(startFocusBreak), keyEquivalent: "")
        breakItem.target = self
        let customFocus = focusSubmenu.addItem(withTitle: "自定义时长…", action: #selector(startCustomFocus), keyEquivalent: "")
        customFocus.target = self
        focusSubmenu.addItem(.separator())
        stopFocusItem = focusSubmenu.addItem(withTitle: "结束当前计时", action: #selector(stopFocus), keyEquivalent: "")
        stopFocusItem.target = self
        stopFocusItem.isEnabled = false
        focusMenuItem = menu.addItem(withTitle: "专注番茄钟", action: nil, keyEquivalent: "")
        decorate(focusMenuItem, with: "timer")
        focusMenuItem.submenu = focusSubmenu

        let biliSubmenu = NSMenu(title: "刷 B 站")
        biliRunItem = biliSubmenu.addItem(withTitle: "现在刷一轮 B 站", action: #selector(toggleBiliScrollRun), keyEquivalent: "")
        biliRunItem.target = self
        let biliWallEntry = biliSubmenu.addItem(withTitle: "查看刷过的视频墙…", action: #selector(showBiliWall), keyEquivalent: "")
        biliWallEntry.target = self
        let biliSettingsEntry = biliSubmenu.addItem(withTitle: "刷 B 站设置…", action: #selector(showBiliSettings), keyEquivalent: "")
        biliSettingsEntry.target = self
        let biliMenuItem = menu.addItem(withTitle: "刷 B 站", action: nil, keyEquivalent: "")
        decorate(biliMenuItem, with: "play.tv")
        biliMenuItem.submenu = biliSubmenu

        item(Self.accountQuery, "creditcard", #selector(showAccount))
        item("桌宠设置…", "slider.horizontal.3", #selector(showExtensions))
        menu.addItem(.separator())
        sleepItem = item("让她睡觉", "moon.stars", #selector(toggleSleep))
        windowPerchItem = item("趴在当前窗口上", "macwindow.on.rectangle", #selector(toggleWindowPerch))
        hidePetItem = item("隐藏大肥鱼", "eye.slash", #selector(togglePetVisibility))

        let moreToggles = NSMenu(title: "更多开关")
        @discardableResult func moreItem(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
            let result = moreToggles.addItem(withTitle: title, action: action, keyEquivalent: "")
            result.target = self
            decorate(result, with: symbol)
            return result
        }
        watchItem = moreItem("陪看 Chrome 画中画", "pip", #selector(toggleWatch))
        subtitlesItem = moreItem("读取 B 站字幕并自动总结", "captions.bubble", #selector(toggleSubtitles))
        agendaItem = moreItem("日历和待办气泡提醒", "calendar", #selector(toggleAgenda))
        pauseItem = moreItem("暂停主动搭话", "bell.slash", #selector(togglePause))
        moreToggles.addItem(.separator())
        moreItem("召回大肥鱼到主屏右下角", "location.viewfinder", #selector(recallPetHome))
        moreItem("设置 DeepSeek 密钥…", "key", #selector(setKey))
        let moreMenuItem = menu.addItem(withTitle: "更多开关", action: nil, keyEquivalent: "")
        decorate(moreMenuItem, with: "switch.2")
        moreMenuItem.submenu = moreToggles
        menu.addItem(.separator())
        let actions = NSMenu(title: "动作")
        let randomAction = actions.addItem(withTitle: "随机整活", action: #selector(performRandomAction), keyEquivalent: "")
        randomAction.target = self
        decorate(randomAction, with: "sparkles")
        actions.addItem(.separator())
        for group in Activity.groups {
            let submenu = NSMenu(title: group)
            for action in Activity.members[group] ?? [] {
                let item = submenu.addItem(withTitle: action.title, action: #selector(performAction(_:)), keyEquivalent: "")
                item.representedObject = action.file
                item.target = self
            }
            actions.addItem(withTitle: group, action: nil, keyEquivalent: "").submenu = submenu
        }
        let actionItem = menu.addItem(withTitle: "动作", action: nil, keyEquivalent: "")
        decorate(actionItem, with: "figure.dance")
        actionItem.submenu = actions
        menu.addItem(.separator())
        item("素材署名", "paintpalette", #selector(credits))
        item("退出蓝色大肥鱼", "power", #selector(quit))
        actions.autoenablesItems = false
        pet.sleepChanged = { [weak self] sleeping in
            guard let self else { return }
            decorate(sleepItem, with: sleeping ? "sun.max" : "moon.stars")
            sleepItem.title = sleeping ? "叫醒大肥鱼" : "让她睡觉"
            actions.items.forEach { $0.isEnabled = !sleeping }
            if sleeping {
                feedingTray.dismissTray()
                if unprompted { cancelRequest() }
                dismissBubble()
            } else { scheduleGreeting() }
            guard !pet.systemResting else { return }
            do { try store?.set(Data([sleeping ? 1 : 0]), for: "pet.sleeping") }
            catch { reportStoreError(error) }
        }
        statusItem.menu = menu
    }

    private func wirePetAndChat() {
        pet.chatVisible = { [weak self] in self?.chat.isVisible == true }
        pet.positionLocked = { [weak self] in
            self?.miniGames != nil || self?.chat.isVisible == true || self?.bubble.isVisible == true || self?.feedingTray.isVisible == true
        }
        pet.dailyContext = { [weak self] in
            guard let self else { return (false, false, 1, nil, nil) }
            let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let coding = library?.companion.matches(bundleID: frontID) == true || windowPerch.activeCompanionPID != nil
            return (
                coding: coding,
                focusing: focusTimer.isActive,
                bondLevel: library?.affection.tier.level ?? 1,
                birthday: library?.birthday,
                weather: library?.weatherEnabled == true ? weatherWatch.current?.kind : nil
            )
        }
        pet.refreshThrowSurface = { [weak self] in
            self?.watch.nextPoll = .distantPast
            self?.updateWatch()
        }
        pet.caught = { [weak self] in
            guard let self, canGreet, Date() >= nextCatchRemark else { return }
            nextCatchRemark = Date().addingTimeInterval(600)
            ask(nil, occasion: "刚被用户甩飞又在空中接住了。可以就这一件事吐槽一句。")
        }
        pet.rapidPoked = { [weak self] in
            guard let self, !chat.isVisible, !pet.activity.isSleeping, !pet.systemResting else { return }
            let lines = ["别戳啦！本鲸的尾巴都要炸毛了！", "喂！再戳本鲸就不给你盛饭了！", "哎呀吓一跳！轻点戳嘛～"]
            showBubble(lines.randomElement()!, kind: .videoSummary)
        }
        pet.view.onFileDrop = { [weak self] pasteboard in
            guard let self else { return false }
            showChat()
            return chat.acceptAttachments(pasteboard)
        }
        pet.view.doubleClicked = { [weak self] in
            guard let self else { return }
            if let game = miniGames { game.pat(); return }
            if chat.isVisible { chat.orderOut(nil) } else { showChat() }
        }
        pet.view.onMenu = { [weak self] event in
            guard let self else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: pet.view)
        }
        if !testing { chat.latencySession = requestSession }
        chat.submit = { [weak self] message in
            guard let self else { return }
            ask(message, attachments: chat.attachments)
        }
        if let image = pet.idleClip.image(at: 0)?.cropping(to: CGRect(x: 180, y: 56, width: 408, height: 328)) {
            chat.portrait.image = NSImage(cgImage: image, size: NSSize(width: 204, height: 164))
        }
        chat.synthesize = { [weak self] text in
            guard let self, let key, !key.isEmpty else { throw ExtensionError("请先设置 DeepSeek 密钥。") }
            return try await DeepSeek.speech(text, key: key, session: requestSession)
        }
        chat.retryLast = { [weak self] in
            guard let self, let failedInput else { return }
            ask(failedInput, attachments: requestAttachments)
        }
        chat.stop = { [weak self] in self?.stopAnswer() }
        chat.pickExtensions = { [weak self] in self?.pickExtensions() }
        chat.configure = { [weak self] in self?.setKey() }
        chat.captureScreenshot = { [weak self] in self?.screenshotAndAsk() }
        chat.searchHistory = { [weak self] query in
            guard let self, let store else { return [] }
            do {
                let results = try store.searchMessages(query: query, limit: 80)
                chat.status.stringValue = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "DeepSeek" : "找到 \(results.count) 条匹配记录"
                return results
            } catch {
                reportStoreError(error)
                return []
            }
        }
        chat.exportHistory = { [weak self] in self?.exportChatMarkdown() }
        chat.clearHistory = { [weak self] in self?.clearChatHistory() }
        chat.lookupBiliVideo = { [weak self] bvid in
            try? self?.store?.biliSeenVideo(bvid: bvid)
        }
        chat.setQuickActions([
            ChatQuickAction(title: "刷 B 站", symbol: "play.tv", toolTip: "让大肥鱼现在去刷一轮 B 站并带图推荐", requiresIdleChat: true) { [weak self] in
                self?.ask("帮我刷一轮 B 站，挑几条没看过的好视频并给出链接")
            },
            ChatQuickAction(title: "视频墙", symbol: "rectangle.grid.2x2", toolTip: "打开刷过的 B 站视频卡片墙", requiresIdleChat: false) { [weak self] in
                self?.showBiliWall()
            },
            ChatQuickAction(title: "查余额", symbol: "creditcard", toolTip: "查询 DeepSeek 余额与本机缓存命中率", requiresIdleChat: true) { [weak self] in
                self?.ask(Self.accountQuery)
            },
            ChatQuickAction(title: "防御龙", symbol: "bolt.circle", toolTip: "查询 Codex GPT 剩余配额", requiresIdleChat: true) { [weak self] in
                self?.ask("查一下防御龙现在的能量还剩多少")
            },
            ChatQuickAction(title: "今日日程", symbol: "calendar", toolTip: "查看今天的日历日程和待办", requiresIdleChat: true) { [weak self] in
                self?.ask("帮我看看今天有什么日程和未完成待办")
            },
            ChatQuickAction(title: "总结视频", symbol: "captions.bubble", toolTip: "总结当前 Chrome 正在播放的 B 站视频", requiresIdleChat: true) { [weak self] in
                self?.ask("帮我总结一下当前正在看的视频")
            }
        ])
        chat.status.stringValue = key == nil ? "配置 DeepSeek 密钥后即可聊天" : "DeepSeek 已配置"
        chat.olderMessages = { [weak self] in self?.loadEarlier() }
    }

    private func wireCompanionsAndTray() {
        feedingTray.onQuickFeed = { [weak self] snack in
            _ = self?.feedPet(snack)
        }
        feedingTray.onDragMove = { [weak self] _, screenPoint in
            guard let self else { return }
            let over = pet.panel.frame.insetBy(dx: -16, dy: -16).contains(screenPoint)
            if over != feedingHoveringPet {
                feedingHoveringPet = over
                if over && !pet.activity.isSleeping && !pet.systemResting {
                    pet.react(.waitForFood)
                }
            }
        }
        feedingTray.onDragCancel = { [weak self] in
            self?.feedingHoveringPet = false
        }
        feedingTray.onDropOnPet = { [weak self] snack, screenPoint in
            guard let self else { return false }
            guard pet.panel.frame.insetBy(dx: -20, dy: -20).contains(screenPoint) else { return false }
            return feedPet(snack)
        }

        hotKeys.onToggleChat = { [weak self] in
            guard let self else { return }
            if chat.isVisible { chat.orderOut(nil) } else { showChat() }
        }
        hotKeys.onScreenshotAsk = { [weak self] in
            self?.screenshotAndAsk()
        }
        hotKeys.onToggleVisibility = { [weak self] in
            self?.togglePetVisibility()
        }
        hotKeys.onToggleFeeding = { [weak self] in
            self?.toggleFeedingTray()
        }

        powerMonitor.onEvent = { [weak self] event in
            guard let self, !pet.systemResting, !pet.activity.isSleeping, miniGames == nil else { return }
            switch event {
            case .lowBattery(let percent):
                pet.react(.yawning)
                if !chat.isVisible {
                    showBubble("电量只剩 \(percent)% 啦，快插上电源，本鲸也要没电了…", kind: .videoSummary)
                }
            case .pluggedIn:
                pet.react(.eatToken)
                if !chat.isVisible {
                    showBubble("插上电啦！本鲸立刻满血复活！", kind: .videoSummary)
                }
            }
        }

        weatherWatch.onUpdate = { [weak self] snapshot in
            self?.library?.weatherSummary = snapshot.summary
        }

        focusTimer.onTick = { [weak self] remaining in
            guard let self else { return }
            self.focusRemainingText = remaining
            if let remaining {
                focusMenuItem.title = (focusTimer.isBreak ? "休息中 · " : "专注中 · ") + remaining
                stopFocusItem.isEnabled = true
            } else {
                focusMenuItem.title = "专注番茄钟"
                stopFocusItem.isEnabled = false
            }
            self.updateStatusBarBadge()
        }
        focusTimer.onComplete = { [weak self] minutes in
            guard let self else { return }
            self.library?.recordFocusCompleted(minutes: minutes)
            NSSound(named: .init("Glass"))?.play()
            let today = self.library?.focusStats.todayMinutesValue() ?? minutes
            if !pet.systemResting && !pet.activity.isSleeping {
                pet.perform([Activity.celebrate.file, Activity.stretch.file])
                showBubble("完成了 \(minutes) 分钟专注（今日累计 \(today) 分钟）！点菜单栏「休息 5 分钟」一起放松吧～", kind: .videoSummary)
            }
        }
        focusTimer.onBreakComplete = { [weak self] minutes in
            guard let self else { return }
            NSSound(named: .init("Purr"))?.play()
            if !pet.systemResting && !pet.activity.isSleeping {
                pet.react(.wave)
                showBubble("休息 \(minutes) 分钟结束啦，元气满满继续加油！", kind: .videoSummary)
            }
        }
    }

    private func restoreDatabase() {
        do {
            let database = try testing ? ChatStore(path: ":memory:") : ChatStore.openLocal()
            store = database
            agendaItem.state = try database.setting("agenda.enabled") == Data([0]) ? .off : .on
            if let data = try database.setting("agenda.inbox") {
                agendaInbox = try JSONDecoder().decode(AgendaInbox.self, from: data)
            } else if let data = try database.setting("agenda.shown") {
                agendaInbox.seen = try JSONDecoder().decode([String: Date].self, from: data)
            }
            try restorePanelPreferences(from: database)
            if !testing, let saved = try database.setting("deepseek.key"), !saved.isEmpty {
                key = String(data: saved, encoding: .utf8)
                chat.status.stringValue = "DeepSeek 已配置"
            }
            history = try database.page(limit: 12, deliveredOnly: true).map(\.turn)
            loadEarlier()
            let library = try getLibrary()
            pet.resize(percent: library.sizePercent)
            pet.performanceMode = library.performanceMode
            pet.autonomyLevel = library.autonomyLevel
            if !testing && library.rememberPosition,
               let data = try database.setting("pet.lastPosition.v1"),
               let saved = try? JSONDecoder().decode(SavedPetPosition.self, from: data) {
                pet.restorePosition(saved)
            }
            library.attendance.check()
            if !testing {
                hotKeys.apply(library.hotKeys)
                windowPerch.anyWindowThrowEnabled = library.anyWindowPerch
            }
            updateBondBadge(library.affection)
            if try database.setting("pet.sleeping") == Data([1]) { pet.play(.sleep) }
        } catch { reportStoreError(error) }
    }

    func updateBondBadge(_ affection: AffectionState) {
        let tier = affection.tier
        if tier.level >= 2 {
            chat.bondBadge.stringValue = "· Lv.\(tier.level) \(tier.title)"
            chat.bondBadge.isHidden = false
        } else {
            chat.bondBadge.isHidden = true
        }
    }

    func restorePanelPreferences(from database: ChatStore, hasScreenAccess: () -> Bool = CGPreflightScreenCaptureAccess) throws {
        chat.sizeChanged = { [weak self] size in
            do { try database.set(JSONEncoder().encode(size), for: "chat.size") }
            catch { self?.reportStoreError(error) }
        }
        if let data = try database.setting("chat.size"),
           let size = try? JSONDecoder().decode(CGSize.self, from: data),
           size.width.isFinite, size.height.isFinite, size.width > 0, size.height > 0 {
            chat.preferredSize = size
            if let screen = pet.panel.screen ?? NSScreen.screens.first { chat.fit(to: screen.visibleFrame.size) }
        }
        if let data = try database.setting("watch.mode"),
           let value = String(data: data, encoding: .utf8), let mode = ChromeWatch.Mode(rawValue: value) {
            if mode == .off || hasScreenAccess() {
                applyWatchMode(mode)
            } else {
                watchItem.toolTip = "恢复陪看需要屏幕录制权限，点此重新启用。"
            }
        }
    }

    // MARK: - Feeding & Affection

    @objc func toggleFeedingTray() {
        guard !pet.systemResting else { return }
        if petHidden { togglePetVisibility() }
        if feedingTray.isVisible {
            feedingTray.dismissTray()
            return
        }
        if pet.activity.isSleeping { pet.play(.wake) }
        guard let screen = pet.panel.screen ?? NSScreen.main else { return }
        let aff = (try? getLibrary().affection) ?? AffectionState()
        let trayFrame = feedingTray.present(on: screen.visibleFrame, affection: aff)
        pet.stepAside(from: trayFrame, on: screen.visibleFrame)
    }

    @discardableResult
    func feedPet(_ snack: SnackItem) -> Bool {
        guard !pet.systemResting, !pet.activity.isSleeping else { return false }
        do {
            let lib = try getLibrary()
            let (leveledUp, tier) = try lib.feed(snack)
            if leveledUp {
                pet.perform([snack.activity.file, Activity.spinShow.file])
            } else {
                pet.play(snack.activity)
            }
            pet.spawnAffectionSparkle(text: leveledUp ? "Lv.\(tier.level) ♥" : "+1 ♥")
            let line: String
            if leveledUp {
                line = "亲密度升到 Lv.\(tier.level)「\(tier.title)」啦！解锁：\(tier.perkSummary)"
            } else {
                line = snack.reactionLines.randomElement()!
            }
            if !chat.isVisible {
                showBubble(line, kind: .videoSummary)
            }
            return true
        } catch {
            reportStoreError(error)
            return false
        }
    }

    // MARK: - Screenshot Ask, Export & Clear History

    @objc func screenshotAndAsk() {
        Task { @MainActor in
            do {
                guard let png = try await ScreenshotCapture.captureInteractivePNG() else { return }
                let attachment = try ChatAttachment(png: png)
                showChat()
                chat.attachments.append(attachment)
                chat.status.stringValue = "截图已添加，输入问题或直接回车发送"
            } catch {
                showChat()
                chat.status.stringValue = error.localizedDescription
            }
        }
    }

    private func exportChatMarkdown() {
        guard let store else { return }
        do {
            let markdown = try store.exportMarkdown()
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.plainText]
            panel.nameFieldStringValue = "蓝色大肥鱼聊天记录.md"
            panel.beginSheetModal(for: chat) { [weak self] result in
                guard result == .OK, let url = panel.url else { return }
                do {
                    try Data(markdown.utf8).write(to: url, options: .atomic)
                    self?.chat.status.stringValue = "已导出聊天记录"
                } catch {
                    self?.chat.status.stringValue = "导出失败：" + error.localizedDescription
                }
            }
        } catch { reportStoreError(error) }
    }

    private func clearChatHistory() {
        guard let store else { return }
        guard PetDialog.confirm(
            title: "清空全部聊天记录？",
            message: "长期记忆、密钥和设置会保留，仅清空历史对话消息。",
            confirmTitle: "清空",
            cancelTitle: "取消",
            symbol: "trash",
            destructive: true
        ) else { return }
        do {
            try store.clearMessages()
            history = []
            oldestMessage = nil
            userMessageID = nil
            failedInput = nil
            chat.clearDisplayedMessages()
            chat.status.stringValue = "已清空聊天记录"
            PetToast.shared.show("已清空历史聊天记录", symbol: "trash")
        } catch { reportStoreError(error) }
    }

    // MARK: - Focus Pomodoro, Window Perch, Birthday & Companion Hook

    @objc private func startFocusPreset(_ sender: NSMenuItem) {
        beginFocus(minutes: sender.tag)
    }

    @objc private func startCustomFocus() {
        guard let raw = PetDialog.prompt(
            title: "自定义专注时长",
            message: "请输入专注分钟数（1 至 240 分钟）：",
            placeholder: "例如 30",
            initialValue: "30",
            secure: false,
            confirmTitle: "开始专注",
            cancelTitle: "取消",
            symbol: "timer"
        ) else { return }
        guard let minutes = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)), (1...240).contains(minutes) else {
            PetToast.shared.show("请输入 1 至 240 之间的整数分钟", isError: true)
            return
        }
        beginFocus(minutes: minutes)
    }

    func beginFocus(minutes: Int) {
        if unprompted { cancelRequest() }
        focusTimer.start(minutes: minutes)
        if !pet.systemResting && !pet.activity.isSleeping {
            pet.play(.writeCode)
            if !chat.isVisible { showBubble("开始 \(minutes) 分钟专注啦，期间本鲸安安静静陪你！", kind: .videoSummary) }
        }
    }

    @objc func startFocusBreak() {
        if petHidden { togglePetVisibility() }
        focusTimer.startBreak(minutes: 5)
        if !pet.systemResting && !pet.activity.isSleeping {
            pet.perform([Activity.stretch.file, Activity.yawning.file])
            showBubble("休息 5 分钟，伸个大懒腰、喝口水看看远方吧～", kind: .videoSummary)
        }
    }

    @objc func stopFocus() {
        guard focusTimer.isActive else { return }
        focusTimer.stop()
        if !chat.isVisible && !pet.systemResting {
            showBubble("已结束专注计时，辛苦啦！", kind: .videoSummary)
        }
    }

    @objc func toggleWindowPerch() {
        if windowPerch.followFrontmostWindow {
            windowPerch.stopFollowingFrontmost()
            updateWindowPerchMenuItem()
            pet.follow(nil, on: .zero)
            return
        }
        guard !pet.systemResting else { return }
        if pet.activity.isSleeping { pet.play(.wake) }
        if windowPerch.startFollowingFrontmost() != nil {
            updateWindowPerchMenuItem()
            watch.nextPoll = .distantPast
            updateWatch()
        } else {
            windowPerch.stopFollowingFrontmost()
            updateWindowPerchMenuItem()
            if !chat.isVisible {
                showBubble("没有找到可以趴上去的普通窗口呢。", kind: .videoSummary)
            }
        }
    }

    func updateWindowPerchMenuItem() {
        let following = windowPerch.followFrontmostWindow
        windowPerchItem?.title = following ? "停止跟随当前窗口" : "趴在当前窗口上"
        windowPerchItem?.state = following ? .on : .off
    }

    func checkBirthday(now: Date = Date()) {
        guard let library, let birthday = library.birthday, birthday.matches(now) else { return }
        let year = Calendar.current.component(.year, from: now)
        guard library.affection.lastBirthdayGreetedYear < year else { return }
        try? library.markBirthdayGreeted(year: year)
        guard !pet.systemResting, !pet.activity.isSleeping else { return }
        pet.perform([Activity.eatLongevityNoodles.file, Activity.openGift.file, Activity.fireworks.file])
        if !chat.isVisible {
            showBubble("生日快乐！！本鲸给你煮了长寿面还准备了烟花，新的一岁继续一起干饭！", kind: .videoSummary)
        }
    }

    @objc private func handleActiveAppChanged(_ notification: Notification) {
        watch.nextPoll = .distantPast
        updateWatch()
    }

    @objc private func handleCompanionNotification(_ notification: Notification) {
        if let event = CompanionHookEvent.parse(userInfo: notification.userInfo) {
            handleCompanionEvent(event)
        }
    }

    func handleCompanionEvent(_ event: CompanionHookEvent) {
        guard !pet.systemResting, !pet.activity.isSleeping else { return }
        pet.react(event.activity)
        if let message = event.message, !chat.isVisible {
            showBubble(message, kind: .videoSummary)
        }
    }

    // MARK: - Window & Timer Loop

    func refreshCachedScreens() {
        cachedScreenMaxFPS = pet?.panel.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? Pet.motionFPS
        cachedScreenFrames = NSScreen.screens.map(\.frame)
    }

    @objc private func handlePetMoved() {
        positionAgenda()
        scheduleSavePosition()
    }

    private func scheduleSavePosition() {
        guard !testing, library?.rememberPosition == true else { return }
        savePositionWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                self?.persistPetPositionNow()
            }
        }
        savePositionWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.8, execute: work)
    }

    private func persistPetPositionNow() {
        guard !testing, library?.rememberPosition == true, let store, let saved = pet?.currentSavedPosition() else { return }
        if let encoded = try? JSONEncoder().encode(saved) {
            try? store.set(encoded, for: "pet.lastPosition.v1")
        }
    }

    @objc private func handlePetScreenChanged() {
        refreshCachedScreens()
        refreshAgendaBubbles()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        miniGames?.close()
        feedingTray.dismissTray()
        pet?.resize()
        refreshCachedScreens()
        if pet != nil { refreshAgendaBubbles() }
        library?.attendance.check()
        if chat.isVisible { position(chat) }
        if bubble.isVisible { position(bubble) }
    }

    func scheduleGreeting() { nextGreeting = Date().addingTimeInterval(.random(in: 1800...3600)) }

    private func updateMotionRate(_ link: CADisplayLink) {
        let screenMax = cachedScreenMaxFPS
        let motionFPS = pet.preferredMotionFPS(screenMaximum: screenMax)
        if link.preferredFrameRateRange.preferred != Float(motionFPS) {
            let rate = Float(motionFPS)
            link.preferredFrameRateRange = CAFrameRateRange(minimum: rate, maximum: rate, preferred: rate)
        }
        let renderFPS = pet.preferredRenderFPS(screenMaximum: screenMax)
        if pet.view.preferredFramesPerSecond != renderFPS {
            pet.view.preferredFramesPerSecond = renderFPS
        }
    }

    @objc private func refreshMotion(_ link: CADisplayLink) {
        if petHidden { return }
        let wasPeeking = pet.peeking
        if let game = miniGames {
            game.tickFrame(at: ProcessInfo.processInfo.systemUptime)
            game.updateMouse()
            if gameBubbleVisible { position(bubble) }
        } else if !testing && !pet.systemResting && !pet.peeking,
                  let wid = pet.perchWindowID,
                  (pet.perch != nil || pet.isCornerDocked) {
            let now = ProcessInfo.processInfo.systemUptime
            // Full display-rate tracking while dragging/moving a window; ~12Hz mid-run; 6Hz when stationary to cut idle IPC by 4x.
            let activeDrag = NSEvent.pressedMouseButtons != 0 || pet.isWindowRecentlyMoving
            let interval: TimeInterval
            if pet.activity == .walk {
                interval = 1.0 / 12.0
            } else if activeDrag {
                interval = 0
            } else {
                interval = 1.0 / 6.0
            }
            if interval == 0 || (now - lastSmoothWindowTrack >= interval) {
                lastSmoothWindowTrack = now
                let isPiP = watch.enabled && watch.windowID == wid
                if let candidate = windowPerch.pollSingleWindow(id: wid, anyLayer: isPiP),
                   candidate.frame != pet.trackedWindowFrame,
                   let screen = bestScreen(for: candidate.frame) {
                    let useCorner = !isPiP && (windowPerch.followFrontmostWindow || windowPerch.activeCompanionPID != nil)
                    pet.follow(candidate.frame, on: screen.visibleFrame, windowLevel: candidate.layer, automatic: true, windowID: candidate.id, cornerFallback: useCorner)
                }
            }
        }
        if !pet.systemResting || pet.activity == .sleep { pet.tick() }
        if wasPeeking && !pet.peeking { refreshAgendaBubbles() }
        updateMotionRate(link)
    }

    private func updateFullScreen() -> [[String: Any]]? {
        let now = ProcessInfo.processInfo.systemUptime
        guard now >= nextFullScreenCheck else { return nil }
        nextFullScreenCheck = now + 0.5
        let wasPeeking = pet.peeking
        var screen: CGRect?
        var fetchedRows: [[String: Any]]?
        if miniGames == nil, let front = NSWorkspace.shared.frontmostApplication {
            let owner = front.processIdentifier == ProcessInfo.processInfo.processIdentifier ? fullScreenOwner :
                (front.activationPolicy == .regular ? front.processIdentifier : nil)
            if let owner, let rows = WindowPerch.copyOnScreenWindows() {
                fetchedRows = rows
                let screens = cachedScreenFrames.isEmpty ? NSScreen.screens.map(\.frame) : cachedScreenFrames
                screen = fullScreenDisplay(rows: rows, pid: owner, screens: screens)
            }
            fullScreenOwner = screen == nil ? nil : owner
        }
        pet.setFullScreen(screen)
        if wasPeeking != pet.peeking {
            if pet.peeking { dismissBubble(); feedingTray.dismissTray() }
            refreshAgendaBubbles()
        }
        return fetchedRows
    }

    func tick() {
        if petHidden { return }
        if pet.systemResting {
            if pet.activity != .sleep { pet.tick() }
            return
        }
        let sharedRows = testing ? nil : updateFullScreen()
        chat.hideIfIdle()
        if pet.peeking { return }
        if agendaBubbles.isVisible { positionAgenda() }
        if miniGames == nil { updateWatch(rows: sharedRows) }
        if let pending = pendingPerchBubble {
            if pet.perch == nil || chat.isVisible || pet.activity.isSleeping {
                pendingPerchBubble = nil
            } else if pet.perchedPose {
                pendingPerchBubble = nil
                showBubble(pending.text, kind: pending.kind)
            }
        }
        if Date() >= bubbleDeadline { dismissBubble() }
        if Date() >= nextGreeting {
            scheduleGreeting()
            if canGreet, pet.perch == nil, !pet.view.pressed {
                ask(nil)
            }
        }
    }

    @objc func showChat() {
        miniGames?.close()
        feedingTray.dismissTray()
        if unprompted { cancelRequest() }
        ignored = 0
        scheduleGreeting()
        pendingPerchBubble = nil
        dismissBubble()
        if !chat.isVisible {
            if !pet.peeking { pet.settleInPlace() }
            position(chat)
        }
        if !pet.peeking { NSApp.activate(ignoringOtherApps: true) }
        chat.makeKeyAndOrderFront(nil)
        chat.makeFirstResponder(chat.input)
    }

    static let accountQuery = "查询 DeepSeek 余额和缓存命中率"

    @objc func showAccount() {
        showChat()
        guard task == nil else { NSSound.beep(); return }
        ask(Self.accountQuery)
    }

    @objc func setKey() {
        guard let raw = PetDialog.prompt(
            title: "设置 DeepSeek API 密钥",
            message: "密钥与聊天记录一起保存在本机 SQLite 数据库（0600 权限），不会上传到第三方。",
            placeholder: "sk-...",
            initialValue: "",
            secure: true,
            confirmTitle: "保存",
            cancelTitle: "取消",
            symbol: "key.fill"
        ) else { return }
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else { return }
        do {
            guard let store else { throw ExtensionError(storeError ?? "本机数据库不可用。") }
            try store.set(Data(value.utf8), for: "deepseek.key")
            cancelRequest()
            key = value
            chat.status.stringValue = "密钥已保存"
            PetToast.shared.show("DeepSeek API 密钥已保存", symbol: "key.fill")
        } catch { PetToast.shared.show(error.localizedDescription, isError: true) }
    }

    func updateStatusBarBadge() {
        guard let button = statusItem?.button else { return }
        if let remaining = focusRemainingText {
            let prefix = focusTimer.isBreak ? " 休 " : " "
            statusItem.length = NSStatusItem.variableLength
            button.imagePosition = .imageLeading
            button.attributedTitle = NSAttributedString(
                string: prefix + remaining,
                attributes: [
                    .font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium),
                    .foregroundColor: NSColor.labelColor
                ]
            )
            button.toolTip = focusTimer.isBreak ? "蓝色大肥鱼 · 休息剩余 \(remaining)" : "蓝色大肥鱼 · 专注剩余 \(remaining)"
        } else if library?.biliScroll.isRunning == true {
            statusItem.length = NSStatusItem.variableLength
            button.imagePosition = .imageLeading
            button.attributedTitle = NSAttributedString(
                string: " 刷B",
                attributes: [
                    .font: NSFont.systemFont(ofSize: 11, weight: .medium),
                    .foregroundColor: NSColor.labelColor
                ]
            )
            button.toolTip = "蓝色大肥鱼 · 正在后台刷 B 站"
        } else {
            statusItem.length = NSStatusItem.squareLength
            button.title = ""
            button.attributedTitle = NSAttributedString(string: "")
            button.imagePosition = .imageOnly
            button.toolTip = petHidden ? "蓝色大肥鱼（已隐藏）" : "蓝色大肥鱼"
        }
    }

    func scheduleBiliCoverTrim() {
        biliCoverTrimWorkItem?.cancel()
        let work = DispatchWorkItem { [weak self] in
            Task { @MainActor in
                guard self?.biliWallPanel?.isVisible != true else { return }
                BiliCoverCache.shared.trim(to: 16)
            }
        }
        biliCoverTrimWorkItem = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
    }

    func cancelBiliCoverTrim() {
        biliCoverTrimWorkItem?.cancel()
        biliCoverTrimWorkItem = nil
    }

    @objc func togglePetVisibility() {
        petHidden.toggle()
        if petHidden {
            feedingTray.dismissTray()
            dismissBubble()
            chat.orderOut(nil)
            agendaBubbles.orderOut(nil)
            pet.panel.ignoresMouseEvents = true
            pet.panel.orderOut(nil)
            displayLink?.isPaused = true
            pet.stopAllStreaming()
            hidePetItem?.title = "显示大肥鱼"
            hidePetItem?.image = NSImage(systemSymbolName: "eye", accessibilityDescription: nil)?.withSymbolConfiguration(
                NSImage.SymbolConfiguration(paletteColors: [ChatPalette.ink]))
            updateStatusBarBadge()
            if !testing {
                PetToast.shared.show("大肥鱼已暂时隐身（零功耗待机），再按老板键或点菜单栏恢复", symbol: "eye.slash")
            }
        } else {
            pet.panel.ignoresMouseEvents = false
            pet.panel.orderFrontRegardless()
            displayLink?.isPaused = false
            pet.tick()
            hidePetItem?.title = "隐藏大肥鱼"
            hidePetItem?.image = NSImage(systemSymbolName: "eye.slash", accessibilityDescription: nil)?.withSymbolConfiguration(
                NSImage.SymbolConfiguration(paletteColors: [ChatPalette.ink]))
            refreshAgendaBubbles()
            updateStatusBarBadge()
            if !testing {
                PetToast.shared.show("大肥鱼回来啦！", symbol: "sparkles")
            }
        }
    }

    @objc func recallPetHome() {
        if petHidden { togglePetVisibility() }
        miniGames?.close()
        feedingTray.dismissTray()
        pet.recallToMainHome()
        refreshAgendaBubbles()
        if !testing {
            PetToast.shared.show("已将大肥鱼召回主屏右下角", symbol: "location.viewfinder")
        }
    }

    @objc func toggleSleep() {
        miniGames?.close()
        feedingTray.dismissTray()
        pet.play(pet.activity.isSleeping ? .wake : .doze)
    }

    @objc func togglePause() {
        paused.toggle()
        pauseItem.state = paused ? .on : .off
        if paused {
            pendingPerchBubble = nil
            if unprompted { cancelRequest() }
            dismissBubble()
        } else { ignored = 0; scheduleGreeting() }
    }

    @objc func performAction(_ sender: NSMenuItem) {
        if let id = sender.representedObject as? String {
            if !chat.isVisible && bubble.isVisible { dismissBubble() }
            pet.preview(Activity(id))
        }
    }

    @objc func performRandomAction() {
        guard !pet.systemResting, !pet.activity.isSleeping else { return }
        if !chat.isVisible && bubble.isVisible { dismissBubble() }
        let groups = ["才艺与特效", "游戏消遣", "餐点零食", "起居陪伴"]
        let pool = groups.flatMap { Activity.members[$0] ?? [] }.filter {
            $0 != .idle && !$0.isSleeping && $0 != .wake && $0 != pet.activity
        }
        if let pick = pool.randomElement() {
            pet.preview(pick)
        }
    }

    private func handleGlobalLeftClick(at point: CGPoint) {
        guard !petHidden, library?.desktopSummonEnabled != false, pet.isDesktopIdle else {
            desktopSummon.reset()
            return
        }
        guard let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
              let desktopTop = NSScreen.screens.first?.frame.maxY,
              let rows = WindowPerch.copyOnScreenWindows(),
              DesktopSummonTracker.isEmptyDesktop(
                  at: point,
                  screenFrame: screen.frame,
                  visibleFrame: screen.visibleFrame,
                  rows: rows,
                  desktopTop: desktopTop
              ) else {
            desktopSummon.reset()
            return
        }
        if let targetPoint = desktopSummon.recordDesktopClick(at: point, now: ProcessInfo.processInfo.systemUptime) {
            pet.summon(to: targetPoint)
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        persistPetPositionNow()
        if let desktopClickMonitor {
            NSEvent.removeMonitor(desktopClickMonitor)
            self.desktopClickMonitor = nil
        }
    }

    @objc func quit() { NSApp.terminate(nil) }
}
