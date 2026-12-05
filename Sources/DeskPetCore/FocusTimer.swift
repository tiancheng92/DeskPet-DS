import Foundation

struct FocusStats: Codable, Equatable, Sendable {
    var totalMinutes = 0
    var totalSessions = 0
    var todayMinutes = 0
    var lastDay = ""

    mutating func record(minutes: Int, now: Date = Date()) {
        guard minutes > 0 else { return }
        let day = AffectionState.dayKey(now)
        if lastDay != day {
            lastDay = day
            todayMinutes = 0
        }
        totalMinutes += minutes
        totalSessions += 1
        todayMinutes += minutes
    }

    func todayMinutesValue(now: Date = Date()) -> Int {
        lastDay == AffectionState.dayKey(now) ? todayMinutes : 0
    }
}

struct MiniGameStats: Codable, Equatable, Sendable {
    var shoreBestRice = 0
    var shoreClears = 0
    var snakeBestLength = 0
    var ticWins = 0
    var ticLosses = 0
    var ticDraws = 0
    var reversiWins = 0
    var reversiLosses = 0
    var reversiDraws = 0
    var gomokuWins = 0
    var gomokuLosses = 0
    var gomokuDraws = 0
    var flightWins = 0
    var flightLosses = 0
    var eightBallWins = 0
    var eightBallLosses = 0
    var nineBallWins = 0
    var nineBallLosses = 0
    var lastRewardDay = ""
    var todayRewardCount = 0

    static let maxDailyBondRewards = 3

    mutating func consumeDailyBondReward(now: Date = Date()) -> Bool {
        let day = AffectionState.dayKey(now)
        if lastRewardDay != day {
            lastRewardDay = day
            todayRewardCount = 0
        }
        guard todayRewardCount < Self.maxDailyBondRewards else { return false }
        todayRewardCount += 1
        return true
    }

    mutating func recordShore(rice: Int, won: Bool, now: Date = Date()) -> (newRecord: Bool, grantBond: Bool) {
        let newBest = rice > shoreBestRice
        if newBest { shoreBestRice = rice }
        if won { shoreClears += 1 }
        let grant = (won || (newBest && rice >= 5)) && consumeDailyBondReward(now: now)
        return (newBest, grant)
    }

    mutating func recordSnake(length: Int, won: Bool, now: Date = Date()) -> (newRecord: Bool, grantBond: Bool) {
        let newBest = length > snakeBestLength
        if newBest { snakeBestLength = length }
        let grant = (won || (newBest && length >= 4)) && consumeDailyBondReward(now: now)
        return (newBest, grant)
    }

    mutating func recordBoard(_ mode: MiniGameMode, playerWon: Bool, draw: Bool, now: Date = Date()) -> Bool {
        switch mode {
        case .tic:
            if draw { ticDraws += 1 } else if playerWon { ticWins += 1 } else { ticLosses += 1 }
        case .reversi:
            if draw { reversiDraws += 1 } else if playerWon { reversiWins += 1 } else { reversiLosses += 1 }
        case .gomoku:
            if draw { gomokuDraws += 1 } else if playerWon { gomokuWins += 1 } else { gomokuLosses += 1 }
        case .flight:
            if playerWon { flightWins += 1 } else { flightLosses += 1 }
        case .eightBall:
            if playerWon { eightBallWins += 1 } else { eightBallLosses += 1 }
        case .nineBall:
            if playerWon { nineBallWins += 1 } else { nineBallLosses += 1 }
        default:
            return false
        }
        return playerWon && consumeDailyBondReward(now: now)
    }

    func hudBadge(for mode: MiniGameMode) -> String? {
        switch mode {
        case .shore:
            return shoreBestRice > 0 ? "最佳 \(shoreBestRice) 碗" + (shoreClears > 0 ? " · 通关 \(shoreClears) 次" : "") : nil
        case .snake:
            return snakeBestLength > 0 ? "最高 \(snakeBestLength) 只" : nil
        case .tic:
            let total = ticWins + ticLosses + ticDraws
            return total > 0 ? "战绩 \(ticWins)胜 \(ticLosses)负 \(ticDraws)平" : nil
        case .reversi:
            let total = reversiWins + reversiLosses + reversiDraws
            return total > 0 ? "战绩 \(reversiWins)胜 \(reversiLosses)负 \(reversiDraws)平" : nil
        case .gomoku:
            let total = gomokuWins + gomokuLosses + gomokuDraws
            return total > 0 ? "战绩 \(gomokuWins)胜 \(gomokuLosses)负 \(gomokuDraws)平" : nil
        case .flight:
            return flightWins + flightLosses > 0 ? "战绩 \(flightWins)胜 \(flightLosses)负" : nil
        case .eightBall:
            return eightBallWins + eightBallLosses > 0 ? "战绩 \(eightBallWins)胜 \(eightBallLosses)负" : nil
        case .nineBall:
            return nineBallWins + nineBallLosses > 0 ? "战绩 \(nineBallWins)胜 \(nineBallLosses)负" : nil
        }
    }

    var totalWinsAndClears: Int {
        shoreClears + ticWins + reversiWins + gomokuWins
    }
}

extension MiniGameStats {
    /// Missing keys keep their defaults, so stats saved before a game existed (or a counter was added) still load
    /// instead of failing to decode and resetting every record.
    init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func load(_ key: CodingKeys, _ value: inout Int) throws { value = try c.decodeIfPresent(Int.self, forKey: key) ?? value }
        try load(.shoreBestRice, &shoreBestRice)
        try load(.shoreClears, &shoreClears)
        try load(.snakeBestLength, &snakeBestLength)
        try load(.ticWins, &ticWins)
        try load(.ticLosses, &ticLosses)
        try load(.ticDraws, &ticDraws)
        try load(.reversiWins, &reversiWins)
        try load(.reversiLosses, &reversiLosses)
        try load(.reversiDraws, &reversiDraws)
        try load(.gomokuWins, &gomokuWins)
        try load(.gomokuLosses, &gomokuLosses)
        try load(.gomokuDraws, &gomokuDraws)
        try load(.flightWins, &flightWins)
        try load(.flightLosses, &flightLosses)
        try load(.eightBallWins, &eightBallWins)
        try load(.eightBallLosses, &eightBallLosses)
        try load(.nineBallWins, &nineBallWins)
        try load(.nineBallLosses, &nineBallLosses)
        try load(.todayRewardCount, &todayRewardCount)
        lastRewardDay = try c.decodeIfPresent(String.self, forKey: .lastRewardDay) ?? lastRewardDay
    }
}

@MainActor
final class FocusTimer {
    enum Phase: Equatable {
        case focus
        case rest
    }

    private(set) var endDate: Date?
    private(set) var plannedMinutes = 0
    private(set) var phase: Phase = .focus
    private var timer: Timer?
    var onTick: ((String?) -> Void)?
    var onComplete: ((Int) -> Void)?
    var onBreakComplete: ((Int) -> Void)?

    var isActive: Bool { endDate != nil }
    var isBreak: Bool { isActive && phase == .rest }

    func remainingSeconds(at now: Date = Date()) -> Int {
        guard let endDate else { return 0 }
        return max(0, Int(ceil(endDate.timeIntervalSince(now))))
    }

    func formattedRemaining(at now: Date = Date()) -> String? {
        guard endDate != nil else { return nil }
        let sec = remainingSeconds(at: now)
        return String(format: "%02d:%02d", sec / 60, sec % 60)
    }

    func start(minutes: Int, now: Date = Date()) {
        start(minutes: minutes, phase: .focus, now: now)
    }

    func startBreak(minutes: Int = 5, now: Date = Date()) {
        start(minutes: minutes, phase: .rest, now: now)
    }

    private func start(minutes: Int, phase: Phase, now: Date) {
        stop()
        let clamped = min(240, max(1, minutes))
        self.phase = phase
        plannedMinutes = clamped
        endDate = now.addingTimeInterval(Double(clamped * 60))
        onTick?(formattedRemaining(at: now))
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.check()
            }
        }
        t.tolerance = 0.2
        RunLoop.main.add(t, forMode: .common)
        timer = t
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        endDate = nil
        plannedMinutes = 0
        phase = .focus
        onTick?(nil)
    }

    func check(now: Date = Date()) {
        guard let endDate else { return }
        if now >= endDate {
            let minutes = plannedMinutes
            let finishedPhase = phase
            stop()
            if finishedPhase == .rest {
                onBreakComplete?(minutes)
            } else {
                onComplete?(minutes)
            }
        } else {
            onTick?(formattedRemaining(at: now))
        }
    }
}
