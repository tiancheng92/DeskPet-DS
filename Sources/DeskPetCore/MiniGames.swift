import AppKit
import CoreGraphics

// MARK: - Game Mode & Metadata

enum MiniGameMode: String, CaseIterable, Sendable {
    case shore
    case tic
    case snake
    case reversi
    case gomoku

    var title: String {
        switch self {
        case .shore: return "米饭海岸"
        case .reversi: return "黑白棋"
        case .gomoku: return "五子棋"
        case .tic: return "井字棋"
        case .snake: return "贪吃鲸"
        }
    }

    var defaultHint: String {
        switch self {
        case .shore: return "← → 或 A D 移动，轻点空格小跳，长按高跳。点大肥鱼也能跳。"
        case .reversi: return "你执黑先行。点击带点的空格夹住白子，点大肥鱼可以求提示。"
        case .gomoku: return "你执黑先行，连成五子获胜。点大肥鱼可以求提示。"
        case .tic: return "你用筷子 ×，本鲸用水圈 ○。三子连线获胜。点大肥鱼请她支招。"
        case .snake: return "方向键或 WASD 开游。吃米饭添小鲸，点大肥鱼可暂停。"
        }
    }

    var isBoardGame: Bool {
        self == .tic || self == .reversi || self == .gomoku
    }

    var aspectRatio: CGFloat {
        switch self {
        case .gomoku: return 1.06
        case .reversi: return 1.12
        case .tic: return 1.5
        case .shore: return 720.0 / 224.0
        case .snake: return 720.0 / 400.0
        }
    }

    var preferredWidth: CGFloat {
        switch self {
        case .gomoku: return 540
        case .reversi: return 510
        case .tic: return 370
        case .shore, .snake: return 960
        }
    }
}

// MARK: - Overlay Panel

private final class GameOverlay: NSPanel {
    override var canBecomeKey: Bool { true }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown && event.keyCode == 53 { close(); return }
        super.sendEvent(event)
    }
}

// MARK: - Interactive Target

enum GameHitTarget: Hashable {
    case pause
    case restart
    case exit
    case resume
    case cell(Int)
}

// MARK: - MiniGames Controller

@MainActor
final class MiniGames: NSWindowController, NSWindowDelegate {
    private weak var deskPet: DeskPet?
    let canvasView = MiniGameView()
    private let home: CGRect
    private let desktop: CGRect

    private(set) var mode: MiniGameMode = .shore
    private(set) var shore = ShoreRun()
    private(set) var train = WhaleTrain()
    private(set) var ticBoard: [TicTacToe.Mark?] = Array(repeating: nil, count: 9)
    private(set) var ticThinking = false
    private(set) var ticHint: Int?
    private(set) var reversi = ReversiGame()
    private(set) var reversiHint: Int?
    private(set) var gomoku = GomokuGame()
    private(set) var gomokuHint: Int?
    private(set) var paused = false

    private(set) var hintText = "" {
        didSet {
            // Board games are turn-based, so read the whale's replies and hints aloud for VoiceOver.
            if mode.isBoardGame && hintText != oldValue { canvasView.announce(hintText) }
        }
    }

    /// One-line description of the game state for VoiceOver.
    var accessibilitySummary: String {
        [mode.title, scoreText, hintText].filter { !$0.isEmpty }.joined(separator: "。")
    }
    private(set) var clock: TimeInterval = 0
    private(set) var stepElapsed: TimeInterval = 0
    private var lastFrameTime: TimeInterval = 0
    private var heldKeys: Set<String> = []
    private var replyTask: Task<Void, Never>?
    private var speechTask: Task<Void, Never>?
    private var reversiFlipStarted: TimeInterval = -1
    private var lastPoseStamp: String = ""

    var reversiFlipProgress: CGFloat {
        guard reversiFlipStarted >= 0 else { return 1.0 }
        let dt = ProcessInfo.processInfo.systemUptime - reversiFlipStarted
        return CGFloat(min(1.0, max(0.0, dt / 0.24)))
    }

    var isActionGameEnded: Bool {
        switch mode {
        case .shore: return shore.status == .won || shore.status == .lost
        case .snake: return train.status == .won || train.status == .lost
        case .tic, .reversi, .gomoku: return false
        }
    }

    var showsOverlay: Bool {
        !mode.isBoardGame && (paused || isActionGameEnded)
    }

    var scoreText: String {
        let base: String
        switch mode {
        case .shore:
            base = "米饭 \(shore.rice) 碗" + (shore.checkpoint ? " · 已到中途码头" : "")
        case .snake:
            base = "跟游小鲸 \(train.body.count - 1) 只"
        case .tic:
            if let win = TicTacToe.winningLine(ticBoard) {
                base = ticBoard[win[0]] == .x ? "你赢了！" : "大肥鱼赢了！"
            } else if ticBoard.allSatisfy({ $0 != nil }) {
                base = "平局，再来一盘？"
            } else {
                base = ticThinking ? "大肥鱼在想…" : "轮到你落子"
            }
        case .reversi:
            let black = reversi.cells.filter { $0 == 1 }.count
            let white = reversi.cells.filter { $0 == -1 }.count
            let turn: String
            if reversi.turn == 1 { turn = "轮到你" }
            else if reversi.turn == -1 { turn = "大肥鱼落子" }
            else if black > white { turn = "你赢了" }
            else if white > black { turn = "大肥鱼赢了" }
            else { turn = "平局" }
            base = "黑 \(black) · 白 \(white)　\(turn)"
        case .gomoku:
            let black = gomoku.cells.filter { $0 == 1 }.count
            let white = gomoku.cells.filter { $0 == -1 }.count
            let status: String
            if gomoku.winner == 1 { status = "五子连珠，你赢了！" }
            else if gomoku.winner == -1 { status = "本鲸五连胜！" }
            else if gomoku.turn == 0 { status = "平局，棋盘下满啦！" }
            else if gomoku.turn == 1 { status = "轮到你落黑子" }
            else { status = "大肥鱼落子中…" }
            base = "黑 \(black) · 白 \(white)　\(status)"
        }
        if let badge = deskPet?.library?.miniGameStats.hudBadge(for: mode) {
            return "\(base) · \(badge)"
        }
        return base
    }

    private func notifyGameReward(_ outcome: (leveledUp: Bool, tier: BondTier, grantedBond: Bool)) {
        guard outcome.grantedBond, let deskPet else { return }
        deskPet.pet.spawnAffectionSparkle(text: outcome.leveledUp ? "Lv.\(outcome.tier.level) 升级!" : "+1 ♥")
        if outcome.leveledUp && !deskPet.testing {
            PetToast.shared.show("小游戏战绩解锁亲密度升级：Lv.\(outcome.tier.level)「\(outcome.tier.title)」！", symbol: "heart.fill")
        }
    }

    var overlayResultText: String {
        if paused { return "游戏已暂停" }
        switch mode {
        case .shore:
            if shore.status == .won { return "通关啦！" }
            return shore.y > 340 ? "大肥鱼掉进海里了" : "被螃蟹夹到了"
        case .snake:
            return train.status == .won ? "鲸群排满了海湾！" : "鲸群撞到了！"
        default:
            return ""
        }
    }

    var overlayResumeText: String {
        if paused { return "继续游戏" }
        if mode == .shore && shore.status == .lost {
            return shore.checkpoint ? "从中途码头继续" : "再试一次"
        }
        return "再来一局"
    }

    init(deskPet: DeskPet, desktop: CGRect) {
        self.deskPet = deskPet
        self.desktop = desktop
        home = deskPet.pet.characterFrame
        let panel = GameOverlay(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.title = "大肥鱼的小游戏"
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.hidesOnDeactivate = false
        panel.level = .floating
        panel.collectionBehavior = [.moveToActiveSpace, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.contentView = canvasView
        super.init(window: panel)
        canvasView.owner = self
        panel.delegate = self
    }

    required init?(coder: NSCoder) { nil }

    // MARK: - Open & Choose

    func open(_ name: String) {
        guard let panel = window, let deskPet else { return }
        let selected = MiniGameMode(rawValue: name) ?? .shore
        deskPet.pet.endGamePose()
        deskPet.endGameSpeech()

        let ratio = selected.aspectRatio
        let width = min(selected.preferredWidth, desktop.width, (desktop.height - 92) * ratio)
        let size = CGSize(width: width, height: ceil(width / ratio) + 92)
        let left = home.minX - size.width - 12
        let right = home.maxX + 12
        let beside = right + size.width <= desktop.maxX || left < desktop.minX ? right : left
        let origin = selected == .shore
            ? CGPoint(x: home.midX - width / 2, y: desktop.minY)
            : CGPoint(x: beside, y: home.midY - size.height / 2)
        panel.setFrame(CGRect(origin: bounded(origin, size: size, area: desktop), size: size), display: true)

        choose(selected)

        panel.ignoresMouseEvents = false
        panel.makeKeyAndOrderFront(nil)
        NSApp.activate()
        panel.makeFirstResponder(canvasView)
        deskPet.pet.panel.order(.above, relativeTo: panel.windowNumber)
        updateMouse()
    }

    private func choose(_ nextMode: MiniGameMode) {
        mode = nextMode
        replyTask?.cancel(); replyTask = nil
        speechTask?.cancel(); speechTask = nil
        ticThinking = false
        ticHint = nil
        reversiHint = nil
        gomokuHint = nil
        reversiFlipStarted = -1
        paused = false
        clock = 0
        stepElapsed = 0
        lastFrameTime = 0
        lastPoseStamp = ""
        heldKeys.removeAll()
        hintText = nextMode.defaultHint

        switch nextMode {
        case .shore:
            shore = ShoreRun()
            canvasView.rebuildLayout()
            syncPetPose()
        case .snake:
            train = WhaleTrain()
            canvasView.rebuildLayout()
            syncPetPose()
        case .tic:
            ticBoard = Array(repeating: nil, count: 9)
            canvasView.rebuildLayout()
            speak("你先下，我执圆圈。", action: "think")
        case .reversi:
            reversi = ReversiGame()
            updateReversiHintText()
            canvasView.rebuildLayout()
        case .gomoku:
            gomoku = GomokuGame()
            updateGomokuHintText()
            canvasView.rebuildLayout()
            emitLine("五子棋开局！你先下。", action: "gomoku")
        }
        canvasView.needsDisplay = true
        updateMouse()
    }

    // MARK: - Mouse & Hit-Testing

    func updateMouse(at screenPoint: CGPoint = NSEvent.mouseLocation) {
        guard let panel = window, panel.isVisible else { return }
        let point = canvasView.convert(panel.convertPoint(fromScreen: screenPoint), from: nil)
        let overInteractive = canvasView.updateHover(at: point)
        let ignores = !overInteractive
        if panel.ignoresMouseEvents != ignores {
            panel.ignoresMouseEvents = ignores
        }
    }

    func cellPointInWindow(index: Int) -> CGPoint? {
        guard let rect = canvasView.rect(for: .cell(index)) else { return nil }
        return canvasView.convert(CGPoint(x: rect.midX, y: rect.midY), to: nil)
    }

    // MARK: - Frame Stepping (Driven by DeskPetApp's CADisplayLink)

    func tickFrame(at now: TimeInterval) {
        guard let panel = window, panel.isVisible else { return }

        if mode == .reversi {
            if reversiFlipStarted >= 0 {
                if now - reversiFlipStarted >= 0.24 {
                    reversiFlipStarted = -1
                }
                canvasView.needsDisplay = true
            }
            return
        }

        guard !mode.isBoardGame, !paused else {
            lastFrameTime = 0
            return
        }

        let isPlaying = (mode == .shore && shore.status == .play) || (mode == .snake && train.status == .play)
        guard isPlaying else {
            lastFrameTime = 0
            return
        }

        let delta = lastFrameTime > 0 ? min(max(0, now - lastFrameTime), 0.09) : 0
        lastFrameTime = now
        clock += delta
        stepElapsed += delta

        let step = mode == .shore ? (1.0 / 60.0) : train.stepInterval
        var stateChanged = false
        while stepElapsed >= step {
            if mode == .shore {
                guard shore.status == .play else { break }
                let bowls = shore.rice
                let openedBricks = shore.opened.count
                let wasCheckpoint = shore.checkpoint
                let axis = (heldKeys.contains("right") ? 1 : 0) - (heldKeys.contains("left") ? 1 : 0)
                shore.step(axis: axis)
                if shore.status == .won {
                    speak("到旗子啦！本鲸先盛饭！", action: "jump")
                    if let lib = deskPet?.library {
                        notifyGameReward(lib.updateMiniGameStats { $0.recordShore(rice: shore.rice, won: true).grantBond })
                    }
                    stateChanged = true
                } else if shore.status == .lost {
                    if let lib = deskPet?.library {
                        notifyGameReward(lib.updateMiniGameStats { $0.recordShore(rice: shore.rice, won: false).grantBond })
                    }
                    stateChanged = true
                } else if !wasCheckpoint && shore.checkpoint {
                    speak("码头记住啦，掉下去可以从这里再来。", action: "jump")
                    stateChanged = true
                } else if shore.opened.count > openedBricks {
                    deskPet?.pet.react(.overheadSmash)
                    stateChanged = true
                    if shore.rice > bowls && bowls == 0 { speak("第一碗，归本鲸！", action: "rice") }
                } else if shore.rice > bowls {
                    stateChanged = true
                    if bowls == 0 { speak("第一碗，归本鲸！", action: "rice") }
                }
            } else {
                guard train.status == .play else { break }
                let count = train.body.count
                train.step()
                if train.body.count > count {
                    speak("吃饱啦！又来了一只小鲸。", action: "rice")
                    stateChanged = true
                } else if train.status != .play {
                    if let lib = deskPet?.library {
                        let len = max(0, train.body.count - 1)
                        let won = train.status == .won
                        notifyGameReward(lib.updateMiniGameStats { $0.recordSnake(length: len, won: won).grantBond })
                    }
                    stateChanged = true
                }
            }
            stepElapsed -= step
        }

        if stateChanged {
            canvasView.rebuildLayout()
            updateMouse()
        }
        syncPetPose()
        canvasView.needsDisplay = true
    }

    private func syncPetPose() {
        guard !mode.isBoardGame, let deskPet, let panel = window, panel.isVisible else { return }
        let stage = canvasView.stageRect
        guard stage.width > 0, stage.height > 0 else { return }

        let scale = stage.width / 720.0
        let x: CGFloat
        let y: CGFloat
        let height: CGFloat
        let moving: Bool
        let right: Bool

        if mode == .shore {
            let cam = max(0, min(2122.0 - 720.0, shore.x - 720.0 * 0.30))
            let footY = min(318.0, shore.y + 35.0)
            x = stage.minX + CGFloat(shore.x + 11.0 - cam) * scale
            y = stage.minY + CGFloat(footY - 96.0) * scale
            height = 38.0 * scale
            moving = !paused && shore.status == .play && (!heldKeys.isEmpty || !shore.grounded)
            right = shore.facing > 0
        } else {
            let cell: CGFloat = 38
            let left = (720.0 - CGFloat(WhaleTrain.cols) * cell) / 2
            let top = (400.0 - CGFloat(WhaleTrain.rows) * cell) / 2
            let progress = train.status == .play ? min(1.0, stepElapsed / train.stepInterval) : 1.0
            let head = train.interpolatedPosition(index: 0, progress: progress)
            let hx = left + (CGFloat(head.x) + 0.5) * cell
            let hy = top + (CGFloat(head.y) + 0.5) * cell + cell / 2
            x = stage.minX + hx * scale
            y = stage.minY + hy * scale
            height = (cell - 1) * scale
            moving = !paused && train.status == .play && train.dir.x != 0
            right = train.dir.x > 0
        }

        guard (8...150).contains(height) else { return }
        let stamp = "\(Int(x.rounded())):\(Int(y.rounded())):\(Int(height.rounded())):\(moving):\(right)"
        if stamp != lastPoseStamp {
            lastPoseStamp = stamp
            deskPet.pet.placeInGame(
                foot: CGPoint(x: panel.frame.minX + x, y: panel.frame.maxY - y),
                height: height,
                moving: moving,
                right: right
            )
        }
    }

    // MARK: - Actions & Input

    func pat() {
        window?.makeKeyAndOrderFront(nil)
        window?.makeFirstResponder(canvasView)
        if let deskPet, let window {
            deskPet.pet.panel.order(.above, relativeTo: window.windowNumber)
        }
        switch mode {
        case .reversi:
            hintReversi()
        case .gomoku:
            hintGomoku()
        case .tic:
            guard !ticThinking, TicTacToe.winningLine(ticBoard) == nil, !ticBoard.allSatisfy({ $0 != nil }) else { return }
            let reversed: [TicTacToe.Mark?] = ticBoard.map { $0 == .o ? .x : ($0 == .x ? .o : nil) }
            ticHint = TicTacToe.whaleMove(reversed)
            canvasView.needsDisplay = true
            speak("本鲸会看这格，你来决定。", action: "think")
        case .shore:
            if paused || isActionGameEnded { resume() }
            else { shore.jump() }
        case .snake:
            if paused || isActionGameEnded { resume() }
            else if train.status == .ready { steerTrain(x: 1, y: 0) }
            else { pause(true) }
        }
    }

    func handleClick(_ target: GameHitTarget) {
        switch target {
        case .pause:
            pause(!paused)
        case .restart:
            choose(mode)
        case .exit:
            close()
        case .resume:
            resume()
        case .cell(let idx):
            switch mode {
            case .tic: placeTic(idx)
            case .reversi: if reversi.turn == 1 { playReversi(idx) }
            case .gomoku: if gomoku.turn == 1 { playGomoku(idx) }
            case .shore, .snake: break
            }
        }
    }

    private func direction(for keyCode: UInt16) -> String? {
        switch keyCode {
        case 123, 0: return "left"   // ArrowLeft, A
        case 124, 2: return "right"  // ArrowRight, D
        case 126, 13: return "up"    // ArrowUp, W
        case 125, 1: return "down"   // ArrowDown, S
        default: return nil
        }
    }

    func handleKeyDown(_ event: NSEvent) {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        guard mods.isEmpty else { return }
        if event.keyCode == 53 { close(); return }
        guard !mode.isBoardGame else { return }
        if event.keyCode == 35 { // P
            if !event.isARepeat { pause(!paused) }
            return
        }
        let isSpace = event.keyCode == 49
        let dir = direction(for: event.keyCode)
        guard dir != nil || isSpace else { return }

        if paused || isActionGameEnded {
            if !event.isARepeat && isSpace { resume() }
            return
        }

        if mode == .shore {
            if dir == "left" || dir == "right", let d = dir { heldKeys.insert(d) }
            if !event.isARepeat && (isSpace || dir == "up") { shore.jump() }
        } else if let dir, !event.isARepeat {
            switch dir {
            case "left": steerTrain(x: -1, y: 0)
            case "right": steerTrain(x: 1, y: 0)
            case "up": steerTrain(x: 0, y: -1)
            case "down": steerTrain(x: 0, y: 1)
            default: break
            }
        }
    }

    func handleKeyUp(_ event: NSEvent) {
        if let dir = direction(for: event.keyCode) {
            heldKeys.remove(dir)
        }
        if mode == .shore && !paused && (event.keyCode == 49 || direction(for: event.keyCode) == "up") {
            shore.releaseJump()
        }
    }

    private func steerTrain(x: Int, y: Int) {
        let starting = train.status == .ready
        train.turn(x: x, y: y)
        if starting && train.status == .play {
            let count = train.body.count
            train.step()
            if train.body.count > count {
                speak("吃饱啦！又来了一只小鲸。", action: "rice")
            }
            stepElapsed = 0
            lastFrameTime = ProcessInfo.processInfo.systemUptime
            canvasView.rebuildLayout()
            syncPetPose()
            canvasView.needsDisplay = true
        }
    }

    func pause(_ value: Bool) {
        guard !mode.isBoardGame, !isActionGameEnded, paused != value else { return }
        paused = value
        heldKeys.removeAll()
        lastFrameTime = 0
        canvasView.rebuildLayout()
        syncPetPose()
        canvasView.needsDisplay = true
        updateMouse()
    }

    private func resume() {
        if paused { pause(false); return }
        if mode == .shore && shore.status == .lost {
            shore.restartAtPier()
            lastFrameTime = 0
            stepElapsed = 0
            heldKeys.removeAll()
            canvasView.rebuildLayout()
            syncPetPose()
            canvasView.needsDisplay = true
            updateMouse()
        } else {
            choose(mode)
        }
    }

    // MARK: - Board Game Turns

    private func placeTic(_ i: Int) {
        guard mode == .tic, !ticThinking, ticBoard[i] == nil, TicTacToe.winningLine(ticBoard) == nil else { return }
        ticHint = nil
        ticBoard[i] = .x
        if TicTacToe.winningLine(ticBoard) != nil {
            if let lib = deskPet?.library {
                notifyGameReward(lib.updateMiniGameStats { $0.recordBoard(.tic, playerWon: true, draw: false) })
            }
            canvasView.rebuildLayout()
            canvasView.needsDisplay = true
            speak("哼，这步算你厉害！你赢啦。", action: "frustrated")
            return
        }
        if ticBoard.allSatisfy({ $0 != nil }) {
            if let lib = deskPet?.library {
                _ = lib.updateMiniGameStats { $0.recordBoard(.tic, playerWon: false, draw: true) }
            }
            canvasView.rebuildLayout()
            canvasView.needsDisplay = true
            speak("平局！再来一盘？", action: "jump")
            return
        }
        ticThinking = true
        canvasView.rebuildLayout()
        canvasView.needsDisplay = true
        speak("轮到本鲸了。", action: "think")

        replyTask?.cancel()
        replyTask = Task { @MainActor [weak self] in
            try? await Task.sleep(nanoseconds: 550_000_000)
            guard let self, !Task.isCancelled, self.mode == .tic else { return }
            if let cell = TicTacToe.whaleMove(self.ticBoard) {
                self.ticBoard[cell] = .o
                self.ticThinking = false
                self.canvasView.rebuildLayout()
                self.canvasView.needsDisplay = true
                if TicTacToe.winningLine(self.ticBoard) != nil {
                    if let lib = self.deskPet?.library {
                        _ = lib.updateMiniGameStats { $0.recordBoard(.tic, playerWon: false, draw: false) }
                    }
                    self.speak("本鲸连成三个啦！", action: "celebrate")
                } else if self.ticBoard.allSatisfy({ $0 != nil }) {
                    if let lib = self.deskPet?.library {
                        _ = lib.updateMiniGameStats { $0.recordBoard(.tic, playerWon: false, draw: true) }
                    }
                    self.speak("平局！再来一盘？", action: "jump")
                } else {
                    self.speak(cell == 4 ? "中间这格，本鲸占啦。" : "我放好了，到你啦。", action: "")
                }
            } else {
                self.ticThinking = false
                self.canvasView.needsDisplay = true
            }
        }
    }

    private func updateReversiHintText() {
        let g = reversi
        if g.turn == 0 {
            hintText = "双方都无棋可下，对局结束。"
        } else if g.passed == 1 {
            hintText = "黑棋无棋可下，大肥鱼继续。"
        } else if g.passed == -1 {
            hintText = "本鲸这一轮没地方下，你再下一手。"
        } else if g.last < 0 {
            hintText = mode.defaultHint
        } else if g.turn == -1 {
            hintText = "大肥鱼 · 让我看看，哪边能围住你的黑子？"
        } else {
            hintText = "大肥鱼 · 本鲸下在第 \(1 + g.last / 8) 行第 \(1 + g.last % 8) 列，翻了 \(g.flipped.count) 枚。到你啦！"
        }
    }

    private func playReversi(_ at: Int) {
        guard reversi.play(at: at) else { return }
        reversiHint = nil
        reversiFlipStarted = ProcessInfo.processInfo.systemUptime
        updateReversiHintText()
        canvasView.rebuildLayout()
        canvasView.needsDisplay = true
        updateMouse()

        if reversi.turn == 0 {
            let black = reversi.cells.filter { $0 == 1 }.count
            let white = reversi.cells.filter { $0 == -1 }.count
            if let lib = deskPet?.library {
                notifyGameReward(lib.updateMiniGameStats { $0.recordBoard(.reversi, playerWon: black > white, draw: black == white) })
            }
            let action = black > white ? "frustrated" : (white > black ? "celebrate" : "jump")
            emitLine(scoreText, action: action)
        } else if reversi.turn == -1 {
            emitLine("本鲸想想这一手。", action: "think")
            replyTask?.cancel()
            replyTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 480_000_000)
                guard let self, !Task.isCancelled, self.mode == .reversi, self.reversi.turn == -1 else { return }
                let move = self.reversi.suggestion()
                if move >= 0 { self.playReversi(move) }
            }
        }
    }

    private func hintReversi() {
        guard reversi.turn == 1 else { return }
        let at = reversi.suggestion()
        guard at >= 0 else { return }
        reversiHint = at
        hintText = "大肥鱼 · 我会下在这里，可以翻 \(reversi.captures(at: at, side: 1).count) 枚白子。"
        canvasView.needsDisplay = true
        emitLine(hintText, action: "think")
    }

    private func updateGomokuHintText() {
        let g = gomoku
        if g.winner == 1 {
            hintText = "大肥鱼 · 居然被你连成五个了，不服再来一盘！"
        } else if g.winner == -1 {
            hintText = "大肥鱼 · 五子连珠！本鲸果然棋艺高超！"
        } else if g.last < 0 {
            hintText = mode.defaultHint
        } else if g.turn == -1 {
            hintText = "大肥鱼 · 让我盯紧你的连子…"
        } else {
            hintText = "大肥鱼 · 本鲸落在 \(MiniGameDescriptions.gomokuCoordinate(g.last, size: g.size))，到你啦！"
        }
    }

    private func playGomoku(_ at: Int) {
        guard gomoku.play(at: at) else { return }
        gomokuHint = nil
        updateGomokuHintText()
        canvasView.rebuildLayout()
        canvasView.needsDisplay = true
        updateMouse()

        if gomoku.turn == 0 {
            if let lib = deskPet?.library {
                notifyGameReward(lib.updateMiniGameStats { $0.recordBoard(.gomoku, playerWon: gomoku.winner == 1, draw: gomoku.winner == 0) })
            }
            if gomoku.winner == 1 { emitLine("居然输给你了，气鼓鼓！", action: "frustrated") }
            else if gomoku.winner == -1 { emitLine("五子连珠，本鲸赢啦！", action: "celebrate") }
            else { emitLine("平局！棋逢对手！", action: "jump") }
        } else if gomoku.turn == -1 {
            emitLine("让本鲸算算这一手。", action: "think")
            replyTask?.cancel()
            replyTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 360_000_000)
                guard let self, !Task.isCancelled, self.mode == .gomoku, self.gomoku.turn == -1 else { return }
                let move = self.gomoku.suggestion(side: -1)
                if move >= 0 { self.playGomoku(move) }
            }
        }
    }

    private func hintGomoku() {
        guard gomoku.turn == 1 else { return }
        let at = gomoku.suggestion(side: 1)
        guard at >= 0 else { return }
        gomokuHint = at
        hintText = "大肥鱼 · 本鲸建议你下在 \(MiniGameDescriptions.gomokuCoordinate(at, size: gomoku.size))！"
        canvasView.needsDisplay = true
        emitLine(hintText, action: "think")
    }

    // MARK: - Pet Speech & Reactions

    private func speak(_ text: String, action: String) {
        if mode == .snake || mode == .shore {
            hintText = "大肥鱼 · " + text
            canvasView.needsDisplay = true
            speechTask?.cancel()
            let currentMode = mode
            speechTask = Task { @MainActor [weak self] in
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                guard let self, !Task.isCancelled, self.mode == currentMode else { return }
                self.hintText = currentMode.defaultHint
                self.canvasView.needsDisplay = true
            }
        }
        emitLine(text, action: action)
    }

    private func emitLine(_ line: String, action: String) {
        guard let deskPet else { return }
        switch action {
        case "rice", "think", "jump": deskPet.pet.react(Activity(action))
        case "frustrated": deskPet.pet.react(.gameFrustrated)
        case "celebrate": deskPet.pet.react(.celebrate)
        case "gomoku": deskPet.pet.react(.playGomoku)
        default: break
        }
        if mode == .tic || mode == .gomoku {
            deskPet.gameSpeech(line)
        }
    }

    // MARK: - Window Delegate

    func windowDidResignKey(_ notification: Notification) {
        pause(true)
    }

    func windowWillClose(_ notification: Notification) {
        replyTask?.cancel(); replyTask = nil
        speechTask?.cancel(); speechTask = nil
        deskPet?.pet.gameClick = nil
        deskPet?.pet.endGamePose()
        deskPet?.endGameSpeech()
        deskPet?.miniGames = nil
        deskPet?.invalidateFullScreen()
    }
}

extension DeskPet {
    @objc func openMiniGame(_ sender: NSMenuItem) {
        guard let game = sender.representedObject as? String else { return }
        openMiniGame(named: game)
    }

    func openMiniGame(named game: String) {
        guard !pet.systemResting, let screen = pet.panel.screen ?? NSScreen.main else { return }
        if unprompted { cancelRequest() }
        if pet.activity.isSleeping { pet.play(.wake) }
        if miniGames == nil {
            pet.finishCorner()
            pet.follow(nil, on: .zero)
            pet.settleInPlace()
            miniGames = MiniGames(deskPet: self, desktop: screen.visibleFrame)
        }
        pet.gameClick = { [weak self] in self?.miniGames?.pat() }
        miniGames?.open(game)
    }
}
