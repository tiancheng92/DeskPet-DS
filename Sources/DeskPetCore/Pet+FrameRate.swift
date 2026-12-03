import AppKit
import SpriteKit

// Frame-rate decisions for the display link and renderer.
extension Pet {
    /// Fresh snapshot of the pet state for `PetFrameRatePolicy`.
    func frameRateState(screenMaximum: Int, now: TimeInterval = ProcessInfo.processInfo.systemUptime) -> PetFrameRateState {
        PetFrameRateState(
            screenMaximum: screenMaximum,
            criticalThermal: criticalThermalState,
            activity: activity,
            blinking: blinkTravel != nil,
            dragging: motion.active,
            windowRecentlyMoving: now - perchState.lastWindowMovedAt < 0.35,
            systemResting: systemResting,
            squashing: SquashStretch.isBoosting(elapsed: now - squashStarted),
            reacting: activeReaction != nil,
            perchedPose: perchState.perchedPose,
            peeking: peeking,
            peekTucked: peekTuckedIdle,
            windowTravel: perchState.windowTravel != nil,
            inMiniGame: gameState != nil,
            hasParticles: sceneHasOverlay(now: now),
            performanceMode: performanceMode,
            lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled,
            idleSeconds: now - lastActiveAt,
            idleClipFPS: idleClip.clipFPS
        )
    }

    /// Fully tucked behind the full-screen corner with nothing animating (see `CornerVisit.tuckedIdle`).
    private var peekTuckedIdle: Bool {
        if case .peeking(let visit) = mode { return visit.tuckedIdle }
        return false
    }

    /// Always evaluates a fresh snapshot and keeps it for the render decision that follows in the same frame.
    func preferredMotionFPS(screenMaximum: Int) -> Int {
        let now = ProcessInfo.processInfo.systemUptime
        let state = frameRateState(screenMaximum: screenMaximum, now: now)
        frameRateCache = (now, screenMaximum, state)
        return PetFrameRatePolicy.motion(state)
    }

    /// Separate GPU render FPS from CADisplayLink window-motion FPS (see `PetFrameRatePolicy.render`).
    /// Reuses the snapshot `preferredMotionFPS` just built for this display-link frame instead of rebuilding it.
    func preferredRenderFPS(screenMaximum: Int) -> Int {
        let now = ProcessInfo.processInfo.systemUptime
        if let cached = frameRateCache {
            frameRateCache = nil
            if cached.screenMaximum == screenMaximum, now >= cached.at, now - cached.at < 0.004 {
                return PetFrameRatePolicy.render(cached.state)
            }
        }
        return PetFrameRatePolicy.render(frameRateState(screenMaximum: screenMaximum, now: now))
    }

    /// Both rates from a single snapshot.
    func preferredFrameRates(screenMaximum: Int) -> (motion: Int, render: Int) {
        let state = frameRateState(screenMaximum: screenMaximum)
        return (PetFrameRatePolicy.motion(state), PetFrameRatePolicy.render(state))
    }
}
