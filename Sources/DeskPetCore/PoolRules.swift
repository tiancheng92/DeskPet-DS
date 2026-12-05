import Foundation

/// What a shot did, collected from the physics events.
struct PoolShotRecord: Equatable, Sendable {
    var firstContact: Int?
    var pocketed: [Int] = []
    /// Any ball touched a cushion after the cue ball's first contact.
    var cushionAfterContact = false

    var scratched: Bool { pocketed.contains(0) }
    var objectBallsPocketed: [Int] { pocketed.filter { $0 != 0 } }

    init(firstContact: Int? = nil, pocketed: [Int] = [], cushionAfterContact: Bool = false) {
        self.firstContact = firstContact
        self.pocketed = pocketed
        self.cushionAfterContact = cushionAfterContact
    }

    init(events: [PoolEvent]) {
        for event in events {
            switch event {
            case .ballHit(let a, let b):
                if firstContact == nil, a == 0 || b == 0 { firstContact = a == 0 ? b : a }
            case .cushion:
                if firstContact != nil { cushionAfterContact = true }
            case .pocketed(let n):
                if !pocketed.contains(n) { pocketed.append(n) }
            }
        }
    }
}

enum PoolVariant: String, Sendable, CaseIterable {
    case eightBall
    case nineBall

    var ballNumbers: [Int] { self == .eightBall ? Array(1...15) : Array(1...9) }
}

enum PoolGroup: String, Sendable {
    case solids, stripes

    func contains(_ n: Int) -> Bool { self == .solids ? (1...7).contains(n) : (9...15).contains(n) }
    var other: PoolGroup { self == .solids ? .stripes : .solids }
    var title: String { self == .solids ? "全色" : "花色" }
}

/// The referee for 8-ball and 9-ball (simplified, no called pockets or push-outs).
///
/// 8-ball: the table is open until a player legally pockets a ball, which gives them that group; clear your group,
/// then pocket the 8. Pocketing the 8 early or while fouling loses; on the break it is re-spotted.
/// 9-ball: the cue ball must hit the lowest ball first; any legal pot continues, a legal 9 wins.
/// Both: scratching, missing, hitting the wrong ball first or (after the break) a shot where nothing is pocketed and
/// nothing reaches a cushion is a foul — the opponent gets ball in hand.
struct PoolRules: Equatable, Sendable {
    static let player = 0, whale = 1

    enum Outcome: Equatable, Sendable {
        case continueTurn
        case switchTurn
        case foul(String)
        case win(Int, String)
    }

    let variant: PoolVariant
    private(set) var shooter: Int
    private(set) var groups: [PoolGroup?] = [nil, nil]
    private(set) var isBreak = true
    private(set) var ballInHand = false
    private(set) var winner: Int?

    init(variant: PoolVariant, breaker: Int = PoolRules.player) {
        self.variant = variant
        shooter = breaker
    }

    var isOpenTable: Bool { variant == .eightBall && groups[0] == nil }

    /// Balls the shooter may hit first.
    func legalTargets(on table: PoolPhysics, for side: Int? = nil) -> [Int] {
        let side = side ?? shooter
        let live = table.balls.filter { $0.number != 0 && !$0.pocketed }.map(\.number)
        switch variant {
        case .nineBall:
            return live.min().map { [$0] } ?? []
        case .eightBall:
            if isBreak { return live }
            guard let group = groups[side] else { return live.filter { $0 != 8 } }
            let remaining = live.filter(group.contains)
            return remaining.isEmpty ? [8] : remaining
        }
    }

    func remaining(_ side: Int, on table: PoolPhysics) -> Int? {
        guard variant == .eightBall, let group = groups[side] else { return nil }
        return table.balls.filter { !$0.pocketed && group.contains($0.number) }.count
    }

    /// Judges a finished shot. `before` is the table as it was when the shot was taken, `after` once everything
    /// stopped; the 8 or 9 may be re-spotted on `after`.
    mutating func judge(_ shot: PoolShotRecord, before: PoolPhysics, after: inout PoolPhysics) -> Outcome {
        guard winner == nil else { return .switchTurn }
        let side = shooter
        let targets = legalTargets(on: before, for: side)
        let wasBreak = isBreak
        let objects = shot.objectBallsPocketed

        var foulReason: String?
        if shot.firstContact == nil { foulReason = "没碰到球" }
        else if !wasBreak || variant == .nineBall, let first = shot.firstContact, !targets.contains(first) {
            foulReason = variant == .nineBall ? "没有先碰 \(targets.first ?? 0) 号球" : "先碰到的不是自己的球"
        }
        if shot.scratched { foulReason = "母球落袋" }
        if foulReason == nil, !wasBreak, objects.isEmpty, !shot.cushionAfterContact { foulReason = "击球后没有球碰库" }
        isBreak = false

        switch variant {
        case .eightBall:
            if objects.contains(8) {
                if wasBreak {
                    after.respot(8)
                } else if foulReason == nil && targets == [8] {
                    return finish(side, "黑八进袋")
                } else {
                    return finish(1 - side, foulReason.map { "犯规打进黑八（\($0)）" } ?? "提前打进黑八")
                }
            }
            if let foulReason { return foul(foulReason) }
            let pottedObjects = objects.filter { $0 != 8 }
            if wasBreak { return pottedObjects.isEmpty ? pass() : .continueTurn }
            if groups[side] == nil, let first = pottedObjects.first {
                let group: PoolGroup = PoolGroup.solids.contains(first) ? .solids : .stripes
                groups[side] = group
                groups[1 - side] = group.other
                return .continueTurn
            }
            if let group = groups[side], pottedObjects.contains(where: group.contains) { return .continueTurn }
            return pass()
        case .nineBall:
            if objects.contains(9) {
                if foulReason == nil { return finish(side, "九号球进袋") }
                after.respot(9)
            }
            if let foulReason { return foul(foulReason) }
            return objects.isEmpty ? pass() : .continueTurn
        }
    }

    /// Ball in hand has been used.
    mutating func placedCueBall() { ballInHand = false }

    private mutating func foul(_ reason: String) -> Outcome {
        shooter = 1 - shooter
        ballInHand = true
        return .foul(reason)
    }

    private mutating func pass() -> Outcome {
        shooter = 1 - shooter
        return .switchTurn
    }

    private mutating func finish(_ side: Int, _ reason: String) -> Outcome {
        winner = side
        return .win(side, reason)
    }

    // MARK: Racks

    /// A fresh rack: the cue ball on the head spot, the object balls in a triangle (8-ball) or diamond (9-ball)
    /// with the apex on the foot spot.
    static func rack(_ variant: PoolVariant, jitter: Double = 0.15) -> PoolPhysics {
        let spec = PoolTableSpec.forVariant(variant)
        let r = spec.ballRadius
        let dx = 2 * r * 0.8661, gap = 2 * r + jitter
        var positions: [Vec2] = []
        let rows: [Int] = variant == .eightBall ? [1, 2, 3, 4, 5] : [1, 2, 3, 2, 1]
        for (row, count) in rows.enumerated() {
            let x = spec.footSpot.x + Double(row) * dx * (gap / (2 * r))
            for k in 0..<count {
                let y = spec.footSpot.y + (Double(k) - Double(count - 1) / 2) * gap
                positions.append(Vec2(x: x, y: y))
            }
        }
        // 8-ball: 1 at the apex, the 8 in the middle of the third row, a solid and a stripe in the back corners.
        // 9-ball: 1 at the apex, the 9 in the middle of the diamond.
        let order = variant == .eightBall ? [1, 10, 2, 3, 8, 11, 12, 4, 13, 5, 6, 14, 7, 15, 9] : [1, 2, 3, 4, 9, 5, 6, 7, 8]
        return PoolPhysics(balls: [PoolBall(number: 0, position: spec.headSpot)]
            + zip(order, positions).map { PoolBall(number: $0.0, position: $0.1) }, spec: spec)
    }
}
