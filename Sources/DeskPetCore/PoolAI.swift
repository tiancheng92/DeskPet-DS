import Foundation

enum PoolLevel: String, CaseIterable, Sendable {
    case easy, normal, master

    var title: String {
        switch self {
        case .easy: return "放水"
        case .normal: return "认真"
        case .master: return "大师"
        }
    }

    var next: PoolLevel {
        switch self {
        case .easy: return .normal
        case .normal: return .master
        case .master: return .easy
        }
    }

    /// Standard deviation of the whale's aim error, in radians.
    var aimNoise: Double {
        switch self {
        case .easy: return 1.7 * .pi / 180
        case .normal: return 0.55 * .pi / 180
        case .master: return 0.12 * .pi / 180
        }
    }

    var powerNoise: Double {
        switch self {
        case .easy: return 0.18
        case .normal: return 0.07
        case .master: return 0.025
        }
    }

    var candidates: Int {
        switch self {
        case .easy: return 3
        case .normal: return 7
        case .master: return 12
        }
    }

    var powers: [Double] {
        switch self {
        case .easy: return [1]
        case .normal: return [0.85, 1.15]
        case .master: return [0.8, 1, 1.25]
        }
    }

    var tips: [CueTip] {
        switch self {
        case .easy: return [.center]
        case .normal: return [.center, CueTip(x: 0, y: 0.5)]
        case .master: return [.center, CueTip(x: 0, y: 0.6), CueTip(x: 0, y: -0.7)]
        }
    }
}

struct PoolShot: Equatable, Sendable {
    var direction: Vec2
    var speed: Double
    var tip: CueTip = .center
    /// Where to put the cue ball first when the shooter has ball in hand.
    var cuePlacement: Vec2?
}

/// The whale's shot selection: geometric candidates (ghost-ball aiming at each pocket), each tried with a few powers
/// and tips on a copy of the table, scored by what the referee says and how the next shot looks.
enum PoolAI {
    struct Candidate: Sendable {
        let target: Int
        let direction: Vec2
        let speed: Double
        let score: Double
    }

    static func chooseShot(table: PoolPhysics, rules: PoolRules, level: PoolLevel,
                           rng: inout some RandomNumberGenerator) -> PoolShot {
        var shot = bestShot(table: table, rules: rules, level: level)
        // Execution error: the plan is perfect, the stroke is not.
        let angle = Vec2.angle(shot.direction) + gaussian(&rng) * level.aimNoise
        shot.direction = Vec2.unit(angle: angle)
        shot.speed = min(PoolPhysics.maxSpeed, max(300, shot.speed * (1 + gaussian(&rng) * level.powerNoise)))
        return shot
    }

    /// The noiseless choice (also the player's hint).
    static func bestShot(table: PoolPhysics, rules: PoolRules, level: PoolLevel) -> PoolShot {
        let spec = table.spec
        if rules.isBreak, let cue = table.ball(0) {
            let apex = table.balls.filter { $0.number != 0 && !$0.pocketed }.min { $0.position.x < $1.position.x }
            let aim = (apex?.position ?? spec.footSpot) - cue.position
            return PoolShot(direction: aim.normalized, speed: 8000, tip: CueTip(x: 0, y: 0.15), cuePlacement: nil)
        }
        var placements: [Vec2?] = [nil]
        if rules.ballInHand { placements = Array(bestPlacements(table: table, rules: rules).prefix(level == .easy ? 1 : 3)) }

        var best: (shot: PoolShot, score: Double)?
        for placement in placements {
            var start = table
            if let placement { start.placeCue(at: placement) }
            guard let cue = start.ball(0), !cue.pocketed else { continue }
            let candidates = geometricShots(table: start, cue: cue.position, targets: rules.legalTargets(on: start))
                .prefix(level.candidates)
            for candidate in candidates {
                for power in level.powers {
                    for tip in level.tips {
                        let shot = PoolShot(direction: candidate.direction, speed: candidate.speed * power, tip: tip, cuePlacement: placement)
                        let score = evaluate(shot, table: start, rules: rules, level: level)
                        if best == nil || score > best!.score { best = (shot, score) }
                    }
                }
            }
            // No pot worth trying: play safe, just make a legal contact softly.
            if best == nil || best!.score < 0 {
                for target in rules.legalTargets(on: start) {
                    guard let ball = start.ball(target) else { continue }
                    let toward = ball.position - cue.position
                    for offset in [0.0, 0.6, -0.6] {
                        let aim = ball.position + toward.normalized.perpendicular * (offset * spec.ballRadius) - cue.position
                        for speed in [900.0, 1500] {
                            let shot = PoolShot(direction: aim.normalized, speed: speed, tip: .center, cuePlacement: placement)
                            let score = evaluate(shot, table: start, rules: rules, level: level)
                            if best == nil || score > best!.score { best = (shot, score) }
                        }
                    }
                }
            }
        }
        if let best { return best.shot }
        // Nothing found at all: hit the nearest ball.
        let cue = table.ball(0)?.position ?? spec.headSpot
        let nearest = table.balls.filter { $0.number != 0 && !$0.pocketed }.min { ($0.position - cue).length < ($1.position - cue).length }
        return PoolShot(direction: ((nearest?.position ?? spec.footSpot) - cue).normalized, speed: 1500,
                        cuePlacement: rules.ballInHand ? spec.headSpot : nil)
    }

    /// Simulates a shot and scores the result for the shooter.
    static func evaluate(_ shot: PoolShot, table: PoolPhysics, rules: PoolRules, level: PoolLevel) -> Double {
        let side = rules.shooter
        var sim = table
        sim.strike(direction: shot.direction, speed: shot.speed, tip: shot.tip)
        let before = table
        let record = PoolShotRecord(events: sim.settle())
        var judged = rules
        switch judged.judge(record, before: before, after: &sim) {
        case .win(let winner, _):
            return winner == side ? 10_000 : -10_000
        case .foul:
            return -600
        case .continueTurn:
            return 500 + 300 * positionScore(sim, rules: judged, side: side)
        case .switchTurn:
            // Leave the opponent as little as possible (the master thinks about it).
            return -40 - (level == .master ? 250 * positionScore(sim, rules: judged, side: 1 - side) : 0)
        }
    }

    /// 0…1: how good the best pot available to `side` is from where the cue ball stopped.
    static func positionScore(_ table: PoolPhysics, rules: PoolRules, side: Int) -> Double {
        guard let cue = table.ball(0), !cue.pocketed else { return 0.6 }
        return geometricShots(table: table, cue: cue.position, targets: rules.legalTargets(on: table, for: side)).first?.score ?? 0
    }

    /// Ghost-ball pots for each target and pocket, best first.
    static func geometricShots(table: PoolPhysics, cue: Vec2, targets: [Int]) -> [Candidate] {
        let spec = table.spec
        let r = spec.ballRadius
        var out: [Candidate] = []
        for target in targets {
            guard let ball = table.ball(target), !ball.pocketed else { continue }
            for pocket in spec.pockets {
                let side = pocket.isSide
                let aim = pocket.aimPoint(ballRadius: r)
                let toPocket = aim - ball.position
                let dTP = toPocket.length
                guard dTP > 1 else { continue }
                let dirTP = toPocket * (1 / dTP)
                // Side pockets only take steep angles, the tighter the mouth the steeper.
                if side && abs(dirTP.y) < (pocket.throatWidth < 2.8 * r ? 0.72 : 0.62) { continue }
                // Corner pockets refuse balls coming in too flat along a rail.
                if !side && dirTP.dot(pocket.outward) < (pocket.throatWidth < 2.6 * r ? 0.55 : 0.4) { continue }
                let ghost = ball.position - dirTP * (2 * r)
                let toGhost = ghost - cue
                let dCG = toGhost.length
                guard dCG > r * 0.5, spec.isOnTable(ghost) || dCG < 4 * r else { continue }
                let cut = toGhost.normalized.dot(dirTP)
                guard cut > 0.22 else { continue }
                let others = table.balls.filter { !$0.pocketed && $0.number != 0 && $0.number != target }
                if others.contains(where: { distance(from: $0.position, toSegment: cue, ghost) < 2 * r - 0.5 }) { continue }
                if others.contains(where: { distance(from: $0.position, toSegment: ball.position, aim) < 2 * r - 0.5 }) { continue }
                let score = cut * cut / (1 + dCG / 1500 + dTP / 1200)
                // Speed so the object ball comes to rest a little past the pocket, plus what the cue ball loses.
                let roll = PoolPhysics.rollingFriction * PoolPhysics.gravity
                let objectSpeed = (2 * roll * (dTP + 250)).squareRoot() * 1.25 + 250
                let cueSpeed = ((objectSpeed / max(cut, 0.3)) * (objectSpeed / max(cut, 0.3)) + 2 * roll * dCG * 1.4).squareRoot()
                out.append(Candidate(target: target, direction: toGhost.normalized, speed: min(5200, max(550, cueSpeed)), score: score))
            }
        }
        return out.sorted { $0.score > $1.score }
    }

    /// Cue ball spots that leave a straight-ish pot, best first.
    static func bestPlacements(table: PoolPhysics, rules: PoolRules) -> [Vec2] {
        let spec = table.spec
        let r = spec.ballRadius
        var spots: [(Vec2, Double)] = []
        for target in rules.legalTargets(on: table) {
            guard let ball = table.ball(target) else { continue }
            for pocket in spec.pockets {
                let dir = (pocket.aimPoint(ballRadius: r) - ball.position).normalized
                for back in [260.0, 480] {
                    let spot = ball.position - dir * (2 * r + back)
                    guard table.canPlaceCue(at: spot) else { continue }
                    if let score = geometricShots(table: table, cue: spot, targets: [target]).first?.score { spots.append((spot, score)) }
                }
            }
        }
        let sorted = spots.sorted { $0.1 > $1.1 }.map(\.0)
        if sorted.isEmpty {
            let fallback = [spec.headSpot, Vec2(x: spec.width * 0.2, y: spec.height * 0.3), Vec2(x: spec.width * 0.2, y: spec.height * 0.7)]
            return fallback.filter(table.canPlaceCue(at:))
        }
        return sorted
    }

    static func distance(from p: Vec2, toSegment a: Vec2, _ b: Vec2) -> Double {
        let ab = b - a
        let len2 = ab.dot(ab)
        guard len2 > 0 else { return (p - a).length }
        let t = max(0, min(1, (p - a).dot(ab) / len2))
        return (p - (a + ab * t)).length
    }

    static func gaussian(_ rng: inout some RandomNumberGenerator) -> Double {
        let u1 = max(Double.random(in: 0..<1, using: &rng), 1e-12)
        let u2 = Double.random(in: 0..<1, using: &rng)
        return (-2 * log(u1)).squareRoot() * cos(2 * .pi * u2)
    }
}

/// Deterministic generator for tests and replays.
struct SeededGenerator: RandomNumberGenerator, Sendable {
    private var state: UInt64
    init(seed: UInt64) { state = seed &+ 0x9E37_79B9_7F4A_7C15 }
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
        z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
        return z ^ (z >> 31)
    }
}
