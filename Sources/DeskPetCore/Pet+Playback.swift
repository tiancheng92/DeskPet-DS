import AppKit
import SpriteKit

// Activity sequencing: choosing clips, starting walks/travel and mini-game poses.
extension Pet {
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

    func advance() {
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
        if let pinned = pinnedClips[action] { return pinned }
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
        if metalView == nil { clip.prefetchStart() }
        else if clip.hasHead { clip.primeAfterHead() } // frame 0 is already in memory; open the stream after it
        else { clip.prefetchMetalStart() }
        activeReaction = (action, clip, now, false)
        if metalView != nil { firstFrameHold = (ObjectIdentifier(clip), now) }
        idleStartPrimed = false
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

    func start(_ requested: Activity, direction: String?, risingFrom: Int? = nil, explicitTarget: CGPoint? = nil, ignorePositionLock: Bool = false) {
        perchState.riseFrame = risingFrom
        idleStartPrimed = false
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
                    } else {
                        walkClip.warmMetalCache()
                    }
                } else if currentClip === wakeClip && watchPose {
                    idleEvictDeadline = nil
                    if metalView == nil {
                        wakeClip.prewarm(samples: wakeClip.sample(forPose: 36)...wakeClip.sample(forPose: 54))
                    } else {
                        wakeClip.warmMetalCache()
                    }
                } else if action == .idle && !watchPose && perchState.target == nil {
                    // After 30 s of continuous idle drop transient decode state; the warm loop frames stay resident.
                    idleEvictDeadline = ProcessInfo.processInfo.systemUptime + 30
                } else if action.isSleeping || systemResting {
                    idleEvictDeadline = nil
                    walkClip.evictCache(keepingLoop: metalView != nil)
                    wakeClip.evictCache(keepingLoop: metalView != nil)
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
            let distance = CGFloat.random(in: ShortWalk.strideRange(for: action)) * panel.frame.width / 462
            (target, facingRight) = ShortWalk.plan(from: origin, facingRight: facingRight, distance: distance, area: area, petWidth: panel.frame.width)
            mirrored = facingRight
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
        // Metal: the clip clock is held until the first frame (decoded off-main) is on screen; see `tick(at:)`.
        if metalView != nil { firstFrameHold = (ObjectIdentifier(currentClip), started) }
        // SpriteKit decodes the first frame synchronously: reset the clock after a slow cold decode so opening
        // frames are never skipped.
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
}
