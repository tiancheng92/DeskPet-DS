import AppKit
import SpriteKit

// Perching on window rims, docking in window corners, stepping aside and desktop summoning.
extension Pet {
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
        if !perchState.perchedPose && perchState.target == nil && !cornerFallback {
            // A perch is being planned: warm the breathing poses off-main while the pet travels to the window.
            if metalView == nil {
                wakeClip.prewarm(samples: wakeClip.sample(forPose: 36)...wakeClip.sample(forPose: 54))
            } else {
                wakeClip.warmMetalCache()
            }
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
        let rim = PerchRim(frame: frame, screen: screen, petSize: size)
        perchState.edgeBaseY = rim.edgeBaseY
        perchState.sideFacesRight = rim.facesRight(
            from: panel.frame.origin,
            caughtEdge: throwState.caughtEdge,
            sticky: wasTrackingSameWindow ? perchState.sideFacesRight : nil
        )
        perchState.edgeX = rim.edgeX(facesRight: perchState.sideFacesRight)
        let point = rim.seat(facesRight: perchState.sideFacesRight, caughtEdge: throwState.caughtEdge, topFraction: throwState.topFraction)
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

    /// Walks the pet smoothly out from behind an obstructing UI panel (e.g. the feeding tray)
    /// to a nearby clear spot right beside it so she stays visible and ready to interact.
    func stepAside(from obstacle: CGRect, on desktop: CGRect) {
        guard !systemResting, !activity.isSleeping, !peeking, gameState == nil else { return }
        let avoid = StepAside.avoidance(for: obstacle)
        guard characterFrame.intersects(avoid) || panel.frame.insetBy(dx: 24, dy: 24).intersects(avoid) else { return }
        let destination = StepAside.destination(beside: obstacle, petSize: panel.frame.size, desktop: desktop)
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
}
