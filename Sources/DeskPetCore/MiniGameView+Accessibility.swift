import AppKit

/// One Core Graphics hit target (toolbar button, resume button or board cell) exposed to VoiceOver.
/// Labels are computed on demand so they always describe the current game state.
/// AppKit queries accessibility on the main thread, hence `MainActor.assumeIsolated`.
final class MiniGameAccessibilityElement: NSAccessibilityElement {
    let target: GameHitTarget
    private weak var view: MiniGameView?

    init(target: GameHitTarget, view: MiniGameView) {
        self.target = target
        self.view = view
        super.init()
        setAccessibilityParent(view)
        setAccessibilityRole(.button)
    }

    override func accessibilityLabel() -> String? {
        let view = view, target = target
        return MainActor.assumeIsolated { view?.accessibilityLabel(for: target) }
    }

    override func accessibilityFrame() -> NSRect {
        let view = view, target = target
        return MainActor.assumeIsolated { view?.screenFrame(of: view?.rect(for: target)) ?? .zero }
    }

    override func isAccessibilityEnabled() -> Bool {
        let view = view, target = target
        return MainActor.assumeIsolated { view?.rect(for: target) != nil }
    }

    override func accessibilityPerformPress() -> Bool {
        let view = view, target = target
        return MainActor.assumeIsolated {
            guard let view, let owner = view.owner, view.rect(for: target) != nil else { return false }
            owner.handleClick(target)
            return true
        }
    }
}

/// Read-only line that summarizes the game state (mode, score/turn and the current hint).
final class MiniGameSummaryElement: NSAccessibilityElement {
    private weak var view: MiniGameView?

    init(view: MiniGameView) {
        self.view = view
        super.init()
        setAccessibilityParent(view)
        setAccessibilityRole(.staticText)
    }

    override func accessibilityValue() -> Any? {
        let view = view
        let summary: String? = MainActor.assumeIsolated { view?.owner?.accessibilitySummary }
        return summary
    }

    override func accessibilityLabel() -> String? {
        "局面"
    }

    override func accessibilityFrame() -> NSRect {
        let view = view
        return MainActor.assumeIsolated {
            guard let view else { return .zero }
            return view.screenFrame(of: view.headerRect.union(view.footerRect))
        }
    }
}

extension MiniGameView {
    override func isAccessibilityElement() -> Bool { true }
    override func accessibilityRole() -> NSAccessibility.Role? { .group }

    override func accessibilityLabel() -> String? {
        guard let owner else { return "大肥鱼的小游戏" }
        return "大肥鱼的小游戏：\(owner.mode.title)"
    }

    override func accessibilityHelp() -> String? {
        owner?.mode.defaultHint
    }

    override func accessibilityChildren() -> [Any]? {
        accessibilityElements()
    }

    /// Converts a rect in view coordinates to screen coordinates for accessibility frames.
    func screenFrame(of rect: CGRect?) -> NSRect {
        guard let rect, let window else { return .zero }
        return window.convertToScreen(convert(rect, to: nil))
    }

    func accessibilityLabel(for target: GameHitTarget) -> String {
        guard let owner else { return "" }
        switch target {
        case .pause: return owner.paused ? "继续（P）" : "暂停（P）"
        case .restart: return "重开"
        case .exit: return "退出小游戏（Esc）"
        case .resume: return owner.overlayResumeText
        case .table: return "球桌。" + (owner.pool?.statusText ?? "") + "。移动指针瞄准，按住蓄力，松开出杆"
        case .spin: return "击球点：" + (owner.pool?.tipText ?? "中杆") + "，拖动选择加塞"
        case .level: return "大肥鱼难度：" + (owner.pool?.level.title ?? "") + "，点按切换"
        case .dice: return MiniGameDescriptions.flightDie(owner.flight, shown: owner.flightShownDie?.value, busy: owner.flightBusy)
        case .cell(let index):
            switch owner.mode {
            case .tic: return MiniGameDescriptions.ticCell(owner.ticBoard, index: index, hint: owner.ticHint)
            case .reversi: return MiniGameDescriptions.reversiCell(owner.reversi, index: index, hint: owner.reversiHint)
            case .gomoku: return MiniGameDescriptions.gomokuCell(owner.gomoku, index: index, hint: owner.gomokuHint)
            case .flight: return MiniGameDescriptions.flightPlane(owner.flight, plane: index, selectable: owner.flightSelectable.contains(index), hint: owner.flightHint)
            case .shore, .snake, .eightBall, .nineBall: return ""
            }
        }
    }

    /// Reads the hint aloud when VoiceOver is running (e.g. where the whale just played).
    func announce(_ text: String) {
        guard !text.isEmpty, NSWorkspace.shared.isVoiceOverEnabled else { return }
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [
            .announcement: text,
            .priority: NSAccessibilityPriorityLevel.medium.rawValue
        ])
    }
}
