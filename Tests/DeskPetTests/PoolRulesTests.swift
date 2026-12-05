import Foundation
import Testing
@testable import DeskPetCore

@Suite("Pool rules and the whale's shots")
struct PoolRulesTests {
    static let r = PoolTableSpec.american.ballRadius

    static func table(_ balls: [(Int, Double, Double)]) -> PoolPhysics {
        PoolPhysics(balls: balls.map { PoolBall(number: $0.0, position: Vec2(x: $0.1, y: $0.2)) })
    }

    /// Rules that are past the break, with `groups` for 8-ball.
    static func midGame(_ variant: PoolVariant, shooter: Int = PoolRules.player, solidsFor: Int? = nil) -> PoolRules {
        var rules = PoolRules(variant: variant, breaker: shooter)
        var t = rack(variant)
        // Spend the break on a clean "nothing pocketed" shot, then hand the turn back if needed.
        _ = rules.judge(PoolShotRecord(firstContact: 1, cushionAfterContact: true), before: t, after: &t)
        if rules.shooter != shooter { _ = rules.judge(PoolShotRecord(firstContact: 1, cushionAfterContact: true), before: t, after: &t) }
        if let solidsFor, variant == .eightBall {
            var after = t
            // Assign groups by a legal solid pot for `solidsFor`.
            if rules.shooter != solidsFor { _ = rules.judge(PoolShotRecord(firstContact: 2, cushionAfterContact: true), before: t, after: &after) }
            _ = rules.judge(PoolShotRecord(firstContact: 3, pocketed: [3]), before: t, after: &after)
            if rules.shooter != shooter { _ = rules.judge(PoolShotRecord(firstContact: 1, cushionAfterContact: true), before: t, after: &after) }
        }
        return rules
    }

    static func rack(_ variant: PoolVariant) -> PoolPhysics { PoolRules.rack(variant) }

    @Test func racksAreCompleteAndTight() {
        for variant in PoolVariant.allCases {
            let t = PoolRules.rack(variant)
            #expect(t.balls.count == variant.ballNumbers.count + 1)
            #expect(Set(t.balls.map(\.number)) == Set([0] + variant.ballNumbers))
            for i in t.balls.indices { for j in t.balls.indices where j > i {
                #expect((t.balls[i].position - t.balls[j].position).length >= 2 * Self.r - 1e-6)
            } }
        }
        let eight = PoolRules.rack(.eightBall)
        let apex = eight.ball(1)!.position
        #expect(apex == PoolTableSpec.american.footSpot)
        #expect(abs(eight.ball(8)!.position.y - PoolTableSpec.american.footSpot.y) < 0.01, "the 8 sits in the middle of the rack")
        let nine = PoolRules.rack(.nineBall)
        #expect(abs(nine.ball(9)!.position.y - PoolTableSpec.american.footSpot.y) < 0.01)
    }

    @Test func eightBallBreakAndGroups() {
        var rules = PoolRules(variant: .eightBall)
        var t = PoolRules.rack(.eightBall)
        #expect(rules.judge(PoolShotRecord(firstContact: 1, pocketed: [9]), before: t, after: &t) == .continueTurn)
        #expect(rules.isOpenTable, "a pot on the break doesn't choose groups")
        #expect(rules.judge(PoolShotRecord(firstContact: 4, pocketed: [4]), before: t, after: &t) == .continueTurn)
        #expect(rules.groups[0] == .solids && rules.groups[1] == .stripes)
        #expect(rules.legalTargets(on: t).allSatisfy { (1...7).contains($0) })
    }

    @Test func eightBallFouls() {
        var t = PoolRules.rack(.eightBall)
        var rules = Self.midGame(.eightBall, solidsFor: PoolRules.player)
        #expect(rules.shooter == PoolRules.player)
        if case .foul(let why) = rules.judge(PoolShotRecord(firstContact: 12, cushionAfterContact: true), before: t, after: &t) {
            #expect(why.contains("不是自己的球"))
        } else { Issue.record("hitting a stripe first is a foul") }
        #expect(rules.ballInHand && rules.shooter == PoolRules.whale)

        rules = Self.midGame(.eightBall, solidsFor: PoolRules.player)
        if case .foul(let why) = rules.judge(PoolShotRecord(firstContact: 2, pocketed: [2, 0]), before: t, after: &t) { #expect(why == "母球落袋") }
        else { Issue.record("scratch") }

        rules = Self.midGame(.eightBall, solidsFor: PoolRules.player)
        if case .foul(let why) = rules.judge(PoolShotRecord(firstContact: 2), before: t, after: &t) { #expect(why.contains("碰库")) }
        else { Issue.record("no rail after contact") }

        rules = Self.midGame(.eightBall, solidsFor: PoolRules.player)
        #expect(rules.judge(PoolShotRecord(firstContact: 2, cushionAfterContact: true), before: t, after: &t) == .switchTurn)
    }

    @Test func eightBallEndings() {
        var t = PoolRules.rack(.eightBall)
        var rules = Self.midGame(.eightBall, solidsFor: PoolRules.player)
        #expect(rules.judge(PoolShotRecord(firstContact: 2, pocketed: [8]), before: t, after: &t) == .win(PoolRules.whale, "提前打进黑八"))

        // Solids cleared: only the 8 is left for the player.
        var cleared = Self.table([(0, 400, 600), (8, 1800, 600), (10, 1500, 300)])
        rules = Self.midGame(.eightBall, solidsFor: PoolRules.player)
        #expect(rules.legalTargets(on: cleared) == [8])
        var copy = cleared
        #expect(rules.judge(PoolShotRecord(firstContact: 8, pocketed: [8]), before: cleared, after: &copy) == .win(PoolRules.player, "黑八进袋"))
        rules = Self.midGame(.eightBall, solidsFor: PoolRules.player)
        if case .win(let side, _) = rules.judge(PoolShotRecord(firstContact: 8, pocketed: [8, 0]), before: cleared, after: &cleared) {
            #expect(side == PoolRules.whale, "scratching on the 8 loses")
        } else { Issue.record("8 with a scratch") }

        // 8 on the break is re-spotted.
        rules = PoolRules(variant: .eightBall)
        var rack = PoolRules.rack(.eightBall)
        var after = rack
        after.balls[after.index(of: 8)!].pocketed = true
        #expect(rules.judge(PoolShotRecord(firstContact: 1, pocketed: [8]), before: rack, after: &after) == .switchTurn)
        #expect(after.ball(8)?.pocketed == false)
        _ = rack
    }

    @Test func nineBallRules() {
        var t = Self.table([(0, 400, 600), (2, 1200, 600), (5, 1500, 400), (9, 1800, 700)])
        var rules = Self.midGame(.nineBall)
        #expect(rules.legalTargets(on: t) == [2])
        if case .foul = rules.judge(PoolShotRecord(firstContact: 5, pocketed: [5]), before: t, after: &t) {} else { Issue.record("wrong ball first") }

        rules = Self.midGame(.nineBall)
        #expect(rules.judge(PoolShotRecord(firstContact: 2, pocketed: [9]), before: t, after: &t) == .win(PoolRules.player, "九号球进袋"))

        rules = Self.midGame(.nineBall)
        var after = t
        after.balls[after.index(of: 9)!].pocketed = true
        if case .foul = rules.judge(PoolShotRecord(firstContact: 2, pocketed: [9, 0]), before: t, after: &after) {} else { Issue.record("9 on a scratch") }
        #expect(after.ball(9)?.pocketed == false, "re-spotted")

        // The break must hit the 1 first.
        rules = PoolRules(variant: .nineBall)
        var rack = PoolRules.rack(.nineBall)
        if case .foul = rules.judge(PoolShotRecord(firstContact: 3), before: rack, after: &rack) {} else { Issue.record("9-ball break on the 3") }
    }

    @Test func shotRecordFromEvents() {
        let record = PoolShotRecord(events: [.cushion(0), .ballHit(0, 5), .ballHit(5, 7), .cushion(7), .pocketed(5), .pocketed(5)])
        #expect(record.firstContact == 5)
        #expect(record.cushionAfterContact)
        #expect(record.pocketed == [5])
    }

    @Test func whalePotsAStraightShot() {
        // The 3 sits in line with the bottom-right corner pocket.
        let t = Self.table([(0, 1500, 700), (3, 2100, 1000)])
        var rules = Self.midGame(.nineBall, shooter: PoolRules.whale)
        _ = rules
        rules = Self.midGame(.nineBall, shooter: PoolRules.whale)
        let shot = PoolAI.bestShot(table: t, rules: rules, level: .master)
        var sim = t
        sim.strike(direction: shot.direction, speed: shot.speed, tip: shot.tip)
        let record = PoolShotRecord(events: sim.settle())
        #expect(record.firstContact == 3)
        #expect(record.pocketed.contains(3), "\(shot) \(record)")
        #expect(!record.scratched)
    }

    @Test func whaleTakesBallInHandAndThinksQuickly() {
        var rack = PoolRules.rack(.eightBall)
        rack.strike(direction: Vec2(x: 1, y: 0.01), speed: 6200)
        rack.settle(limit: 40)
        rack.balls[0].pocketed = true
        var rules = Self.midGame(.eightBall, shooter: PoolRules.player)
        var dummy = rack
        _ = rules.judge(PoolShotRecord(firstContact: 2, pocketed: [0]), before: rack, after: &dummy) // player scratches
        #expect(rules.ballInHand && rules.shooter == PoolRules.whale)
        var rng = SeededGenerator(seed: 7)
        let started = Date()
        let shot = PoolAI.chooseShot(table: rack, rules: rules, level: .master, rng: &rng)
        let elapsed = Date().timeIntervalSince(started)
        #expect(shot.cuePlacement != nil)
        #expect(rack.canPlaceCue(at: shot.cuePlacement!))
        #expect(elapsed < 6, "master thinking took \(elapsed) s")
        print("master think time", elapsed)
    }

    @Test func levelsAndNoise() {
        #expect(PoolLevel.easy.next == .normal && PoolLevel.master.next == .easy)
        #expect(PoolLevel.easy.aimNoise > PoolLevel.normal.aimNoise && PoolLevel.normal.aimNoise > PoolLevel.master.aimNoise)
        var a = SeededGenerator(seed: 1), b = SeededGenerator(seed: 1)
        #expect(PoolAI.gaussian(&a) == PoolAI.gaussian(&b))
    }
}

@Suite("Pool session flow")
@MainActor
struct PoolSessionTests {
    @Test func playerBreakRunsToTheNextTurn() {
        let session = PoolSession(variant: .nineBall, level: .easy, breaker: PoolRules.player)
        var hints: [String] = []
        session.onHint = { hints.append($0) }
        session.start()
        #expect(session.phase == .aiming)
        // Aim at the rack and charge to about two thirds.
        let cue = session.cuePosition!
        session.tick(now: 1, pointer: PoolTableSpec.american.footSpot)
        #expect(abs(session.aimDirection.dot((PoolTableSpec.american.footSpot - cue).normalized) - 1) < 1e-6)
        session.startCharge()
        #expect(session.phase == .charging)
        session.tick(now: ProcessInfo.processInfo.systemUptime + PoolSession.chargePeriod * 0.7, pointer: nil)
        #expect(session.power > 0.5 && session.power < 0.9)
        session.release()
        #expect(session.phase == .rolling)
        var t = 10.0
        while session.phase == .rolling && t < 80 {
            session.tick(now: t, pointer: nil)
            t += 1.0 / 60
        }
        #expect(session.phase != .rolling, "the shot finished")
        #expect([.aiming, .placing, .whaleThinking, .over].contains(session.phase))
        #expect(!hints.isEmpty)
        session.cancel()
    }

    @Test func powerMapsBothWays() {
        for p in [0.1, 0.5, 0.9] {
            #expect(abs(PoolSession.power(forSpeed: PoolSession.speed(forPower: p)) - p) < 1e-9)
        }
        #expect(PoolSession.speed(forPower: 1) <= PoolPhysics.maxSpeed)
    }
}
