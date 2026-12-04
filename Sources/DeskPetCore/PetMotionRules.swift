import Foundation
import CoreGraphics

// Pure, deterministic motion and scheduling rules used by `Pet`.
// Everything here is free of AppKit/SpriteKit state so it can be unit tested directly.

// MARK: - Frame rate

/// Snapshot of the pet state that drives display-link and render frame rate decisions.
struct PetFrameRateState: Sendable {
    var screenMaximum: Int
    var criticalThermal = false
    var activity = Activity.idle
    var blinking = false
    var dragging = false
    var windowRecentlyMoving = false
    var systemResting = false
    var squashing = false
    var reacting = false
    var perchedPose = false
    var peeking = false
    /// Peeking and fully tucked behind the screen edge: not hovered, not waving, not emerging.
    var peekTucked = false
    var windowTravel = false
    var inMiniGame = false
    var hasParticles = false
    var performanceMode = PerformanceMode.smooth60
    var lowPower = false
    var idleSeconds: TimeInterval = 0
    var idleClipFPS = Clip.movieFPS
}

enum PetFrameRatePolicy {
    static let motionFPS = 60
    static let idleFPS = Clip.movieFPS
    static let smartPowerIdleSeconds: TimeInterval = 25
    /// Motion / render rates while tucked into the full-screen corner with only the static tuck pose showing.
    static let peekTuckedMotionFPS = 15
    static let peekTuckedRenderFPS = 30

    private static func cap(_ state: PetFrameRateState) -> Int {
        let base = state.screenMaximum > 0 ? state.screenMaximum : motionFPS
        return state.criticalThermal ? min(30, base) : base
    }

    private static func smartPowerThrottled(_ state: PetFrameRateState) -> Bool {
        state.performanceMode == .smartPower && (state.lowPower || state.idleSeconds > smartPowerIdleSeconds)
    }

    /// Hidden in the corner and nothing is moving: hover/wave detection only needs a slow poll.
    private static func peekResting(_ state: PetFrameRateState) -> Bool {
        state.peeking && state.peekTucked && !state.squashing && !state.reacting && !state.dragging && !state.blinking
    }

    /// CADisplayLink rate for moving the window.
    static func motion(_ state: PetFrameRateState) -> Int {
        let cap = cap(state)
        if state.blinking { return min(motionFPS, cap) }
        if state.dragging || state.activity == .walk || state.windowRecentlyMoving { return min(120, cap) }
        if state.systemResting { return state.activity == .sleep ? 4 : min(motionFPS, cap) }
        if state.activity == .sleep { return 12 }
        if peekResting(state) { return min(peekTuckedMotionFPS, cap) }
        let expressive = state.activity != .idle || state.reacting || state.perchedPose
        if state.peeking || state.squashing || state.windowTravel || state.inMiniGame || expressive {
            return min(motionFPS, cap)
        }
        if state.performanceMode == .eco30 || smartPowerThrottled(state) { return min(30, cap) }
        return min(state.idleClipFPS, cap)
    }

    /// GPU render rate, kept separate from window motion. Defaults to native 60fps (`smooth60`),
    /// with optional smart-power / eco 30fps (exact 1/2 of 60Hz, zero judder).
    static func render(_ state: PetFrameRateState) -> Int {
        let cap = cap(state)
        if state.systemResting { return state.activity == .sleep ? 4 : min(idleFPS, cap) }
        if state.activity == .sleep { return 12 }
        if peekResting(state) && !state.hasParticles { return min(peekTuckedRenderFPS, cap) }
        if state.performanceMode == .eco30 { return min(30, cap) }
        let expressive = state.activity != .idle || state.reacting || state.perchedPose || state.dragging || state.blinking
        if state.peeking || state.squashing || state.hasParticles || state.windowTravel || state.inMiniGame || expressive {
            return min(motionFPS, cap)
        }
        if smartPowerThrottled(state) { return min(30, cap) }
        return min(state.idleClipFPS, cap)
    }
}

// MARK: - Squash & stretch

enum SquashStretch {
    static let duration = 0.22
    /// Frame rate stays boosted slightly longer than the visible squash.
    static let boostWindow = 0.25
    static let clickDepth = 0.45
    /// Gentle squash the moment the pet is pressed, so a click feels answered before the reaction clip starts.
    static let pressDepth = 0.16
    static let landingThreshold: CGFloat = 300

    /// Vertical scale `elapsed` seconds after a squash started: ease-in compress then back-out overshoot.
    static func scale(elapsed: Double, depth: Double, reduceMotion: Bool = false) -> Double {
        let u = elapsed / duration
        guard u >= 0 && u < 1 && !reduceMotion else { return 1 }
        if u < 0.45 { return 1 - depth * pow(u / 0.45, 2) }
        let p = (u - 0.45) / 0.55 - 1
        return 1 + depth * (2.70158 * p * p * p + 1.70158 * p * p)
    }

    static func isBoosting(elapsed: Double) -> Bool { elapsed >= 0 && elapsed < boostWindow }

    /// Squash depth for a landing; only meaningful when `speed > landingThreshold`.
    static func landingDepth(speed: CGFloat) -> Double {
        clickDepth * min(1, Double(speed - landingThreshold) / 1200)
    }

    /// Reaction for a throw that just hit a wall/floor, or `nil` to keep playing the current animation.
    static func landingReaction(impact: CGFloat, landingSpeed: CGFloat, current: Activity?) -> Activity? {
        if impact >= 1200 && current != .impact { return .impact }
        if landingSpeed >= 650 && landingSpeed < 1200 && current == nil { return .gravitySquash }
        return nil
    }
}

// MARK: - Grab & poke

enum ThrowCatch {
    static let minimumSpeed: CGFloat = 400

    static func isScored(flying: Bool, speed: CGFloat) -> Bool { flying && speed >= minimumSpeed }

    /// Points shown when catching the pet mid-flight; scaled so bigger pets do not score less.
    static func points(speed: CGFloat, interactionWidth: CGFloat) -> Int {
        max(1, Int((speed / 100 * 462 / interactionWidth).rounded()))
    }
}

/// Counts clicks inside a sliding window to escalate from normal reactions to annoyed ones.
struct RapidPokeCounter: Sendable {
    enum Outcome: Equatable, Sendable {
        case normal
        case annoyed
        /// Annoyed and also past the limit: the counter resets and the host should complain.
        case fedUp
    }

    static let window: TimeInterval = 4
    private(set) var clicks: [TimeInterval] = []

    mutating func register(at now: TimeInterval) -> Outcome {
        clicks.removeAll { now - $0 > Self.window }
        clicks.append(now)
        guard clicks.count >= 4 else { return .normal }
        guard clicks.count >= 5 else { return .annoyed }
        clicks.removeAll()
        return .fedUp
    }
}

// MARK: - Placement

enum EdgeSnap {
    static let distance: CGFloat = 14

    /// Soft magnetic snap to the left/right/bottom of `area`. Returns `nil` when nothing changes.
    static func target(for origin: CGPoint, size: CGSize, area: CGRect) -> CGPoint? {
        var snapped = origin
        if abs(snapped.x - area.minX) <= distance { snapped.x = area.minX }
        else if abs((area.maxX - size.width) - snapped.x) <= distance { snapped.x = area.maxX - size.width }
        if abs(snapped.y - area.minY) <= distance { snapped.y = area.minY }
        return snapped == origin ? nil : bounded(snapped, size: size, area: area)
    }
}

enum StepAside {
    /// The obstacle plus the clearance the pet keeps around it.
    static func avoidance(for obstacle: CGRect) -> CGRect { obstacle.insetBy(dx: -12, dy: -12) }

    /// Nearby spot beside `obstacle`: the first candidate clear of it, else the one with the least overlap.
    static func destination(beside obstacle: CGRect, petSize size: CGSize, desktop: CGRect) -> CGPoint {
        let avoid = avoidance(for: obstacle)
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
            if inter.isNull || inter.width <= 0 || inter.height <= 0 { return candidate }
            let overlap = inter.width * inter.height
            if overlap < bestOverlap {
                bestOverlap = overlap
                destination = candidate
            }
        }
        return destination
    }
}

enum ShortWalk {
    /// Unscaled stride range (in points for a 462pt-wide pet) for each short-walk animation.
    static func strideRange(for action: Activity) -> ClosedRange<CGFloat> {
        action == .floatStep ? 40...120 : (action == .happyTrot ? 80...260 : 60...240)
    }

    /// Turns around when there is not enough room ahead, then walks at most `distance` within `area`.
    static func plan(from origin: CGPoint, facingRight: Bool, distance: CGFloat, area: CGRect, petWidth: CGFloat)
        -> (target: CGPoint, facingRight: Bool) {
        let left = origin.x - area.minX, right = area.maxX - petWidth - origin.x
        var facesRight = facingRight
        if facesRight && right < distance { facesRight = false }
        else if !facesRight && left < distance { facesRight = true }
        var target = origin
        target.x += facesRight ? min(distance, max(0, right)) : -min(distance, max(0, left))
        return (target, facesRight)
    }
}

/// Geometry for sitting on the top rim of a window and climbing up its side.
struct PerchRim: Equatable, Sendable {
    let frame: CGRect
    let screen: CGRect
    let size: CGSize
    let foot: CGFloat
    let topY: CGFloat
    let edgeBaseY: CGFloat
    let leftRoom: CGFloat
    let rightRoom: CGFloat
    let leftEdgeX: CGFloat
    let rightEdgeX: CGFloat
    let leftSeatX: CGFloat
    let rightSeatX: CGFloat
    let inset: CGFloat

    /// Horizontal room needed beside the window to climb up that side.
    var neededRoom: CGFloat { size.width * 0.60 }

    init(frame: CGRect, screen: CGRect, petSize size: CGSize, foot: CGFloat? = nil) {
        self.frame = frame
        self.screen = screen
        self.size = size
        let foot = foot ?? Clip.footMargin * size.height / Clip.canvas.height
        self.foot = foot
        func clampX(_ x: CGFloat) -> CGFloat { bounded(CGPoint(x: x, y: 0), size: size, area: screen).x }
        topY = bounded(CGPoint(x: screen.minX, y: frame.maxY - foot), size: size, area: screen).y
        edgeBaseY = max(screen.minY, frame.minY - size.height / 2)
        leftRoom = frame.minX - screen.minX
        rightRoom = screen.maxX - frame.maxX
        leftEdgeX = clampX(frame.minX - size.width * 0.10 - size.width / 2)
        rightEdgeX = clampX(frame.maxX + size.width * 0.10 - size.width / 2)
        inset = min(36, frame.width * 0.18)
        leftSeatX = clampX(frame.minX + inset - size.width / 2)
        rightSeatX = clampX(frame.maxX - inset - size.width / 2)
    }

    /// Which way the pet faces while perched. Facing right means it climbs the window's left side.
    /// - Parameter sticky: the side already chosen for this window, kept while it still fits so dragging never ping-pongs.
    func facesRight(from current: CGPoint, caughtEdge: WindowEdge?, sticky: Bool?) -> Bool {
        if caughtEdge == .left || caughtEdge == .right { return caughtEdge == .left }
        if let sticky, (sticky ? leftRoom : rightRoom) >= neededRoom { return sticky }
        if min(leftRoom, rightRoom) >= neededRoom {
            // Pick the strictly shortest path from the pet's current position.
            let leftCost: CGFloat, rightCost: CGFloat
            if current.y >= topY - 24 {
                leftCost = hypot(leftSeatX - current.x, topY - current.y)
                rightCost = hypot(rightSeatX - current.x, topY - current.y)
            } else {
                leftCost = abs(leftEdgeX - current.x) + abs(leftSeatX - leftEdgeX)
                rightCost = abs(rightEdgeX - current.x) + abs(rightSeatX - rightEdgeX)
            }
            return leftCost <= rightCost
        }
        return leftRoom > rightRoom
    }

    func edgeX(facesRight: Bool) -> CGFloat { facesRight ? leftEdgeX : rightEdgeX }

    /// Panel origin while seated. A pet caught on the top edge stays where it landed (`topFraction` across the rim).
    func seat(facesRight: Bool, caughtEdge: WindowEdge?, topFraction: CGFloat) -> CGPoint {
        let side: CGFloat = facesRight ? -1 : 1
        let rim = facesRight ? frame.minX : frame.maxX
        let seatX = caughtEdge == .top ? frame.minX + frame.width * topFraction : rim - side * inset
        return bounded(CGPoint(x: seatX - size.width / 2, y: frame.maxY - foot), size: size, area: screen)
    }
}

// MARK: - Idle poses

enum PerchedBreathing {
    /// Walk-clip pose while sitting on a window: slow breathing with a periodic deeper nod.
    static func pose(elapsed: Double) -> Double {
        let beat = (elapsed * Clip.fps).truncatingRemainder(dividingBy: 84)
        return beat < 64 ? 48 + 5 * sin(beat * 2 * .pi / 64) : 48 - 12 * sin((beat - 64) * .pi / 20)
    }
}

/// Peeking from the bottom-right corner while a full-screen app is in front.
enum CornerPeek {
    static let damping = 6.0
    static let waveDuration = 1.1
    static let wavePeriod = 2.8
    static let poseCount = 13

    /// Seconds to run into the corner, capped so far-away corners still arrive quickly.
    static func runDuration(distance: CGFloat, petWidth: CGFloat) -> Double {
        min(1.2, distance / max(1000, petWidth * 5))
    }

    /// Critically damped spring for how far the pet is tucked behind the screen edge (0 = shown, 1 = hidden).
    static func spring(hidden: Double, velocity: Double, goal: Double, dt: Double) -> (hidden: Double, velocity: Double) {
        let delta = hidden - goal, slope = velocity + damping * delta
        let decay = exp(-damping * dt)
        let nextHidden = goal + (delta + slope * dt) * decay
        let nextVelocity = (velocity - damping * slope * dt) * decay
        if abs(nextHidden - goal) < 0.001 && abs(nextVelocity) < 0.012 { return (goal, 0) }
        return (nextHidden, nextVelocity)
    }

    /// Beat inside the repeating mitten-wave cycle that starts once the pet settled into the corner.
    static func waveBeat(sinceSettled elapsed: Double) -> Double {
        max(0, elapsed).truncatingRemainder(dividingBy: wavePeriod)
    }

    /// Whether the mitten wave is playing at `beat`, or starts within `lead` seconds (so a slow
    /// display link is back at full rate before the first wave pose).
    static func isWaving(beat: Double, lead: Double = 0.1) -> Bool {
        beat < waveDuration || beat >= wavePeriod - lead
    }

    /// Index into the 13 mitten warp poses for a wave beat, or `nil` outside the waving part of the cycle.
    static func mittenPoseIndex(beat: Double) -> Int? {
        guard beat < waveDuration else { return nil }
        let wave = sin(beat * 4 * .pi / waveDuration) * sin(beat * .pi / waveDuration)
        return poseCount / 2 + Int((Double(poseCount / 2) * wave).rounded())
    }
}

// MARK: - Clip transitions

/// Where the character stands in a frame, in canvas coordinates (bottom-left origin, `Clip.canvas` space).
struct FrameStance: Equatable, Sendable {
    /// Horizontal centre of mass of the opaque silhouette.
    var centerX: CGFloat
    /// Lowest opaque row (the feet).
    var feetY: CGFloat
}

/// Hides the positional "jump" when playback switches between clips whose poses are not aligned (a walk that stops
/// mid-stride, an interrupted action, an action starting from an arbitrary idle frame): the incoming clip is first
/// shifted so the character stays exactly where she was, then eased back to its own placement.
struct TransitionSettle: Equatable, Sendable {
    static let duration: TimeInterval = 0.28
    /// Larger horizontal gaps are a real change of pose/placement (lying down, props); leave those alone.
    static let maxCanvasDX: CGFloat = 14
    /// Feet are only re-aligned for small vertical gaps so jumps / lying poses are not dragged up or down.
    static let maxCanvasDY: CGFloat = 5
    /// Gaps below this (in panel points) are invisible; no settle is started.
    static let minimumPoints: CGFloat = 0.6

    /// Offset (panel points) applied to the incoming clip at the start of the settle.
    let offset: CGVector
    let started: TimeInterval

    /// Canvas → panel scale and the horizontal mirroring of each side (`xScale` sign).
    static func make(from outgoing: FrameStance, outgoingXScale: CGFloat,
                     to incoming: FrameStance, incomingXScale: CGFloat,
                     canvasToPanel scale: CGFloat, now: TimeInterval) -> TransitionSettle? {
        let half = Clip.canvas.width / 2
        // Mirroring flips a canvas x around the canvas centre.
        let outX = half + (outgoing.centerX - half) * (outgoingXScale < 0 ? -1 : 1)
        let inX = half + (incoming.centerX - half) * (incomingXScale < 0 ? -1 : 1)
        let canvasDX = outX - inX
        let canvasDY = outgoing.feetY - incoming.feetY
        guard abs(canvasDX) <= maxCanvasDX else { return nil }
        let dx = canvasDX * scale
        let dy = abs(canvasDY) <= maxCanvasDY ? canvasDY * scale : 0
        guard hypot(dx, dy) >= minimumPoints else { return nil }
        return TransitionSettle(offset: CGVector(dx: dx, dy: dy), started: now)
    }

    /// Remaining offset at `now` (ease-out cubic to zero), or `nil` once the settle is over.
    func offset(at now: TimeInterval) -> CGVector? {
        let u = (now - started) / Self.duration
        guard u < 1 else { return nil }
        let k = CGFloat(u <= 0 ? 1 : pow(1 - u, 3))
        return CGVector(dx: offset.dx * k, dy: offset.dy * k)
    }
}
