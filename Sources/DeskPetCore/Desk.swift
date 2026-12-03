import AppKit
import SpriteKit

@MainActor
final class CharacterView: SKView {
    var clicked: (() -> Void)?
    var doubleClicked: (() -> Void)?
    var grabbed: ((TimeInterval) -> Void)?
    var dragged: ((CGPoint, TimeInterval) -> Void)?
    var released: ((TimeInterval) -> Void)?
    var stroked: (() -> Bool)?
    private var touchPoint: CGPoint?
    private var strokeDistance: CGFloat = 0

    private func petUnderPointer() {
        if stroked?() == true { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard !pressed, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty,
              !event.phase.intersection([.began, .changed]).isEmpty,
              event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { super.scrollWheel(with: event); return }
        petUnderPointer()
    }

    override func touchesMoved(with event: NSEvent) {
        let touches = event.touches(matching: .touching, in: self)
        guard touches.count == 2, !pressed else { resetStroke(); return }
        let middle = touches.reduce(CGPoint.zero) {
            CGPoint(x: $0.x + $1.normalizedPosition.x / 2, y: $0.y + $1.normalizedPosition.y / 2)
        }
        if let previous = touchPoint {
            strokeDistance += hypot(middle.x - previous.x, middle.y - previous.y)
            if strokeDistance >= 0.06 {
                strokeDistance = 0
                petUnderPointer()
            }
        }
        touchPoint = middle
    }

    override func touchesEnded(with event: NSEvent) { resetStroke() }
    override func touchesCancelled(with event: NSEvent) { resetStroke() }
    private func resetStroke() { touchPoint = nil; strokeDistance = 0 }

    var onMenu: ((NSEvent) -> Void)?
    var onFileDragHover: ((Bool) -> Void)?
    var onFileDrop: ((NSPasteboard) -> Bool)?
    private var start: CGPoint?
    private var offset = CGPoint.zero
    private(set) var moving = false
    var pressed: Bool { start != nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.availableType(from: MessageInput.attachmentTypes) != nil else { return [] }
        onFileDragHover?(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onFileDragHover?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onFileDragHover?(false)
        return onFileDrop?(sender.draggingPasteboard) == true
    }

    func cancelPress() {
        start = nil
        moving = false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        start = window?.convertPoint(toScreen: event.locationInWindow)
        offset = event.locationInWindow
        grabbed?(event.timestamp)
        moving = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        guard let point = window?.convertPoint(toScreen: event.locationInWindow) else { return }
        if moving || hypot(point.x - start.x, point.y - start.y) >= 5 {
            moving = true
            dragged?(CGPoint(x: point.x - offset.x, y: point.y - offset.y), event.timestamp)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        let wasDragged = moving
        cancelPress()
        if wasDragged { released?(event.timestamp) }
        else if event.clickCount == 2 { doubleClicked?() }
        else { clicked?() }
    }

    override func rightMouseDown(with event: NSEvent) { onMenu?(event) }
}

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
    static let motionFPS = 60
    static let idleFPS = Clip.movieFPS

    struct CornerVisit {
        let screen: CGRect, from: CGPoint, home: CGPoint
        let start: Double
        let initialOffset: CGFloat
        let initialPose: Double
        var lastTick: Double
        var hidden = 0.0
        var hoverUntil = -Double.infinity
        var velocity = 0.0
        var chatWasVisible = false
        var waitForPointerExit = false
        var idleSince: Double?
        var exit: (time: Double, hidden: Double, x: CGFloat, from: CGPoint)?
    }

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
    private let metalView: MetalPetView?
    private var lastMetalDraw: (clip: ObjectIdentifier, sample: Int, transform: MetalPetView.Transform)?
    private var skClearFrames = 0
    var longDistanceBlinkEnabled: Bool
    private var blinkTravel: BlinkTravel?
    private var blinkArrivalSpawned = false
    private var hydroGlow: CGFloat = 0
    private var reduceMotionEnabled = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
    private nonisolated(unsafe) var reduceMotionObserver: NSObjectProtocol?
    private var criticalThermalState = ProcessInfo.processInfo.thermalState == .critical
    private nonisolated(unsafe) var thermalStateObserver: NSObjectProtocol?
    let sprite = SKSpriteNode()
    var positionLocked: () -> Bool = { false }
    private var motion = PointerMotion()
    private(set) var mode: Mode = .desktop
    private var perchState = PerchState()
    private var throwState = ThrowState()

    var peeking: Bool {
        if case .peeking = mode { return true }
        return false
    }

    var systemResting: Bool {
        if case .systemRest = mode { return true }
        return false
    }

    private var gameState: GameState? {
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
    private var lastActiveAt: TimeInterval = ProcessInfo.processInfo.systemUptime

    func markUserActivity(now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        lastActiveAt = now
    }

    func handleMemoryPressure() {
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
        walkClip.evictCache()
        wakeClip.evictCache()
        activeReaction?.clip.stopStreaming()
        metalView?.flushCache()
        lastMetalDraw = nil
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

    func preferredMotionFPS(screenMaximum: Int) -> Int {
        let baseCap = screenMaximum > 0 ? screenMaximum : Self.motionFPS
        let cap = criticalThermalState ? min(30, baseCap) : baseCap
        if blinkTravel != nil {
            return min(Self.motionFPS, cap)
        }
        if motion.active || activity == .walk || isWindowRecentlyMoving {
            return min(120, cap)
        }
        if systemResting {
            return activity == .sleep ? 4 : min(Self.motionFPS, cap)
        }
        if activity == .sleep {
            return 12
        }
        let now = ProcessInfo.processInfo.systemUptime
        let squashing = now - squashStarted >= 0 && now - squashStarted < 0.25
        let activeExpressive = activity != .idle || activeReaction != nil || perchState.perchedPose
        if peeking || squashing || perchState.windowTravel != nil || gameState != nil || activeExpressive {
            return min(Self.motionFPS, cap)
        }
        if performanceMode == .eco30 {
            return min(30, cap)
        }
        if performanceMode == .smartPower && (ProcessInfo.processInfo.isLowPowerModeEnabled || now - lastActiveAt > 25) {
            return min(30, cap)
        }
        return min(idleClip.clipFPS, cap)
    }

    /// Separate GPU render FPS from CADisplayLink window-motion FPS:
    /// Defaults to native 60fps (`smooth60`), with optional smart-power / eco 30fps (exact 1/2 of 60Hz, zero judder).
    func preferredRenderFPS(screenMaximum: Int) -> Int {
        let baseCap = screenMaximum > 0 ? screenMaximum : Self.motionFPS
        let cap = criticalThermalState ? min(30, baseCap) : baseCap
        if systemResting {
            return activity == .sleep ? 4 : min(Self.idleFPS, cap)
        }
        if activity == .sleep {
            return 12
        }
        if performanceMode == .eco30 {
            return min(30, cap)
        }
        let now = ProcessInfo.processInfo.systemUptime
        let squashing = now - squashStarted >= 0 && now - squashStarted < 0.25
        let hasParticles = (view.scene?.children.count ?? 0) > 1
        let activeExpressive = activity != .idle || activeReaction != nil || perchState.perchedPose || motion.active || blinkTravel != nil
        if peeking || squashing || hasParticles || perchState.windowTravel != nil || gameState != nil || activeExpressive {
            return min(Self.motionFPS, cap)
        }
        if performanceMode == .smartPower && (ProcessInfo.processInfo.isLowPowerModeEnabled || now - lastActiveAt > 25) {
            return min(30, cap)
        }
        return min(idleClip.clipFPS, cap)
    }

    private var activeReaction: (action: Activity, clip: Clip, started: TimeInterval, calibrated: Bool)? {
        didSet {
            if let old = oldValue, old.clip !== activeReaction?.clip && old.clip !== currentClip {
                old.clip.stopStreaming()
            }
        }
    }
    var reaction: Activity? { activeReaction?.action }
    private var squashStarted = -Double.infinity
    private var squashDepth = 0.45
    private var scoredGrab = false
    private var facingRight = false
    let idleClip: Clip
    private let walkClip: Clip
    private let wakeClip: Clip
    // Small LRU pool for frequent interactive/companion clips (lift, shy, impact, waitForFood, etc.) so user interactions never stall on disk open.
    private var clipLRU: [(action: Activity, clip: Clip)] = []
    private static let maxCachedClips = 3
    private(set) var currentClip: Clip
    private var desktop = PetDesktop(displays: [])
    private var cachedMovementBounds: [CGRect] = []
    var area: CGRect { desktop.display(at: CGPoint(x: panel.frame.midX, y: panel.frame.midY))?.usable ?? .zero }
    private var crossings: [CGPoint] = []
    private var crossingOrigin = CGPoint.zero
    private var crossingTime = 0.0
    private(set) var sizePercent = 100
    // Pointer physics uses the original character width, excluding the new margin for effects.
    private var interactionWidth: CGFloat { panel.frame.width * 204 / Clip.canvas.width }
    private var canDrag: Bool {
        !systemResting && !peeking && !activity.isSleeping && activity != .wake && !positionLocked()
    }
    var gameClick: (() -> Void)?
    var caught: (() -> Void)?
    var rapidPoked: (() -> Void)?
    var refreshThrowSurface: (() -> Void)?
    var dailyContext: () -> (coding: Bool, focusing: Bool, bondLevel: Int, birthday: BirthdayDate?, weather: WeatherKind?) = {
        (false, false, 1, nil, nil)
    }
    private var lastStroke = -Double.infinity
    private var recentClicks: [TimeInterval] = []
    var chatVisible: () -> Bool = { false }
    var sleepChanged: ((Bool) -> Void)?

    // Hit-test memoization to avoid redundant pixel mask lookups while pointer and frame are stationary.
    private var lastHitTest: (clip: ObjectIdentifier, sample: Int, pointer: CGPoint, pressed: Bool, peeking: Bool)?

    // In this side profile the mittens are below the chin, to the left of the torso.
    private static let mittenPoses: [SKWarpGeometryGrid] = {
        let grid = SKWarpGeometryGrid(columns: 8, rows: 12)
        return (-6...6).map { step in
            let amount = Float(step) / 6
            let positions = (0..<grid.vertexCount).map { index -> SIMD2<Float> in
                var p = grid.sourcePosition(at: index)
                let weight = max(0, 1 - abs(p.x - 0.31) / 0.19) * max(0, 1 - abs(p.y - 0.32) / 0.10)
                p.x -= 0.031 * amount * weight
                p.y += 0.027 * amount * weight
                return p
            }
            return grid.replacingByDestinationPositions(positions: positions)
        }
    }()

    private func sleepCorner(in area: CGRect, size: CGSize) -> CGPoint {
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

    private(set) var activity = Activity.idle
    private var started = ProcessInfo.processInfo.systemUptime
    private var idleRest: IdleRest?
    private var origin = CGPoint.zero, target = CGPoint.zero
    private var walk: WalkPlayback?
    private var walkProgress: CGFloat = 0
    private var heldAt: TimeInterval?
    private var mirrored = false
    private var pending: [String] = []
    private(set) var lastFrame = -1
    private(set) weak var displayedClip: Clip?
    private(set) var displayedSample = -1
    private(set) var displayedCanvasRect: CGRect = .zero
    private var lastLayoutPanelSize: CGSize = .zero
    private let streamTextures = StreamTextureRing()
    private var idleEvictDeadline: TimeInterval?
    private var lastTextureSize: CGSize = .zero
    private let texelSizeUniform = SKUniform(name: "u_texel_size", vectorFloat2: vector_float2(1.0 / 256.0, 1.0 / 288.0))

    /// GPU BGRA->RGBA swizzle, vertical flip, and edge color-decontamination shader:
    /// - Performs BGRA->RGBA swizzle (`.bgra`) and top-down->bottom-up UV flip (`1.0 - y`) at zero CPU cost.
    /// - ~98% of pixels (transparent background `a <= 0.02` & opaque interior `a >= 0.96`) exit on the first texture fetch.
    /// - Only the ~2% semi-transparent silhouette band samples a branch-free 12-tap concentric ring of opaque neighbors to replace white-matted outline color while preserving detached translucent effects (steam/sparkles).
    private static let edgeDefringeSource = """
    void main() {
        vec2 uv = vec2(v_tex_coord.x, 1.0 - v_tex_coord.y);
        vec4 c = texture2D(u_texture, uv).bgra;
        float a = c.a;
        vec4 outColor = vec4(0.0);
        if (a >= 0.99) {
            outColor = vec4(c.rgb, 1.0) * v_color_mix.a;
        } else if (a >= 0.96) {
            outColor = vec4(min(c.rgb, vec3(a)), a) * v_color_mix.a;
        } else if (a > 0.06) {
            vec3 sumRGB = vec3(0.0);
            float sumW = 0.0;
            vec2 t = u_texel_size;
            vec4 n;
            // Ring 1 cardinal (d2 = 1.0, w = 0.6667)
            n = texture2D(u_texture, uv + vec2( t.x,  0.0)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.6667; sumW += 0.6667; }
            n = texture2D(u_texture, uv + vec2(-t.x,  0.0)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.6667; sumW += 0.6667; }
            n = texture2D(u_texture, uv + vec2( 0.0,  t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.6667; sumW += 0.6667; }
            n = texture2D(u_texture, uv + vec2( 0.0, -t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.6667; sumW += 0.6667; }
            // Ring 1 diagonal (d2 = 2.0, w = 0.4000)
            n = texture2D(u_texture, uv + vec2( t.x,  t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.4000; sumW += 0.4000; }
            n = texture2D(u_texture, uv + vec2(-t.x,  t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.4000; sumW += 0.4000; }
            n = texture2D(u_texture, uv + vec2( t.x, -t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.4000; sumW += 0.4000; }
            n = texture2D(u_texture, uv + vec2(-t.x, -t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.4000; sumW += 0.4000; }
            // Ring 2 cardinal (d2 = 4.0, w = 0.2222)
            n = texture2D(u_texture, uv + vec2( 2.0 * t.x,  0.0)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.2222; sumW += 0.2222; }
            n = texture2D(u_texture, uv + vec2(-2.0 * t.x,  0.0)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.2222; sumW += 0.2222; }
            n = texture2D(u_texture, uv + vec2( 0.0,  2.0 * t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.2222; sumW += 0.2222; }
            n = texture2D(u_texture, uv + vec2( 0.0, -2.0 * t.y)).bgra; if (n.a >= 0.90) { sumRGB += (n.rgb / n.a) * 0.2222; sumW += 0.2222; }

            float cleanA = clamp((a - 0.04) / 0.94, 0.0, 1.0);
            vec3 origRGB = clamp(c.rgb / max(a, 0.01), 0.0, 1.0);
            if (sumW > 0.0) {
                vec3 neighborRGB = sumRGB / sumW;
                float trust = 1.0 - smoothstep(0.15, 0.85, cleanA);
                vec3 finalRGB = mix(origRGB, neighborRGB, trust) * cleanA;
                outColor = vec4(finalRGB, cleanA) * v_color_mix.a;
            } else if (a > 0.095) {
                outColor = vec4(origRGB * cleanA, cleanA) * v_color_mix.a;
            }
        }
        gl_FragColor = outColor;
    }
    """

    init(useMetalZeroCopy: Bool = !CommandLine.arguments.contains("--self-test")) throws {
        longDistanceBlinkEnabled = !CommandLine.arguments.contains("--self-test")
        idleClip = try Clip(.idle)
        currentClip = idleClip
        walkClip = try Clip(.walk)
        wakeClip = (try? Clip(.wake)) ?? idleClip
        metalView = useMetalZeroCopy ? MetalPetView.make() : nil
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
        // Warm walk/wake caches lazily when walking or perching instead of pinning ~110 MB at launch while idle.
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
        view.grabbed = { [weak self] now in
            guard let self else { return }
            markUserActivity(now: now)
            guard canDrag else { scoredGrab = false; return }
            let speed = hypot(motion.velocity.dx, motion.velocity.dy)
            scoredGrab = motion.flying && speed >= 400
            if scoredGrab {
                caught?()
                let score = max(1, Int((speed / 100 * 462 / interactionWidth).rounded()))
                let label = SKLabelNode(text: "+\(score)")
                label.fontName = NSFont.deskPetUI.fontName
                label.fontSize = NSFont.deskPetUI.pointSize
                label.fontColor = .systemYellow
                label.position = CGPoint(x: panel.frame.width / 2, y: panel.frame.height * 0.76)
                label.zPosition = 1
                view.isPaused = false
                view.scene?.addChild(label)
                label.run(.sequence([.wait(forDuration: 0.4), .fadeOut(withDuration: 0.4), .removeFromParent()]))
            }
            throwState.dragHome = perchState.homeBeforeWatching ?? panel.frame.origin
            motion.grab(at: panel.frame.origin, now: now)
            if perchState.homeBeforeWatching == nil && activity != .think { play(.idle) }
        }
        view.dragged = { [weak self] point, now in
            guard let self else { return }
            guard canDrag else { return }
            if perchState.homeBeforeWatching != nil || perchState.cornerDock {
                if throwState.caughtEdge == .left || throwState.caughtEdge == .right {
                    throwState.wallPush = (throwState.caughtEdge == .left ? -1 : 1, panel.frame.minX)
                }
                perchState.target = nil
                perchState.homeBeforeWatching = nil
                perchState.cornerDock = false
                throwState.caughtEdge = nil
                perchState.resumeClimb = false
                throwState.detached = true
                play(.idle)
            }
            if reaction != .lift { react(.lift, now: now) }
            motion.drag(to: point, now: now)
        }
        view.released = { [weak self] now in
            guard let self else { return }
            guard canDrag else { return }
            motion.release(now: now, width: interactionWidth)
            if let push = throwState.wallPush, (motion.position.x - push.x) * push.sign > interactionWidth * 0.08 {
                motion.pushOffWall(outward: push.sign)
            }
            throwState.wallPush = nil
            if motion.flying {
                refreshThrowSurface?()
            } else {
                throwState.dragHome = nil
                // Soft magnetic snap when released within 14pt of a screen edge (skip during self-test exact coordinates).
                if metalView != nil, perchState.target == nil, !perchState.cornerDock {
                    var snapped = panel.frame.origin
                    let sz = panel.frame.size
                    let snapDist: CGFloat = 14
                    if abs(snapped.x - area.minX) <= snapDist { snapped.x = area.minX }
                    else if abs((area.maxX - sz.width) - snapped.x) <= snapDist { snapped.x = area.maxX - sz.width }
                    if abs(snapped.y - area.minY) <= snapDist { snapped.y = area.minY }
                    if snapped != panel.frame.origin {
                        panel.setFrameOrigin(bounded(snapped, size: sz, area: area))
                    }
                }
            }
            activeReaction = nil
            if !pending.isEmpty && !motion.flying { advance() } else { tick() }
        }
        view.clicked = { [weak self] in
            guard let self, !systemResting else { return }
            markUserActivity()
            throwState.dragHome = nil
            if let gameClick { gameClick(); return }
            if activity.isSleeping { play(.wake); return }
            guard activity != .wake, perch == nil else { return }
            if !scoredGrab {
                let now = ProcessInfo.processInfo.systemUptime
                recentClicks.removeAll { now - $0 > 4.0 }
                recentClicks.append(now)
                let action: Activity?
                if recentClicks.count >= 4 {
                    action = [.pout, .startled, .tail, .overheadSmash].randomElement()
                    if recentClicks.count >= 5 {
                        recentClicks.removeAll()
                        rapidPoked?()
                    }
                } else {
                    action = Activity.clicks.randomElement()
                }
                if let action {
                    react(action, now: now)
                    squashStarted = now
                    squashDepth = 0.45
                }
            }
        }
        play(.idle)
    }

    deinit {
        if let reduceMotionObserver {
            NSWorkspace.shared.notificationCenter.removeObserver(reduceMotionObserver)
        }
        if let thermalStateObserver {
            NotificationCenter.default.removeObserver(thermalStateObserver)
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

    func stroke(now: Double = ProcessInfo.processInfo.systemUptime) -> Bool {
        guard case .desktop = mode, !activity.isSleeping, !motion.active, !view.pressed,
              now - lastStroke >= 0.8, let scene = view.scene else { return false }
        lastStroke = now
        markUserActivity(now: now)
        view.isPaused = false
        if !perchState.perchedPose && perchState.windowTravel == nil && reaction != .shy { react(.shy, now: now) }
        let r = panel.frame.height * 0.053
        let path = CGMutablePath()
        path.move(to: CGPoint(x: 0, y: -r))
        path.addCurve(to: CGPoint(x: 0, y: r * 0.5), control1: CGPoint(x: -2 * r, y: r * 0.3), control2: CGPoint(x: -r * 0.7, y: r * 1.7))
        path.addCurve(to: CGPoint(x: 0, y: -r), control1: CGPoint(x: r * 0.7, y: r * 1.7), control2: CGPoint(x: 2 * r, y: r * 0.3))
        path.closeSubpath()
        let heart = SKShapeNode(path: path)
        heart.fillColor = NSColor(srgbRed: 1, green: 0.74, blue: 0.86, alpha: 1)
        heart.strokeColor = NSColor(srgbRed: 0.75, green: 0.47, blue: 0.64, alpha: 1)
        heart.lineWidth = max(0.75, r * 0.1)
        heart.position = CGPoint(x: panel.frame.width * 0.61, y: panel.frame.height * 0.71)
        heart.zPosition = 2
        scene.addChild(heart)

        let fade = SKAction.sequence([.wait(forDuration: 0.42), .fadeOut(withDuration: 0.46)])
        if reduceMotionEnabled {
            heart.run(.sequence([fade, .removeFromParent()]))
        } else {
            heart.setScale(0.55)
            let pop = SKAction.scale(to: 1.15, duration: 0.16)
            pop.timingMode = .easeOut
            let drift = SKAction.moveBy(x: r * 0.9, y: r * 2.8, duration: 0.88)
            drift.timingMode = .easeOut
            heart.run(.sequence([.group([.sequence([pop, .scale(to: 1, duration: 0.16)]), drift, fade]), .removeFromParent()]))
            // Lv.2+ bond unlocks a second sparkling heart on gentle strokes.
            if dailyContext().bondLevel >= 2 {
                let extra = SKShapeNode(path: path)
                extra.fillColor = NSColor(srgbRed: 1, green: 0.85, blue: 0.92, alpha: 1)
                extra.strokeColor = heart.strokeColor
                extra.lineWidth = heart.lineWidth
                extra.position = CGPoint(x: panel.frame.width * 0.44, y: panel.frame.height * 0.74)
                extra.zPosition = 2
                extra.setScale(0.42)
                scene.addChild(extra)
                let extraDrift = SKAction.moveBy(x: -r * 1.1, y: r * 3.1, duration: 0.92)
                extraDrift.timingMode = .easeOut
                extra.run(.sequence([.wait(forDuration: 0.08), .group([.scale(to: 0.88, duration: 0.18), extraDrift, fade]), .removeFromParent()]))
            }
        }
        return true
    }

    func spawnAffectionSparkle(text: String = "+1 ♥") {
        guard let scene = view.scene else { return }
        view.isPaused = false
        let label = SKLabelNode(text: text)
        label.fontName = NSFont.speechBubbleText.fontName
        label.fontSize = 18
        label.fontColor = NSColor(srgbRed: 1, green: 0.48, blue: 0.68, alpha: 1)
        label.position = CGPoint(x: panel.frame.width / 2, y: panel.frame.height * 0.78)
        label.zPosition = 3
        scene.addChild(label)
        let rise = SKAction.moveBy(x: 0, y: 28, duration: 1.0)
        rise.timingMode = .easeOut
        label.run(.sequence([.group([rise, .sequence([.wait(forDuration: 0.45), .fadeOut(withDuration: 0.55)])]), .removeFromParent()]))
    }

    private func spawnBlinkEffect(arriving: Bool) {
        guard let scene = view.scene else { return }
        view.isPaused = false
        let w = panel.frame.width
        let h = panel.frame.height
        let footCenter = CGPoint(x: w * 0.5, y: h * 0.21)
        let bodyCenter = CGPoint(x: w * 0.5, y: h * 0.48)
        let reduceMotion = reduceMotionEnabled

        // Grounded perspective water-ripple portal right beneath her feet.
        let baseRx = max(24, w * 0.20)
        let baseRy = max(9, h * 0.085)
        let ellipsePath = CGPath(ellipseIn: CGRect(x: -baseRx, y: -baseRy, width: baseRx * 2, height: baseRy * 2), transform: nil)

        let outerRing = SKShapeNode(path: ellipsePath)
        outerRing.position = footCenter
        outerRing.zPosition = 2
        outerRing.fillColor = NSColor(srgbRed: 0.36, green: 0.78, blue: 1.0, alpha: arriving ? 0.22 : 0.16)
        outerRing.strokeColor = NSColor(srgbRed: 0.52, green: 0.88, blue: 1.0, alpha: 0.94)
        outerRing.lineWidth = max(1.6, h * 0.012)
        outerRing.glowWidth = max(2.2, h * 0.018)
        scene.addChild(outerRing)

        if reduceMotion {
            outerRing.run(.sequence([.fadeOut(withDuration: 0.26), .removeFromParent()]))
            return
        }

        outerRing.setScale(arriving ? 0.38 : 0.58)
        let outerGrow = SKAction.scale(to: arriving ? 1.55 : 1.32, duration: arriving ? 0.38 : 0.26)
        outerGrow.timingMode = .easeOut
        let outerFade = SKAction.sequence([.wait(forDuration: arriving ? 0.08 : 0.04), .fadeOut(withDuration: arriving ? 0.30 : 0.22)])
        outerRing.run(.sequence([.group([outerGrow, outerFade]), .removeFromParent()]))

        // Second staggered foam ripple for layered ocean depth.
        let innerRing = SKShapeNode(path: ellipsePath)
        innerRing.position = footCenter
        innerRing.zPosition = 2
        innerRing.fillColor = .clear
        innerRing.strokeColor = NSColor(srgbRed: 0.84, green: 0.96, blue: 1.0, alpha: 0.92)
        innerRing.lineWidth = max(1.1, h * 0.008)
        innerRing.glowWidth = 1.4
        innerRing.setScale(arriving ? 0.24 : 0.42)
        innerRing.alpha = 0
        scene.addChild(innerRing)
        let innerGrow = SKAction.scale(to: arriving ? 1.38 : 1.16, duration: arriving ? 0.34 : 0.24)
        innerGrow.timingMode = .easeOut
        innerRing.run(.sequence([
            .wait(forDuration: 0.05),
            .fadeAlpha(to: 0.92, duration: 0.04),
            .group([innerGrow, .fadeOut(withDuration: arriving ? 0.30 : 0.20)]),
            .removeFromParent()
        ]))

        // Translucent vertical hydro-light veil linking the ground portal to the dissolving silhouette.
        let beamW = max(18, w * 0.14)
        let beamH = max(56, h * 0.52)
        let beam = SKShapeNode(rectOf: CGSize(width: beamW, height: beamH), cornerRadius: beamW * 0.5)
        beam.position = CGPoint(x: w * 0.5, y: h * 0.46)
        beam.zPosition = 2
        beam.fillColor = NSColor(srgbRed: 0.62, green: 0.92, blue: 1.0, alpha: arriving ? 0.34 : 0.28)
        beam.strokeColor = .clear
        beam.glowWidth = max(4, w * 0.025)
        beam.xScale = arriving ? 0.45 : 1.0
        beam.yScale = arriving ? 1.15 : 0.65
        scene.addChild(beam)
        let beamStretch = SKAction.scaleX(to: arriving ? 1.25 : 0.22, duration: arriving ? 0.26 : 0.20)
        beamStretch.timingMode = .easeOut
        let beamVert = SKAction.scaleY(to: arriving ? 0.55 : 1.30, duration: arriving ? 0.26 : 0.20)
        beamVert.timingMode = .easeOut
        beam.run(.sequence([.group([beamStretch, beamVert, .fadeOut(withDuration: arriving ? 0.26 : 0.20)]), .removeFromParent()]))

        // Hollow translucent whale bubbles rising smoothly within the panel bounds.
        let bubbleOffsets: [(CGFloat, CGFloat, CGFloat, Double)] = [
            (-0.18, 0.24, 4.2, 0.00),
            ( 0.19, 0.26, 3.4, 0.03),
            (-0.10, 0.34, 2.8, 0.06),
            ( 0.12, 0.30, 4.6, 0.02),
            ( 0.00, 0.28, 3.1, 0.05)
        ]
        for (idx, spec) in bubbleOffsets.enumerated() {
            let r = max(2.2, spec.2 * (h / 162.0))
            let bubble = SKShapeNode(circleOfRadius: r)
            bubble.fillColor = NSColor(srgbRed: 0.72, green: 0.94, blue: 1.0, alpha: 0.24)
            bubble.strokeColor = NSColor(srgbRed: 0.84, green: 0.97, blue: 1.0, alpha: 0.92)
            bubble.lineWidth = 1.0
            bubble.position = CGPoint(x: w * (0.5 + spec.0 * (arriving ? 0.7 : 1.0)), y: h * spec.1)
            bubble.zPosition = 3
            bubble.setScale(0.4)
            scene.addChild(bubble)
            let dur = arriving ? 0.40 : 0.28
            let driftX = w * spec.0 * (arriving ? 0.65 : -0.35)
            let driftY = h * (arriving ? 0.34 : 0.40)
            let move = SKAction.moveBy(x: driftX, y: driftY, duration: dur)
            move.timingMode = .easeOut
            let pop = SKAction.sequence([.scale(to: 1.1, duration: dur * 0.35), .scale(to: 0.2, duration: dur * 0.65)])
            let fade = SKAction.sequence([.wait(forDuration: dur * 0.35), .fadeOut(withDuration: dur * 0.65)])
            bubble.run(.sequence([.wait(forDuration: spec.3 + Double(idx % 2) * 0.02), .group([move, pop, fade]), .removeFromParent()]))
        }

        // Crisp 4-point starlight sparkles around her silhouette (stay strictly inside panel margins).
        let starRadius = max(4.0, h * 0.034)
        let starPath = CGMutablePath()
        starPath.move(to: CGPoint(x: 0, y: starRadius))
        starPath.addQuadCurve(to: CGPoint(x: starRadius, y: 0), control: CGPoint(x: starRadius * 0.22, y: starRadius * 0.22))
        starPath.addQuadCurve(to: CGPoint(x: 0, y: -starRadius), control: CGPoint(x: starRadius * 0.22, y: -starRadius * 0.22))
        starPath.addQuadCurve(to: CGPoint(x: -starRadius, y: 0), control: CGPoint(x: -starRadius * 0.22, y: -starRadius * 0.22))
        starPath.addQuadCurve(to: CGPoint(x: 0, y: starRadius), control: CGPoint(x: -starRadius * 0.22, y: starRadius * 0.22))
        starPath.closeSubpath()

        let starCoords: [(CGFloat, CGFloat, CGFloat)] = [
            (-0.22,  0.16, 1.00),
            ( 0.23,  0.12, 0.85),
            (-0.15, -0.10, 0.72),
            ( 0.17,  0.25, 0.90)
        ]
        for (idx, coord) in starCoords.enumerated() {
            let star = SKShapeNode(path: starPath)
            star.fillColor = idx.isMultiple(of: 2)
                ? NSColor(srgbRed: 0.90, green: 0.98, blue: 1.0, alpha: 0.98)
                : NSColor(srgbRed: 0.54, green: 0.88, blue: 1.0, alpha: 0.96)
            star.strokeColor = .clear
            star.glowWidth = 1.6
            star.position = CGPoint(x: bodyCenter.x + w * coord.0 * 0.55, y: bodyCenter.y + h * coord.1 * 0.55)
            star.zPosition = 3
            star.setScale(0.2)
            scene.addChild(star)
            let dur = arriving ? 0.36 : 0.24
            let move = SKAction.moveBy(x: w * coord.0 * (arriving ? 0.55 : 0.35), y: h * (coord.1 * 0.45 + 0.10), duration: dur)
            move.timingMode = .easeOut
            let twinkle = SKAction.sequence([
                .scale(to: coord.2, duration: dur * 0.35),
                .scale(to: 0.05, duration: dur * 0.65)
            ])
            let spin = SKAction.rotate(byAngle: idx.isMultiple(of: 2) ? .pi * 0.4 : -.pi * 0.4, duration: dur)
            star.run(.sequence([
                .wait(forDuration: Double(idx) * 0.025),
                .group([move, twinkle, spin, .sequence([.wait(forDuration: dur * 0.38), .fadeOut(withDuration: dur * 0.62)])]),
                .removeFromParent()
            ]))
        }
    }

    func setFullScreen(_ screen: CGRect?, at now: Double = ProcessInfo.processInfo.systemUptime) {
        guard let screen else {
            if case .peeking(var visit) = mode, visit.exit == nil {
                visit.exit = (now, visit.hidden, sprite.position.x, panel.frame.origin)
                mode = .peeking(visit)
            }
            return
        }
        if case .systemRest = mode { return }
        if case .miniGame = mode { return }
        var existingCorner: CornerVisit?
        if case .peeking(let visit) = mode {
            guard visit.screen != screen || visit.exit != nil else { return }
            existingCorner = visit
        }
        let home = existingCorner?.home ?? perchState.homeBeforeWatching ?? panel.frame.origin
        let from = panel.frame.origin
        let offset = sprite.position.x / panel.frame.width - 0.5
        let pose = displayedClip === walkClip ? Double(displayedSample * Clip.count) / Double(walkClip.sampleCount) : 0
        throwState.clear()
        perchState.target = nil
        perchState.homeBeforeWatching = nil
        perchState.resumeClimb = false
        perchState.cornerDock = false
        perchState.windowID = nil
        if existingCorner == nil {
            settleInPlace()
            if !activity.isSleeping { play(.idle) }
        }
        mode = .peeking(CornerVisit(screen: screen, from: from, home: home, start: now, initialOffset: offset, initialPose: pose, lastTick: now))
        panel.level = .statusBar
    }

    func finishCorner() {
        guard case .peeking(let previous) = mode else { return }
        mode = .desktop
        sprite.warpGeometry = nil
        panel.level = .floating
        let size = panel.frame.size
        panel.setFrameOrigin(cornerReturn(previous, size: size))
        sprite.position = CGPoint(x: size.width / 2, y: size.height / 2)
        sprite.xScale = mirrored ? -1 : 1
        lastHitTest = nil
        if activity.isSleeping { start(activity, direction: nil) } else { play(.idle) }
    }

    private func cornerReturn(_ visit: CornerVisit, size: CGSize) -> CGPoint {
        let screen = desktop.display(at: CGPoint(x: visit.home.x + size.width / 2, y: visit.home.y + size.height / 2))
        let back = CGPoint(x: visit.home.x, y: visit.exit?.from.y ?? visit.home.y)
        return bounded(back, size: size, area: screen?.usable ?? area)
    }

    private func hitsCharacter(_ point: CGPoint, clip: Clip?, sample: Int) -> Bool {
        let size = panel.frame.size
        guard let parent = sprite.parent else { return false }
        let local = sprite.convert(point, from: parent)
        let pixel = CGPoint(x: local.x + size.width / 2, y: local.y + size.height / 2)
        return clip?.contains(pixel, in: size, sample: sample, flipped: false) == true
    }

    private func overTuckedHead(_ local: CGPoint, size: CGSize) -> Bool {
        let pixel = CGPoint(x: local.x - size.width * 0.58, y: local.y)
        return walkClip.contains(pixel, in: size, sample: walkClip.sample(forPose: 54), flipped: false)
    }

    func drawCorner(at now: Double, pointer: CGPoint) {
        guard case .peeking(var visit) = mode else { return }
        let size = panel.frame.size
        let end = CGPoint(x: visit.screen.maxX - size.width, y: visit.screen.minY)
        let from = visit.exit?.from ?? visit.from
        let destination = visit.exit == nil ? end : cornerReturn(visit, size: size)
        let dx = destination.x - from.x, dy = destination.y - from.y
        let duration = min(1.2, hypot(dx, dy) / max(1000, size.width * 5))
        let emergeDuration = visit.exit == nil ? 0.0 : 0.85
        let elapsed = max(0, now - (visit.exit?.time ?? visit.start))
        let runTime = elapsed - emergeDuration
        if runTime >= 0 && runTime < duration {
            let t = runTime / duration
            panel.setFrameOrigin(CGPoint(x: from.x + dx * t, y: from.y + dy * t))
            let offset = visit.exit == nil ? visit.initialOffset * (1 - t) : 0
            sprite.position = CGPoint(x: size.width * (0.5 + offset), y: size.height / 2)
            sprite.xScale = dx > 0 ? -1 : 1
            sprite.warpGeometry = nil
            sprite.yScale = 1
            displayWalk(pose: WalkPlayback.runningPose(at: runTime * 36))
            return
        }
        let openX = size.width * (1.5 - (idleClip.silhouette(sample: 0)?.maxX ?? 1))
        let tuckedX = size.width * 1.08
        let arrival = min(1, max(0, (elapsed - duration) / 0.65))
        let easedArrival = smoothstep(arrival)
        var x: CGFloat
        if let exit = visit.exit {
            if runTime >= duration { finishCorner(); return }
            let blend = smoothstep(max(0, 1 - elapsed / emergeDuration))
            visit.hidden = exit.hidden * blend
            x = size.width / 2 + (exit.x - size.width / 2) * blend
        } else {
            if panel.frame.origin != end { panel.setFrameOrigin(end) }
            let dt = max(0, now - max(visit.lastTick, visit.start + duration))
            let local = CGPoint(x: pointer.x - end.x, y: pointer.y - end.y)
            let hovering = panel.frame.contains(pointer) && (overTuckedHead(local, size: size) ||
                hitsCharacter(local, clip: displayedClip, sample: displayedSample))
            let chat = chatVisible()
            if visit.chatWasVisible && !chat {
                visit.waitForPointerExit = hovering
                visit.hoverUntil = -.infinity
            }
            visit.chatWasVisible = chat
            if !hovering { visit.waitForPointerExit = false }
            if hovering && !visit.waitForPointerExit { visit.hoverUntil = now + 0.32 }
            let goal = chat || now < visit.hoverUntil ? 0.0 : 1.0
            let damping = 6.0
            let delta = visit.hidden - goal, slope = visit.velocity + damping * delta
            let decay = exp(-damping * dt)
            visit.hidden = goal + (delta + slope * dt) * decay
            visit.velocity = (visit.velocity - damping * slope * dt) * decay
            if abs(visit.hidden - goal) < 0.001 && abs(visit.velocity) < 0.012 {
                visit.hidden = goal
                visit.velocity = 0
            }
            let startX = size.width * (0.5 + (duration == 0 ? visit.initialOffset : 0))
            let originX = startX + (openX - startX) * easedArrival
            x = originX + (tuckedX - originX) * visit.hidden
        }
        visit.lastTick = now
        if visit.hidden == 0 && (visit.exit != nil || easedArrival == 1) { if visit.idleSince == nil { visit.idleSince = now } }
        else { visit.idleSince = nil }
        mode = .peeking(visit)
        sprite.xScale = 1
        sprite.yScale = 1
        sprite.position = CGPoint(x: x, y: size.height / 2)
        let beat = max(0, now - visit.start - duration - 0.28).truncatingRemainder(dividingBy: 2.8)
        if visit.hidden == 1 && now >= visit.hoverUntil && beat < 1.1 && !reduceMotionEnabled {
            let wave = sin(beat * 4 * .pi / 1.1) * sin(beat * .pi / 1.1)
            let pose = Self.mittenPoses[6 + Int((6 * wave).rounded())]
            if sprite.warpGeometry !== pose { sprite.warpGeometry = pose }
        } else if sprite.warpGeometry != nil { sprite.warpGeometry = nil }
        if let since = visit.idleSince {
            let sample = Int(max(0, now - since) * Double(idleClip.clipFPS)) % idleClip.sampleCount
            display(idleClip, sample: sample)
        } else {
            let arrivalPose = duration == 0 ? visit.initialPose : WalkPlayback.runningPose(at: duration * 36)
            let firstPose = visit.exit == nil ? arrivalPose * (1 - easedArrival) : 0
            let pose = firstPose + (54 - firstPose) * visit.hidden
            if visit.exit == nil, easedArrival == 1, visit.hidden > 0, visit.hidden < 1 {
                let index = walkClip.sample(forPose: Int(pose), fraction: pose - floor(pose))
                if let current = walkClip.silhouette(sample: index), let resting = idleClip.silhouette(sample: 0),
                   let tucked = walkClip.silhouette(sample: walkClip.sample(forPose: 54)) {
                    let leadingX = resting.minX + (tucked.minX - resting.minX) * visit.hidden
                    sprite.position.x += (leadingX - current.minX) * size.width
                }
            }
            displayWalk(pose: pose)
        }
    }

    func follow(
        _ frame: CGRect?,
        on screen: CGRect,
        windowLevel: Int = NSWindow.Level.floating.rawValue,
        automatic: Bool = true,
        windowID: CGWindowID? = nil,
        cornerFallback: Bool = false
    ) {
        guard case .desktop = mode else { return }
        throwState.pipSurface = frame.map { ($0, screen, windowLevel) }
        if frame == nil { throwState.caughtEdge = nil; throwState.detached = false }
        guard let frame, !activity.isSleeping else {
            if panel.level != .floating { panel.level = .floating }
            guard perchState.target != nil || perchState.cornerDock else {
                perchState.windowID = nil
                perchState.lastWindowFrame = nil
                return
            }
            let wasCorner = perchState.cornerDock
            perchState.target = nil
            perchState.resumeClimb = false
            perchState.cornerDock = false
            perchState.windowID = nil
            perchState.lastWindowFrame = nil
            perchState.travelPhaseOffset = 0
            if wasCorner {
                perchState.homeBeforeWatching = nil
                play(.idle)
            } else if perchState.perchedPose {
                start(.wake, direction: nil, risingFrom: lastFrame >= 0 ? lastFrame : 48)
            } else if activity == .walk {
                play(positionLocked() || view.pressed ? .idle : .walk)
            }
            return
        }
        if activity == .wake {
            // Do not interrupt waking from sleep; if only rising from a previous perch and a new target arrives, switch smoothly.
            guard perchState.riseFrame != nil, automatic else { return }
            perchState.riseFrame = nil
        }
        let sameGeometry: Bool = {
            guard let prev = perchState.lastWindowFrame else { return false }
            return abs(prev.minX - frame.minX) <= 4 && abs(prev.minY - frame.minY) <= 4
                && abs(prev.width - frame.width) <= 4 && abs(prev.height - frame.height) <= 4
        }()
        let switchedWindow = windowID != nil && perchState.windowID != nil && windowID != perchState.windowID && !sameGeometry
        if switchedWindow && !view.pressed && !motion.active {
            throwState.detached = false
            throwState.caughtEdge = nil
        }
        guard automatic || needsThrowSurface else { return }
        if metalView == nil && !perchState.perchedPose && perchState.target == nil && !cornerFallback {
            wakeClip.prewarm(samples: wakeClip.sample(forPose: 36)...wakeClip.sample(forPose: 54))
        }
        let level = NSWindow.Level(rawValue: max(NSWindow.Level.floating.rawValue, windowLevel + 1))
        if panel.level != level { panel.level = level }
        guard !positionLocked(), !view.pressed, !motion.active, (!throwState.detached && automatic) || throwState.caughtEdge != nil else { return }
        let size = panel.frame.size
        let now = ProcessInfo.processInfo.systemUptime
        if perchState.lastWindowFrame != frame {
            perchState.lastWindowMovedAt = now
        }
        func captureRunningPhase() -> TimeInterval {
            guard activity == .walk, let existing = perchState.windowTravel else { return 0 }
            return max(0, now - started - crossingTime) + existing.phaseOffset
        }
        let placement = WindowPerch.placement(for: frame, on: screen, petSize: size)
        if case .bottomRightCorner(let cornerPoint) = placement {
            // Never lie down inside a window when there isn't enough headroom above its top edge.
            throwState.caughtEdge = nil
            if !cornerFallback {
                if perchState.target != nil || perchState.cornerDock {
                    follow(nil, on: .zero)
                }
                return
            }
            let modeChanged = !perchState.cornerDock || perchState.target == nil || switchedWindow
            let runningPhase = captureRunningPhase()
            perchState.cornerDock = true
            perchState.windowID = windowID
            perchState.lastWindowFrame = frame
            perchState.target = cornerPoint
            perchState.perchedPose = false
            perchState.homeBeforeWatching = nil
            let dist = hypot(cornerPoint.x - panel.frame.origin.x, cornerPoint.y - panel.frame.origin.y)
            perchState.travelMaxY = screen.maxY - size.height
            if dist <= 3 {
                if panel.frame.origin != cornerPoint { panel.setFrameOrigin(cornerPoint) }
                if activity != .idle { play(.idle) }
            } else if modeChanged || activity != .walk {
                if modeChanged || dist > 36 || activity == .walk {
                    perchState.resumeClimb = false
                    perchState.travelPhaseOffset = runningPhase
                    perchState.suppressArc = true
                    start(.walk, direction: nil)
                } else {
                    panel.setFrameOrigin(cornerPoint)
                }
            } else if hypot(cornerPoint.x - target.x, cornerPoint.y - target.y) > 4 {
                if blinkTravel != nil {
                    target = cornerPoint
                    blinkTravel?.to = cornerPoint
                } else {
                    perchState.travelPhaseOffset = runningPhase
                    perchState.suppressArc = true
                    start(.walk, direction: nil)
                }
            }
            return
        }
        let modeChanged = perchState.cornerDock || switchedWindow
        let wasTrackingSameWindow = !modeChanged && perchState.target != nil
        let runningPhase = captureRunningPhase()
        perchState.cornerDock = false
        perchState.windowID = windowID
        perchState.lastWindowFrame = frame
        perchState.travelMaxY = screen.maxY - size.height
        let foot = Clip.footMargin * size.height / Clip.canvas.height
        let topY = bounded(CGPoint(x: screen.minX, y: frame.maxY - foot), size: size, area: screen).y
        perchState.edgeBaseY = max(screen.minY, frame.minY - size.height / 2)
        let leftRoom = frame.minX - screen.minX, rightRoom = screen.maxX - frame.maxX
        let needed = size.width * 0.60
        let leftEdgeX = bounded(CGPoint(x: frame.minX - size.width * 0.10 - size.width / 2, y: 0), size: size, area: screen).x
        let rightEdgeX = bounded(CGPoint(x: frame.maxX + size.width * 0.10 - size.width / 2, y: 0), size: size, area: screen).x
        let inset = min(36, frame.width * 0.18)
        let leftSeatX = bounded(CGPoint(x: frame.minX + inset - size.width / 2, y: 0), size: size, area: screen).x
        let rightSeatX = bounded(CGPoint(x: frame.maxX - inset - size.width / 2, y: 0), size: size, area: screen).x
        if throwState.caughtEdge == .left || throwState.caughtEdge == .right {
            perchState.sideFacesRight = throwState.caughtEdge == .left
        } else if wasTrackingSameWindow && (perchState.sideFacesRight ? leftRoom : rightRoom) >= needed {
            // Keep the chosen rim sticky on the same window so dragging never ping-pongs sides.
        } else if min(leftRoom, rightRoom) >= needed {
            // Pick the strictly shortest path from the pet's current position.
            let current = panel.frame.origin
            let leftCost: CGFloat
            let rightCost: CGFloat
            if current.y >= topY - 24 {
                leftCost = hypot(leftSeatX - current.x, topY - current.y)
                rightCost = hypot(rightSeatX - current.x, topY - current.y)
            } else {
                leftCost = abs(leftEdgeX - current.x) + abs(leftSeatX - leftEdgeX)
                rightCost = abs(rightEdgeX - current.x) + abs(rightSeatX - rightEdgeX)
            }
            perchState.sideFacesRight = leftCost <= rightCost
        } else {
            perchState.sideFacesRight = leftRoom > rightRoom
        }
        let side: CGFloat = perchState.sideFacesRight ? -1 : 1
        let rim = perchState.sideFacesRight ? frame.minX : frame.maxX
        perchState.edgeX = perchState.sideFacesRight ? leftEdgeX : rightEdgeX
        let seat = throwState.caughtEdge == .top ? frame.minX + frame.width * throwState.topFraction : rim - side * inset
        let point = bounded(CGPoint(x: seat - size.width / 2, y: frame.maxY - foot), size: size, area: screen)
        let arriving = perchState.target == nil || modeChanged
        perchState.target = point
        if arriving || perchState.resumeClimb {
            if perchState.homeBeforeWatching == nil { perchState.homeBeforeWatching = panel.frame.origin }
            perchState.resumeClimb = false
            if throwState.caughtEdge == .top {
                panel.setFrameOrigin(point)
                play(.idle)
            } else {
                perchState.travelPhaseOffset = runningPhase
                start(.walk, direction: nil)
            }
        } else if activity == .walk {
            if blinkTravel != nil {
                target = point
                blinkTravel?.to = point
            } else {
                let movedTarget = hypot(point.x - target.x, point.y - target.y) > 2
                let movedEdge = abs((perchState.windowTravel?.edgeX ?? perchState.edgeX) - perchState.edgeX) > 2
                    || abs((perchState.windowTravel?.edgeBaseY ?? perchState.edgeBaseY) - perchState.edgeBaseY) > 2
                if movedTarget || movedEdge {
                    perchState.travelPhaseOffset = runningPhase
                    perchState.preserveWallClimb = perchState.windowTravel?.direct == false && perchState.windowTravel?.climbing == true
                    perchState.suppressArc = true
                    start(.walk, direction: nil)
                }
            }
        } else {
            let jumpDist = hypot(point.x - panel.frame.origin.x, point.y - panel.frame.origin.y)
            if jumpDist > 96 {
                perchState.travelPhaseOffset = 0
                perchState.preserveWallClimb = false
                start(.walk, direction: nil)
            } else {
                if point != panel.frame.origin { panel.setFrameOrigin(point) }
                if activity == .idle && !perchState.perchedPose { play(.idle) }
            }
        }
    }

    func settleInPlace() {
        guard !systemResting else { return }
        blinkTravel = nil
        blinkArrivalSpawned = false
        hydroGlow = 0
        if sprite.alpha != 1 { sprite.alpha = 1 }
        view.cancelPress()
        motion = PointerMotion()
        scoredGrab = false
        if reaction == .lift {
            activeReaction = nil
        }
        pending.removeAll { Reply.activity($0)?.travels == true }
        if activity.travels {
            perchState.resumeClimb = perchState.target != nil
            if pending.isEmpty { play(.idle) } else { advance() }
        }
    }

    func perform(_ sequence: [String]) {
        guard !systemResting else { return }
        var sequence = sequence
        if activity.isSleeping {
            guard let wake = sequence.firstIndex(of: "wake") else { return }
            sequence = Array(sequence[wake...])
        } else { sequence.removeAll { $0 == "wake" } }
        pending = positionLocked() ? sequence.filter { Reply.activity($0)?.travels != true } : sequence
        if pending.isEmpty { return }
        if !view.moving && !motion.flying { advance() }
    }

    private func advance() {
        if !pending.isEmpty {
            let next = pending.removeFirst()
            if let action = Reply.activity(next) {
                start(action, direction: ["left", "right"].contains(next) ? next : nil)
                prefetchNextPending()
                return
            }
        }
        if activity == .turn && perchState.homeBeforeWatching == nil { facingRight.toggle() }
        play(.idle)
    }

    private func prefetchNextPending() {
        guard let upcoming = pending.first, let action = Reply.activity(upcoming) else { return }
        if action != .idle && action != .walk && action != .wake, let clip = loadClip(action) {
            if metalView != nil { clip.prefetchMetalStart() } else { clip.prefetchStart() }
        }
    }

    private func loadClip(_ action: Activity) -> Clip? {
        switch action {
        case .idle: return idleClip
        case .walk: return walkClip
        case .wake: return wakeClip
        default: break
        }
        if let idx = clipLRU.firstIndex(where: { $0.action == action }) {
            let entry = clipLRU.remove(at: idx)
            clipLRU.append(entry)
            return entry.clip
        }
        guard let clip = try? Clip(action) else { return nil }
        if metalView != nil { clip.prefetchMetalStart() } else { clip.prefetchStart() }
        clipLRU.append((action, clip))
        if clipLRU.count > Self.maxCachedClips {
            clipLRU.removeFirst()
        }
        return clip
    }

    func react(_ action: Activity, now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let clip = loadClip(action) else { return }
        if metalView != nil { clip.prefetchMetalStart() } else { clip.prefetchStart() }
        activeReaction = (action, clip, now, false)
    }

    func preview(_ action: Activity) {
        guard !systemResting else { return }
        guard !activity.isSleeping || action == .wake else { return }
        if !activity.isSleeping && (action.isSleeping || action == .wake || action == .think) {
            play(.idle)
            react(action)
            tick()
        } else { play(action) }
    }

    func working(_ action: Activity) {
        if activity == .think, reaction != action { react(action) }
    }

    func play(_ action: Activity, direction: String? = nil) {
        guard !systemResting else { return }
        guard !activity.isSleeping || action == .wake else { return }
        pending.removeAll()
        start(action, direction: direction)
    }

    /// Walks the pet smoothly out from behind an obstructing UI panel (e.g. the feeding tray)
    /// to a nearby clear spot right beside it so she stays visible and ready to interact.
    func stepAside(from obstacle: CGRect, on desktop: CGRect) {
        guard !systemResting, !activity.isSleeping, !peeking, gameState == nil else { return }
        let avoid = obstacle.insetBy(dx: -12, dy: -12)
        guard characterFrame.intersects(avoid) || panel.frame.insetBy(dx: 24, dy: 24).intersects(avoid) else { return }
        let size = panel.frame.size
        let candidates: [CGPoint] = [
            CGPoint(x: obstacle.minX - size.width + 18, y: obstacle.minY),
            CGPoint(x: obstacle.maxX - size.width, y: obstacle.maxY + 8),
            CGPoint(x: obstacle.minX, y: obstacle.maxY + 8),
            CGPoint(x: obstacle.maxX + 12, y: obstacle.minY)
        ]
        var destination = bounded(candidates[0], size: size, area: desktop)
        var bestOverlap = CGFloat.infinity
        for raw in candidates {
            let candidate = bounded(raw, size: size, area: desktop)
            let petBox = CGRect(origin: candidate, size: size).insetBy(dx: 24, dy: 24)
            let inter = petBox.intersection(avoid)
            if inter.isNull || inter.width <= 0 || inter.height <= 0 {
                destination = candidate
                break
            }
            let overlap = inter.width * inter.height
            if overlap < bestOverlap {
                bestOverlap = overlap
                destination = candidate
            }
        }
        guard hypot(destination.x - panel.frame.origin.x, destination.y - panel.frame.origin.y) >= 8 else { return }
        pending = [Activity.waitForFood.file]
        if perchState.cornerDock || perchState.target != nil {
            perchState.target = nil
            perchState.perchedPose = false
            perchState.cornerDock = false
            perchState.homeBeforeWatching = nil
            perchState.windowTravel = nil
        }
        start(.walk, direction: nil, explicitTarget: destination, ignorePositionLock: true)
    }

    /// Summons an idle desktop pet to the clicked desktop coordinate (feet landing on `screenPoint`).
    /// Runs naturally for nearby clicks and hydro-blinks across long distances or monitors.
    @discardableResult
    func summon(to screenPoint: CGPoint) -> Bool {
        guard isDesktopIdle else { return false }
        let targetDisplay = desktop.display(at: screenPoint)
        let targetArea = targetDisplay?.usable ?? area
        guard !targetArea.isEmpty else { return false }
        let size = panel.frame.size
        let foot = Clip.footMargin * size.height / Clip.canvas.height
        let rawOrigin = CGPoint(x: screenPoint.x - size.width * 0.5, y: screenPoint.y - foot)
        let destination = bounded(rawOrigin, size: size, area: targetArea)
        markUserActivity()
        if hypot(destination.x - panel.frame.origin.x, destination.y - panel.frame.origin.y) < 24 {
            react(.spinShow)
            return true
        }
        pending.removeAll()
        perchState.homeBeforeWatching = nil
        start(.walk, direction: nil, explicitTarget: destination)
        return true
    }

    private func start(_ requested: Activity, direction: String?, risingFrom: Int? = nil, explicitTarget: CGPoint? = nil, ignorePositionLock: Bool = false) {
        perchState.riseFrame = risingFrom
        var action = requested == .walk && !systemResting && !ignorePositionLock && positionLocked() ? Activity.idle : requested
        if action.isSleeping {
            pending.removeAll()
            view.cancelPress()
            motion = PointerMotion()
            squashStarted = -.infinity
        }
        if reaction != .lift || action.isSleeping {
            activeReaction = nil
        }
        let watchPose = action == .idle && perchState.target != nil && !perchState.resumeClimb && !perchState.cornerDock
        if watchPose != perchState.perchedPose || activity != action {
            let previousClip = currentClip
            perchState.perchedPose = watchPose
            switch action {
            case .idle: currentClip = watchPose ? wakeClip : idleClip
            case .wake where risingFrom != nil: break
            case .walk: currentClip = walkClip
            default:
                if let clip = loadClip(action) { currentClip = clip }
                else { currentClip = idleClip; action = .idle }
            }
            if previousClip !== currentClip {
                previousClip.stopStreaming()
                if currentClip === walkClip {
                    idleEvictDeadline = nil
                    if metalView == nil {
                        walkClip.prewarm(samples: walkClip.sample(forPose: 27)...walkClip.sample(forPose: 37))
                    }
                } else if currentClip === wakeClip && watchPose {
                    idleEvictDeadline = nil
                    if metalView == nil {
                        wakeClip.prewarm(samples: wakeClip.sample(forPose: 36)...wakeClip.sample(forPose: 54))
                    }
                } else if action == .idle && !watchPose && perchState.target == nil {
                    // Defer walk/wake cache eviction by 30s of continuous idle so back-to-back walks hit warm cache with 0ms stutter.
                    idleEvictDeadline = ProcessInfo.processInfo.systemUptime + 30
                } else if action.isSleeping || systemResting {
                    idleEvictDeadline = nil
                    walkClip.evictCache()
                    wakeClip.evictCache()
                    streamTextures.reset()
                }
            }
        }
        let wasSleeping = activity.isSleeping
        idleRest = action == .idle && pending.isEmpty && perchState.homeBeforeWatching == nil
            ? IdleRest(
                after: activity,
                clipFrames: currentClip.sampleCount,
                clipFPS: currentClip.clipFPS,
                seconds: Int.random(in: autonomyLevel.idleSecondsRange)
            ) : nil
        activity = action
        if wasSleeping != activity.isSleeping { sleepChanged?(activity.isSleeping) }
        started = ProcessInfo.processInfo.systemUptime
        origin = panel.frame.origin
        target = origin
        if action.hasText { facingRight = false }
        mirrored = facingRight
        if watchPose || risingFrom != nil { mirrored = perchState.sideFacesRight }
        walk = nil
        walkProgress = 0
        blinkTravel = nil
        blinkArrivalSpawned = false
        hydroGlow = 0
        if sprite.alpha != 1 { sprite.alpha = 1 }
        heldAt = nil
        perchState.windowTravel = nil
        crossings = []
        crossingTime = 0
        if action.isShortWalk && !positionLocked() && perchState.homeBeforeWatching == nil && !perchState.cornerDock {
            let limits: ClosedRange<CGFloat> = action == .floatStep ? 40...120 : (action == .happyTrot ? 80...260 : 60...240)
            let distance = CGFloat.random(in: limits) * panel.frame.width / 462
            let left = origin.x - area.minX, right = area.maxX - panel.frame.width - origin.x
            if facingRight && right < distance { facingRight = false }
            else if !facingRight && left < distance { facingRight = true }
            mirrored = facingRight
            target.x += facingRight ? min(distance, max(0, right)) : -min(distance, max(0, left))
        }
        if action == .walk, let explicitTarget {
            target = explicitTarget
        } else if action == .walk && systemResting {
            target = sleepCorner(in: area, size: panel.frame.size)
        } else if action == .walk && perchState.cornerDock, let dock = perchState.target {
            target = dock
        } else if action == .walk, let home = perchState.homeBeforeWatching {
            target = perchState.target ?? home
        } else if action == .walk {
            let destination: CGRect
            if direction == nil, let other = desktop.displays.randomElement() {
                destination = other.usable
            } else { destination = area }
            let right = max(destination.minX, destination.maxX - panel.frame.width)
            switch direction {
            case "left": target = CGPoint(x: destination.minX, y: origin.y)
            case "right": target = CGPoint(x: right, y: origin.y)
            default: target = CGPoint(x: .random(in: destination.minX...right), y: dailyWalkY(in: destination, height: panel.frame.height))
            }
        }
        if action == .walk {
            let size = panel.frame.size
            crossingOrigin = origin
            guard let route = desktop.crossings(from: origin, to: target, size: size) else {
                perchState.target = nil
                perchState.homeBeforeWatching = nil
                play(.idle)
                return
            }
            let hasDefiniteTarget = explicitTarget != nil || perchState.cornerDock || perchState.homeBeforeWatching != nil
            if longDistanceBlinkEnabled, !systemResting, direction == nil, throwState.caughtEdge == nil,
               BlinkTravel.shouldBlink(
                   from: crossingOrigin,
                   to: target,
                   spriteWidth: size.width,
                   screenWidth: area.width,
                   crossesDisplay: !route.isEmpty,
                   hasDefiniteTarget: hasDefiniteTarget
               ) {
                crossings = []
                walk = nil
                perchState.windowTravel = nil
                perchState.travelPhaseOffset = 0
                perchState.preserveWallClimb = false
                perchState.suppressArc = false
                facingRight = target.x >= crossingOrigin.x
                mirrored = facingRight
                blinkTravel = BlinkTravel(
                    from: crossingOrigin,
                    to: target,
                    facingRight: facingRight,
                    reduceMotion: reduceMotionEnabled
                )
                blinkArrivalSpawned = false
                spawnBlinkEffect(arriving: false)
            } else {
                crossings = route
                origin = route.last ?? origin
                if perchState.cornerDock {
                    let phase = perchState.travelPhaseOffset
                    perchState.travelPhaseOffset = 0
                    perchState.suppressArc = false
                    perchState.windowTravel = WindowTravel(
                        from: origin, to: target, size: size,
                        climbing: false, facesRight: target.x >= origin.x,
                        edgeX: target.x, edgeBaseY: target.y,
                        direct: true, allowArc: false, maxY: perchState.travelMaxY, phaseOffset: phase
                    )
                } else if perchState.homeBeforeWatching != nil {
                    let phase = perchState.travelPhaseOffset
                    let keepClimb = perchState.preserveWallClimb
                    let noArc = perchState.suppressArc
                    perchState.travelPhaseOffset = 0
                    perchState.preserveWallClimb = false
                    perchState.suppressArc = false
                    let climbing = perchState.target != nil
                    let directHop = climbing && !keepClimb && throwState.caughtEdge == nil && origin.y >= target.y - 24
                    perchState.windowTravel = WindowTravel(
                        from: origin, to: target, size: size,
                        climbing: climbing, facesRight: perchState.sideFacesRight,
                        edgeX: perchState.edgeX, edgeBaseY: perchState.edgeBaseY,
                        direct: directHop, allowArc: !noArc, maxY: perchState.travelMaxY, phaseOffset: phase
                    )
                } else {
                    let distance = hypot(target.x - origin.x, target.y - origin.y)
                    if distance < 1 && systemResting { panel.setFrameOrigin(target); start(.doze, direction: nil); return }
                    if distance < 1 && route.isEmpty { if pending.isEmpty { play(.idle) } else { advance() }; return }
                    walk = WalkPlayback(distance: distance, spriteWidth: size.width)
                    mirrored = target.x > origin.x
                    facingRight = mirrored
                }
            }
        }
        sprite.xScale = mirrored ? -1 : 1
        lastFrame = -1
        // Reset clock after cold first-frame decode so slow disk/HEVC open never skips opening frames of ANY animation.
        let before = started
        tick()
        let nowAfter = ProcessInfo.processInfo.systemUptime
        if nowAfter - before > 0.015 {
            started = nowAfter
        }
    }

    func placeInGame(foot: CGPoint, height: CGFloat, moving: Bool, right: Bool) {
        let home: CGRect
        if case .miniGame(let existing) = mode {
            home = existing.homeBeforeGame
        } else {
            home = panel.frame
        }
        mode = .miniGame(GameState(homeBeforeGame: home, foot: foot, height: height, moving: moving, right: right))
    }

    func endGamePose() {
        guard case .miniGame(let state) = mode else { return }
        mode = .desktop
        let home = state.homeBeforeGame
        panel.setFrame(home, display: true)
        sprite.position = CGPoint(x: home.width / 2, y: home.height / 2)
        sprite.yScale = 1
        displayedClip = nil
        lastHitTest = nil
        play(.idle)
    }

    func tick(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        if case .miniGame(let pose) = mode {
            let clip: Clip
            let index: Int
            if let activeReaction, now - activeReaction.started < 0.9 {
                clip = activeReaction.clip
                index = min(clip.sampleCount - 1, Int(max(0, now - activeReaction.started) * Double(clip.clipFPS)))
            } else {
                activeReaction = nil
                clip = pose.moving ? walkClip : idleClip
                let frame = Int(now * Double(clip.clipFPS))
                let walkStart = clip.sample(forPose: 27)
                let walkSpan = max(1, clip.sample(forPose: 37) - walkStart)
                index = pose.moving ? min(clip.sampleCount - 1, walkStart + frame % walkSpan) : frame % clip.sampleCount
            }
            let scale = pose.height / (Clip.canvas.height * (idleClip.silhouette(sample: 0)?.height ?? 0.6))
            let size = CGSize(width: (Clip.canvas.width * scale).rounded(), height: (Clip.canvas.height * scale).rounded())
            let resized = panel.frame.size != size
            if resized { panel.setContentSize(size) }
            sprite.position = CGPoint(x: size.width / 2, y: size.height / 2)
            sprite.yScale = 1
            sprite.xScale = pose.moving && pose.right ? -1 : 1
            if resized { layoutSprite(for: displayedCanvasRect.isEmpty ? clip.frameInCanvas : displayedCanvasRect) }
            display(clip, sample: index)
            let visible = characterFrame
            let origin = panel.frame.origin
            let target = CGPoint(x: origin.x + pose.foot.x - visible.midX, y: origin.y + pose.foot.y - visible.minY)
            if hypot(origin.x - target.x, origin.y - target.y) >= 0.5 { panel.setFrameOrigin(target) }
            return
        }
        let size = panel.frame.size
        if peeking { drawCorner(at: now, pointer: NSEvent.mouseLocation); return }
        if motion.active {
            let before = panel.frame.origin
            let wasFlying = motion.flying
            let bounds = cachedMovementBounds.isEmpty ? desktop.movementBounds(size: size) : cachedMovementBounds
            let impact = motion.step(now: now, bounds: bounds)
            if wasFlying, let surface = throwState.pipSurface, !positionLocked(),
               WindowPerch.placement(for: surface.frame, on: surface.screen, petSize: size) == .topEdge,
               let edge = WindowEdge.crossed(by: characterFrame, moving: CGPoint(x: motion.position.x - before.x, y: motion.position.y - before.y), window: surface.frame) {
                let landing = motion.position
                throwState.caughtEdge = edge
                throwState.hangUntil = edge == .top ? -.infinity : now + 0.24
                throwState.topFraction = min(1, max(0, (landing.x + size.width / 2 - surface.frame.minX) / surface.frame.width))
                perchState.homeBeforeWatching = throwState.dragHome ?? before
                throwState.dragHome = nil
                motion = PointerMotion()
                panel.setFrameOrigin(landing)
                follow(surface.frame, on: surface.screen, windowLevel: surface.layer)
                return
            }
            if wasFlying && !motion.flying { throwState.dragHome = nil }
            panel.setFrameOrigin(motion.position)
            if motion.landingSpeed > 300 {
                squashStarted = now
                squashDepth = 0.45 * min(1, (motion.landingSpeed - 300) / 1200)
            }
            if wasFlying && !motion.flying && !pending.isEmpty { advance(); return }
            if impact >= 1200 && reaction != .impact {
                react(.impact, now: now)
            } else if motion.landingSpeed >= 650 && motion.landingSpeed < 1200 && reaction == nil {
                react(.gravitySquash, now: now)
            }
        }
        let u = (now - squashStarted) / 0.22
        var scale = 1.0
        if u >= 0 && u < 1 && !reduceMotionEnabled {
            if u < 0.45 { scale -= squashDepth * pow(u / 0.45, 2) }
            else { let p = (u - 0.45) / 0.55 - 1; scale += squashDepth * (2.70158 * p * p * p + 1.70158 * p * p) }
        }
        let centerY = size.height * (Clip.footMargin / Clip.canvas.height + (0.5 - Clip.footMargin / Clip.canvas.height) * scale)
        if sprite.yScale != scale { sprite.yScale = scale }
        if sprite.position.y != centerY { sprite.position.y = centerY }
        if let current = activeReaction {
            let clip = current.clip
            let elapsed = Int(max(0, now - current.started) * Double(clip.clipFPS))
            if current.action == .lift || elapsed < clip.sampleCount {
                let index = min(elapsed, clip.sampleCount - 1)
                if heldAt == nil { heldAt = now }
                let decodeStart = ProcessInfo.processInfo.systemUptime
                display(clip, sample: index)
                if !current.calibrated {
                    let decodeEnd = ProcessInfo.processInfo.systemUptime
                    let calibratedStart = (decodeEnd - decodeStart > 0.015) ? decodeEnd : current.started
                    activeReaction = (current.action, current.clip, calibratedStart, true)
                }
                lastFrame = -1
                return
            }
            activeReaction = nil
        }
        if perchState.windowTravel != nil, throwState.caughtEdge != nil, now < throwState.hangUntil {
            if heldAt == nil { heldAt = now }
            sprite.xScale = perchState.sideFacesRight ? -1 : 1
            displayWalk(pose: 53, tilt: perchState.sideFacesRight ? 0.9 : -0.9)
            return
        }
        if (walk != nil && !systemResting && (view.pressed || motion.flying)) ||
            (perchState.windowTravel != nil && (positionLocked() || view.pressed)) {
            if heldAt == nil { heldAt = now }
            return
        }
        if let heldAt {
            started += now - heldAt
            self.heldAt = nil
        }
        if let blink = blinkTravel {
            let blinkElapsed = max(0, now - started)
            let sample = blink.sample(at: blinkElapsed)
            if sample.teleported && !blinkArrivalSpawned {
                blinkArrivalSpawned = true
                panel.setFrameOrigin(blink.to)
                spawnBlinkEffect(arriving: true)
            }
            if sample.done {
                blinkTravel = nil
                blinkArrivalSpawned = false
                hydroGlow = 0
                sprite.alpha = 1
                sprite.yScale = 1
                sprite.xScale = blink.facingRight ? -1 : 1
                sprite.position = CGPoint(x: size.width / 2, y: size.height / 2)
                panel.setFrameOrigin(blink.to)
                if perchState.target == nil && !perchState.cornerDock { perchState.homeBeforeWatching = nil }
                if perchState.cornerDock { facingRight = false }
                if perchState.target != nil || perchState.cornerDock || pending.isEmpty {
                    play(.idle)
                } else {
                    advance()
                }
                return
            }
            if panel.frame.origin != sample.position { panel.setFrameOrigin(sample.position) }
            sprite.alpha = sample.alpha
            hydroGlow = sample.hydroGlow
            sprite.xScale = (blink.facingRight ? -1 : 1) * sample.scaleX
            sprite.yScale = sample.scaleY
            let lift = sample.yOffset * (size.height / 162.0)
            let blinkY = size.height * (Clip.footMargin / Clip.canvas.height + (0.5 - Clip.footMargin / Clip.canvas.height) * sample.scaleY) + lift
            sprite.position = CGPoint(x: size.width / 2, y: blinkY)
            display(idleClip, sample: 0)
            return
        }
        let speed = WalkPlayback.speed(for: size.width)
        while let gate = crossings.first {
            let dx = gate.x - crossingOrigin.x, dy = gate.y - crossingOrigin.y
            let duration = hypot(dx, dy) / speed
            let elapsed = max(0, now - started - crossingTime)
            if elapsed < duration {
                let t = elapsed / duration
                panel.setFrameOrigin(CGPoint(x: crossingOrigin.x + dx * t, y: crossingOrigin.y + dy * t))
                if dx != 0 { facingRight = dx > 0 }
                sprite.xScale = facingRight ? -1 : 1
                let pose = WalkPlayback.runningPose(at: max(0, now - started) * WalkPlayback.posesPerSecond)
                displayWalk(pose: pose)
                return
            }
            panel.setFrameOrigin(gate)
            crossings.removeFirst()
            crossingOrigin = gate
            crossingTime += duration
            sprite.xScale = mirrored ? -1 : 1
        }
        let elapsed = max(0, now - started - crossingTime)
        if activity == .idle, perchState.target == nil, perchState.homeBeforeWatching != nil, !positionLocked(), !view.pressed {
            play(.walk)
            return
        }
        if let travel = perchState.windowTravel {
            let sample = travel.sample(elapsed)
            if sample.point != panel.frame.origin { panel.setFrameOrigin(sample.point) }
            facingRight = sample.right
            let nextScale: CGFloat = facingRight ? -1 : 1
            if sprite.xScale != nextScale { sprite.xScale = nextScale }
            if sample.done {
                if !travel.climbing && !perchState.cornerDock { perchState.homeBeforeWatching = nil }
                if perchState.cornerDock { facingRight = false }
                play(.idle)
                return
            }
            displayWalk(pose: sample.pose, tilt: sample.tilt)
            return
        }
        if let riseFrame = perchState.riseFrame {
            let pose = Double(riseFrame) + elapsed * Clip.fps * 2
            if pose >= 96 { play(.idle); return }
            let frame = Int(pose)
            display(currentClip, sample: currentClip.sample(forPose: frame, fraction: pose - Double(frame)))
            return
        }
        if perchState.perchedPose {
            let beat = (elapsed * Clip.fps).truncatingRemainder(dividingBy: 84)
            let pose = beat < 64 ? 48 + 5 * sin(beat * 2 * .pi / 64) : 48 - 12 * sin((beat - 64) * .pi / 20)
            let frame = Int(floor(pose))
            lastFrame = Int(pose.rounded())
            display(currentClip, sample: currentClip.sample(forPose: frame, fraction: pose - Double(frame)))
            return
        }
        if let deadline = idleEvictDeadline, now >= deadline {
            idleEvictDeadline = nil
            if activity == .idle && !perchState.perchedPose && perchState.target == nil {
                walkClip.evictCache()
                wakeClip.evictCache()
                idleClip.evictMasks()
                clipLRU.removeAll { $0.clip !== currentClip && $0.clip !== activeReaction?.clip }
                Clip.purgeSharedMemoryPool()
            }
        }
        if walk == nil {
            if activity.isShortWalk && origin != target && !positionLocked() && !view.pressed {
                let duration = Double(currentClip.sampleCount) / Double(currentClip.clipFPS)
                let rawProgress = min(1, max(0, (elapsed - 2) / max(0.5, duration - 4)))
                let progress = CGFloat(smoothstep(rawProgress))
                panel.setFrameOrigin(CGPoint(x: origin.x + (target.x - origin.x) * progress, y: origin.y))
            }
            let index: Int
            if let idleRest {
                guard let frame = idleRest.frame(at: elapsed) else {
                    let ctx = dailyContext()
                    var next = idleRest.after.nextDaily(facingRight: facingRight, codingMode: ctx.coding, focusing: ctx.focusing,
                                                        bondLevel: ctx.bondLevel, birthday: ctx.birthday, weather: ctx.weather,
                                                        autonomy: autonomyLevel)
                    if perchState.cornerDock && (next.travels || next.isShortWalk) {
                        next = [.writeCode, .busyTyping, .eatToken, .screenMumble, .lightRecord].randomElement()!
                    }
                    play(next)
                    return
                }
                index = frame
            } else {
                let sample = Int(elapsed * Double(currentClip.clipFPS))
                if activity != .sleep && activity != .think && sample >= currentClip.sampleCount {
                    if activity == .doze { start(.sleep, direction: nil) }
                    else { advance() }
                    return
                }
                index = sample % currentClip.sampleCount
            }
            lastFrame = index * Clip.count / currentClip.sampleCount
            display(currentClip, sample: index)
            return
        }
        let walkPhase = elapsed * WalkPlayback.posesPerSecond
        guard let sample = walk?.sample(at: walkPhase) else { return }
        let index = sample.frame
        let t = sample.progress
        if t != walkProgress {
            walkProgress = t
            let point = CGPoint(x: origin.x + (target.x - origin.x) * t, y: origin.y + (target.y - origin.y) * t)
            if point != panel.frame.origin { panel.setFrameOrigin(point) }
        }
        if systemResting && t >= 1 { start(.doze, direction: nil); return }
        if index >= Clip.count {
            advance()
            return
        }
        lastFrame = index
        let fraction = walkPhase - floor(walkPhase)
        display(currentClip, sample: currentClip.sample(forPose: index, fraction: fraction))
    }

    var characterFrame: CGRect {
        let frame = panel.frame
        guard let parent = sprite.parent, let rect = displayedClip?.silhouette(sample: displayedSample) else { return frame }
        func screenPoint(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            let point = sprite.convert(CGPoint(x: (x - 0.5) * frame.width, y: (y - 0.5) * frame.height), to: parent)
            return CGPoint(x: frame.minX + point.x, y: frame.minY + point.y)
        }
        let a = screenPoint(rect.minX, rect.minY), b = screenPoint(rect.maxX, rect.maxY)
        var bounds = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(b.x - a.x), height: abs(b.y - a.y))
        if sprite.zRotation != 0 {
            for point in [screenPoint(rect.minX, rect.maxY), screenPoint(rect.maxX, rect.minY)] {
                bounds = bounds.union(CGRect(origin: point, size: .zero))
            }
        }
        return bounds
    }

    private func layoutSprite(for rect: CGRect) {
        let canvas = Clip.canvas
        let size = panel.frame.size
        guard rect.width > 0, rect.height > 0 else { return }
        displayedCanvasRect = rect
        lastLayoutPanelSize = size
        sprite.anchorPoint = CGPoint(x: (canvas.width / 2 - rect.minX) / rect.width, y: (canvas.height / 2 - rect.minY) / rect.height)
        let squash = sprite.yScale
        sprite.yScale = 1
        sprite.size = CGSize(width: size.width * rect.width / canvas.width, height: size.height * rect.height / canvas.height)
        sprite.yScale = squash
    }

    private func displayWalk(pose: Double, tilt: CGFloat = 0) {
        let frame = Int(pose)
        display(walkClip, sample: walkClip.sample(forPose: frame, fraction: pose - Double(frame)), tilt: tilt)
    }

    private func display(_ clip: Clip, sample index: Int, tilt: CGFloat = 0) {
        if sprite.zRotation != tilt { sprite.zRotation = tilt }
        let useMetal = metalView != nil && sprite.warpGeometry == nil
        if useMetal, let metalView {
            if clip.frameInCanvas != displayedCanvasRect || panel.frame.size != lastLayoutPanelSize {
                layoutSprite(for: clip.frameInCanvas)
            }
            let transform = MetalPetView.Transform(
                panelSize: panel.frame.size,
                canvasRect: clip.frameInCanvas,
                canvasSize: Clip.canvas,
                position: sprite.position,
                xScale: sprite.xScale,
                yScale: sprite.yScale,
                rotation: sprite.zRotation,
                alpha: sprite.alpha,
                hydroGlow: hydroGlow
            )
            let clipID = ObjectIdentifier(clip)
            let needsDraw = lastMetalDraw?.clip != clipID || lastMetalDraw?.sample != index || lastMetalDraw?.transform != transform
            if needsDraw, let pb = clip.metalPixelBuffer(sample: index) {
                if metalView.draw(pixelBuffer: pb, transform: transform) {
                    lastMetalDraw = (clipID, index, transform)
                    displayedClip = clip
                    displayedSample = index
                    if metalView.isHidden { metalView.isHidden = false }
                    if !sprite.isHidden {
                        sprite.isHidden = true
                        sprite.texture = nil
                        skClearFrames = 2
                    }
                }
            }
            let hasOverlay = (view.scene?.children.count ?? 0) > 1
            if hasOverlay {
                if view.isPaused { view.isPaused = false }
            } else if skClearFrames > 0 {
                // Keep SKView unpaused for 2 frames after hiding `sprite` so it renders a clean transparent
                // framebuffer instead of freezing a stale SpriteKit silhouette over `MetalPetView`.
                if view.isPaused { view.isPaused = false }
                skClearFrames -= 1
            } else if !view.isPaused {
                view.isPaused = true
            }
        } else {
            skClearFrames = 0
            if let metalView, !metalView.isHidden {
                metalView.isHidden = true
                lastMetalDraw = nil
            }
            if sprite.isHidden { sprite.isHidden = false }
            if view.isPaused { view.isPaused = false }
            if (clip !== displayedClip || index != displayedSample), let rendered = clip.render(sample: index, into: streamTextures) {
                if rendered.canvasRect != displayedCanvasRect || panel.frame.size != lastLayoutPanelSize {
                    layoutSprite(for: rendered.canvasRect)
                }
                displayedClip = clip
                displayedSample = index
                let texSize = rendered.texture.size()
                if texSize != lastTextureSize, texSize.width > 0, texSize.height > 0 {
                    lastTextureSize = texSize
                    texelSizeUniform.vectorFloat2Value = vector_float2(Float(1.0 / texSize.width), Float(1.0 / texSize.height))
                }
                if sprite.texture !== rendered.texture {
                    sprite.texture = rendered.texture
                }
            }
        }
        let pointer = panel.mouseLocationOutsideOfEventStream
        // Fast path: when cursor is outside the pet's panel bounds, skip SpriteKit coordinate transform & mask lookup.
        if !view.pressed && !peeking && !CGRect(origin: .zero, size: panel.frame.size).contains(pointer) {
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            return
        }
        let clipID = ObjectIdentifier(clip)
        let hitBucket = clip.clipFPS >= 48 ? (index / 2) : index
        if let cached = lastHitTest, cached.clip == clipID, cached.sample == hitBucket,
           cached.pointer == pointer, cached.pressed == view.pressed, cached.peeking == peeking {
            return
        }
        lastHitTest = (clipID, hitBucket, pointer, view.pressed, peeking)
        let atTip = peeking && overTuckedHead(pointer, size: panel.frame.size)
        let ignores = !view.pressed && !atTip && !hitsCharacter(pointer, clip: clip, sample: index)
        if panel.ignoresMouseEvents != ignores { panel.ignoresMouseEvents = ignores }
    }
}
