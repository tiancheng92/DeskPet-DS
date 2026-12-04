import AppKit
import SpriteKit

struct SavedPetPosition: Codable, Equatable, Sendable {
    var x: CGFloat
    var y: CGFloat
    var displayID: UInt32
}

enum PerformanceMode: String, Codable, CaseIterable, Sendable {
    case smooth60
    case smartPower
    case eco30

    var title: String {
        switch self {
        case .smooth60: return "丝滑 60fps（默认）"
        case .smartPower: return "智能省电（静置降 30fps）"
        case .eco30: return "省电 30fps"
        }
    }

    var subtitle: String {
        switch self {
        case .smooth60: return "全天候原生 60fps 渲染，待机与互动同样丝滑"
        case .smartPower: return "互动/奔跑/游戏全程 60fps，静置待机或低电量时自动降至 30fps"
        case .eco30: return "锁定 30fps 渲染（60Hz 精确整除），大幅降低待机续航消耗"
        }
    }
}

@MainActor
final class Pet {
    static let motionFPS = PetFrameRatePolicy.motionFPS
    static let idleFPS = PetFrameRatePolicy.idleFPS

    struct GameState {
        let homeBeforeGame: CGRect
        var foot: CGPoint
        var height: CGFloat
        var moving: Bool
        var right: Bool
    }

    struct PerchState {
        var target: CGPoint?
        var homeBeforeWatching: CGPoint?
        var windowTravel: WindowTravel?
        var riseFrame: Int?
        var edgeX: CGFloat = 0
        var edgeBaseY: CGFloat = 0
        var resumeClimb = false
        var perchedPose = false
        var sideFacesRight = false
        var cornerDock = false
        var windowID: CGWindowID?
        var lastWindowFrame: CGRect?
        var lastWindowMovedAt: TimeInterval = -.infinity
        var travelPhaseOffset: TimeInterval = 0
        var preserveWallClimb = false
        var suppressArc = false
        var travelMaxY: CGFloat?

        mutating func reset() {
            target = nil
            homeBeforeWatching = nil
            windowTravel = nil
            riseFrame = nil
            resumeClimb = false
            perchedPose = false
            cornerDock = false
            windowID = nil
            lastWindowFrame = nil
            lastWindowMovedAt = -.infinity
            travelPhaseOffset = 0
            preserveWallClimb = false
            suppressArc = false
            travelMaxY = nil
        }
    }

    struct ThrowState {
        var pipSurface: (frame: CGRect, screen: CGRect, layer: Int)?
        var caughtEdge: WindowEdge?
        var topFraction: CGFloat = 0.5
        var detached = false
        var wallPush: (sign: CGFloat, x: CGFloat)?
        var hangUntil = -Double.infinity
        var dragHome: CGPoint?

        mutating func clear() {
            wallPush = nil
            hangUntil = -.infinity
            pipSurface = nil
            caughtEdge = nil
            dragHome = nil
            detached = false
        }
    }

    enum Mode {
        case desktop
        case peeking(CornerVisit)
        case miniGame(GameState)
        case systemRest(wakeOnReturn: Bool)
    }

    let panel = NSPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    let view = CharacterView(frame: .zero)
    /// Core Animation particle effects, kept above the character views (see `Pet+Effects.swift`).
    let effects = PetEffectView(frame: .zero)
    let metalView: PetFrameView?
    var lastMetalDraw: (clip: ObjectIdentifier, sample: Int, transform: PetFrameView.Transform)?
    /// The frame currently on the Metal layer, whatever clip it came from. While a newly requested frame is still
    /// being decoded it is redrawn under the *current* transform, so a mid-blink stretch / glow / fade (or an old
    /// squash, flip or position) never lingers on screen as a grey ghost.
    var lastShownMetalFrame: (clip: ObjectIdentifier, sample: Int, frame: MetalFrame)?
    /// Short Metal GPU crossfade between the outgoing clip's last shown frame and the incoming clip so
    /// transitions back to `idle` (including interrupted/looping clips like `walk`, `wake`, `think`, `lift`) never pop.
    var clipCrossfade: (fromFrame: MetalFrame, fromTransform: PetFrameView.Transform, toClip: ObjectIdentifier, started: TimeInterval, duration: TimeInterval)?
    /// SpriteKit keeps rendering until this uptime so it presents a clean frame (sprite hidden / last overlay gone)
    /// before pausing; a paused `SKView` otherwise freezes whatever it drew last on top of the Metal layer.
    var skClearUntil: TimeInterval = -.infinity
    /// Positional ease that hides pose jumps when the displayed clip changes (see `TransitionSettle`).
    var transitionSettle: TransitionSettle?
    /// Whether idle's first frames were already prefetched for the clip that is ending (reset per clip start).
    var idleStartPrimed = false
    /// When the Metal layer last received a frame; a switch only aligns to a frame that is still on screen.
    var lastMetalDrawAt: TimeInterval = -.infinity
    /// Whether SpriteKit overlays were on screen at the previous `display` call.
    var hadSceneOverlay = false
    /// Longest a newly started clip (or reaction) holds its clock while its first frame is decoded off-main.
    /// Short enough that a cold clip never visibly freezes an interaction (a hold used to last up to 0.75 s).
    static let firstFrameHoldLimit: TimeInterval = 0.15
    /// Clip whose first Metal frame is still being decoded; its playback clock starts once that frame is on screen.
    var firstFrameHold: (clip: ObjectIdentifier, since: TimeInterval)?
    /// Set by `display` when the held clip had no frame ready during the current tick.
    var firstFrameMissed = false
    /// Per-frame memo of `view.scene.children.count > 1` (see `sceneHasOverlay`).
    var overlayCheck: (at: TimeInterval, value: Bool)?
    /// Per-frame memo of the frame-rate snapshot shared by the motion and render decisions.
    var frameRateCache: (at: TimeInterval, screenMaximum: Int, state: PetFrameRateState)?
    var longDistanceBlinkEnabled: Bool
    var blinkTravel: BlinkTravel?
    var blinkArrivalSpawned = false
    var hydroGlow: CGFloat = 0
    var reduceMotionEnabled = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private nonisolated(unsafe) var reduceMotionObserver: NSObjectProtocol?
    var criticalThermalState = ProcessInfo.processInfo.thermalState == .critical
    private nonisolated(unsafe) var thermalStateObserver: NSObjectProtocol?
    /// Low Power Mode, cached from its change notification: reading `isLowPowerModeEnabled` takes a lock and the
    /// frame-rate policy is evaluated every display-link frame.
    var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    private nonisolated(unsafe) var powerStateObserver: NSObjectProtocol?
    let sprite = SKSpriteNode()
    var positionLocked: () -> Bool = { false }
    var motion = PointerMotion()
    var mode: Mode = .desktop
    var perchState = PerchState()
    var throwState = ThrowState()

    var peeking: Bool {
        if case .peeking = mode { return true }
        return false
    }

    var systemResting: Bool {
        if case .systemRest = mode { return true }
        return false
    }

    var gameState: GameState? {
        if case .miniGame(let state) = mode { return state }
        return nil
    }

    var perch: CGPoint? {
        get { perchState.target }
        set { perchState.target = newValue }
    }

    var perchedPose: Bool { perchState.perchedPose }
    var isCornerDocked: Bool { perchState.cornerDock }
    var perchWindowID: CGWindowID? { perchState.windowID }
    var trackedWindowFrame: CGRect? { perchState.lastWindowFrame }
    var isWindowRecentlyMoving: Bool { ProcessInfo.processInfo.systemUptime - perchState.lastWindowMovedAt < 0.35 }
    var needsThrowSurface: Bool { motion.active || view.pressed || throwState.caughtEdge != nil }
    var isDesktopIdle: Bool {
        guard case .desktop = mode else { return false }
        return activity == .idle
            && activeReaction == nil
            && blinkTravel == nil
            && perchState.target == nil
            && !perchState.perchedPose
            && !perchState.cornerDock
            && !motion.active
            && !view.pressed
            && !positionLocked()
    }

    var performanceMode: PerformanceMode = .smooth60
    var autonomyLevel: AutonomyLevel = .standard
    var lastActiveAt: TimeInterval = ProcessInfo.processInfo.systemUptime

    func markUserActivity(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastActiveAt = now
    }

    func handleMemoryPressure() {
        currentClip.purgeLowRateCache()
        if currentClip !== walkClip { walkClip.evictCache() }
        if currentClip !== wakeClip { wakeClip.evictCache() }
        idleClip.evictMasks()
        clipLRU.removeAll { $0.clip !== currentClip && $0.clip !== activeReaction?.clip }
        if activity.isSleeping || systemResting {
            streamTextures.reset()
        }
        metalView?.flushCache()
        Clip.purgeSharedMemoryPool()
    }

    func stopAllStreaming() {
        blinkTravel = nil
        blinkArrivalSpawned = false
        hydroGlow = 0
        if sprite.alpha != 1 { sprite.alpha = 1 }
        currentClip.stopStreaming()
        idleClip.stopStreaming()
        walkClip.stopStreaming()
        wakeClip.stopStreaming()
        walkClip.evictCache(keepingLoop: metalView != nil)
        wakeClip.evictCache(keepingLoop: metalView != nil)
        activeReaction?.clip.stopStreaming()
        metalView?.flushCache()
        lastMetalDraw = nil
        clipCrossfade = nil
        transitionSettle = nil
        view.isPaused = true
    }

    func recallToMainHome() {
        guard let mainArea = PetDisplay.connected.first?.usable ?? NSScreen.main?.visibleFrame else { return }
        let previous = panel.frame.origin
        blinkTravel = nil
        blinkArrivalSpawned = false
        hydroGlow = 0
        if sprite.alpha != 1 { sprite.alpha = 1 }
        perchState = PerchState()
        throwState.clear()
        motion = PointerMotion()
        mode = .desktop
        panel.level = .floating
        sprite.warpGeometry = nil
        let size = panel.frame.size
        let home = bounded(CGPoint(x: mainArea.maxX - size.width - 12, y: mainArea.minY + 12), size: size, area: mainArea)
        panel.setFrameOrigin(home)
        play(.idle)
        if longDistanceBlinkEnabled && hypot(home.x - previous.x, home.y - previous.y) > 40 {
            spawnBlinkEffect(arriving: true)
        }
    }

    func currentSavedPosition() -> SavedPetPosition? {
        guard case .desktop = mode,
              perchState.target == nil,
              !perchState.cornerDock,
              !systemResting,
              !peeking,
              let display = desktop.display(at: CGPoint(x: panel.frame.midX, y: panel.frame.midY)) else {
            return nil
        }
        return SavedPetPosition(x: panel.frame.origin.x, y: panel.frame.origin.y, displayID: display.id)
    }

    func restorePosition(_ saved: SavedPetPosition) {
        guard saved.x.isFinite, saved.y.isFinite else { return }
        let targetDisplay = desktop.displays.first { $0.id == saved.displayID }
            ?? desktop.display(at: CGPoint(x: saved.x + panel.frame.width * 0.5, y: saved.y + panel.frame.height * 0.5))
            ?? desktop.displays.first
        guard let targetDisplay else { return }
        let point = bounded(CGPoint(x: saved.x, y: saved.y), size: panel.frame.size, area: targetDisplay.usable)
        panel.setFrameOrigin(point)
        lastHitTest = nil
    }

    var activeReaction: (action: Activity, clip: Clip, started: TimeInterval, calibrated: Bool)? {
        didSet {
            if let old = oldValue, old.clip !== activeReaction?.clip && old.clip !== currentClip {
                old.clip.stopStreaming()
            }
            if oldValue != nil && activeReaction == nil && activity == .idle && !perchState.perchedPose
                && walk == nil && blinkTravel == nil && perchState.windowTravel == nil {
                // Restart idle cleanly from sample 0 so reactions always settle back into idle's starting pose.
                started = ProcessInfo.processInfo.systemUptime
                heldAt = nil
            }
        }
    }
    var reaction: Activity? { activeReaction?.action }
    var squashStarted = -Double.infinity
    var squashDepth = SquashStretch.clickDepth
    var scoredGrab = false
    var facingRight = false
    let idleClip: Clip
    let walkClip: Clip
    let wakeClip: Clip
    // Small LRU pool for frequent interactive/companion clips (lift, shy, impact, waitForFood, etc.) so user interactions never stall on disk open.
    var clipLRU: [(action: Activity, clip: Clip)] = []
    static let maxCachedClips = 3
    /// Interaction clips that must start instantly — grab, hard landing, squash and every click / rapid-poke reaction:
    /// created at launch with their first frames decoded ahead (`Clip.warmHead`), never evicted by the small LRU.
    static let pinnedActions: [Activity] = {
        var list: [Activity] = [.lift, .impact, .gravitySquash, .shy]
        for action in Activity.clicks + [.pout, .startled, .tail, .overheadSmash] where !list.contains(action) { list.append(action) }
        return list
    }()
    /// Frames of each pinned clip kept ready (~133 ms at 60 fps: enough for the stream to open and catch up).
    static let pinnedHeadFrames = 8
    var pinnedClips: [Activity: Clip] = [:]
    var currentClip: Clip
    var desktop = PetDesktop(displays: [])
    var cachedMovementBounds: [CGRect] = []
    var area: CGRect { desktop.display(at: CGPoint(x: panel.frame.midX, y: panel.frame.midY))?.usable ?? .zero }
    var crossings: [CGPoint] = []
    var crossingOrigin = CGPoint.zero
    var crossingTime = 0.0
    private(set) var sizePercent = 100
    // Pointer physics uses the original character width, excluding the new margin for effects.
    var interactionWidth: CGFloat { panel.frame.width * 204 / Clip.canvas.width }
    var canDrag: Bool {
        !systemResting && !peeking && !activity.isSleeping && activity != .wake && !positionLocked()
    }
    var gameClick: (() -> Void)?
    var caught: (() -> Void)?
    var rapidPoked: (() -> Void)?
    var refreshThrowSurface: (() -> Void)?
    var dailyContext: () -> (coding: Bool, focusing: Bool, bondLevel: Int, birthday: BirthdayDate?, weather: WeatherKind?) = {
        (false, false, 1, nil, nil)
    }
    var lastStroke = -Double.infinity
    var pokes = RapidPokeCounter()
    var chatVisible: () -> Bool = { false }
    var sleepChanged: ((Bool) -> Void)?

    // Hit-test memoization to avoid redundant pixel mask lookups while pointer and frame are stationary.
    var lastHitTest: (clip: ObjectIdentifier, sample: Int, pointer: CGPoint, pressed: Bool, peeking: Bool)?

    func sleepCorner(in area: CGRect, size: CGSize) -> CGPoint {
        bounded(CGPoint(x: area.maxX - size.width - 12, y: area.minY + 12), size: size, area: area)
    }

    func beginSystemRest(immediate: Bool) {
        if !systemResting {
            finishCorner()
            if case .miniGame = mode { endGamePose() }
            throwState.clear()
            mode = .systemRest(wakeOnReturn: !activity.isSleeping)
            view.cancelPress()
            motion = PointerMotion()
            activeReaction = nil
            squashStarted = -.infinity
            pending.removeAll()
            panel.level = .floating
            perchState.reset()
            if !immediate && !activity.isSleeping {
                start(.walk, direction: nil)
                return
            }
        } else if !immediate { return }
        panel.setFrameOrigin(sleepCorner(in: area, size: panel.frame.size))
        if activity != .sleep { start(.sleep, direction: nil) }
    }

    func endSystemRest() {
        guard case .systemRest(let shouldWake) = mode else { return }
        // The OS may have suspended drawing in the middle of the run.
        beginSystemRest(immediate: true)
        if shouldWake { start(.wake, direction: nil) }
        mode = .desktop
    }

    var activity = Activity.idle
    var started = ProcessInfo.processInfo.systemUptime
    var idleRest: IdleRest?
    var origin = CGPoint.zero, target = CGPoint.zero
    var walk: WalkPlayback?
    var walkProgress: CGFloat = 0
    var heldAt: TimeInterval?
    var mirrored = false
    var pending: [String] = []
    var lastFrame = -1
    weak var displayedClip: Clip?
    var displayedSample = -1
    var displayedCanvasRect: CGRect = .zero
    var lastLayoutPanelSize: CGSize = .zero
    let streamTextures = StreamTextureRing()
    var idleEvictDeadline: TimeInterval?
    var lastTextureSize: CGSize = .zero
    let texelSizeUniform = SKUniform(name: "u_texel_size", vectorFloat2: vector_float2(1.0 / 256.0, 1.0 / 288.0))

    init(useMetalZeroCopy: Bool = !CommandLine.arguments.contains("--self-test")) throws {
        longDistanceBlinkEnabled = !CommandLine.arguments.contains("--self-test")
        idleClip = try Clip(.idle)
        currentClip = idleClip
        walkClip = try Clip(.walk)
        wakeClip = (try? Clip(.wake)) ?? idleClip
        metalView = useMetalZeroCopy ? PetFrameView.make() : nil
        reduceMotionObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.accessibilityDisplayOptionsDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.reduceMotionEnabled = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            }
        }
        thermalStateObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.criticalThermalState = ProcessInfo.processInfo.thermalState == .critical
            }
        }
        powerStateObserver = NotificationCenter.default.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated {
                self?.lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
            }
        }
        // Warm walk/wake caches (~35 MB of cropped frames) lazily when a walk or perch is planned, not at launch.
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        if let metalView {
            let host = NSView(frame: .zero)
            host.autoresizingMask = [.width, .height]
            metalView.autoresizingMask = [.width, .height]
            view.autoresizingMask = [.width, .height]
            host.addSubview(metalView)
            host.addSubview(view)
            panel.contentView = host
        } else {
            panel.contentView = view
        }
        effects.attach(to: panel.contentView)
        view.allowsTransparency = true
        view.ignoresSiblingOrder = true
        view.shouldCullNonVisibleNodes = true
        view.allowedTouchTypes = [.indirect]
        view.registerForDraggedTypes(MessageInput.attachmentTypes)
        view.onFileDragHover = { [weak self] hovering in
            guard let self, !systemResting, !peeking, !activity.isSleeping else { return }
            if hovering {
                if reaction != .waitForFood { react(.waitForFood) }
            } else if reaction == .waitForFood {
                activeReaction = nil
            }
        }
        view.stroked = { [weak self] in self?.panel.ignoresMouseEvents == false && self?.stroke() == true }
        view.toolTip = "单击回应 · 双击开关聊天框 · 双指轻抚 · 拖入文件直接提问 · 拖动甩出 · 连按两次拖动弹射"
        view.preferredFramesPerSecond = Self.idleFPS
        let scene = SKScene(size: Clip.canvas)
        scene.scaleMode = .resizeFill
        scene.backgroundColor = .clear
        sprite.shader = SKShader(source: Self.edgeDefringeSource, uniforms: [texelSizeUniform])
        scene.addChild(sprite)
        view.presentScene(scene)
        resize()
        wireGestures()
        play(.idle)
        if metalView != nil {
            for action in Self.pinnedActions {
                if let clip = try? Clip(action) { pinnedClips[action] = clip }
            }
            // Warm the walk stride and perch breathing loops shortly after launch (utility QoS), so even the first run
            // or perch wraps its loop from memory instead of reopening the decoder mid-stride.
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                MainActor.assumeIsolated {
                    guard let self else { return }
                    self.walkClip.warmMetalCache()
                    self.wakeClip.warmMetalCache()
                    for clip in self.pinnedClips.values { clip.warmHead(frames: Self.pinnedHeadFrames) }
                }
            }
        }
    }

    deinit {
        if let reduceMotionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(reduceMotionObserver)
        }
        if let thermalStateObserver {
            NotificationCenter.default.removeObserver(thermalStateObserver)
        }
        if let powerStateObserver {
            NotificationCenter.default.removeObserver(powerStateObserver)
        }
    }

    func resize(percent: Int? = nil, displays: [PetDisplay] = PetDisplay.connected) {
        guard let primary = displays.first else { return }
        if let percent { sizePercent = min(200, max(50, percent)) }
        let old = panel.frame
        let previous = desktop
        let center = CGPoint(x: old.midX, y: old.midY)
        let oldDisplay = previous.display(at: center)
        desktop = PetDesktop(displays: displays)
        let screen = displays.first { $0.id == oldDisplay?.id } ?? (oldDisplay == nil ? primary : desktop.display(at: center) ?? primary)
        let canvas = Clip.canvas
        let scale = min(0.72 * CGFloat(sizePercent) / 100, screen.usable.width / canvas.width, screen.usable.height / canvas.height)
        let size = CGSize(width: canvas.width * scale, height: canvas.height * scale)
        func relocated(_ p: CGPoint, from source: PetDisplay?, to destination: PetDisplay) -> CGPoint {
            var point = p
            if let source, source.id == destination.id {
                point.x += destination.frame.minX - source.frame.minX
                point.y += destination.frame.minY - source.frame.minY
            }
            return bounded(point, size: size, area: destination.usable)
        }
        let position: CGPoint
        if oldDisplay == nil || (systemResting && activity.isSleeping) {
            position = sleepCorner(in: screen.usable, size: size)
        } else {
            let point = positionLocked() ? old.origin : CGPoint(x: old.midX - size.width / 2, y: old.minY + Clip.footMargin * (old.height - size.height) / canvas.height)
            position = relocated(point, from: oldDisplay, to: screen)
        }
        panel.setFrame(CGRect(origin: position, size: size), display: true)
        cachedMovementBounds = desktop.movementBounds(size: size)
        if previous.displays != displays || old.size != size {
            if let home = perchState.homeBeforeWatching {
                let homeCenter = CGPoint(x: home.x + old.width / 2, y: home.y + old.height / 2)
                let was = previous.display(at: homeCenter)
                let now = displays.first { $0.id == was?.id } ?? desktop.display(at: homeCenter) ?? primary
                perchState.homeBeforeWatching = relocated(home, from: was, to: now)
            }
            if let perch = perchState.target {
                let was = previous.display(at: CGPoint(x: perch.x + old.width / 2, y: perch.y + old.height / 2))
                if let now = displays.first(where: { $0.id == was?.id }) {
                    perchState.target = relocated(perch, from: was, to: now)
                } else {
                    follow(nil, on: .zero)
                }
            }
            if previous.displays != displays {
                view.cancelPress()
                motion = PointerMotion()
                if reaction == .lift { activeReaction = nil }
            } else {
                motion.translate(by: CGVector(dx: position.x - old.minX, dy: position.y - old.minY))
            }
            if activity.travels { start(activity, direction: nil) }
        }
        if let displayedClip {
            layoutSprite(for: displayedCanvasRect.isEmpty ? displayedClip.frameInCanvas : displayedCanvasRect)
        }
        sprite.position = CGPoint(x: panel.frame.width / 2, y: panel.frame.height / 2)
        lastHitTest = nil
        if lastFrame >= 0 { tick() }
    }
}
