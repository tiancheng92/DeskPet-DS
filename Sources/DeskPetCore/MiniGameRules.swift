import Foundation

// MARK: - ShoreRun (米饭海岸 · 第一关)

struct ShoreRun: Sendable {
    static let floor: Double = 263
    static let flag: Double = 2018

    enum PlatformKind: String, Sendable {
        case shore, rice, brick, pipe, dock
    }

    struct Platform: Sendable {
        let x: Double
        let y: Double
        let width: Double
        let height: Double
        let kind: PlatformKind
    }

    struct Crab: Sendable, Equatable {
        var x: Double
        let min: Double
        let max: Double
        var dir: Double
        var alive: Bool
    }

    struct RicePop: Sendable, Equatable {
        let x: Double
        let y: Double
        var frames: Int
    }

    enum Status: Equatable, Sendable {
        case play, won, lost
    }

    static let platforms: [Platform] = [
        Platform(x: 0, y: 263, width: 460, height: 95, kind: .shore),
        Platform(x: 522, y: 263, width: 459, height: 95, kind: .shore),
        Platform(x: 1054, y: 263, width: 425, height: 95, kind: .shore),
        Platform(x: 1547, y: 263, width: 575, height: 95, kind: .shore),
        Platform(x: 175, y: 191, width: 34, height: 27, kind: .rice),
        Platform(x: 209, y: 191, width: 34, height: 27, kind: .brick),
        Platform(x: 243, y: 191, width: 34, height: 27, kind: .rice),
        Platform(x: 344, y: 225, width: 44, height: 38, kind: .pipe),
        Platform(x: 632, y: 216, width: 44, height: 47, kind: .pipe),
        Platform(x: 759, y: 186, width: 34, height: 27, kind: .rice),
        Platform(x: 1160, y: 224, width: 84, height: 39, kind: .dock),
        Platform(x: 1276, y: 194, width: 78, height: 24, kind: .dock),
        Platform(x: 1383, y: 178, width: 34, height: 27, kind: .rice),
        Platform(x: 1700, y: 231, width: 34, height: 32, kind: .brick),
        Platform(x: 1734, y: 199, width: 34, height: 64, kind: .brick),
        Platform(x: 1768, y: 167, width: 34, height: 96, kind: .brick)
    ]

    static let ricePositions: [(x: Double, y: Double)] = [
        (124, 224), (297, 224), (473, 186), (496, 181), (578, 226), (702, 217),
        (991, 181), (1022, 180), (1182, 195), (1305, 162), (1488, 184), (1520, 181),
        (1643, 223), (1785, 136), (1890, 220)
    ]

    var collected: Set<Int> = []
    var opened: Set<Int> = []
    var checkpoint = false
    var x: Double = 44
    var y: Double = ShoreRun.floor - 35
    var vy: Double = 0
    var facing: Int = 1
    var grounded = true
    var grace: Double = 0.08
    var jumpBuffer: Double = 0
    var shortJump = false
    var ricePop: RicePop?
    var status: Status = .play
    var crabs: [Crab] = []

    init() {
        restartAtPier()
    }

    mutating func restartAtPier() {
        x = checkpoint ? 1090 : 44
        y = Self.floor - 35
        vy = 0
        facing = 1
        grounded = true
        grace = 0.08
        jumpBuffer = 0
        shortJump = false
        ricePop = nil
        status = .play
        crabs = [(275.0, 320.0), (810.0, 914.0), (1575.0, 1643.0)].map {
            Crab(x: $0.0, min: $0.0, max: $0.1, dir: 1, alive: true)
        }
    }

    var rice: Int { collected.count + opened.count }

    mutating func jump() {
        jumpBuffer = 0.12
        shortJump = false
    }

    mutating func releaseJump() {
        if jumpBuffer > 0 { shortJump = true }
        if vy < -228 { vy = -228 }
    }

    mutating func step(axis: Int) {
        guard status == .play else { return }
        let dt = 1.0 / 60.0
        let w = 22.0
        let h = 35.0
        let oldX = x
        let oldY = y

        if var pop = ricePop {
            pop.frames -= 1
            ricePop = pop.frames > 0 ? pop : nil
        }

        if axis != 0 { facing = axis }
        x = max(0, x + Double(axis) * 172 * dt)

        for p in Self.platforms {
            if oldY + h <= p.y || oldY >= p.y + p.height { continue }
            if oldX + w <= p.x && x + w > p.x { x = p.x - w }
            if oldX >= p.x + p.width && x < p.x + p.width { x = p.x + p.width }
        }

        if jumpBuffer > 0 && grace > 0 {
            vy = shortJump ? -228 : -414
            grace = 0
            jumpBuffer = 0
        }
        jumpBuffer -= dt
        grace -= dt
        vy += 1010 * dt
        y += vy * dt
        grounded = false

        for (i, p) in Self.platforms.enumerated() {
            if x + w <= p.x || x >= p.x + p.width { continue }
            if oldY + h <= p.y && y + h >= p.y && vy >= 0 {
                y = p.y - h
                vy = 0
                grounded = true
                grace = 0.08
            } else if oldY >= p.y + p.height && y <= p.y + p.height && vy < 0 {
                y = p.y + p.height
                vy = 0
                if p.kind == .rice && !opened.contains(i) {
                    opened.insert(i)
                    ricePop = RicePop(x: p.x + p.width / 2, y: p.y - 8, frames: 26)
                }
            }
        }

        for (i, pos) in Self.ricePositions.enumerated() {
            if abs(x + w / 2 - pos.x) < 21 && abs(y + h / 2 - pos.y) < 26 {
                collected.insert(i)
            }
        }

        for i in crabs.indices {
            guard crabs[i].alive else { continue }
            crabs[i].x += crabs[i].dir * 34 * dt
            if crabs[i].x <= crabs[i].min || crabs[i].x >= crabs[i].max {
                crabs[i].dir *= -1
            }
            let cx = crabs[i].x
            if x + w <= cx - 11 || x >= cx + 11 || y + h <= Self.floor - 14 || y >= Self.floor {
                continue
            }
            if oldY + h <= Self.floor - 12 && vy >= 0 {
                crabs[i].alive = false
                vy = -245
                grace = 0
                grounded = false
            } else {
                status = .lost
            }
        }

        if y > 340 { status = .lost }
        if x >= 1082 && grounded { checkpoint = true }
        if x + w >= Self.flag && status == .play { status = .won }
    }
}

// MARK: - WhaleTrain (贪吃鲸)

struct WhaleTrain: Sendable {
    static let cols = 18
    static let rows = 10

    struct GridPoint: Equatable, Hashable, Sendable {
        var x: Int
        var y: Int
    }

    enum Status: Equatable, Sendable {
        case ready, play, won, lost
    }

    var body: [GridPoint]
    var previous: [GridPoint]
    var dir: GridPoint
    var turns: [GridPoint]
    var food: GridPoint?
    var status: Status

    init() {
        let start = [GridPoint(x: 6, y: 5)]
        body = start
        previous = start
        dir = GridPoint(x: 1, y: 0)
        turns = []
        food = GridPoint(x: 8, y: 5)
        status = .ready
    }

    var stepInterval: Double {
        max(0.125, 0.255 - Double(body.count - 1) * 0.008)
    }

    mutating func turn(x: Int, y: Int) {
        guard status == .play || status == .ready else { return }
        let last = turns.last ?? dir
        if (body.count > 1 || !turns.isEmpty) && x == -last.x && y == -last.y { return }
        status = .play
        if (x != last.x || y != last.y) && turns.count < 2 {
            turns.append(GridPoint(x: x, y: y))
        }
    }

    mutating func step() {
        guard status == .play else { return }
        if !turns.isEmpty { dir = turns.removeFirst() }
        let head = GridPoint(x: body[0].x + dir.x, y: body[0].y + dir.y)
        let eating = food == head
        let occupied = eating ? body : Array(body.dropLast())
        if head.x < 0 || head.x >= Self.cols || head.y < 0 || head.y >= Self.rows || occupied.contains(head) {
            status = .lost
            return
        }
        previous = body
        body = [head] + (eating ? body : occupied)
        guard eating else { return }
        let cells = Set(body.map { $0.y * Self.cols + $0.x })
        var free: [Int] = []
        free.reserveCapacity(Self.cols * Self.rows - cells.count)
        for cell in 0..<(Self.cols * Self.rows) where !cells.contains(cell) {
            free.append(cell)
        }
        guard let next = free.randomElement() else {
            status = .won
            food = nil
            return
        }
        food = GridPoint(x: next % Self.cols, y: next / Self.cols)
    }

    func interpolatedPosition(index: Int, progress: Double) -> (x: Double, y: Double) {
        let current = body[index]
        let old = previous[min(index, previous.count - 1)]
        return (
            Double(old.x) + Double(current.x - old.x) * progress,
            Double(old.y) + Double(current.y - old.y) * progress
        )
    }
}

// MARK: - TicTacToe (井字棋)

enum TicTacToe {
    enum Mark: String, Equatable, Sendable {
        case x = "X"
        case o = "O"
    }

    static let lines: [[Int]] = [
        [0, 1, 2], [3, 4, 5], [6, 7, 8],
        [0, 3, 6], [1, 4, 7], [2, 5, 8],
        [0, 4, 8], [2, 4, 6]
    ]

    static func winningLine(_ board: [Mark?]) -> [Int]? {
        lines.first { line in
            guard let a = board[line[0]] else { return false }
            return a == board[line[1]] && a == board[line[2]]
        }
    }

    static func whaleMove(_ board: [Mark?]) -> Int? {
        let order = [4, 0, 2, 6, 8, 1, 3, 5, 7]
        let empty = order.filter { board[$0] == nil }
        for mark in [Mark.o, Mark.x] {
            for i in empty {
                var trial = board
                trial[i] = mark
                if winningLine(trial) != nil { return i }
            }
        }
        return empty.first
    }
}

// MARK: - Reversi (黑白棋)

struct ReversiGame: Sendable {
    var cells: [Int]
    var turn: Int // black = 1, white = -1, finished = 0
    var last: Int
    var flipped: [Int]
    var passed: Int

    init() {
        var grid = Array(repeating: 0, count: 64)
        grid[27] = -1
        grid[36] = -1
        grid[28] = 1
        grid[35] = 1
        cells = grid
        turn = 1
        last = -1
        flipped = []
        passed = 0
    }

    func captures(at index: Int, side: Int) -> [Int] {
        guard side != 0, index >= 0, index < 64, cells[index] == 0 else { return [] }
        var flips: [Int] = []
        let row = index / 8
        let col = index % 8
        for dy in -1...1 {
            for dx in -1...1 {
                if dx == 0 && dy == 0 { continue }
                var x = col + dx
                var y = row + dy
                var ray: [Int] = []
                while x >= 0 && x < 8 && y >= 0 && y < 8 {
                    let i = y * 8 + x
                    let piece = cells[i]
                    if piece != -side {
                        if piece == side { flips.append(contentsOf: ray) }
                        break
                    }
                    ray.append(i)
                    x += dx
                    y += dy
                }
            }
        }
        return flips
    }

    func moves(side: Int? = nil) -> [Int] {
        let active = side ?? turn
        var result: [Int] = []
        for i in 0..<64 where !captures(at: i, side: active).isEmpty {
            result.append(i)
        }
        return result
    }

    @discardableResult
    mutating func play(at index: Int) -> Bool {
        let side = turn
        let flips = captures(at: index, side: side)
        guard !flips.isEmpty else { return false }
        last = index
        flipped = flips
        passed = 0
        cells[index] = side
        for i in flips { cells[i] = side }
        turn = -side
        if moves().isEmpty {
            passed = -side
            turn = moves(side: side).isEmpty ? 0 : side
        }
        return true
    }

    func suggestion() -> Int {
        var best = -1
        var bestScore = -Double.infinity
        let corners: Set<Int> = [0, 7, 56, 63]
        for at in moves() {
            let flips = captures(at: at, side: turn)
            var trial = ReversiGame()
            trial.cells = cells
            trial.cells[at] = turn
            for i in flips { trial.cells[i] = turn }
            let replies = trial.moves(side: -turn)
            var value = Double(flips.count - 2 * replies.count)
            if corners.contains(at) { value += 100 }
            if replies.contains(where: { corners.contains($0) }) { value -= 60 }
            if replies.isEmpty { value += 16 }
            if value > bestScore {
                bestScore = value
                best = at
            }
        }
        return best
    }
}

// MARK: - Gomoku (五子棋)

struct GomokuGame: Sendable {
    let size: Int
    var cells: [Int]
    var turn: Int // 1 = player (black), -1 = whale (white), 0 = finished
    var winner: Int
    var winLine: [Int]
    var last: Int

    init(size: Int = 15) {
        self.size = size
        cells = Array(repeating: 0, count: size * size)
        turn = 1
        winner = 0
        winLine = []
        last = -1
    }

    @discardableResult
    mutating func play(at index: Int) -> Bool {
        guard turn != 0, index >= 0, index < cells.count, cells[index] == 0 else { return false }
        let side = turn
        cells[index] = side
        last = index
        if let line = checkWin(at: index, side: side) {
            winner = side
            winLine = line
            turn = 0
        } else if cells.allSatisfy({ $0 != 0 }) {
            winner = 0
            turn = 0
        } else {
            turn = -side
        }
        return true
    }

    func checkWin(at index: Int, side: Int) -> [Int]? {
        let n = size
        let r = index / n
        let c = index % n
        let dirs = [(1, 0), (0, 1), (1, 1), (1, -1)]
        for (dx, dy) in dirs {
            var line = [index]
            for sign in [-1, 1] {
                var x = c + dx * sign
                var y = r + dy * sign
                while x >= 0 && x < n && y >= 0 && y < n && cells[y * n + x] == side {
                    line.append(y * n + x)
                    x += dx * sign
                    y += dy * sign
                }
            }
            if line.count >= 5 { return line }
        }
        return nil
    }

    func scoreCell(at index: Int, side: Int) -> Double {
        let n = size
        let r = index / n
        let c = index % n
        let dirs = [(1, 0), (0, 1), (1, 1), (1, -1)]
        var total = 0.0
        for (dx, dy) in dirs {
            var count = 1
            var open = 0
            for sign in [-1, 1] {
                var x = c + dx * sign
                var y = r + dy * sign
                while x >= 0 && x < n && y >= 0 && y < n && cells[y * n + x] == side {
                    count += 1
                    x += dx * sign
                    y += dy * sign
                }
                if x >= 0 && x < n && y >= 0 && y < n && cells[y * n + x] == 0 {
                    open += 1
                }
            }
            if count >= 5 { total += 100_000 }
            else if count == 4 && open == 2 { total += 15_000 }
            else if count == 4 && open == 1 { total += 2_200 }
            else if count == 3 && open == 2 { total += 1_800 }
            else if count == 3 && open == 1 { total += 220 }
            else if count == 2 && open == 2 { total += 160 }
            else if count == 2 && open == 1 { total += 24 }
            else if count == 1 && open == 2 { total += 6 }
        }
        return total
    }

    func suggestion(side: Int? = nil) -> Int {
        let active = side ?? turn
        let n = size
        let mid = n / 2
        if cells.allSatisfy({ $0 == 0 }) { return mid * n + mid }
        var candidates: [Int] = []
        for i in 0..<cells.count {
            if cells[i] != 0 { continue }
            let r = i / n
            let c = i % n
            var near = false
            for dr in -2...2 where !near {
                for dc in -2...2 where !near {
                    let rr = r + dr
                    let cc = c + dc
                    if rr >= 0 && rr < n && cc >= 0 && cc < n && cells[rr * n + cc] != 0 {
                        near = true
                    }
                }
            }
            if near { candidates.append(i) }
        }
        if candidates.isEmpty { return cells.firstIndex(of: 0) ?? -1 }
        var best = candidates[0]
        var bestScore = -Double.infinity
        for at in candidates {
            let attack = scoreCell(at: at, side: active)
            let defend = scoreCell(at: at, side: -active)
            let r = at / n
            let c = at % n
            let center = Double(14 - (abs(r - mid) + abs(c - mid)))
            let score = attack * 1.12 + defend + center * 0.5
            if score > bestScore {
                bestScore = score
                best = at
            }
        }
        return best
    }
}

// MARK: - Spoken descriptions (VoiceOver)

/// Plain-text descriptions of board cells for the mini games' accessibility elements.
enum MiniGameDescriptions {
    /// Gomoku coordinate as used in the whale's hints, e.g. index 112 on a 15×15 board → "H8".
    static func gomokuCoordinate(_ index: Int, size: Int = 15) -> String {
        let column = Character(UnicodeScalar(UInt8(65 + index % size)))
        return "\(column)\(1 + index / size)"
    }

    static func ticCell(_ board: [TicTacToe.Mark?], index: Int, hint: Int?) -> String {
        var parts = ["第 \(1 + index / 3) 行第 \(1 + index % 3) 列"]
        switch board[index] {
        case .x: parts.append("你的筷子 ×")
        case .o: parts.append("大肥鱼的水圈 ○")
        case nil: parts.append("空")
        }
        if TicTacToe.winningLine(board)?.contains(index) == true { parts.append("连线") }
        if hint == index { parts.append("大肥鱼建议") }
        return parts.joined(separator: "，")
    }

    static func reversiCell(_ game: ReversiGame, index: Int, hint: Int?) -> String {
        var parts = ["第 \(1 + index / 8) 行第 \(1 + index % 8) 列"]
        switch game.cells[index] {
        case 1: parts.append("黑子（你）")
        case -1: parts.append("白子（大肥鱼）")
        default: parts.append(game.turn == 1 && game.moves().contains(index) ? "空，可落子" : "空")
        }
        if game.last == index { parts.append("最新一手") }
        if hint == index { parts.append("大肥鱼建议") }
        return parts.joined(separator: "，")
    }

    static func gomokuCell(_ game: GomokuGame, index: Int, hint: Int?) -> String {
        var parts = [gomokuCoordinate(index, size: game.size)]
        switch game.cells[index] {
        case 1: parts.append("黑子（你）")
        case -1: parts.append("白子（大肥鱼）")
        default: parts.append("空")
        }
        if game.winLine.contains(index) { parts.append("五连") }
        if game.last == index { parts.append("最新一手") }
        if hint == index { parts.append("大肥鱼建议") }
        return parts.joined(separator: "，")
    }

    static func flightPlane(_ game: FlightChess, plane: Int, selectable: Bool, hint: Int?) -> String {
        var parts = ["你的第 \(plane + 1) 架饭碗飞机"]
        let p = game.progress[FlightChess.player][plane]
        if p < 0 { parts.append("在机库") }
        else if p == FlightChess.goal { parts.append("已到家") }
        else if p > FlightChess.ringSteps { parts.append("回家路第 \(p - FlightChess.ringSteps) 格，离终点 \(FlightChess.goal - p) 步") }
        else { parts.append("航线第 \(p + 1) 格，离终点 \(FlightChess.goal - p) 步") }
        if selectable { parts.append("可以走") }
        if hint == plane { parts.append("大肥鱼建议") }
        return parts.joined(separator: "，")
    }

    static func flightDie(_ game: FlightChess, shown: Int?, busy: Bool) -> String {
        if game.winner != nil { return "骰子，对局已结束" }
        if game.turn == FlightChess.player && game.die == nil && !busy { return "骰子，按下掷骰（空格）" + (shown.map { "，上次 \($0) 点" } ?? "") }
        return "骰子" + (shown.map { "，\($0) 点" } ?? "")
    }
}
