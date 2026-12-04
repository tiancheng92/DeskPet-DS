import AppKit

struct IdleRest: Sendable {
    let after: Activity
    /// Actual rest length: a whole number of idle loops at the clip's native frame rate, closest to the requested
    /// seconds. (Stretching playback to hit the requested length instead slowed 60 fps breathing to 40–55 fps and
    /// repeated every few frames on a 60 Hz display.)
    let duration: TimeInterval
    private let clipFrames: Int
    private let clipFPS: Int

    init(after: Activity, clipFrames: Int, clipFPS: Int = Clip.movieFPS, seconds: Int = Int.random(in: 30...60)) {
        self.after = after
        self.clipFrames = max(1, clipFrames)
        self.clipFPS = max(1, clipFPS)
        let loopSeconds = Double(self.clipFrames) / Double(self.clipFPS)
        let cycles = max(1, Int((Double(seconds) / loopSeconds).rounded()))
        duration = Double(cycles) * loopSeconds
    }

    func frame(at elapsed: TimeInterval) -> Int? {
        guard elapsed < duration else { return nil }
        return Int(max(0, elapsed) * Double(clipFPS)) % clipFrames
    }
}

// The original turn plays once. Poses 27..<37 have matching strides and a steady expression.
struct WalkPlayback: Sendable {
    // 24 poses/s ≈ 120 samples/s of the 60 fps walk clip: an even 2 samples per 60 Hz tick and 1 per 120 Hz tick.
    // (18 poses/s = 90 samples/s alternated 1- and 2-sample steps, which made the legs stutter.)
    static let posesPerSecond = Clip.fps * 2
    static func speed(for width: CGFloat) -> CGFloat { 9 * width / Clip.canvas.width * posesPerSecond }
    static let stridePoses = 27..<37
    static func runningPose(at phase: Double) -> Double {
        Double(stridePoses.lowerBound) + phase.truncatingRemainder(dividingBy: Double(stridePoses.count))
    }
    let movingFrames: Int

    init(distance: CGFloat, spriteWidth: CGFloat) {
        let pointsPerFrame = Self.speed(for: spriteWidth) / Self.posesPerSecond
        movingFrames = max(1, Int(ceil(distance / pointsPerFrame)))
    }

    func sample(at phase: Double) -> (frame: Int, progress: CGFloat) {
        let tick = Int(phase)
        if tick < 20 { return (tick, 0) }
        let step = tick - 20
        if step < movingFrames {
            let frame = tick < Self.stridePoses.lowerBound ? tick : Int(Self.runningPose(at: Double(tick - Self.stridePoses.lowerBound)))
            return (frame, (phase - 20) / Double(movingFrames))
        }
        return (53 + step - movingFrames, 1)
    }
}

func smoothstep(_ t: Double) -> Double { t * t * (3 - 2 * t) }

// Approach the visible side, swim up the edge, then pull over the rim;
// or take a direct shortest-line run (no trip/faceplant) when already at/above the ledge or heading to a corner dock.
struct WindowTravel: Sendable {
    let from: CGPoint
    let to: CGPoint
    let size: CGSize
    let climbing: Bool
    let facesRight: Bool
    let edgeX: CGFloat
    let edgeBaseY: CGFloat
    let direct: Bool
    let allowArc: Bool
    let maxY: CGFloat?
    let phaseOffset: TimeInterval

    init(
        from: CGPoint,
        to: CGPoint,
        size: CGSize,
        climbing: Bool,
        facesRight: Bool,
        edgeX: CGFloat,
        edgeBaseY: CGFloat,
        direct: Bool = false,
        allowArc: Bool = true,
        maxY: CGFloat? = nil,
        phaseOffset: TimeInterval = 0
    ) {
        self.from = from
        self.to = to
        self.size = size
        self.climbing = climbing
        self.facesRight = facesRight
        self.edgeX = edgeX
        self.edgeBaseY = edgeBaseY
        self.direct = direct
        self.allowArc = allowArc
        self.maxY = maxY
        self.phaseOffset = phaseOffset
    }

    func sample(_ elapsed: TimeInterval) -> (point: CGPoint, pose: Double, right: Bool, tilt: CGFloat, done: Bool) {
        let t = max(0, elapsed)
        let strideTime = t + phaseOffset
        let dx = to.x - from.x, dy = to.y - from.y
        if direct {
            let dist = hypot(dx, dy)
            let speed = max(1, WalkPlayback.speed(for: size.width) * 1.35)
            let duration = dist / speed
            let right = abs(dx) > 1 ? dx > 0 : facesRight
            if duration <= 0.001 || t >= duration {
                return (to, 0, right, 0, true)
            }
            let p = t / duration
            let rawArc: CGFloat = allowArc && climbing && dist > 60 ? sin(p * .pi) * min(38, dist * 0.08) : 0
            let linearY = from.y + dy * p
            let y = maxY.map { min($0, linearY + rawArc) } ?? (linearY + rawArc)
            let point = CGPoint(x: from.x + dx * p, y: y)
            return (point, WalkPlayback.runningPose(at: strideTime * WalkPlayback.posesPerSecond), right, 0, false)
        }
        let runDX = climbing ? edgeX - from.x : dx
        let run = abs(runDX) / WalkPlayback.speed(for: size.width)
        let base = climbing ? min(to.y, max(from.y, edgeBaseY)) : from.y
        let jump = sqrt(2 * abs(base - from.y) / (size.height * 4))
        let pulls = max(1, ceil(abs(to.y - base) / (size.height * 0.48)))
        let strokeDuration = 0.23
        let vertical = climbing ? pulls * strokeDuration : sqrt(2 * abs(dy) / (size.height * 4))
        if climbing && t < run || !climbing && t >= vertical && t < vertical + run {
            let step = climbing ? t : t - vertical
            let x = from.x + runDX * step / run
            return (CGPoint(x: x, y: climbing ? from.y : to.y), WalkPlayback.runningPose(at: (step + phaseOffset) * WalkPlayback.posesPerSecond), runDX > 0, 0, false)
        }
        if climbing {
            if t < run + jump {
                let remaining = 1 - (t - run) / jump
                return (CGPoint(x: edgeX, y: base - (base - from.y) * remaining * remaining), WalkPlayback.runningPose(at: strideTime * WalkPlayback.posesPerSecond), facesRight, 0, false)
            }
            let swimming = t - run - jump
            let lift = smoothstep(min(1, swimming / vertical))
            // Begin rounding the corner before reaching the top so both axes move together.
            let turn = min(0.12, vertical * 0.2)
            let mantle = min(1, max(0, (swimming - vertical + turn) / (0.45 + turn)))
            let point = CGPoint(x: edgeX + (to.x - edgeX) * smoothstep(mantle), y: base + (to.y - base) * lift)
            let tilt = (facesRight ? 1.0 : -1.0) * 1.15 * smoothstep(min(1, swimming / 0.18)) * (1 - smoothstep(mantle))
            let pose = mantle > 0 ? 53 + 10 * mantle : WalkPlayback.runningPose(at: strideTime * WalkPlayback.posesPerSecond)
            return (point, pose, facesRight, tilt, mantle >= 1)
        }
        if t < vertical {
            let fall = t / vertical
            let progress = dy < 0 ? fall * fall : 1 - (1 - fall) * (1 - fall)
            return (CGPoint(x: from.x, y: from.y + dy * progress), 53 + 2 * fall, runDX > 0, 0, false)
        }
        return (to, 79, dx > 0, 0, true)
    }
}

func bounded(_ p: CGPoint, size: CGSize, area: CGRect) -> CGPoint {
    CGPoint(x: min(max(area.minX, p.x), max(area.minX, area.maxX - size.width)),
            y: min(max(area.minY, p.y), max(area.minY, area.maxY - size.height)))
}

/// Fast ocean-ripple hydro-blink for long-distance travel across wide/multi-display desktops.
/// Four-beat animation: playful anticipation crouch -> hydro-light zip vanish -> brief arrival portal bloom -> elastic splash landing.
struct BlinkTravel: Sendable {
    static let minimumDistance: CGFloat = 780
    static let maximumThreshold: CGFloat = 1120
    static let spriteWidthMultiplier: CGFloat = 3.2
    static let screenWidthFraction: CGFloat = 0.32
    static let crossDisplayMinimumDistance: CGFloat = 560

    static let anticipationDuration: TimeInterval = 0.08
    static let vanishDuration: TimeInterval = 0.22
    static let arriveLeadDuration: TimeInterval = 0.26
    static let totalDuration: TimeInterval = 0.56
    static let reducedDuration: TimeInterval = 0.28

    struct Sample: Equatable, Sendable {
        let position: CGPoint
        let scaleX: CGFloat
        let scaleY: CGFloat
        let yOffset: CGFloat
        let alpha: CGFloat
        let hydroGlow: CGFloat
        let teleported: Bool
        let done: Bool
    }

    let from: CGPoint
    var to: CGPoint
    let facingRight: Bool
    let reduceMotion: Bool

    /// Screen-aware distance threshold: lets short and medium trips run naturally (~7–9s),
    /// while long cross-screen or cross-display hops trigger the hydro-blink.
    static func distanceThreshold(spriteWidth: CGFloat, screenWidth: CGFloat = 0, crossesDisplay: Bool = false) -> CGFloat {
        if crossesDisplay {
            return max(crossDisplayMinimumDistance, spriteWidth * 2.2)
        }
        let bodyBased = max(minimumDistance, spriteWidth * spriteWidthMultiplier)
        guard screenWidth > 0 else { return bodyBased }
        let screenBased = min(maximumThreshold, max(minimumDistance, screenWidth * screenWidthFraction))
        return max(bodyBased, screenBased)
    }

    static func shouldBlink(
        from: CGPoint,
        to: CGPoint,
        spriteWidth: CGFloat,
        screenWidth: CGFloat = 0,
        crossesDisplay: Bool = false,
        hasDefiniteTarget: Bool = true
    ) -> Bool {
        guard hasDefiniteTarget else { return false }
        let threshold = distanceThreshold(spriteWidth: spriteWidth, screenWidth: screenWidth, crossesDisplay: crossesDisplay)
        return hypot(to.x - from.x, to.y - from.y) >= threshold
    }

    func sample(at elapsed: TimeInterval) -> Sample {
        let t = max(0, elapsed)
        if reduceMotion {
            let half = Self.reducedDuration * 0.5
            if t >= Self.reducedDuration {
                return Sample(position: to, scaleX: 1, scaleY: 1, yOffset: 0, alpha: 1, hydroGlow: 0, teleported: true, done: true)
            }
            if t < half {
                let p = CGFloat(t / half)
                return Sample(position: from, scaleX: 1, scaleY: 1, yOffset: 0, alpha: 1 - p, hydroGlow: 0.28 * p, teleported: false, done: false)
            }
            let p = CGFloat((t - half) / half)
            return Sample(position: to, scaleX: 1, scaleY: 1, yOffset: 0, alpha: p, hydroGlow: 0.28 * (1 - p), teleported: true, done: false)
        }
        if t >= Self.totalDuration {
            return Sample(position: to, scaleX: 1, scaleY: 1, yOffset: 0, alpha: 1, hydroGlow: 0, teleported: true, done: true)
        }
        // Beat 1: Quick playful anticipation crouch as the water portal opens under her feet.
        if t < Self.anticipationDuration {
            let u = smoothstep(t / Self.anticipationDuration)
            let p = CGFloat(u)
            return Sample(
                position: from,
                scaleX: 1.0 + 0.13 * p,
                scaleY: 1.0 - 0.15 * p,
                yOffset: 0,
                alpha: 1.0,
                hydroGlow: 0.28 * p,
                teleported: false,
                done: false
            )
        }
        // Beat 2: Rapid upward hydro-stream pull into luminous blue water-light.
        if t < Self.vanishDuration {
            let u = (t - Self.anticipationDuration) / (Self.vanishDuration - Self.anticipationDuration)
            let easeIn = CGFloat(u * u)
            let fastFade = CGFloat(min(1.0, max(0.0, (u - 0.12) / 0.88)))
            return Sample(
                position: from,
                scaleX: 1.13 - 0.89 * easeIn,
                scaleY: 0.85 + 0.57 * easeIn,
                yOffset: 12.0 * easeIn,
                alpha: max(0, 1.0 - fastFade * fastFade),
                hydroGlow: 0.28 + 0.62 * CGFloat(u),
                teleported: false,
                done: false
            )
        }
        // Beat 3: Brief 40ms arrival-portal bloom at destination before she emerges.
        if t < Self.arriveLeadDuration {
            return Sample(
                position: to,
                scaleX: 0.28,
                scaleY: 1.38,
                yOffset: 14.0,
                alpha: 0,
                hydroGlow: 0.90,
                teleported: true,
                done: false
            )
        }
        // Beat 4: Splash materialize with damped elastic bounce & fading hydro-flash.
        let u = (t - Self.arriveLeadDuration) / (Self.totalDuration - Self.arriveLeadDuration)
        let alpha = CGFloat(min(1.0, u / 0.34))
        let glow = CGFloat(max(0.0, 1.0 - u / 0.72)) * 0.90
        // Smooth landing drop from +14pt to ground plane during first half of Beat 4.
        let landU = min(1.0, u / 0.52)
        let landEase = 1.0 - pow(1.0 - landU, 3)
        let yOffset = CGFloat(14.0 * (1.0 - landEase))
        // Under-damped spring curve: 0.30/1.38 -> slight squash overshoot ~1.10/0.91 -> clean 1.0/1.0.
        let decay = exp(-5.6 * u)
        let wave = cos(u * .pi * 2.15)
        let scaleX = CGFloat(1.0 - 0.70 * decay * wave)
        let scaleY = CGFloat(1.0 + 0.38 * decay * wave)
        return Sample(
            position: to,
            scaleX: scaleX,
            scaleY: scaleY,
            yOffset: yOffset,
            alpha: alpha,
            hydroGlow: glow,
            teleported: true,
            done: false
        )
    }
}
