import Foundation

/// One game of 8-ball or 9-ball between the player and the whale: aiming, ball in hand, charging the stroke, running
/// the physics, refereeing, and the whale's turns (planned off the main thread).
@MainActor
final class PoolSession {
    enum Phase: Equatable { case aiming, placing, charging, rolling, whaleThinking, whaleAiming, over }

    /// Where the aim line meets the first ball or cushion.
    struct AimPrediction {
        let ghost: Vec2
        let target: Int?
        /// Object ball's departure direction and the cue ball's tangent line (only when a ball is hit).
        let objectDirection: Vec2?
        let cueDirection: Vec2?
    }

    let variant: PoolVariant
    private(set) var physics: PoolPhysics
    private(set) var rules: PoolRules
    var level: PoolLevel
    private(set) var phase: Phase = .aiming
    private(set) var aimAngle = 0.0
    private(set) var tip = CueTip.center
    /// 0…1 stroke strength, for the power bar and how far the cue is drawn back.
    private(set) var power = 0.0
    private(set) var hintShot: PoolShot?
    /// Cue ball position under the pointer while placing ball in hand (nil when the spot is taken).
    private(set) var placingPoint: Vec2?
    private(set) var lastPlacingPointer: Vec2?

    var onHint: ((String) -> Void)?
    var onLine: ((String, String) -> Void)?
    var onGameOver: ((Bool) -> Void)?

    private var chargeStart: TimeInterval = 0
    private var shotBefore: PoolPhysics?
    private var shotEvents: [PoolEvent] = []
    private var lastTick: TimeInterval = 0
    private var whalePlan: (shot: PoolShot, start: TimeInterval, from: Double)?
    private var lastPointer: Vec2?
    private var keyboardAim = false
    private var thinkTask: Task<Void, Never>?
    private var hintTask: Task<Void, Never>?
    /// Balls dropping into a pocket: where they went over the edge, the hole they fall into, when.
    private var falling: [Int: (from: Vec2, to: Vec2, start: TimeInterval)] = [:]
    static let fallDuration = 0.3

    static let chargePeriod = 1.5
    static let playbackSpeed = 1.2

    init(variant: PoolVariant, level: PoolLevel, breaker: Int) {
        self.variant = variant
        self.level = level
        rules = PoolRules(variant: variant, breaker: breaker)
        var rack = PoolRules.rack(variant)
        for i in rack.balls.indices where rack.balls[i].number != 0 {
            rack.balls[i].orientation = .showingNumber(twist: Double.random(in: -0.5...0.5))
        }
        physics = rack
        if let cue = physics.ball(0), let apex = physics.ball(1) { aimAngle = Vec2.angle(apex.position - cue.position) }
    }

    func start() {
        if rules.shooter == PoolRules.whale {
            onHint?("大肥鱼先开球…")
            beginWhaleTurn()
        } else {
            phase = .aiming
            onHint?("你开球！移动鼠标瞄准，按住鼠标蓄力，松开出杆。")
        }
    }

    func cancel() {
        thinkTask?.cancel()
        hintTask?.cancel()
    }

    var isPlayersTurn: Bool { rules.shooter == PoolRules.player && rules.winner == nil }
    var cuePosition: Vec2? { physics.ball(0).flatMap { $0.pocketed ? nil : $0.position } }
    var aimDirection: Vec2 { Vec2.unit(angle: aimAngle) }

    static func speed(forPower p: Double) -> Double { 250 + 8250 * pow(max(0, min(1, p)), 1.6) }
    static func power(forSpeed s: Double) -> Double { min(1, pow(max(0, (s - 250) / 8250), 1 / 1.6)) }

    // MARK: Frame

    func tick(now: TimeInterval, pointer: Vec2?) {
        let dt = lastTick > 0 ? min(0.05, max(0, now - lastTick)) : 0
        lastTick = now
        switch phase {
        case .aiming:
            if let pointer, let cue = cuePosition {
                let moved = lastPointer.map { ($0 - pointer).length > (keyboardAim ? 18 : 0.5) } ?? true
                if moved && (pointer - cue).length > physics.spec.ballRadius * 0.6 {
                    keyboardAim = false
                    aimAngle = Vec2.angle(pointer - cue)
                    lastPointer = pointer
                }
            }
        case .placing:
            lastPlacingPointer = pointer
            if let pointer {
                let r = physics.spec.ballRadius
                let p = Vec2(x: min(max(pointer.x, r), physics.spec.width - r), y: min(max(pointer.y, r), physics.spec.height - r))
                placingPoint = physics.canPlaceCue(at: p) ? p : nil
            } else {
                placingPoint = nil
            }
        case .charging:
            let t = (now - chargeStart) / Self.chargePeriod
            let phaseInCycle = t.truncatingRemainder(dividingBy: 2)
            power = phaseInCycle <= 1 ? phaseInCycle : 2 - phaseInCycle
        case .rolling:
            let events = physics.advance(dt * Self.playbackSpeed)
            shotEvents += events
            for case .pocketed(let n) in events {
                guard let ball = physics.ball(n),
                      let pocket = physics.spec.pockets.min(by: { ($0.holeCenter - ball.position).length < ($1.holeCenter - ball.position).length })
                else { continue }
                falling[n] = (ball.position, pocket.holeCenter, now)
            }
            if !physics.isMoving { finishShot() }
        case .whaleAiming:
            guard let plan = whalePlan else { break }
            let e = now - plan.start
            let target = Vec2.angle(plan.shot.direction)
            var delta = (target - plan.from).truncatingRemainder(dividingBy: 2 * .pi)
            if delta > .pi { delta -= 2 * .pi } else if delta < -.pi { delta += 2 * .pi }
            let aimT = min(1, e / 0.9)
            let eased = aimT * aimT * (3 - 2 * aimT)
            aimAngle = plan.from + delta * eased
            tip = plan.shot.tip
            power = e > 0.9 ? min(1, (e - 0.9) / 0.45) * Self.power(forSpeed: plan.shot.speed) : 0
            if e >= 1.45 {
                whalePlan = nil
                aimAngle = target
                shoot(speed: plan.shot.speed, tip: plan.shot.tip, direction: plan.shot.direction)
            }
        case .whaleThinking, .over:
            break
        }
    }

    /// Balls still on their way into a pocket: position, size factor and opacity.
    func fallingBalls(at now: TimeInterval) -> [(number: Int, position: Vec2, scale: Double, alpha: Double)] {
        falling.compactMap { number, fall in
            let t = (now - fall.start) / Self.fallDuration
            guard t >= 0, t < 1 else { return nil }
            let eased = 1 - (1 - t) * (1 - t)
            return (number, fall.from + (fall.to - fall.from) * eased, 1 - 0.38 * t, 1 - t * t)
        }
    }

    func hasFallingBalls(at now: TimeInterval) -> Bool {
        falling = falling.filter { now - $0.value.start < Self.fallDuration }
        return !falling.isEmpty
    }

    // MARK: Player input

    func pointerDown(at point: Vec2?) {
        guard isPlayersTurn else { return }
        switch phase {
        case .placing:
            guard let spot = placingPoint ?? point.flatMap({ physics.canPlaceCue(at: $0) ? $0 : nil }) else { return }
            physics.placeCue(at: spot)
            rules.placedCueBall()
            placingPoint = nil
            phase = .aiming
            lastPointer = nil
            onHint?("母球放好了，瞄准出杆吧。")
        case .aiming:
            startCharge()
        default:
            break
        }
    }

    func pointerUp() {
        if phase == .charging { release() }
    }

    func startCharge() {
        guard isPlayersTurn, phase == .aiming, cuePosition != nil else { return }
        hintShot = nil
        chargeStart = ProcessInfo.processInfo.systemUptime
        power = 0
        phase = .charging
    }

    func release() {
        guard phase == .charging else { return }
        guard power > 0.02 else { phase = .aiming; power = 0; return }
        shoot(speed: Self.speed(forPower: power), tip: tip, direction: aimDirection)
    }

    func nudgeAim(by radians: Double) {
        guard isPlayersTurn, phase == .aiming else { return }
        keyboardAim = true
        aimAngle += radians
    }

    func setTip(_ value: CueTip) {
        guard isPlayersTurn, phase == .aiming || phase == .placing else { return }
        tip = value.clamped
    }

    func requestHint() {
        guard isPlayersTurn, phase == .aiming else {
            if phase == .placing { onHint?("先把母球放到台面上。") }
            return
        }
        let table = physics, rules = rules
        onHint?("让本鲸看看…")
        hintTask?.cancel()
        hintTask = Task { [weak self] in
            let shot = await Task.detached(priority: .userInitiated) { PoolAI.bestShot(table: table, rules: rules, level: .normal) }.value
            guard let self, !Task.isCancelled, self.phase == .aiming, self.isPlayersTurn else { return }
            self.hintShot = shot
            self.aimAngle = Vec2.angle(shot.direction)
            self.keyboardAim = true
            self.tip = shot.tip
            let force = Self.power(forSpeed: shot.speed)
            let strength = force < 0.3 ? "轻一点" : (force < 0.6 ? "中等力度" : "用力")
            self.onHint?("大肥鱼 · 本鲸瞄好啦，" + strength + "打出去试试。")
        }
    }

    // MARK: Shots

    private func shoot(speed: Double, tip: CueTip, direction: Vec2) {
        shotBefore = physics
        shotEvents = []
        physics.strike(direction: direction, speed: speed, tip: tip)
        power = 0
        phase = .rolling
        lastTick = 0
    }

    private func finishShot() {
        guard let before = shotBefore else { return }
        let side = rules.shooter
        let record = PoolShotRecord(events: shotEvents)
        var after = physics
        let groupsBefore = rules.groups
        let outcome = rules.judge(record, before: before, after: &after)
        physics = after
        shotBefore = nil
        let mine = side == PoolRules.player
        let potted = record.objectBallsPocketed
        switch outcome {
        case .win(let winner, let reason):
            phase = .over
            let playerWon = winner == PoolRules.player
            onHint?((playerWon ? "你赢了！" : "大肥鱼赢了！") + reason + "。点「重开」再来一局。")
            onLine?(playerWon ? "哼，这局算你厉害！" : "一杆收台，本鲸赢啦！", playerWon ? "frustrated" : "celebrate")
            onGameOver?(playerWon)
            return
        case .foul(let reason):
            onHint?("犯规：\(reason)。" + (mine ? "大肥鱼拿到自由球。" : "你拿到自由球，点台面放母球。"))
            onLine?(mine ? "嘿嘿，自由球归本鲸了！" : "呜，犯规了…", mine ? "celebrate" : "frustrated")
        case .continueTurn:
            if variant == .eightBall, groupsBefore[side] == nil, let group = rules.groups[side] {
                onHint?((mine ? "你打" : "大肥鱼打") + group.title + "，" + (mine ? "继续！" : "本鲸继续！"))
            } else {
                onHint?(potted.isEmpty ? "继续击球。" : (mine ? "好球！\(potted.map { "\($0) 号" }.joined(separator: "、"))进袋，继续。" : "本鲸进了 \(potted.map { "\($0) 号" }.joined(separator: "、"))，继续！"))
            }
            if !mine, !potted.isEmpty { onLine?("进啦！", "rice") }
        case .switchTurn:
            onHint?(mine ? "没进，轮到大肥鱼。" : "本鲸没进，轮到你！")
        }
        if rules.shooter == PoolRules.player {
            beginPlayerTurn()
        } else {
            beginWhaleTurn()
        }
    }

    private func beginPlayerTurn() {
        hintShot = nil
        lastPointer = nil
        keyboardAim = false
        tip = .center
        phase = rules.ballInHand ? .placing : .aiming
    }

    private func beginWhaleTurn() {
        phase = .whaleThinking
        tip = .center
        let table = physics, rules = rules, level = level
        let started = ProcessInfo.processInfo.systemUptime
        thinkTask?.cancel()
        thinkTask = Task { [weak self] in
            let shot = await Task.detached(priority: .userInitiated) {
                var rng = SystemRandomNumberGenerator()
                return PoolAI.chooseShot(table: table, rules: rules, level: level, rng: &rng)
            }.value
            let wait = 0.7 - (ProcessInfo.processInfo.systemUptime - started)
            if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000)) }
            guard let self, !Task.isCancelled, self.phase == .whaleThinking else { return }
            if let spot = shot.cuePlacement, self.rules.ballInHand {
                self.physics.placeCue(at: self.physics.canPlaceCue(at: spot) ? spot : (PoolAI.bestPlacements(table: self.physics, rules: self.rules).first ?? physics.spec.headSpot))
                self.rules.placedCueBall()
            }
            self.whalePlan = (shot, ProcessInfo.processInfo.systemUptime, self.aimAngle)
            self.phase = .whaleAiming
        }
    }

    // MARK: Aim assist

    func predictAim(direction: Vec2? = nil) -> AimPrediction? {
        guard let cue = cuePosition else { return nil }
        let d = (direction ?? aimDirection).normalized
        let r = physics.spec.ballRadius
        var best: (t: Double, ball: PoolBall)?
        for ball in physics.balls where ball.number != 0 && !ball.pocketed {
            let rel = ball.position - cue
            let along = rel.dot(d)
            guard along > 0 else { continue }
            let perp2 = rel.dot(rel) - along * along
            let reach = 4 * r * r
            guard perp2 < reach else { continue }
            let t = along - (reach - perp2).squareRoot()
            if t > 0, best == nil || t < best!.t { best = (t, ball) }
        }
        // Distance to the cushion line the ball's centre can reach.
        var wall = Double.infinity
        if d.x > 0 { wall = min(wall, (physics.spec.width - r - cue.x) / d.x) }
        if d.x < 0 { wall = min(wall, (r - cue.x) / d.x) }
        if d.y > 0 { wall = min(wall, (physics.spec.height - r - cue.y) / d.y) }
        if d.y < 0 { wall = min(wall, (r - cue.y) / d.y) }
        if let best, best.t < wall {
            let ghost = cue + d * best.t
            let objectDir = (best.ball.position - ghost).normalized
            let tangent = d - objectDir * d.dot(objectDir)
            return AimPrediction(ghost: ghost, target: best.ball.number, objectDirection: objectDir,
                                 cueDirection: tangent.length > 0.02 ? tangent.normalized : nil)
        }
        return AimPrediction(ghost: cue + d * max(0, wall), target: nil, objectDirection: nil, cueDirection: nil)
    }

    // MARK: Status

    var statusText: String {
        let turn: String
        switch phase {
        case .over: turn = rules.winner == PoolRules.player ? "你赢了！" : "大肥鱼赢了"
        case .whaleThinking: turn = "大肥鱼思考中…"
        case .whaleAiming: turn = "大肥鱼出杆"
        case .rolling: turn = rules.shooter == PoolRules.player ? "看球…" : "大肥鱼击球中"
        case .placing: turn = "你的自由球"
        case .aiming, .charging: turn = "轮到你"
        }
        switch variant {
        case .eightBall:
            if rules.isOpenTable { return "开放球局　" + turn }
            let mine = rules.groups[PoolRules.player].map { "\($0.title) 剩 \(rules.remaining(PoolRules.player, on: physics) ?? 0)" } ?? ""
            let theirs = rules.groups[PoolRules.whale].map { "\($0.title) 剩 \(rules.remaining(PoolRules.whale, on: physics) ?? 0)" } ?? ""
            return "你 \(mine) · 大肥鱼 \(theirs)　\(turn)"
        case .nineBall:
            let lowest = rules.legalTargets(on: physics).first.map { "目标 \($0) 号球" } ?? ""
            return "\(lowest)　\(turn)"
        }
    }

    /// Changes whenever something visible changes while the balls are still (so idle frames skip redrawing).
    var frameKey: String {
        let place = placingPoint.map { "\(Int($0.x)),\(Int($0.y))" } ?? lastPlacingPointer.map { "x\(Int($0.x)),\(Int($0.y))" } ?? "-"
        return "\(phase)|\(aimAngle)|\(power)|\(tip.x),\(tip.y)|\(place)|\(hintShot != nil)|\(level)"
    }

    /// Tip description for the spin widget.
    var tipText: String {
        var parts: [String] = []
        if tip.y > 0.2 { parts.append("高杆") } else if tip.y < -0.2 { parts.append("低杆") }
        if tip.x > 0.2 { parts.append("右塞") } else if tip.x < -0.2 { parts.append("左塞") }
        return parts.isEmpty ? "中杆" : parts.joined(separator: "·")
    }
}
