import Foundation
import Testing
@testable import DeskPetCore

@Suite("Flight chess rules")
struct FlightChessTests {
    private static let hangar = [-1, -1, -1, -1]

    @Test func boardGeometry() {
        // Each start cell has its own colour, and the turn into the home lane is the middle of the same side.
        for color in 0..<4 {
            #expect(FlightChess.color(ofRing: FlightChess.start(ofColor: color)) == color)
        }
        for side in [FlightChess.player, FlightChess.whale] {
            let turnOff = FlightChess.ringIndex(side: side, progress: FlightChess.ringSteps)!
            #expect(turnOff == FlightChess.colors[side] * FlightChess.sideLength + FlightChess.sideLength / 2)
        }
        #expect(FlightChess.ringIndex(side: 0, progress: -1) == nil)
        #expect(FlightChess.ringIndex(side: 0, progress: FlightChess.ringSteps + 1) == nil)
        #expect(FlightChess.ringIndex(side: 0, progress: 40) == (8 + 40) % 48)
    }

    @Test func onlyASixTakesOffAndEarnsAnotherRoll() {
        var game = FlightChess()
        game.roll(5)
        #expect(game.die == nil, "nothing can move: the turn passes")
        #expect(game.turn == FlightChess.whale)

        game = FlightChess()
        game.roll(6)
        #expect(game.legalPlanes() == [0, 1, 2, 3])
        let move = game.move(plane: 2)
        #expect(move?.tookOff == true)
        #expect(move?.path == [0])
        #expect(game.progress[0][2] == 0)
        #expect(game.turn == FlightChess.player, "a 6 rolls again")
    }

    @Test func thirdSixInARowEndsTheTurn() {
        var game = FlightChess(progress: [[10, 20, 30, -1], Self.hangar])
        for _ in 0..<2 {
            game.roll(6)
            game.move(plane: 0)
            #expect(game.turn == FlightChess.player)
        }
        game.roll(6)
        game.move(plane: 0)
        #expect(game.turn == FlightChess.whale)
    }

    @Test func landingOnOwnColourJumpsAhead() {
        // Progress 7 is ring 15, the first blue cell after the corner; it jumps once, to the next blue cell (progress 11).
        #expect(FlightChess.color(ofRing: FlightChess.ringIndex(side: 0, progress: 7)!) == 0)
        var game = FlightChess(progress: [[3, -1, -1, -1], Self.hangar])
        game.roll(4)
        let move = game.move(plane: 0)!
        #expect(move.jumped)
        #expect(move.path == [4, 5, 6, 7, 11])
        #expect(game.progress[0][0] == 11)
        #expect(FlightChess.color(ofRing: FlightChess.ringIndex(side: 0, progress: 11)!) == 0)
        // A non-colour landing does not jump.
        var other = FlightChess(progress: [[0, -1, -1, -1], Self.hangar])
        other.roll(3)
        #expect(other.move(plane: 0)?.jumped == false)
    }

    @Test func landingOnTheWhaleSendsItHome() {
        // Player progress 5 is ring cell 13; the whale (colour 2, start 32) is there at progress 29.
        let cell = FlightChess.ringIndex(side: 0, progress: 5)!
        let whaleProgress = (cell - FlightChess.start(ofColor: 2) + 48) % 48
        var game = FlightChess(progress: [[2, -1, -1, -1], [whaleProgress, -1, -1, -1]])
        game.roll(3)
        let move = game.move(plane: 0)!
        #expect(move.captured == [0])
        #expect(game.progress[1][0] == -1)
    }

    @Test func homeLaneIsSafeAndTheCentreNeedsAnExactRoll() {
        var game = FlightChess(progress: [[50, -1, -1, -1], Self.hangar])
        game.roll(4)
        let move = game.move(plane: 0)!
        #expect(move.bounced)
        #expect(move.path == [51, 52, 51, 50])
        #expect(game.progress[0][0] == 50)

        var exact = FlightChess(progress: [[49, -1, -1, -1], Self.hangar])
        exact.roll(3)
        #expect(exact.move(plane: 0)?.reachedGoal == true)
        #expect(exact.legalPlanes().isEmpty)
    }

    @Test func lastPlaneHomeWins() {
        var game = FlightChess(progress: [[52, 52, 52, 51], [10, -1, -1, -1]])
        game.roll(1)
        game.move(plane: 3)
        #expect(game.winner == FlightChess.player)
        #expect(game.turn == nil)
        game.roll(6)
        #expect(game.die == nil, "no rolls after the game ends")
    }

    @Test func whalePrefersGoalThenCaptureThenTakeOff() {
        // Whale turn: plane 0 can reach the centre exactly; plane 1 could merely advance.
        var game = FlightChess(progress: [Self.hangar, [49, 10, -1, -1]], turn: FlightChess.whale)
        game.roll(3)
        #expect(game.suggestion() == 0)

        // A capture beats a plain advance.
        let target = FlightChess.ringIndex(side: 1, progress: 14)!
        let playerProgress = (target - FlightChess.start(ofColor: 0) + 48) % 48
        game = FlightChess(progress: [[playerProgress, -1, -1, -1], [11, 30, -1, -1]], turn: FlightChess.whale)
        game.roll(3)
        #expect(game.suggestion() == 0)

        // With a 6 and nothing better, take off.
        game = FlightChess(progress: [Self.hangar, [20, -1, -1, -1]], turn: FlightChess.whale)
        game.roll(6)
        #expect(game.suggestion() != 0)
    }

    @Test func statsKeepOldRecordsWhenNewGamesAreAdded() throws {
        let old = #"{"shoreBestRice":7,"ticWins":3,"gomokuWins":2,"lastRewardDay":"2026-12-01","todayRewardCount":1}"#
        let stats = try JSONDecoder().decode(MiniGameStats.self, from: Data(old.utf8))
        #expect(stats.shoreBestRice == 7)
        #expect(stats.ticWins == 3)
        #expect(stats.gomokuWins == 2)
        #expect(stats.flightWins == 0)
        var next = stats
        #expect(next.recordBoard(.flight, playerWon: true, draw: false) == true || next.flightWins == 1)
        #expect(next.flightWins == 1)
        #expect(next.hudBadge(for: .flight) == "战绩 1胜 0负")
    }
}
