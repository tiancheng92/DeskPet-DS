import AppKit
import SpriteKit

// Per-frame state machine that advances motion, travel and animation playback.
extension Pet {
    /// Seconds before a one-shot clip ends at which idle's first frames are decoded in the background, so the switch
    /// back to idle never waits on (or holds) a cold idle frame.
    static let idleStartLead: TimeInterval = 0.5

    /// Prefetches idle from sample 0 once per clip when the clip that is playing is about to end.
    func primeIdleStart(remainingSamples: Int, fps: Int) {
        guard metalView != nil, !idleStartPrimed, displayedClip !== idleClip,
              Double(remainingSamples) <= Self.idleStartLead * Double(max(1, fps)) else { return }
        idleStartPrimed = true
        idleClip.prefetchMetalStart()
    }

    func tick(at now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        firstFrameMissed = false
        step(at: now)
        // Metal clips decode off the main thread: until a new clip's first frame is on screen the previous frame
        // stays up and the clip clock does not run, so no opening frames are skipped (replaces blocking first decodes).
        guard firstFrameMissed, let hold = firstFrameHold, hold.clip == ObjectIdentifier(currentClip) else { return }
        if now - hold.since < Self.firstFrameHoldLimit {
            started = now
        } else {
            firstFrameHold = nil
        }
    }

    private func step(at now: TimeInterval) {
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
            if motion.landingSpeed > SquashStretch.landingThreshold {
                squashStarted = now
                squashDepth = SquashStretch.landingDepth(speed: motion.landingSpeed)
            }
            if wasFlying && !motion.flying && !pending.isEmpty { advance(); return }
            if let landing = SquashStretch.landingReaction(impact: impact, landingSpeed: motion.landingSpeed, current: reaction) {
                react(landing, now: now)
            }
        }
        let scale = SquashStretch.scale(elapsed: now - squashStarted, depth: squashDepth, reduceMotion: reduceMotionEnabled)
        let centerY = size.height * (Clip.footMargin / Clip.canvas.height + (0.5 - Clip.footMargin / Clip.canvas.height) * scale)
        if sprite.yScale != scale { sprite.yScale = scale }
        if sprite.position.y != centerY { sprite.position.y = centerY }
        if let current = activeReaction {
            let clip = current.clip
            let elapsed = Int(max(0, now - current.started) * Double(clip.clipFPS))
            if current.action == .lift || elapsed < clip.sampleCount {
                let index = min(elapsed, clip.sampleCount - 1)
                if current.action != .lift && activity == .idle { primeIdleStart(remainingSamples: clip.sampleCount - index, fps: clip.clipFPS) }
                if heldAt == nil { heldAt = now }
                let decodeStart = ProcessInfo.processInfo.systemUptime
                firstFrameMissed = false
                display(clip, sample: index)
                if !current.calibrated {
                    if firstFrameMissed, let hold = firstFrameHold, hold.clip == ObjectIdentifier(clip),
                       now - hold.since < Self.firstFrameHoldLimit {
                        // Metal: the reaction clock starts once its first frame (decoded off-main) is on screen.
                        activeReaction = (current.action, current.clip, now, false)
                        firstFrameMissed = false
                    } else {
                        // SpriteKit decodes synchronously: discount a slow cold first decode from the reaction clock.
                        let decodeEnd = ProcessInfo.processInfo.systemUptime
                        let calibratedStart = (decodeEnd - decodeStart > 0.015) ? decodeEnd : current.started
                        activeReaction = (current.action, current.clip, calibratedStart, true)
                    }
                }
                lastFrame = -1
                return
            }
            activeReaction = nil
            if activity == .idle && !perchState.perchedPose && walk == nil && blinkTravel == nil && perchState.windowTravel == nil {
                started = now
                self.heldAt = nil
            }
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
            let pose = PerchedBreathing.pose(elapsed: elapsed)
            let frame = Int(floor(pose))
            lastFrame = Int(pose.rounded())
            display(currentClip, sample: currentClip.sample(forPose: frame, fraction: pose - Double(frame)))
            return
        }
        if let deadline = idleEvictDeadline, now >= deadline {
            idleEvictDeadline = nil
            if activity == .idle && !perchState.perchedPose && perchState.target == nil {
                walkClip.evictCache(keepingLoop: metalView != nil)
                wakeClip.evictCache(keepingLoop: metalView != nil)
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
                if activity != .sleep && activity != .think && activity != .doze && pending.isEmpty {
                    primeIdleStart(remainingSamples: currentClip.sampleCount - sample, fps: currentClip.clipFPS)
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
}
