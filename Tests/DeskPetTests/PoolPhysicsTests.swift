import Foundation
import Testing
@testable import DeskPetCore

@Suite("Pool physics")
struct PoolPhysicsTests {
    static let r = PoolTableSpec.american.ballRadius
    var r: Double { Self.r }

    /// Cue ball and one object ball on a line along +x, `gap` mm between their surfaces.
    static func headOn(gap: Double = 400) -> PoolPhysics {
        let cue = Vec2(x: 800, y: 635)
        return PoolPhysics(balls: [
            PoolBall(number: 0, position: cue),
            PoolBall(number: 1, position: Vec2(x: cue.x + 2 * r + gap, y: 635))
        ])
    }

    @Test func stunShotStopsTheCueBall() {
        var table = Self.headOn(gap: 150)
        table.strike(direction: Vec2(x: 1, y: 0), speed: 2500, tip: CueTip(x: 0, y: -0.25))
        let events = table.settle()
        #expect(events.contains(.ballHit(0, 1)))
        let cue = table.ball(0)!, object = table.ball(1)!
        #expect(abs(cue.position.x - 800) < 160, "the cue ball stays near the contact point: \(cue.position.x)")
        #expect(object.pocketed || (object.position - Vec2(x: 800 + 2 * r + 150, y: 635)).length > 400 || events.contains(.cushion(1)))
        print("stun: cue", cue.position, "object", object.position, object.pocketed)
    }

    @Test func followRunsThroughAndDrawComesBack() {
        var follow = Self.headOn(gap: 300)
        follow.strike(direction: Vec2(x: 1, y: 0), speed: 1800, tip: CueTip(x: 0, y: 1))
        follow.settle()
        let contact = 800 + 300.0
        #expect(follow.ball(0)!.position.x > contact + 150, "follow: \(follow.ball(0)!.position.x)")

        var draw = Self.headOn(gap: 300)
        draw.strike(direction: Vec2(x: 1, y: 0), speed: 2200, tip: CueTip(x: 0, y: -1))
        draw.settle()
        #expect(draw.ball(0)!.position.x < contact - 150, "draw: \(draw.ball(0)!.position.x)")
    }

    @Test func naturalRollReachesFiveSevenths() {
        var table = PoolPhysics(balls: [PoolBall(number: 0, position: Vec2(x: 300, y: 635))])
        table.strike(direction: Vec2(x: 1, y: 0), speed: 1400)
        table.advance(0.6)
        let speed = table.ball(0)!.velocity.length
        #expect(abs(speed / 1400 - 5.0 / 7.0) < 0.06, "stun becomes rolling at ~5/7 of the speed: \(speed)")
    }

    @Test func cushionReboundLosesEnergyAndEnglishBendsIt() {
        var plain = PoolPhysics(balls: [PoolBall(number: 0, position: Vec2(x: 900, y: 900))])
        plain.strike(direction: Vec2(x: 0, y: -1), speed: 1500)
        let hit = plain.advance(1.2)
        #expect(hit.contains(.cushion(0)))
        let back = plain.ball(0)!
        #expect(back.velocity.y > 0, "coming back down the table")
        #expect(abs(back.velocity.x) < 20)

        var english = PoolPhysics(balls: [PoolBall(number: 0, position: Vec2(x: 1100, y: 900))])
        english.strike(direction: Vec2(x: 0, y: -1), speed: 1500, tip: CueTip(x: 1, y: 0))
        english.advance(1.2)
        // Moving up the screen, the shooter's right is +x: right english throws the rebound that way.
        #expect(english.ball(0)!.velocity.x > 30, "right english: \(english.ball(0)!.velocity.x)")
        print("rebound plain", back.velocity, "english", english.ball(0)!.velocity)
    }

    @Test func ballsDropIntoPockets() {
        var corner = PoolPhysics(balls: [PoolBall(number: 3, position: Vec2(x: 600, y: 600)), PoolBall(number: 0, position: Vec2(x: 2000, y: 1000))])
        corner.balls[0].velocity = Vec2(x: -600, y: -600)
        let events = corner.settle()
        #expect(events.contains(.pocketed(3)))

        // Rolling along the top cushion into the corner.
        var rail = PoolPhysics(balls: [PoolBall(number: 5, position: Vec2(x: 700, y: r + 1))])
        rail.balls[0].velocity = Vec2(x: -900, y: 0)
        #expect(rail.settle().contains(.pocketed(5)))

        // A slow ball short of the side pocket stays on the table.
        var short = PoolPhysics(balls: [PoolBall(number: 6, position: Vec2(x: 1270, y: 400))])
        short.balls[0].velocity = Vec2(x: 0, y: -150)
        short.settle()
        #expect(short.ball(6)?.pocketed == false)
    }

    @Test func everythingComesToRestOnTheTable() {
        var table = PoolPhysics(balls: (0..<16).map { n in
            PoolBall(number: n, position: n == 0 ? PoolTableSpec.american.headSpot : Vec2(x: 1700 + Double(n % 5) * 60, y: 400 + Double(n / 5) * 80))
        })
        table.strike(direction: Vec2(x: 1, y: 0.03), speed: 6500, tip: CueTip(x: 0.2, y: 0.3))
        table.settle(limit: 40)
        #expect(!table.isMoving)
        for ball in table.balls where !ball.pocketed {
            #expect(ball.position.x.isFinite && ball.position.y.isFinite)
            #expect(ball.position.x >= r - 1 && ball.position.x <= PoolTableSpec.american.width - r + 1)
            #expect(ball.position.y >= r - 1 && ball.position.y <= PoolTableSpec.american.height - r + 1)
        }
        // No two balls overlap.
        let live = table.balls.filter { !$0.pocketed }
        for i in live.indices { for j in live.indices where j > i { #expect((live[i].position - live[j].position).length > 2 * r - 1) } }
    }

    @Test func orientationTurnsWithTheRoll() {
        var table = PoolPhysics(balls: [PoolBall(number: 0, position: Vec2(x: 300, y: 635))])
        table.strike(direction: Vec2(x: 1, y: 0), speed: 800, tip: CueTip(x: 0, y: 0.4))
        table.advance(0.3)
        // Rolling toward +x, the point that faced the viewer has turned toward the direction of travel.
        let top = table.ball(0)!.orientation.toLocal(Vec3(x: 1, y: 0, z: 0))
        #expect(top.z > 0.05, "\(top)")
        #expect(abs(Quat.identity.toLocal(Vec3(x: 0.3, y: 0.4, z: 0.5)).y - 0.4) < 1e-12)
    }

    @Test func placementAndRespot() {
        var table = Self.headOn()
        #expect(!table.canPlaceCue(at: table.ball(1)!.position))
        #expect(table.canPlaceCue(at: Vec2(x: 300, y: 300)))
        #expect(!table.canPlaceCue(at: Vec2(x: 5, y: 300)))
        table.balls.append(PoolBall(number: 8, position: PoolTableSpec.american.footSpot, pocketed: true))
        table.balls[1].position = PoolTableSpec.american.footSpot
        table.respot(8)
        #expect(table.ball(8)!.pocketed == false)
        #expect((table.ball(8)!.position - table.ball(1)!.position).length >= 2 * r)
    }
}

@Suite("Pool table specs")
struct PoolTableSpecTests {
    @Test func pocketMouthsMatchTheSpecs() {
        for spec in [PoolTableSpec.american, .chinese] {
            #expect(spec.pockets.count == 6)
            for pocket in spec.pockets {
                let mouth = pocket.isSide ? spec.sideMouth : spec.cornerMouth
                #expect(abs(pocket.mouthWidth - mouth) < 0.01, "\(spec.name) mouth \(pocket.mouthWidth)")
                #expect(pocket.throatWidth < pocket.mouthWidth, "jaws narrow toward the throat")
                #expect(pocket.throatWidth > 2 * spec.ballRadius, "a ball still fits through")
            }
        }
        // WPA: corner 4.5–4.625″, side 5–5.125″, side about ½″ wider.
        #expect((114.3...117.5).contains(PoolTableSpec.american.cornerMouth))
        #expect((127...130.2).contains(PoolTableSpec.american.sideMouth))
        #expect(PoolTableSpec.american.ballRadius * 2 == 57.15)
        #expect(PoolTableSpec.chinese.cornerMouth < PoolTableSpec.american.cornerMouth - 20, "Chinese pockets are much tighter")
        #expect(PoolTableSpec.forVariant(.eightBall) == .chinese && PoolTableSpec.forVariant(.nineBall) == .american)
        #expect(PoolRules.rack(.eightBall).spec == .chinese)
    }

    @Test func straightShotsDropOnBothTables() {
        for spec in [PoolTableSpec.american, .chinese] {
            let r = spec.ballRadius
            // Down the bisector into the top-left corner.
            var corner = PoolPhysics(balls: [PoolBall(number: 2, position: Vec2(x: 500, y: 500))], spec: spec)
            corner.balls[0].velocity = Vec2(x: -700, y: -700)
            #expect(corner.settle().contains(.pocketed(2)), "\(spec.name)")
            // Straight into the top side pocket.
            var side = PoolPhysics(balls: [PoolBall(number: 3, position: Vec2(x: spec.width / 2, y: 500))], spec: spec)
            side.balls[0].velocity = Vec2(x: 0, y: -900)
            #expect(side.settle().contains(.pocketed(3)), "\(spec.name)")
            // Hugging the top rail into the corner.
            var rail = PoolPhysics(balls: [PoolBall(number: 4, position: Vec2(x: 600, y: r + 0.5))], spec: spec)
            rail.balls[0].velocity = Vec2(x: -800, y: 0)
            #expect(rail.settle().contains(.pocketed(4)), "\(spec.name)")
        }
    }

    @Test func sidePocketsRejectFlatAngles() {
        // Rolling along the top rail past the side pocket: the near jaw turns it away, it doesn't drop.
        let spec = PoolTableSpec.chinese
        var table = PoolPhysics(balls: [PoolBall(number: 5, position: Vec2(x: 600, y: spec.ballRadius + 0.5))], spec: spec)
        table.balls[0].velocity = Vec2(x: 1600, y: 0)
        table.advance(0.6)
        #expect(table.ball(5)?.pocketed == false)
    }
}
