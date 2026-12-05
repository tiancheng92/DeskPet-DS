import Foundation

// MARK: - Vector maths

struct Vec2: Equatable, Sendable {
    var x: Double
    var y: Double
    static let zero = Vec2(x: 0, y: 0)
    static func + (a: Vec2, b: Vec2) -> Vec2 { Vec2(x: a.x + b.x, y: a.y + b.y) }
    static func - (a: Vec2, b: Vec2) -> Vec2 { Vec2(x: a.x - b.x, y: a.y - b.y) }
    static func * (a: Vec2, s: Double) -> Vec2 { Vec2(x: a.x * s, y: a.y * s) }
    static prefix func - (a: Vec2) -> Vec2 { Vec2(x: -a.x, y: -a.y) }
    func dot(_ b: Vec2) -> Double { x * b.x + y * b.y }
    var length: Double { (x * x + y * y).squareRoot() }
    var normalized: Vec2 { let l = length; return l > 0 ? Vec2(x: x / l, y: y / l) : .zero }
    /// Rotated 90° counter-clockwise in a y-down frame's maths sense (x, y) → (-y, x).
    var perpendicular: Vec2 { Vec2(x: -y, y: x) }
    func rotated(by angle: Double) -> Vec2 {
        let c = cos(angle), s = sin(angle)
        return Vec2(x: x * c - y * s, y: x * s + y * c)
    }
    static func angle(_ v: Vec2) -> Double { atan2(v.y, v.x) }
    static func unit(angle: Double) -> Vec2 { Vec2(x: cos(angle), y: sin(angle)) }
}

struct Vec3: Equatable, Sendable {
    var x: Double, y: Double, z: Double
    static let zero = Vec3(x: 0, y: 0, z: 0)
    var length: Double { (x * x + y * y + z * z).squareRoot() }
}

/// Unit quaternion for a ball's orientation (only used to draw it rolling).
struct Quat: Equatable, Sendable {
    var w: Double, x: Double, y: Double, z: Double
    static let identity = Quat(w: 1, x: 0, y: 0, z: 0)

    /// Integrates angular velocity `omega` (world frame) over `dt`.
    func integrated(_ omega: Vec3, dt: Double) -> Quat {
        let angle = omega.length * dt
        guard angle > 1e-9 else { return self }
        let s = sin(angle / 2) / omega.length
        let r = Quat(w: cos(angle / 2), x: omega.x * s, y: omega.y * s, z: omega.z * s)
        return (r * self).normalized
    }

    static func * (a: Quat, b: Quat) -> Quat {
        Quat(w: a.w * b.w - a.x * b.x - a.y * b.y - a.z * b.z,
             x: a.w * b.x + a.x * b.w + a.y * b.z - a.z * b.y,
             y: a.w * b.y - a.x * b.z + a.y * b.w + a.z * b.x,
             z: a.w * b.z + a.x * b.y - a.y * b.x + a.z * b.w)
    }

    var normalized: Quat {
        let l = (w * w + x * x + y * y + z * z).squareRoot()
        return Quat(w: w / l, x: x / l, y: y / l, z: z / l)
    }

    /// Rotates a world vector into the ball's own frame: q⁻¹ · v · q.
    func toLocal(_ v: Vec3) -> Vec3 {
        let (qw, qx, qy, qz) = (w, -x, -y, -z)
        let tx = 2 * (qy * v.z - qz * v.y), ty = 2 * (qz * v.x - qx * v.z), tz = 2 * (qx * v.y - qy * v.x)
        return Vec3(x: v.x + qw * tx + (qy * tz - qz * ty),
                    y: v.y + qw * ty + (qz * tx - qx * tz),
                    z: v.z + qw * tz + (qx * ty - qy * tx))
    }
}

// MARK: - Table

/// One pocket built from its mouth: the two cushion points, the jaws angled back from them into the pocket, and the
/// line past which a ball's centre drops.
struct PoolPocket: Equatable, Sendable {
    /// Cushion points either side of the mouth (where the mouth is measured).
    let mouthA: Vec2
    let mouthB: Vec2
    /// Far ends of the jaws: the throat.
    let jawA: Vec2
    let jawB: Vec2
    /// Unit normal pointing out of the table through the mouth.
    let outward: Vec2
    /// How far past the mouth line the centre has to go to drop (the shelf).
    let dropDepth: Double
    let isSide: Bool

    var mouthCenter: Vec2 { (mouthA + mouthB) * 0.5 }
    var mouthWidth: Double { (mouthB - mouthA).length }
    var throatWidth: Double { (jawB - jawA).length }

    func contains(_ p: Vec2) -> Bool {
        let rel = p - mouthCenter
        let tangent = outward.perpendicular
        return rel.dot(outward) > dropDepth && abs(rel.dot(tangent)) < mouthWidth / 2 + dropDepth
    }

    /// Where the whale aims an object ball: the middle of the mouth, a little toward the drop.
    func aimPoint(ballRadius r: Double) -> Vec2 { mouthCenter + outward * (isSide ? 0.25 * r : 0.35 * r) }

    /// The hole in the slate: its near edge sits on the drop line, it reaches back under the rail.
    var holeRadius: Double { max(throatWidth, mouthWidth * 0.86) / 2 * (isSide ? 1.04 : 1.08) }
    var holeCenter: Vec2 { mouthCenter + outward * (dropDepth + holeRadius * 0.9) }
}

/// Table equipment: playing surface (cushion nose to cushion nose), ball, pocket mouths and jaw cut angles, rails.
/// Origin at the top-left of the playing surface, y downward (like the view), millimetres.
struct PoolTableSpec: Equatable, Sendable {
    let name: String
    let width: Double
    let height: Double
    let ballRadius: Double
    let cornerMouth: Double
    let sideMouth: Double
    /// Angle between the cushion nose and the jaw face (WPA: 142° corners, 104° sides).
    let cornerCutAngle: Double
    let sideCutAngle: Double
    let cushionDepth: Double
    /// Rail width including the cushion, for drawing.
    let railWidth: Double
    /// Cloth colour (sRGB).
    let cloth: (Double, Double, Double)

    let pockets: [PoolPocket]
    let cushions: [PoolCushion]

    static func == (a: PoolTableSpec, b: PoolTableSpec) -> Bool { a.name == b.name }

    /// American 9-ft table, WPA recommended specs: 100″ × 50″, 2¼″ balls, corner mouths 4½–4⅝″, sides 5–5⅛″.
    static let american = PoolTableSpec(name: "美式 9 尺台", width: 2540, height: 1270, ballRadius: 57.15 / 2,
                                        cornerMouth: 115, sideMouth: 128, cornerCutAngle: 142, sideCutAngle: 104,
                                        cushionDepth: 50, railWidth: 152, cloth: (0.09, 0.42, 0.62))

    /// Chinese eight-ball table (CBSA): 2540 × 1270 mm, 57.15 mm balls, much tighter pockets (about 85 mm at the
    /// corners; the side pockets a little wider — the rules leave pocket sizes to the makers).
    static let chinese = PoolTableSpec(name: "中式台", width: 2540, height: 1270, ballRadius: 57.15 / 2,
                                       cornerMouth: 85, sideMouth: 100, cornerCutAngle: 140, sideCutAngle: 104,
                                       cushionDepth: 45, railWidth: 140, cloth: (0.07, 0.43, 0.32))

    static func forVariant(_ variant: PoolVariant) -> PoolTableSpec { variant == .eightBall ? .chinese : .american }

    init(name: String, width: Double, height: Double, ballRadius: Double, cornerMouth: Double, sideMouth: Double,
         cornerCutAngle: Double, sideCutAngle: Double, cushionDepth: Double, railWidth: Double, cloth: (Double, Double, Double)) {
        self.name = name
        self.width = width
        self.height = height
        self.ballRadius = ballRadius
        self.cornerMouth = cornerMouth
        self.sideMouth = sideMouth
        self.cornerCutAngle = cornerCutAngle
        self.sideCutAngle = sideCutAngle
        self.cushionDepth = cushionDepth
        self.railWidth = railWidth
        self.cloth = cloth
        let r = ballRadius
        var pockets: [PoolPocket] = []
        // Corners: the mouth's cushion points sit `g` from the corner along each rail (mouth = g·√2).
        let g = cornerMouth / 2.0.squareRoot()
        let phi = (180 - cornerCutAngle) * .pi / 180
        let jawLength = cushionDepth / sin(phi)
        for (cx, cy) in [(0.0, 0.0), (width, 0.0), (0.0, height), (width, height)] {
            let sx = cx == 0 ? 1.0 : -1.0, sy = cy == 0 ? 1.0 : -1.0
            let a = Vec2(x: cx + sx * g, y: cy), b = Vec2(x: cx, y: cy + sy * g)
            let ja = a + Vec2(x: -sx * cos(phi), y: -sy * sin(phi)) * jawLength
            let jb = b + Vec2(x: -sx * sin(phi), y: -sy * cos(phi)) * jawLength
            pockets.append(PoolPocket(mouthA: a, mouthB: b, jawA: ja, jawB: jb,
                                      outward: Vec2(x: -sx, y: -sy).normalized, dropDepth: 0.9 * r, isSide: false))
        }
        // Sides: in the middle of the long rails.
        let half = sideMouth / 2
        let psi = (180 - sideCutAngle) * .pi / 180
        let sideJaw = cushionDepth / sin(psi)
        for cy in [0.0, height] {
            let sy = cy == 0 ? 1.0 : -1.0
            let a = Vec2(x: width / 2 - half, y: cy), b = Vec2(x: width / 2 + half, y: cy)
            let ja = a + Vec2(x: cos(psi), y: -sy * sin(psi)) * sideJaw
            let jb = b + Vec2(x: -cos(psi), y: -sy * sin(psi)) * sideJaw
            pockets.append(PoolPocket(mouthA: a, mouthB: b, jawA: ja, jawB: jb,
                                      outward: Vec2(x: 0, y: -sy), dropDepth: 0.45 * r, isSide: true))
        }
        // Keep the usual order: top-left, top-side, top-right, bottom-left, bottom-side, bottom-right.
        self.pockets = [pockets[0], pockets[4], pockets[1], pockets[2], pockets[5], pockets[3]]

        let tl = self.pockets[0], ts = self.pockets[1], tr = self.pockets[2]
        let bl = self.pockets[3], bs = self.pockets[4], br = self.pockets[5]
        var cushions: [PoolCushion] = [
            PoolCushion(a: tl.mouthA, b: ts.mouthA), PoolCushion(a: ts.mouthB, b: tr.mouthA),
            PoolCushion(a: bl.mouthA, b: bs.mouthA), PoolCushion(a: bs.mouthB, b: br.mouthA),
            PoolCushion(a: tl.mouthB, b: bl.mouthB), PoolCushion(a: tr.mouthB, b: br.mouthB)
        ]
        for pocket in self.pockets {
            cushions.append(PoolCushion(a: pocket.mouthA, b: pocket.jawA, isJaw: true))
            cushions.append(PoolCushion(a: pocket.mouthB, b: pocket.jawB, isJaw: true))
        }
        self.cushions = cushions
    }

    /// Break position for the cue ball and the apex of the rack (the head and foot spots, a quarter in from each end).
    var headSpot: Vec2 { Vec2(x: width * 0.25, y: height / 2) }
    var footSpot: Vec2 { Vec2(x: width * 0.75, y: height / 2) }

    func isOnTable(_ p: Vec2) -> Bool {
        p.x >= ballRadius && p.x <= width - ballRadius && p.y >= ballRadius && p.y <= height - ballRadius
    }
}

/// A cushion or jaw face the ball's surface touches; the ball centre stays one radius away from it.
struct PoolCushion: Equatable, Sendable {
    let a: Vec2
    let b: Vec2
    /// Pocket facings are softer than the long cushions, so balls die in the jaws instead of springing out.
    var isJaw = false
}

// MARK: - Balls and physics

struct PoolBall: Equatable, Sendable {
    let number: Int // 0 = cue ball
    var position: Vec2
    var velocity: Vec2 = .zero
    /// Angular velocity in rad/s; x/y roll the ball across the cloth, z is side spin.
    var spin: Vec3 = .zero
    var orientation: Quat = .identity
    var pocketed = false

    var isMoving: Bool { !pocketed && (velocity.length > 0 || spin.length > 0) }
}

enum PoolEvent: Equatable, Sendable {
    case ballHit(Int, Int)
    case cushion(Int)
    case pocketed(Int)
}

/// Cue tip contact point on the cue ball, in ball radii: `x` side spin (−1 left … 1 right), `y` top (1) / back (−1).
struct CueTip: Equatable, Sendable {
    var x = 0.0
    var y = 0.0
    static let center = CueTip()
    /// Keeps the tip within the miscue limit (half a radius from centre).
    var clamped: CueTip {
        let l = (x * x + y * y).squareRoot()
        return l > 1 ? CueTip(x: x / l, y: y / l) : self
    }
}

struct PoolPhysics: Equatable, Sendable {
    static let gravity = 9810.0
    static let slidingFriction = 0.2
    static let rollingFriction = 0.014
    static let spinFriction = 0.045
    static let ballRestitution = 0.95
    static let cushionRestitution = 0.76
    static let jawRestitution = 0.55
    /// How strongly side spin bends the rebound off a cushion.
    static let cushionEnglish = 0.22
    static let maxSpeed = 9000.0
    static let step = 1.0 / 500.0

    var balls: [PoolBall]
    var spec: PoolTableSpec = .american

    var isMoving: Bool { balls.contains(where: \.isMoving) }

    func ball(_ number: Int) -> PoolBall? { balls.first { $0.number == number } }

    func index(of number: Int) -> Int? { balls.firstIndex { $0.number == number } }

    /// Hits the cue ball. Topspin/backspin comes from `tip.y`, side spin from `tip.x` (both up to half a radius off centre).
    mutating func strike(direction: Vec2, speed: Double, tip: CueTip = .center) {
        guard let i = index(of: 0), !balls[i].pocketed else { return }
        let d = direction.normalized
        let v = min(max(speed, 0), Self.maxSpeed)
        let t = tip.clamped
        let r = spec.ballRadius
        balls[i].velocity = d * v
        // A tip h above centre gives ω = 5·v·h / (2R²) about the forward-roll axis; the tip reaches h = R/2.
        // Forward roll for this model is ω = (−vy, vx) / R (see the slip velocity in `stepOnce`).
        let roll = 2.5 * v * (0.5 * t.y) / r
        // `spin.z` is signed side spin: positive = right english (counter-clockwise seen from above).
        balls[i].spin = Vec3(x: -d.y * roll, y: d.x * roll, z: 2.5 * v * (0.5 * t.x) / r)
    }

    /// Advances the simulation by `dt` seconds in fixed sub-steps and returns what happened.
    @discardableResult
    mutating func advance(_ dt: Double, step: Double = PoolPhysics.step) -> [PoolEvent] {
        var events: [PoolEvent] = []
        var remaining = dt
        while remaining > 1e-9 && isMoving {
            let h = min(step, remaining)
            stepOnce(h, events: &events)
            remaining -= h
        }
        return events
    }

    /// Runs until everything stops (or `limit` seconds pass) — used by the whale to try shots.
    @discardableResult
    mutating func settle(limit: Double = 25, step: Double = 1.0 / 250.0) -> [PoolEvent] {
        var events: [PoolEvent] = []
        var t = 0.0
        while isMoving && t < limit {
            stepOnce(step, events: &events)
            t += step
        }
        if isMoving { for i in balls.indices { balls[i].velocity = .zero; balls[i].spin = .zero } }
        return events
    }

    private mutating func stepOnce(_ h: Double, events: inout [PoolEvent]) {
        let r = spec.ballRadius
        let g = Self.gravity
        for i in balls.indices where balls[i].isMoving {
            var b = balls[i]
            // Velocity of the contact point with the cloth.
            let slip = Vec2(x: b.velocity.x - r * b.spin.y, y: b.velocity.y + r * b.spin.x)
            if slip.length > 8 {
                let u = slip.normalized
                let a = Self.slidingFriction * g * h
                b.velocity = b.velocity - u * a
                b.spin.x += 2.5 / r * (-Self.slidingFriction * g * u.y) * h
                b.spin.y += 2.5 / r * (Self.slidingFriction * g * u.x) * h
                let after = Vec2(x: b.velocity.x - r * b.spin.y, y: b.velocity.y + r * b.spin.x)
                if after.dot(slip) <= 0 { Self.roll(&b, radius: r) }
            } else {
                let speed = b.velocity.length
                let slowed = max(0, speed - Self.rollingFriction * g * h)
                b.velocity = speed > 0 ? b.velocity * (slowed / speed) : .zero
                Self.roll(&b, radius: r)
            }
            let spinDecay = 2.5 * Self.spinFriction * g / r * h
            b.spin.z = abs(b.spin.z) <= spinDecay ? 0 : b.spin.z - (b.spin.z > 0 ? spinDecay : -spinDecay)
            b.position = b.position + b.velocity * h
            b.orientation = b.orientation.integrated(Vec3(x: b.spin.x, y: b.spin.y, z: -b.spin.z), dt: h)
            if b.velocity.length < 4 && abs(b.spin.z) < 0.6 && Vec2(x: b.velocity.x - r * b.spin.y, y: b.velocity.y + r * b.spin.x).length < 8 {
                b.velocity = .zero
                b.spin = .zero
            }
            balls[i] = b
        }
        collideBalls(&events)
        collideCushions(&events)
        dropIntoPockets(&events)
    }

    /// Rolling without slipping: spin follows the velocity (side spin is kept).
    private static func roll(_ b: inout PoolBall, radius r: Double) {
        b.spin.x = -b.velocity.y / r
        b.spin.y = b.velocity.x / r
    }

    private mutating func collideBalls(_ events: inout [PoolEvent]) {
        let diameter = 2 * spec.ballRadius
        for i in balls.indices where !balls[i].pocketed {
            for j in (i + 1)..<balls.count where !balls[j].pocketed {
                let d = balls[j].position - balls[i].position
                let dist = d.length
                guard dist < diameter, dist > 0 else { continue }
                let n = d * (1 / dist)
                let approach = (balls[i].velocity - balls[j].velocity).dot(n)
                let push = (diameter - dist) / 2
                balls[i].position = balls[i].position - n * push
                balls[j].position = balls[j].position + n * push
                guard approach > 0 else { continue }
                let impulse = (1 + Self.ballRestitution) / 2 * approach
                balls[i].velocity = balls[i].velocity - n * impulse
                balls[j].velocity = balls[j].velocity + n * impulse
                events.append(.ballHit(balls[i].number, balls[j].number))
            }
        }
    }

    private mutating func collideCushions(_ events: inout [PoolEvent]) {
        let r = spec.ballRadius
        for i in balls.indices where !balls[i].pocketed {
            for cushion in spec.cushions {
                let p = balls[i].position
                let ab = cushion.b - cushion.a
                let t = max(0, min(1, (p - cushion.a).dot(ab) / ab.dot(ab)))
                let closest = cushion.a + ab * t
                let offset = p - closest
                let dist = offset.length
                guard dist < r, dist > 0 else { continue }
                let n = offset * (1 / dist)
                balls[i].position = closest + n * r
                let vn = balls[i].velocity.dot(n)
                guard vn < 0 else { continue }
                let incoming = balls[i].velocity.normalized
                let restitution = cushion.isJaw ? Self.jawRestitution : Self.cushionRestitution
                var v = balls[i].velocity - n * ((1 + restitution) * vn)
                // Side spin grips the rubber: right english throws the rebound to the right of the incoming path
                // ("running" english opens the angle, "reverse" closes it).
                let tangent = n.perpendicular
                let right = Vec2(x: -incoming.y, y: incoming.x)
                let side = right.dot(tangent) >= 0 ? 1.0 : -1.0
                v = v + tangent * (side * Self.cushionEnglish * r * balls[i].spin.z)
                balls[i].velocity = v
                balls[i].spin.z *= 0.6
                balls[i].spin.x *= 0.5
                balls[i].spin.y *= 0.5
                events.append(.cushion(balls[i].number))
            }
        }
    }

    private mutating func dropIntoPockets(_ events: inout [PoolEvent]) {
        let r = spec.ballRadius
        for i in balls.indices where !balls[i].pocketed {
            let p = balls[i].position
            let inPocket = spec.pockets.contains { $0.contains(p) }
            // Anything that escapes the cushions (jumping a jaw at speed) counts as pocketed too.
            let escaped = p.x < -3 * r || p.y < -3 * r || p.x > spec.width + 3 * r || p.y > spec.height + 3 * r
            guard inPocket || escaped else { continue }
            balls[i].pocketed = true
            balls[i].velocity = .zero
            balls[i].spin = .zero
            events.append(.pocketed(balls[i].number))
        }
    }

    // MARK: Placement

    /// Whether the cue ball can be put at `p` (on the cloth, not touching another ball).
    func canPlaceCue(at p: Vec2) -> Bool {
        guard spec.isOnTable(p) else { return false }
        return !balls.contains { $0.number != 0 && !$0.pocketed && ($0.position - p).length < 2 * spec.ballRadius + 0.5 }
    }

    /// Puts a pocketed ball back on the foot spot, sliding toward the foot rail until it is free.
    mutating func respot(_ number: Int) {
        guard let i = index(of: number) else { return }
        var p = spec.footSpot
        while balls.contains(where: { $0.number != number && !$0.pocketed && ($0.position - p).length < 2 * spec.ballRadius + 0.5 }),
              p.x < spec.width - spec.ballRadius {
            p.x += 4
        }
        balls[i] = PoolBall(number: number, position: p)
    }

    mutating func placeCue(at p: Vec2) {
        guard let i = index(of: 0) else { return }
        balls[i] = PoolBall(number: 0, position: p, orientation: balls[i].orientation)
    }
}
