import AppKit
import SpriteKit

// Peeking from the bottom-right corner while a full-screen app is frontmost.
extension Pet {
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
        /// Fully tucked, not hovered and not (about to be) waving: only the static tuck pose is on screen,
        /// so the frame-rate policy drops to a slow poll (`PetFrameRatePolicy.peekTuckedMotionFPS`).
        var tuckedIdle = false
        var exit: (time: Double, hidden: Double, x: CGFloat, from: CGPoint)?
    }

    // In this side profile the mittens are below the chin, to the left of the torso.
    private static let mittenPoses: [SKWarpGeometryGrid] = {
        let grid = SKWarpGeometryGrid(columns: 8, rows: 12)
        let half = CornerPeek.poseCount / 2
        return (-half...half).map { step in
            let amount = Float(step) / Float(half)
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

    func setFullScreen(_ screen: CGRect?, at now: Double = ProcessInfo.processInfo.systemUptime) {
        guard let screen else {
            if case .peeking(var visit) = mode, visit.exit == nil {
                visit.exit = (now, visit.hidden, sprite.position.x, panel.frame.origin)
                visit.tuckedIdle = false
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

    func drawCorner(at now: Double, pointer: CGPoint) {
        guard case .peeking(var visit) = mode else { return }
        let size = panel.frame.size
        let end = CGPoint(x: visit.screen.maxX - size.width, y: visit.screen.minY)
        let from = visit.exit?.from ?? visit.from
        let destination = visit.exit == nil ? end : cornerReturn(visit, size: size)
        let dx = destination.x - from.x, dy = destination.y - from.y
        let duration = CornerPeek.runDuration(distance: hypot(dx, dy), petWidth: size.width)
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
            (visit.hidden, visit.velocity) = CornerPeek.spring(hidden: visit.hidden, velocity: visit.velocity, goal: goal, dt: dt)
            let startX = size.width * (0.5 + (duration == 0 ? visit.initialOffset : 0))
            let originX = startX + (openX - startX) * easedArrival
            x = originX + (tuckedX - originX) * visit.hidden
        }
        visit.lastTick = now
        if visit.hidden == 0 && (visit.exit != nil || easedArrival == 1) { if visit.idleSince == nil { visit.idleSince = now } }
        else { visit.idleSince = nil }
        let beat = CornerPeek.waveBeat(sinceSettled: now - visit.start - duration - 0.28)
        visit.tuckedIdle = visit.exit == nil && visit.hidden == 1 && now >= visit.hoverUntil
            && (reduceMotionEnabled || !CornerPeek.isWaving(beat: beat))
        mode = .peeking(visit)
        sprite.xScale = 1
        sprite.yScale = 1
        sprite.position = CGPoint(x: x, y: size.height / 2)
        if visit.hidden == 1 && now >= visit.hoverUntil && !reduceMotionEnabled, let wave = CornerPeek.mittenPoseIndex(beat: beat) {
            let pose = Self.mittenPoses[wave]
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
}
