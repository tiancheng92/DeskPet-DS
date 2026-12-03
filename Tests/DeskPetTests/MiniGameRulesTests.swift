import Testing
@testable import DeskPetCore

@Suite("原生小游戏规则")
struct MiniGameRulesTests {
    @Test("米饭海岸：完整通关、米饭砖、落海与码头复活、大小跳")
    func shoreRunRules() {
        var run = ShoreRun()
        var jumps: [Double] = [135, 270, 445, 608, 793, 959, 1130, 1233, 1430, 1550, 1662, 1735]
        for _ in 0..<1300 where run.status == .play {
            if let next = jumps.first, run.x >= next, run.grounded {
                run.jump()
                jumps.removeFirst()
            }
            run.step(axis: 1)
        }
        #expect(run.status == .won)
        #expect(run.checkpoint && run.rice > 0)

        run.restartAtPier()
        #expect(run.x == 1090)
        #expect(run.status == .play)

        run.x = 494
        for _ in 0..<80 { run.step(axis: 0) }
        #expect(run.status == .lost)

        var block = ShoreRun()
        block.x = 180
        block.jump()
        for _ in 0..<65 { block.step(axis: 0) }
        #expect(block.opened.count == 1)
        block.jump()
        for _ in 0..<65 { block.step(axis: 0) }
        #expect(block.rice == 1)

        var short = ShoreRun()
        var high = ShoreRun()
        short.jump()
        short.releaseJump()
        high.jump()
        for _ in 0..<16 {
            short.step(axis: 0)
            high.step(axis: 0)
        }
        #expect(short.y - high.y > 30)
    }

    @Test("贪吃鲸：增长、跟游插值、禁止掉头及边界/自身碰撞")
    func whaleTrainRules() {
        var snake = WhaleTrain()
        snake.step()
        #expect(snake.body[0].x == 6)

        snake.turn(x: 1, y: 0)
        snake.step()
        snake.step()
        #expect(snake.body.count == 2)
        if let food = snake.food {
            #expect(!snake.body.contains(food))
        }

        // 禁止 180 度掉头
        snake.turn(x: -1, y: 0)
        snake.step()
        #expect(snake.body[0].x == 9)

        // 连续排队转向
        snake.turn(x: 0, y: -1)
        snake.turn(x: -1, y: 0)
        snake.step()
        snake.step()
        #expect(snake.body[0] == WhaleTrain.GridPoint(x: 8, y: 4))
        #expect(snake.body != snake.previous)

        while snake.status == .play { snake.step() }
        #expect(snake.status == .lost)

        var selfHit = WhaleTrain()
        selfHit.body = [
            .init(x: 4, y: 4), .init(x: 4, y: 5), .init(x: 5, y: 5),
            .init(x: 5, y: 4), .init(x: 5, y: 3)
        ]
        selfHit.turn(x: 1, y: 0)
        selfHit.step()
        #expect(selfHit.status == .lost)
    }

    @Test("井字棋：制胜、封堵与平局判定")
    func ticTacToeRules() {
        var board: [TicTacToe.Mark?] = Array(repeating: nil, count: 9)
        board[0] = .x
        board[1] = .x
        #expect(TicTacToe.whaleMove(board) == 2)

        board[3] = .o
        board[4] = .o
        #expect(TicTacToe.whaleMove(board) == 5)

        board[5] = .o
        #expect(TicTacToe.winningLine(board) == [3, 4, 5])

        let draw: [TicTacToe.Mark?] = [.x, .o, .x, .x, .o, .o, .o, .x, .x]
        #expect(TicTacToe.winningLine(draw) == nil)
    }

    @Test("黑白棋：合法开局、八向翻子、边界校验、停着及完整对局")
    func reversiRules() {
        var othello = ReversiGame()
        #expect(othello.moves() == [19, 26, 37, 44])
        #expect(othello.play(at: 0) == false)
        #expect(othello.play(at: 19) == true)
        #expect(othello.cells[27] == 1)
        #expect(othello.turn == -1)

        var rays = ReversiGame()
        rays.cells = Array(repeating: 0, count: 64)
        for d in [-9, -8, -7, -1, 1, 7, 8, 9] {
            rays.cells[27 + d] = -1
            rays.cells[27 + 2 * d] = 1
        }
        #expect(rays.captures(at: 27, side: 1).count == 8)
        #expect(rays.play(at: 27) == true)
        #expect(rays.turn == 0)

        var edge = ReversiGame()
        edge.cells = Array(repeating: 0, count: 64)
        edge.cells[8] = -1
        edge.cells[9] = 1
        #expect(edge.play(at: 7) == false)

        var pass = ReversiGame()
        pass.cells = Array(repeating: 1, count: 64)
        pass.cells[0] = 0
        pass.cells[3] = 0
        pass.cells[1] = -1
        pass.cells[4] = -1
        #expect(pass.play(at: 0) == true)
        #expect(pass.passed == -1)
        #expect(pass.turn == 1)
        #expect(pass.play(at: 3) == true)
        #expect(pass.turn == 0)
        #expect(pass.cells.allSatisfy { $0 == 1 })

        while othello.turn != 0 {
            #expect(othello.play(at: othello.suggestion()) == true)
        }
        #expect(othello.moves(side: 1).isEmpty && othello.moves(side: -1).isEmpty)
    }

    @Test("五子棋：落子校验、防重复、四连封堵和五子连珠胜负判定")
    func gomokuRules() {
        var g = GomokuGame()
        #expect(g.suggestion() == 112)
        #expect(g.play(at: 112) == true)
        #expect(g.play(at: 112) == false)

        var gWin = GomokuGame()
        for c in 3..<7 { gWin.cells[7 * 15 + c] = 1 }
        gWin.turn = -1
        #expect(gWin.suggestion(side: -1) == 7 * 15 + 7)
        gWin.turn = 1
        #expect(gWin.play(at: 7 * 15 + 7) == true)
        #expect(gWin.winner == 1)
        #expect(gWin.turn == 0)
        #expect(gWin.winLine.count >= 5)
    }

    @Test("棋盘格的 VoiceOver 描述：坐标、棋子、可落子、最新一手与提示")
    func boardCellDescriptions() {
        #expect(MiniGameDescriptions.gomokuCoordinate(0) == "A1")
        #expect(MiniGameDescriptions.gomokuCoordinate(112) == "H8")
        #expect(MiniGameDescriptions.gomokuCoordinate(224) == "O15")

        var tic: [TicTacToe.Mark?] = Array(repeating: nil, count: 9)
        tic[0] = .x; tic[4] = .o
        #expect(MiniGameDescriptions.ticCell(tic, index: 0, hint: nil) == "第 1 行第 1 列，你的筷子 ×")
        #expect(MiniGameDescriptions.ticCell(tic, index: 4, hint: nil) == "第 2 行第 2 列，大肥鱼的水圈 ○")
        #expect(MiniGameDescriptions.ticCell(tic, index: 8, hint: 8) == "第 3 行第 3 列，空，大肥鱼建议")
        tic[1] = .x; tic[2] = .x
        #expect(MiniGameDescriptions.ticCell(tic, index: 2, hint: nil).hasSuffix("连线"))

        var reversi = ReversiGame()
        #expect(MiniGameDescriptions.reversiCell(reversi, index: 19, hint: nil) == "第 3 行第 4 列，空，可落子")
        #expect(MiniGameDescriptions.reversiCell(reversi, index: 0, hint: nil) == "第 1 行第 1 列，空")
        #expect(MiniGameDescriptions.reversiCell(reversi, index: 28, hint: nil) == "第 4 行第 5 列，黑子（你）")
        reversi.play(at: 19)
        #expect(MiniGameDescriptions.reversiCell(reversi, index: 19, hint: nil) == "第 3 行第 4 列，黑子（你），最新一手")

        var gomoku = GomokuGame()
        gomoku.play(at: 112)
        #expect(MiniGameDescriptions.gomokuCell(gomoku, index: 112, hint: nil) == "H8，黑子（你），最新一手")
        #expect(MiniGameDescriptions.gomokuCell(gomoku, index: 113, hint: 113) == "I8，空，大肥鱼建议")
    }
}
