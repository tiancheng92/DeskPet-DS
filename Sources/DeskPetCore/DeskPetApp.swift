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
    let statusMenu = StatusMenuController()
    var systemRestReasons = Set<Notification.Name>()
    var restObserverTokens: [NSObjectProtocol] = []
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
    /// The chat transcript is built lazily on the first `showChat()`; rows older than this id are not loaded yet.
    var transcriptBound: Int64?
    var transcriptLoaded = false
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
    var miniGames: MiniGames?
    var selectedServer: MCPServer?
    var selectedSkill: LocalSkill?
    var generation = 0
    var unprompted = false
    var ignored = 0
    private var fullScreenOwner: pid_t?
    private var fullScreenWindow: FullScreenWindow?
    private var nextFullScreenCheck = 0.0
    private var nextFullScreenProbe = 0.0
    private var fullScreenFastUntil = 0.0
    var nextGreeting = Date.distantFuture
    var bubbleDeadline = Date.distantFuture
    enum BubbleKind { case message, greeting, videoSummary, game }
    var gameBubbleVisible = false
    var pendingPerchBubble: (text: String, kind: BubbleKind)?
    var paused = false
    var requestSession = URLSession(configuration: .ephemeral)
    let watch = ChromeWatch()
    let agendaMonitor = AgendaMonitor()
    let agendaBubbles = AgendaBubbles()
    var agendaInbox = AgendaInbox()
    var nextCatchRemark = Date.distantPast
    var completedVideo: String?
    var failedVideo: String?
    var retryVideoAt = Date.distantPast
    private var displayLink: CADisplayLink?
    private var ticker: Timer?
    private var periodicTimer: Timer?
    private var wakeObserverTokens: [NSObjectProtocol] = []
    var feedingHoveringPet = false
    private var lastSmoothWindowTrack: TimeInterval = 0
    private var cachedScreenMaxFPS: Int = Pet.motionFPS
    private var cachedScreenFrames: [CGRect] = []
    var lastAgendaPositionAt: TimeInterval = 0
    var petHidden = false
    var focusRemainingText: String?
    private var memoryPressureSource: DispatchSourceMemoryPressure?
    private var biliCoverTrimTask: Task<Void, Never>?
    private var positionDirty = false
    private var lastPetMoveAt: TimeInterval = 0
    private var lastSavedPosition: Data?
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
        key = testing ? "fixture" : ProcessInfo.processInfo.environment["DEEPSEEK_API_KEY"]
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
            observeRestEnd(workspace: NSWorkspace.shared.notificationCenter, screenLock: DistributedNotificationCenter.default())
            powerMonitor.start()
            DistributedNotificationCenter.default().addObserver(
                self, selector: #selector(handleCompanionNotification(_:)),
                name: Notification.Name("lab.deskpet.whale.notify"), object: nil, suspensionBehavior: .deliverImmediately
            )
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(handleActiveAppChanged(_:)),
                name: NSWorkspace.didActivateApplicationNotification, object: nil
            )
            NSWorkspace.shared.notificationCenter.addObserver(
                self, selector: #selector(handleActiveSpaceChanged(_:)),
                name: NSWorkspace.activeSpaceDidChangeNotification, object: nil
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
        self.ticker = ticker

        if let onLaunch {
            onLaunch(self)
        } else if !testing {
            let timer = Timer(timeInterval: 15, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { self?.periodicCheck() }
            }
            timer.tolerance = 3
            RunLoop.main.add(timer, forMode: .common)
            periodicTimer = timer
            agendaMonitor.onDue = { [weak self] in self?.checkAgenda() }
            agendaMonitor.startObserving()
            periodicCheck(includeBilibili: false)
        }
    }

    /// The slow (15 s) housekeeping timer. EventKit is read only when `AgendaMonitor` says a notice may be due
    /// (it also fires its own one-shot timer). Agenda, birthday and weather wait while the system rests;
    /// Bilibili schedule/DM polling keeps its own cadence.
    func periodicCheck(includeBilibili: Bool = true) {
        if !pet.systemResting {
            if agendaMonitor.isDue() { checkAgenda() }
            checkBirthday()
            if let enabled = library?.weatherEnabled {
                weatherWatch.refreshIfNeeded(enabled: enabled)
            }
        }
        if includeBilibili, let lib = library {
            lib.biliScroll.checkScheduleIfNeeded(apiKey: key, memories: lib.memories)
            lib.biliScroll.pollDMIfNeeded(apiKey: key)
        }
    }

    /// Resume the display link as soon as the system-rest observers (BubbleAndAgenda) have woken the pet.
    private func observeRestEnd(workspace: NotificationCenter, screenLock: DistributedNotificationCenter) {
        for name in [NSWorkspace.didWakeNotification, NSWorkspace.screensDidWakeNotification] {
            wakeObserverTokens.append(workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in self?.syncDisplayLinkForRest() }
            })
        }
        screenLock.addObserver(self, selector: #selector(screenUnlockedForDisplayLink(_:)), name: Self.screenUnlocked,
                               object: nil, suspensionBehavior: .deliverImmediately)
    }

    @objc private func screenUnlockedForDisplayLink(_ notification: Notification) {
        Task { @MainActor in syncDisplayLinkForRest() }
    }

    /// While the screen is locked or the displays sleep the pet sleeps in its corner where nobody can see it,
    /// so the display link and SpriteKit view stop entirely instead of animating at 4 Hz.
    private func syncDisplayLinkForRest() {
        guard !testing, let displayLink, let pet else { return }
        let pause = petHidden || (pet.systemResting && pet.activity == .sleep)
        guard displayLink.isPaused != pause else { return }
        displayLink.isPaused = pause
        if !pause {
            pet.tick()
        } else if !petHidden {
            pet.view.isPaused = true
        }
    }

    @objc private func handleActiveAppChanged(_ notification: Notification) {
        invalidateFullScreen()
        if (notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication)?.bundleIdentifier == ChromeProcesses.bundleID {
            watch.nextRead = .distantPast // Leave the background back-off as soon as Chrome comes forward.
        }
        watch.nextPoll = .distantPast
        updateWatch()
    }

    @objc private func handleActiveSpaceChanged(_ notification: Notification) {
        invalidateFullScreen()
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        for url in urls {
            if let event = CompanionHookEvent.parse(url: url) {
                handleCompanionEvent(event)
            }
        }
    }

    // MARK: - Window & Timer Loop

    func refreshCachedScreens() {
        cachedScreenMaxFPS = pet?.panel.screen?.maximumFramesPerSecond ?? NSScreen.main?.maximumFramesPerSecond ?? Pet.motionFPS
        cachedScreenFrames = NSScreen.screens.map(\.frame)
    }

    @objc private func handlePetMoved() {
        positionAgenda()
        // didMove fires at display rate while walking or dragging; just mark the position dirty here.
        positionDirty = true
        lastPetMoveAt = ProcessInfo.processInfo.systemUptime
    }

    /// Saves the remembered position once the pet has stood still for a second (checked from the 0.25 s tick).
    private func savePositionIfSettled() {
        guard ProcessInfo.processInfo.systemUptime - lastPetMoveAt >= 1, pet.activity != .walk, !pet.view.pressed else { return }
        positionDirty = false
        persistPetPositionNow()
    }

    private func persistPetPositionNow() {
        guard !testing, library?.rememberPosition == true, let store, let saved = pet?.currentSavedPosition(),
              let encoded = try? JSONEncoder().encode(saved), encoded != lastSavedPosition else { return }
        if (try? store.set(encoded, for: "pet.lastPosition.v1")) != nil { lastSavedPosition = encoded }
    }

    @objc private func handlePetScreenChanged() {
        refreshCachedScreens()
        refreshAgendaBubbles()
    }

    func applicationDidChangeScreenParameters(_ notification: Notification) {
        invalidateFullScreen()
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

    /// Full-screen detection is event driven: app activation, Space switches and display changes call this, which
    /// re-checks on the next tick and keeps a 0.5 s cadence for a moment while full-screen animations settle.
    func invalidateFullScreen() {
        let now = ProcessInfo.processInfo.systemUptime
        nextFullScreenCheck = 0
        fullScreenFastUntil = now + Self.fullScreenSettleWindow
    }

    private static let fullScreenSettleWindow: TimeInterval = 2
    private static let fullScreenSafetyPoll: TimeInterval = 4
    private static let fullScreenProbeInterval: TimeInterval = 1

    /// Returns the raw on-screen window list when it had to be fetched, so `updateWatch` can reuse it.
    private func updateFullScreen() -> NSArray? {
        let now = ProcessInfo.processInfo.systemUptime
        if now < nextFullScreenCheck {
            // While peeking at a tracked full-screen window, probe just that window to notice it moving or closing.
            guard let tracked = fullScreenWindow, now >= nextFullScreenProbe else { return nil }
            nextFullScreenProbe = now + Self.fullScreenProbeInterval
            if onScreenWindowBounds(id: tracked.windowID) == tracked.bounds { return nil }
        }
        nextFullScreenCheck = now + (now < fullScreenFastUntil ? 0.5 : Self.fullScreenSafetyPoll)
        nextFullScreenProbe = now + Self.fullScreenProbeInterval
        let wasPeeking = pet.peeking
        var match: FullScreenWindow?
        var fetched: NSArray?
        if miniGames == nil, let front = NSWorkspace.shared.frontmostApplication {
            let owner = front.processIdentifier == ProcessInfo.processInfo.processIdentifier ? fullScreenOwner :
                (front.activationPolicy == .regular ? front.processIdentifier : nil)
            if let owner, let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as NSArray? {
                fetched = list
                let screens = cachedScreenFrames.isEmpty ? NSScreen.screens.map(\.frame) : cachedScreenFrames
                match = matchFullScreenWindow(in: list, pid: owner, screens: screens)
            }
            fullScreenOwner = match == nil ? nil : owner
            fullScreenWindow = match
        }
        pet.setFullScreen(match?.screen)
        if wasPeeking != pet.peeking {
            if pet.peeking { dismissBubble(); feedingTray.dismissTray() }
            refreshAgendaBubbles()
        }
        return fetched
    }

    func tick() {
        if positionDirty { savePositionIfSettled() }
        if petHidden { return }
        if pet.systemResting {
            if pet.activity != .sleep { pet.tick() }
            syncDisplayLinkForRest()
            return
        }
        syncDisplayLinkForRest()
        let windowList = testing ? nil : updateFullScreen()
        chat.hideIfIdle()
        if pet.peeking { return }
        if agendaBubbles.isVisible { positionAgenda() }
        if miniGames == nil {
            // Bridge the shared list only when the watch cycle is actually due to read it.
            let sharedRows = windowList != nil && Date() >= watch.nextPoll ? windowList as? [[String: Any]] : nil
            updateWatch(rows: sharedRows)
        }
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
        loadTranscriptIfNeeded()
        if !chat.isVisible {
            if !pet.peeking { pet.settleInPlace() }
            position(chat)
        }
        if !pet.peeking { NSApp.activate() }
        chat.makeKeyAndOrderFront(nil)
        chat.makeFirstResponder(chat.input)
    }

    static let accountQuery = ChatRoute.accountQuery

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

    func scheduleBiliCoverTrim() {
        biliCoverTrimTask?.cancel()
        biliCoverTrimTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled, self?.biliWallPanel?.isVisible != true else { return }
            BiliCoverCache.shared.trim(to: 16)
        }
    }

    func cancelBiliCoverTrim() {
        biliCoverTrimTask?.cancel()
        biliCoverTrimTask = nil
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
            statusMenu.setPetHidden(true)
            updateStatusBarBadge()
            if !testing {
                PetToast.shared.show("大肥鱼已暂时隐身（零功耗待机），再按老板键或点菜单栏恢复", symbol: "eye.slash")
            }
        } else {
            pet.panel.ignoresMouseEvents = false
            pet.panel.orderFrontRegardless()
            displayLink?.isPaused = false
            pet.tick()
            statusMenu.setPetHidden(false)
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
        guard !petHidden, library?.desktopSummonEnabled != false, pet.isDesktopIdle,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(point) }),
              screen.visibleFrame.contains(point) else {
            desktopSummon.reset()
            return
        }
        // Count clicks first; only the completed gesture pays for a WindowServer window-list query.
        let target = desktopSummon.recordDesktopClick(at: point, now: ProcessInfo.processInfo.systemUptime) {
            guard let desktopTop = NSScreen.screens.first?.frame.maxY,
                  let rows = WindowPerch.copyOnScreenWindows() else { return false }
            return DesktopSummonTracker.isEmptyDesktop(
                at: point,
                screenFrame: screen.frame,
                visibleFrame: screen.visibleFrame,
                rows: rows,
                desktopTop: desktopTop
            )
        }
        if let target { pet.summon(to: target) }
    }

    func applicationWillTerminate(_ notification: Notification) {
        ticker?.invalidate()
        periodicTimer?.invalidate()
        persistPetPositionNow()
        if let desktopClickMonitor {
            NSEvent.removeMonitor(desktopClickMonitor)
            self.desktopClickMonitor = nil
        }
    }

    @objc func quit() { NSApp.terminate(nil) }
}
