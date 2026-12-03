import AppKit
@testable import DeskPetCore

extension DeskPet {
    @MainActor func checkMiniGames() async throws {
        let games = menu.item(withTitle: "小游戏")!.submenu!
        let home = pet.panel.frame
        func open(_ index: Int) { games.performActionForItem(at: index) }
        open(0)
        let controller = miniGames!, view = controller.canvasView, panel = controller.window!
        precondition(!panel.isOpaque && panel.styleMask.contains(.borderless) && !panel.hasShadow)

        func waitFor(_ label: String, _ condition: @MainActor () -> Bool) async throws {
            for _ in 0..<120 {
                if condition() { return }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
            throw ExtensionError("小游戏未达预期：" + label)
        }
        func key(_ code: UInt16, _ chars: String, _ down: Bool) {
            if panel.firstResponder !== view { panel.makeFirstResponder(view) }
            let event = NSEvent.keyEvent(
                with: down ? .keyDown : .keyUp,
                location: .zero,
                modifierFlags: [],
                timestamp: ProcessInfo.processInfo.systemUptime,
                windowNumber: panel.windowNumber,
                context: nil,
                characters: chars,
                charactersIgnoringModifiers: chars,
                isARepeat: false,
                keyCode: code
            )!
            panel.sendEvent(event)
        }
        func click(_ window: NSWindow, at point: CGPoint) {
            for kind in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                let event = NSEvent.mouseEvent(
                    with: kind,
                    location: point,
                    modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber,
                    context: nil,
                    eventNumber: 1,
                    clickCount: 1,
                    pressure: 1
                )!
                window.sendEvent(event)
            }
        }
        func pat() {
            click(pet.panel, at: pet.panel.convertPoint(fromScreen: CGPoint(x: pet.characterFrame.midX, y: pet.characterFrame.midY)))
        }
        func clickCell(_ index: Int) async throws {
            guard let cellPoint = controller.cellPointInWindow(index: index) else {
                throw ExtensionError("找不到棋盘格：\(index)")
            }
            controller.updateMouse(at: panel.convertPoint(toScreen: cellPoint))
            guard !panel.ignoresMouseEvents else {
                throw ExtensionError("棋盘格未能接收点击：\(index)")
            }
            click(panel, at: cellPoint)
        }

        // 1. 米饭海岸 · 第一关
        try await waitFor("shore ready") { controller.mode == .shore && !controller.paused }
        controller.updateMouse(at: CGPoint(x: panel.frame.minX + 2, y: panel.frame.midY))
        precondition(panel.ignoresMouseEvents)

        key(124, "\u{F703}", true)
        try await waitFor("shore move right") { controller.shore.x > 65 }
        precondition(pet.panel.frame.size != home.size && pet.sprite.xScale < 0)
        pat()
        try await waitFor("shore jump") { controller.shore.y < 215 }
        key(124, "\u{F703}", false)
        key(123, "\u{F702}", true)
        try await waitFor("shore turn left & land") { controller.shore.facing == -1 && controller.shore.grounded }
        precondition(pet.sprite.xScale > 0)
        key(123, "\u{F702}", false)

        // 2. 井字棋
        open(1)
        try await waitFor("tic ready") { controller.mode == .tic && controller.ticBoard.allSatisfy { $0 == nil } }
        precondition(pet.panel.frame == home)
        pat()
        try await waitFor("tic hint center") { controller.ticHint == 4 }
        try await clickCell(0)
        try await waitFor("tic whale reply") { controller.ticBoard[0] == .x && controller.ticBoard[4] == .o }

        // 3. 贪吃鲸
        open(2)
        try await waitFor("snake ready") { controller.mode == .snake && !controller.paused }
        pat()
        try await waitFor("snake grow") { controller.train.body.count == 2 }
        try await waitFor("snake hint below canvas") {
            controller.hintText.contains("又来了一只小鲸") && view.footerRect.minY >= view.stageRect.maxY
        }
        precondition(pet.reaction == .rice && !bubble.isVisible)
        key(126, "\u{F700}", true); key(126, "\u{F700}", false)
        try await waitFor("snake turn up") { controller.train.dir.y == -1 }
        pat()
        try await waitFor("snake pause") { controller.paused }

        // 4. 黑白棋
        open(3)
        try await waitFor("reversi ready") { controller.mode == .reversi && controller.reversi.moves().count == 4 }
        pat()
        try await waitFor("reversi hint") { controller.reversiHint != nil }
        try await clickCell(19)
        try await waitFor("reversi whale reply") {
            controller.reversi.turn == 1 && controller.reversi.cells.filter { $0 != 0 }.count == 6 && controller.reversi.last >= 0
        }
        precondition(pet.panel.frame == home)

        // 5. 五子棋
        open(4)
        try await waitFor("gomoku ready") { controller.mode == .gomoku && controller.gomoku.turn == 1 }
        pat()
        try await waitFor("gomoku hint center") { controller.gomokuHint == 112 }
        try await clickCell(112)
        try await waitFor("gomoku whale reply") {
            controller.gomoku.turn == 1 && controller.gomoku.cells.filter { $0 != 0 }.count == 2
        }
        precondition(pet.panel.frame == home)

        // 6. Esc 退出复位 & 重开
        key(53, "\u{1b}", true)
        for _ in 0..<30 where miniGames != nil { try await Task.sleep(nanoseconds: 50_000_000) }
        guard miniGames == nil, pet.panel.frame == home, pet.gameClick == nil, !bubble.isVisible else {
            throw ExtensionError("游戏退出复位：已关闭=\(miniGames == nil)，原位=\(pet.panel.frame == home)，点击复位=\(pet.gameClick == nil)，气泡收起=\(!bubble.isVisible)")
        }
        open(1)
        precondition(miniGames !== controller)
        miniGames?.close()
        print("通过：纯原生 Swift 桌面小游戏菜单、真实桌宠左右移动和点击跳跃、井字棋落子和求提示、吃饭添鲸、暂停、黑白棋/五子棋求提示及人机落子、退出复位和重开。")
    }
}
