import AppKit
import SpriteKit

// Frame-rate decisions for the display link and renderer.
extension Pet {
    private func frameRateState(screenMaximum: Int) -> PetFrameRateState {
        let now = ProcessInfo.processInfo.systemUptime
        return PetFrameRateState(
            screenMaximum: screenMaximum,
            criticalThermal: criticalThermalState,
            activity: activity,
            blinking: blinkTravel != nil,
            dragging: motion.active,
            windowRecentlyMoving: isWindowRecentlyMoving,
            systemResting: systemResting,
            squashing: SquashStretch.isBoosting(elapsed: now - squashStarted),
            reacting: activeReaction != nil,
            perchedPose: perchState.perchedPose,
            peeking: peeking,
            peekTucked: peekTuckedIdle,
            windowTravel: perchState.windowTravel != nil,
            inMiniGame: gameState != nil,
            hasParticles: (view.scene?.children.count ?? 0) > 1,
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

    func preferredMotionFPS(screenMaximum: Int) -> Int {
        PetFrameRatePolicy.motion(frameRateState(screenMaximum: screenMaximum))
    }

    /// Separate GPU render FPS from CADisplayLink window-motion FPS (see `PetFrameRatePolicy.render`).
    func preferredRenderFPS(screenMaximum: Int) -> Int {
        PetFrameRatePolicy.render(frameRateState(screenMaximum: screenMaximum))
    }
}
