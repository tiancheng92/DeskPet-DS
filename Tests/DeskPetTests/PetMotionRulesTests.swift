import Foundation
import CoreGraphics
import Testing
@testable import DeskPetCore

@Suite("Pet Motion Rules")
struct PetMotionRulesTests {
    @Test func frameRatePolicyPrioritiesAndPowerModes() {
        let idle = PetFrameRateState(screenMaximum: 120, idleClipFPS: 24)
        #expect(PetFrameRatePolicy.motion(idle) == 24)
        #expect(PetFrameRatePolicy.render(idle) == 24)

        // Unknown display maximum falls back to 60; critical thermal state caps at 30.
        var unknown = idle
        unknown.screenMaximum = 0
        unknown.activity = .walk
        #expect(PetFrameRatePolicy.motion(unknown) == 60)
        var hot = idle
        hot.criticalThermal = true
        hot.dragging = true
        #expect(PetFrameRatePolicy.motion(hot) == 30)

        // Dragging, walking and window tracking get the full ProMotion rate; blinking stays at 60.
        var dragging = idle
        dragging.dragging = true
        #expect(PetFrameRatePolicy.motion(dragging) == 120)
        #expect(PetFrameRatePolicy.render(dragging) == 60)
        var blinking = dragging
        blinking.blinking = true
        #expect(PetFrameRatePolicy.motion(blinking) == 60)

        // Sleep is cheap, and even cheaper when the system is resting.
        var sleeping = idle
        sleeping.activity = .sleep
        #expect(PetFrameRatePolicy.motion(sleeping) == 12)
        #expect(PetFrameRatePolicy.render(sleeping) == 12)
        sleeping.systemResting = true
        #expect(PetFrameRatePolicy.motion(sleeping) == 4)
        #expect(PetFrameRatePolicy.render(sleeping) == 4)
        var restingAwake = idle
        restingAwake.systemResting = true
        #expect(PetFrameRatePolicy.motion(restingAwake) == 60)
        #expect(PetFrameRatePolicy.render(restingAwake) == PetFrameRatePolicy.idleFPS)

        // Expressive states render at 60 unless eco mode forces 30 for rendering.
        for expressive in [\PetFrameRateState.reacting, \.perchedPose, \.peeking, \.squashing, \.windowTravel, \.inMiniGame] {
            var state = idle
            state[keyPath: expressive] = true
            #expect(PetFrameRatePolicy.motion(state) == 60)
            #expect(PetFrameRatePolicy.render(state) == 60)
            state.performanceMode = .eco30
            #expect(PetFrameRatePolicy.motion(state) == 60)
            #expect(PetFrameRatePolicy.render(state) == 30)
        }
        var particles = idle
        particles.hasParticles = true
        #expect(PetFrameRatePolicy.motion(particles) == 24)
        #expect(PetFrameRatePolicy.render(particles) == 60)

        // Smart power only throttles after 25s without input or in Low Power Mode.
        var smart = idle
        smart.idleClipFPS = 60
        smart.performanceMode = .smartPower
        smart.idleSeconds = 10
        #expect(PetFrameRatePolicy.motion(smart) == 60)
        smart.idleSeconds = 26
        #expect(PetFrameRatePolicy.motion(smart) == 30)
        #expect(PetFrameRatePolicy.render(smart) == 30)
        smart.idleSeconds = 0
        smart.lowPower = true
        #expect(PetFrameRatePolicy.render(smart) == 30)
    }

    @Test func tuckedCornerPeekDropsToSlowPoll() {
        var peek = PetFrameRateState(screenMaximum: 120, idleClipFPS: 60)
        peek.peeking = true
        #expect(PetFrameRatePolicy.motion(peek) == 60)
        #expect(PetFrameRatePolicy.render(peek) == 60)

        // Fully tucked, not hovered, not waving: 15 Hz motion / 30 Hz render.
        var tucked = peek
        tucked.peekTucked = true
        #expect(PetFrameRatePolicy.motion(tucked) == PetFrameRatePolicy.peekTuckedMotionFPS)
        #expect(PetFrameRatePolicy.render(tucked) == PetFrameRatePolicy.peekTuckedRenderFPS)
        #expect(PetFrameRatePolicy.motion(tucked) == 15 && PetFrameRatePolicy.render(tucked) == 30)
        var ecoTucked = tucked
        ecoTucked.performanceMode = .eco30
        #expect(PetFrameRatePolicy.motion(ecoTucked) == 15 && PetFrameRatePolicy.render(ecoTucked) == 30)
        var hot = tucked
        hot.criticalThermal = true
        hot.screenMaximum = 10
        #expect(PetFrameRatePolicy.motion(hot) == 10 && PetFrameRatePolicy.render(hot) == 10)

        // The tuck flag alone (not peeking) never throttles.
        var stray = PetFrameRateState(screenMaximum: 120, idleClipFPS: 60)
        stray.peekTucked = true
        stray.reacting = true
        #expect(PetFrameRatePolicy.motion(stray) == 60 && PetFrameRatePolicy.render(stray) == 60)

        // Anything animating while tucked restores the full rate.
        for active in [\PetFrameRateState.squashing, \.reacting, \.dragging, \.blinking] {
            var state = tucked
            state[keyPath: active] = true
            #expect(PetFrameRatePolicy.motion(state) >= 60)
            #expect(PetFrameRatePolicy.render(state) == 60)
        }
        var sparkles = tucked
        sparkles.hasParticles = true
        #expect(PetFrameRatePolicy.motion(sparkles) == 15)
        #expect(PetFrameRatePolicy.render(sparkles) == 60)

        // Sleeping in the corner keeps the cheaper sleep rate.
        var asleep = tucked
        asleep.activity = .sleep
        #expect(PetFrameRatePolicy.motion(asleep) == 12 && PetFrameRatePolicy.render(asleep) == 12)
    }

    @Test func cornerWaveCountsAsActiveSlightlyEarly() {
        #expect(CornerPeek.isWaving(beat: 0))
        #expect(CornerPeek.isWaving(beat: CornerPeek.waveDuration - 0.01))
        #expect(!CornerPeek.isWaving(beat: CornerPeek.waveDuration))
        #expect(!CornerPeek.isWaving(beat: 2.0))
        // A 15 Hz poll (66 ms) must already be back at full rate when the next wave starts.
        #expect(CornerPeek.isWaving(beat: CornerPeek.wavePeriod - 0.08))
        #expect(!CornerPeek.isWaving(beat: CornerPeek.wavePeriod - 0.08, lead: 0.05))
        for beat in stride(from: 0.0, to: CornerPeek.wavePeriod, by: 0.01) where CornerPeek.mittenPoseIndex(beat: beat) != nil {
            #expect(CornerPeek.isWaving(beat: beat))
        }
    }

    @Test func squashStretchCurveAndLandingReactions() {
        #expect(SquashStretch.scale(elapsed: -0.01, depth: 0.45) == 1)
        #expect(SquashStretch.scale(elapsed: 0, depth: 0.45) == 1)
        #expect(SquashStretch.scale(elapsed: SquashStretch.duration, depth: 0.45) == 1)
        // Deepest compression at 45% of the squash, then a back-out overshoot above 1.
        let deepest = SquashStretch.scale(elapsed: 0.45 * SquashStretch.duration - 1e-9, depth: 0.45)
        #expect(abs(deepest - 0.55) < 1e-6)
        let samples = stride(from: 0.0, to: SquashStretch.duration, by: 0.002).map { SquashStretch.scale(elapsed: $0, depth: 0.45) }
        #expect(samples.min()! >= 0.55 - 1e-6)
        #expect(samples.max()! > 1)
        #expect(SquashStretch.scale(elapsed: 0.05, depth: 0.45, reduceMotion: true) == 1)
        #expect(SquashStretch.isBoosting(elapsed: 0.24))
        #expect(!SquashStretch.isBoosting(elapsed: 0.25))

        #expect(SquashStretch.landingDepth(speed: 900) == 0.45 * 0.5)
        #expect(SquashStretch.landingDepth(speed: 5000) == 0.45)

        #expect(SquashStretch.landingReaction(impact: 1500, landingSpeed: 0, current: nil) == .impact)
        #expect(SquashStretch.landingReaction(impact: 1500, landingSpeed: 0, current: .impact) == nil)
        #expect(SquashStretch.landingReaction(impact: 0, landingSpeed: 800, current: nil) == .gravitySquash)
        #expect(SquashStretch.landingReaction(impact: 0, landingSpeed: 800, current: .lift) == nil)
        #expect(SquashStretch.landingReaction(impact: 0, landingSpeed: 600, current: nil) == nil)
        #expect(SquashStretch.landingReaction(impact: 0, landingSpeed: 1200, current: nil) == nil)
    }

    @Test func grabScoreAndRapidPokes() {
        #expect(!ThrowCatch.isScored(flying: false, speed: 2000))
        #expect(!ThrowCatch.isScored(flying: true, speed: 399))
        #expect(ThrowCatch.isScored(flying: true, speed: 400))
        #expect(ThrowCatch.points(speed: 400, interactionWidth: 462) == 4)
        #expect(ThrowCatch.points(speed: 400, interactionWidth: 231) == 8)
        #expect(ThrowCatch.points(speed: 1, interactionWidth: 462) == 1)

        var pokes = RapidPokeCounter()
        #expect(pokes.register(at: 0) == .normal)
        #expect(pokes.register(at: 1) == .normal)
        #expect(pokes.register(at: 2) == .normal)
        #expect(pokes.register(at: 3) == .annoyed)
        #expect(pokes.register(at: 3.5) == .fedUp)
        #expect(pokes.clicks.isEmpty)
        // Clicks older than the 4s window are forgotten.
        _ = pokes.register(at: 10)
        _ = pokes.register(at: 11)
        _ = pokes.register(at: 12)
        #expect(pokes.register(at: 15.5) == .normal)
        #expect(pokes.clicks == [12, 15.5])
    }

    @Test func edgeSnapStepAsideAndShortWalk() {
        let area = CGRect(x: 0, y: 25, width: 1000, height: 700)
        let size = CGSize(width: 100, height: 80)
        #expect(EdgeSnap.target(for: CGPoint(x: 400, y: 300), size: size, area: area) == nil)
        #expect(EdgeSnap.target(for: CGPoint(x: 10, y: 35), size: size, area: area) == CGPoint(x: 0, y: 25))
        #expect(EdgeSnap.target(for: CGPoint(x: 890, y: 300), size: size, area: area) == CGPoint(x: 900, y: 300))
        #expect(EdgeSnap.target(for: CGPoint(x: 885, y: 300), size: size, area: area) == nil)

        // A tray in the bottom-right corner: the spot above it is the first one fully clear.
        let desktop = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pet = CGSize(width: 200, height: 160)
        let tray = CGRect(x: 1100, y: 20, width: 320, height: 120)
        let above = StepAside.destination(beside: tray, petSize: pet, desktop: desktop)
        #expect(above == CGPoint(x: 1220, y: 148))
        let avoid = StepAside.avoidance(for: tray)
        #expect(!CGRect(origin: above, size: pet).insetBy(dx: 24, dy: 24).intersects(avoid))
        // No room above: every candidate overlaps, so the least overlapping one (left of the tray) wins.
        let short = CGRect(x: 0, y: 0, width: 1440, height: 200)
        #expect(StepAside.destination(beside: tray, petSize: pet, desktop: short) == CGPoint(x: 918, y: 20))
        let cramped = CGRect(x: 1100, y: 0, width: 340, height: 200)
        let fallback = StepAside.destination(beside: tray, petSize: pet, desktop: cramped)
        #expect(cramped.contains(CGRect(origin: fallback, size: pet)))

        #expect(ShortWalk.strideRange(for: .floatStep) == 40...120)
        #expect(ShortWalk.strideRange(for: .happyTrot) == 80...260)
        #expect(ShortWalk.strideRange(for: .crab) == 60...240)
        let walkArea = CGRect(x: 0, y: 0, width: 1000, height: 600)
        let free = ShortWalk.plan(from: CGPoint(x: 400, y: 50), facingRight: true, distance: 100, area: walkArea, petWidth: 200)
        #expect(free.facingRight && free.target == CGPoint(x: 500, y: 50))
        let wall = ShortWalk.plan(from: CGPoint(x: 750, y: 50), facingRight: true, distance: 100, area: walkArea, petWidth: 200)
        #expect(!wall.facingRight && wall.target == CGPoint(x: 650, y: 50))
        // Boxed in on both sides: walk only as far as the room allows.
        let boxed = ShortWalk.plan(from: CGPoint(x: 30, y: 0), facingRight: false, distance: 100, area: CGRect(x: 0, y: 0, width: 260, height: 100), petWidth: 200)
        #expect(boxed.facingRight && boxed.target.x == 60)
    }

    @Test func perchRimSideSelectionAndSeat() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let size = CGSize(width: 200, height: 160)
        let window = CGRect(x: 400, y: 200, width: 600, height: 400)
        let rim = PerchRim(frame: window, screen: screen, petSize: size, foot: 20)
        #expect(rim.inset == 36)
        #expect(rim.edgeBaseY == 120)
        #expect(rim.leftEdgeX == 280 && rim.rightEdgeX == 920)
        #expect(rim.leftSeatX == 336 && rim.rightSeatX == 864)

        // Already above the rim: straight-line distance to each seat decides.
        #expect(rim.facesRight(from: CGPoint(x: 350, y: 650), caughtEdge: nil, sticky: nil))
        #expect(!rim.facesRight(from: CGPoint(x: 900, y: 650), caughtEdge: nil, sticky: nil))
        // Below the rim: climb distance along the nearer side decides.
        #expect(rim.facesRight(from: CGPoint(x: 100, y: 0), caughtEdge: nil, sticky: nil))
        #expect(!rim.facesRight(from: CGPoint(x: 1300, y: 0), caughtEdge: nil, sticky: nil))
        // The same window keeps its side while it fits, and caught edges always win.
        #expect(!rim.facesRight(from: CGPoint(x: 100, y: 0), caughtEdge: nil, sticky: false))
        #expect(rim.facesRight(from: CGPoint(x: 1300, y: 0), caughtEdge: .left, sticky: false))
        #expect(!rim.facesRight(from: CGPoint(x: 100, y: 0), caughtEdge: .right, sticky: true))

        // A window flush with the left screen edge only leaves room on the right.
        let flush = PerchRim(frame: CGRect(x: 0, y: 200, width: 600, height: 400), screen: screen, petSize: size, foot: 20)
        #expect(!flush.facesRight(from: CGPoint(x: 0, y: 0), caughtEdge: nil, sticky: true))

        #expect(rim.seat(facesRight: true, caughtEdge: nil, topFraction: 0.5) == CGPoint(x: 336, y: 580))
        #expect(rim.seat(facesRight: false, caughtEdge: nil, topFraction: 0.5) == CGPoint(x: 864, y: 580))
        #expect(rim.seat(facesRight: false, caughtEdge: .top, topFraction: 0.5) == CGPoint(x: 600, y: 580))
        #expect(rim.edgeX(facesRight: true) == rim.leftEdgeX)

        // The seat never leaves the screen even for a window touching the top.
        let tall = PerchRim(frame: CGRect(x: 400, y: 200, width: 600, height: 700), screen: screen, petSize: size, foot: 20)
        #expect(tall.seat(facesRight: true, caughtEdge: nil, topFraction: 0).y == screen.maxY - size.height)
    }

    @Test func perchedBreathingAndCornerPeek() {
        let poses = stride(from: 0.0, to: 7.0, by: 1.0 / 120).map(PerchedBreathing.pose(elapsed:))
        #expect(abs(poses.max()! - 53) < 0.01)
        #expect(abs(poses.min()! - 36) < 0.01)
        #expect(PerchedBreathing.pose(elapsed: 0) == 48)
        #expect(abs(PerchedBreathing.pose(elapsed: 84 / Clip.fps) - 48) < 1e-9)

        #expect(CornerPeek.runDuration(distance: 0, petWidth: 200) == 0)
        #expect(CornerPeek.runDuration(distance: 500, petWidth: 100) == 0.5)
        #expect(CornerPeek.runDuration(distance: 5000, petWidth: 100) == 1.2)
        #expect(CornerPeek.runDuration(distance: 1000, petWidth: 400) == 0.5)

        // Spring converges to the goal without overshooting and snaps once close enough.
        var state = (hidden: 0.0, velocity: 0.0)
        var previous = state.hidden
        for _ in 0..<240 {
            state = CornerPeek.spring(hidden: state.hidden, velocity: state.velocity, goal: 1, dt: 1.0 / 60)
            #expect(state.hidden >= previous - 1e-12 && state.hidden <= 1)
            previous = state.hidden
        }
        #expect(state.hidden == 1 && state.velocity == 0)
        let still = CornerPeek.spring(hidden: 0.3, velocity: 0, goal: 0.3, dt: 0)
        #expect(still.hidden == 0.3 && still.velocity == 0)
        // Frame-rate independent: one 1/30s step equals two 1/60s steps.
        let coarse = CornerPeek.spring(hidden: 0, velocity: 0, goal: 1, dt: 1.0 / 30)
        let half = CornerPeek.spring(hidden: 0, velocity: 0, goal: 1, dt: 1.0 / 60)
        let fine = CornerPeek.spring(hidden: half.hidden, velocity: half.velocity, goal: 1, dt: 1.0 / 60)
        #expect(abs(coarse.hidden - fine.hidden) < 1e-9 && abs(coarse.velocity - fine.velocity) < 1e-9)

        #expect(CornerPeek.waveBeat(sinceSettled: -3) == 0)
        #expect(abs(CornerPeek.waveBeat(sinceSettled: 3.0) - 0.2) < 1e-9)
        #expect(CornerPeek.mittenPoseIndex(beat: 0) == 6)
        #expect(CornerPeek.mittenPoseIndex(beat: 1.1) == nil)
        let indices = stride(from: 0.0, to: 1.1, by: 0.005).compactMap(CornerPeek.mittenPoseIndex(beat:))
        #expect(indices.allSatisfy { (0..<CornerPeek.poseCount).contains($0) })
        #expect(indices.contains { $0 > 6 } && indices.contains { $0 < 6 })
    }

    @Test func transitionSettleAlignsThenEasesOut() {
        let idle = FrameStance(centerX: 191.4, feetY: 40)
        let running = FrameStance(centerX: 198.0, feetY: 40)   // walk loop leans ~6.6 canvas px forward
        let scale: CGFloat = 0.72                                // 277 pt panel / 384 canvas
        let settle = TransitionSettle.make(from: running, outgoingXScale: 1, to: idle, incomingXScale: 1, canvasToPanel: scale, now: 10)
        #expect(settle != nil)
        #expect(abs(settle!.offset.dx - 6.6 * scale) < 1e-6 && settle!.offset.dy == 0)
        // Starts fully aligned, eases out monotonically, and is gone after `duration`.
        #expect(settle!.offset(at: 10) == settle!.offset)
        var previous = settle!.offset.dx
        for step in 1..<28 {
            let remaining = settle!.offset(at: 10 + Double(step) / 100)!.dx
            #expect(remaining < previous && remaining > 0)
            previous = remaining
        }
        #expect(settle!.offset(at: 10 + TransitionSettle.duration + 1e-6) == nil)

        // Mirrored playback flips canvas x around the centre: a mirrored lean forward becomes a lean to the left.
        let mirrored = TransitionSettle.make(from: running, outgoingXScale: -1, to: idle, incomingXScale: -1, canvasToPanel: scale, now: 0)!
        #expect(abs(mirrored.offset.dx + 6.6 * scale) < 1e-6)
        // Aligned poses (tails that already land on idle) start no settle.
        #expect(TransitionSettle.make(from: idle, outgoingXScale: 1, to: FrameStance(centerX: 191.6, feetY: 40.3),
                                      incomingXScale: 1, canvasToPanel: scale, now: 0) == nil)
        // Big gaps are real pose changes (lying down, props): left alone. Feet only follow small vertical gaps.
        #expect(TransitionSettle.make(from: FrameStance(centerX: 220, feetY: 40), outgoingXScale: 1, to: idle,
                                      incomingXScale: 1, canvasToPanel: scale, now: 0) == nil)
        let hop = TransitionSettle.make(from: FrameStance(centerX: 195, feetY: 52), outgoingXScale: 1, to: idle,
                                        incomingXScale: 1, canvasToPanel: scale, now: 0)!
        #expect(hop.offset.dy == 0 && hop.offset.dx > 0)
        let step = TransitionSettle.make(from: FrameStance(centerX: 191.4, feetY: 43), outgoingXScale: 1, to: idle,
                                         incomingXScale: 1, canvasToPanel: scale, now: 0)!
        #expect(abs(step.offset.dy - 3 * scale) < 1e-6)
    }
}
