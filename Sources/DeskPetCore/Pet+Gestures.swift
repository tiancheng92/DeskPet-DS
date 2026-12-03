import AppKit
import SpriteKit

// Mouse gestures on the character: grab/drag/throw physics, catching mid-air and click reactions.
extension Pet {
    func wireGestures() {
        view.grabbed = { [weak self] now in
            guard let self else { return }
            markUserActivity(now: now)
            guard canDrag else { scoredGrab = false; return }
            let speed = hypot(motion.velocity.dx, motion.velocity.dy)
            scoredGrab = ThrowCatch.isScored(flying: motion.flying, speed: speed)
            if scoredGrab {
                caught?()
                let score = ThrowCatch.points(speed: speed, interactionWidth: interactionWidth)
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
                if metalView != nil, perchState.target == nil, !perchState.cornerDock,
                   let snapped = EdgeSnap.target(for: panel.frame.origin, size: panel.frame.size, area: area) {
                    panel.setFrameOrigin(snapped)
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
                let action: Activity?
                switch pokes.register(at: now) {
                case .normal:
                    action = Activity.clicks.randomElement()
                case .annoyed:
                    action = [.pout, .startled, .tail, .overheadSmash].randomElement()
                case .fedUp:
                    action = [.pout, .startled, .tail, .overheadSmash].randomElement()
                    rapidPoked?()
                }
                if let action {
                    react(action, now: now)
                    squashStarted = now
                    squashDepth = SquashStretch.clickDepth
                }
            }
        }
    }
}
