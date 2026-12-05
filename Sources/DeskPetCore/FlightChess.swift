import Foundation

/// Two-player flight chess (飞行棋): the player against the whale, four planes each.
///
/// The board is a 48-cell ring, 12 per side, coloured in four repeating colours, with a five-cell home lane from the
/// middle of each side to the centre. Ring cells are numbered counter-clockwise on screen from the bottom-left corner:
/// bottom (0–11, left→right), right (12–23, upward), top (24–35, right→left), left (36–47, downward).
///
/// A plane's `progress` is -1 in the hangar, 0…46 on the ring counted from its colour's start cell, 47…51 in its home
/// lane and 52 at the centre. Rules: a 6 takes a plane off and earns another roll (not a third in a row); landing on
/// your own colour jumps ahead to the next cell of that colour; landing on the other side's planes sends them home;
/// the centre needs an exact roll and the surplus bounces back.
struct FlightChess: Equatable, Sendable {
    static let sideLength = 12
    static let ringCells = 48
    /// Last ring progress: the middle cell of the plane's own side, where it turns into the home lane.
    static let ringSteps = 46
    static let goal = 52
    static let planeCount = 4
    static let takeOffRoll = 6

    /// Board colour of each side: the player is blue (bottom), the whale coral (top).
    static let colors = [0, 2]
    static let player = 0, whale = 1

    struct Move: Equatable, Sendable {
        let side: Int
        let plane: Int
        /// Progress values the plane passes through, one per animation step (take-off, steps, jump, bounce).
        let path: [Int]
        let captured: [Int]
        let tookOff: Bool
        let jumped: Bool
        let reachedGoal: Bool
        let bounced: Bool
    }

    private(set) var progress: [[Int]] = Array(repeating: Array(repeating: -1, count: planeCount), count: 2)
    /// Side to act, or nil once someone has won.
    private(set) var turn: Int? = FlightChess.player
    /// The roll waiting to be played.
    private(set) var die: Int?
    private(set) var winner: Int?
    private(set) var sixes = 0
    private(set) var lastMove: Move?

    init() {}

    /// A position to continue from (tests, and resuming a described game).
    init(progress: [[Int]], turn: Int = FlightChess.player) {
        self.progress = progress
        self.turn = turn
    }

    // MARK: Board geometry

    static func color(ofRing index: Int) -> Int { (index + index / sideLength) % 4 }

    /// Ring cell where a colour's planes take off: just past the middle of its side.
    static func start(ofColor color: Int) -> Int { color * sideLength + 8 }

    /// Ring cell for a side's progress, or nil in the hangar, home lane or centre.
    static func ringIndex(side: Int, progress: Int) -> Int? {
        guard (0...ringSteps).contains(progress) else { return nil }
        return (start(ofColor: colors[side]) + progress) % ringCells
    }

    func planesHome(_ side: Int) -> Int { progress[side].filter { $0 == Self.goal }.count }

    // MARK: Turns

    /// Records a roll for the side to act. With nothing to move the turn passes straight away (a 6 still rolls again).
    mutating func roll(_ value: Int) {
        guard let turn, die == nil, (1...6).contains(value) else { return }
        die = value
        lastMove = nil
        if legalPlanes().isEmpty { finishTurn(side: turn, rolled: value) }
    }

    func legalPlanes() -> [Int] {
        guard let turn, let die else { return [] }
        return (0..<Self.planeCount).filter { plane in
            let p = progress[turn][plane]
            return p == -1 ? die == Self.takeOffRoll : p < Self.goal
        }
    }

    @discardableResult
    mutating func move(plane: Int) -> Move? {
        guard let side = turn, let die, legalPlanes().contains(plane) else { return nil }
        let from = progress[side][plane]
        var path: [Int] = []
        var captured: [Int] = []
        var jumped = false, bounced = false
        var at: Int
        if from == -1 {
            at = 0
            path = [0]
            captured += capture(by: side, at: 0)
        } else {
            at = from
            var forward = true
            for _ in 0..<die {
                if at == Self.goal { forward = false }
                at += forward ? 1 : -1
                if !forward { bounced = true }
                path.append(at)
            }
            captured += capture(by: side, at: at)
            if at > 0, at <= Self.ringSteps, let jump = jumpTarget(side: side, from: at) {
                at = jump
                jumped = true
                path.append(at)
                captured += capture(by: side, at: at)
            }
        }
        progress[side][plane] = at
        let move = Move(side: side, plane: plane, path: path, captured: captured, tookOff: from == -1,
                        jumped: jumped, reachedGoal: at == Self.goal, bounced: bounced)
        lastMove = move
        if planesHome(side) == Self.planeCount {
            winner = side
            turn = nil
            self.die = nil
        } else {
            finishTurn(side: side, rolled: die)
        }
        return move
    }

    /// Next cell of the plane's own colour within reach, if it is still on the ring.
    func jumpTarget(side: Int, from at: Int) -> Int? {
        guard let here = Self.ringIndex(side: side, progress: at), Self.color(ofRing: here) == Self.colors[side] else { return nil }
        for step in 1...5 {
            let next = at + step
            guard next <= Self.ringSteps, let index = Self.ringIndex(side: side, progress: next) else { return nil }
            if Self.color(ofRing: index) == Self.colors[side] { return next }
        }
        return nil
    }

    /// Sends the other side's planes on the same ring cell back to their hangar.
    private mutating func capture(by side: Int, at progress: Int) -> [Int] {
        guard let cell = Self.ringIndex(side: side, progress: progress) else { return [] }
        let other = 1 - side
        var hit: [Int] = []
        for plane in 0..<Self.planeCount where Self.ringIndex(side: other, progress: self.progress[other][plane]) == cell {
            self.progress[other][plane] = -1
            hit.append(plane)
        }
        return hit
    }

    private mutating func finishTurn(side: Int, rolled: Int) {
        die = nil
        if rolled == Self.takeOffRoll && sixes < 2 {
            sixes += 1
            turn = side
        } else {
            sixes = 0
            turn = 1 - side
        }
    }

    // MARK: Whale's choice

    /// Best plane for the side to act with the current roll (also the player's hint).
    func suggestion() -> Int? {
        guard let side = turn, die != nil else { return nil }
        let other = 1 - side
        let threats = progress[other].compactMap { Self.ringIndex(side: other, progress: $0) }
        func inDanger(_ cell: Int?) -> Bool {
            guard let cell else { return false }
            return threats.contains { (cell - $0 + Self.ringCells) % Self.ringCells <= 6 && $0 != cell }
        }
        let otherStart = Self.start(ofColor: Self.colors[other])
        let otherHasHangar = progress[other].contains(-1)
        var best: (plane: Int, score: Double)?
        for plane in legalPlanes() {
            var trial = self
            guard let move = trial.move(plane: plane) else { continue }
            let from = progress[side][plane]
            let to = trial.progress[side][plane]
            let landing = Self.ringIndex(side: side, progress: to)
            var score = Double(max(to, 0)) * 0.3
            if move.reachedGoal { score += 100 }
            score += Double(move.captured.count) * 60
            if move.tookOff { score += 45 }
            if move.jumped { score += 15 }
            if from <= Self.ringSteps && to > Self.ringSteps { score += 30 }
            if inDanger(Self.ringIndex(side: side, progress: from)) { score += 20 }
            if inDanger(landing) { score -= 25 }
            if landing == otherStart && otherHasHangar { score -= 10 }
            if move.bounced { score -= 5 }
            if best == nil || score > best!.score { best = (plane, score) }
        }
        return best?.plane
    }
}
