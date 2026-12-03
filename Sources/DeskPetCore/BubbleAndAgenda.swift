import AppKit

extension DeskPet {
    /// Hook: when true, clicking any video-summary / notice bubble opens chat with its full text instead of
    /// only dismissing it. Off by default (the self-test expects a click to just dismiss short summaries);
    /// truncated summaries always open chat so the full text stays reachable.
    static var videoSummaryClickOpensChat = false

    func configureBubble() {
        bubble.isOpaque = false
        bubble.backgroundColor = .clear
        bubble.hidesOnDeactivate = false
        bubble.level = .floating
        bubble.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        bubble.hasShadow = true
        bubbleButton.isBordered = false
        bubbleButton.target = self
        bubble.contentView = bubbleButton
    }

    func position(_ panel: NSPanel) {
        guard let screen = pet.panel.screen ?? NSScreen.screens.first else { return }
        if panel === bubble {
            bubbleButton.position(panel, near: gameBubbleVisible ? pet.characterFrame : pet.panel.frame, desktop: screen.visibleFrame)
            return
        }
        chat.fit(to: screen.visibleFrame.size)
        panel.setFrameOrigin(beside(pet.panel.frame, size: panel.frame.size, desktop: screen.visibleFrame))
    }

    func gameSpeech(_ line: String) {
        if !bubble.isVisible || gameBubbleVisible { showBubble(line, kind: .game) }
    }

    func endGameSpeech() {
        if gameBubbleVisible { dismissBubble() }
    }

    @objc func dismissBubble() {
        gameBubbleVisible = false
        bubble.deskPetOrderOutFading()
        bubbleDeadline = .distantFuture
    }

    /// Click on a video-summary / notice bubble: dismiss it, or open chat with the full text when the bubble
    /// had to truncate it (or `videoSummaryClickOpensChat` is on).
    @objc func summaryBubbleClicked() {
        let text = bubbleButton.title
        guard bubbleButton.isTruncated || Self.videoSummaryClickOpensChat else {
            dismissBubble()
            return
        }
        showChat()
        chat.revealReply(text)
    }

    func showBubble(_ text: String, kind: BubbleKind) {
        guard let screen = pet.panel.screen ?? NSScreen.screens.first else { return }
        gameBubbleVisible = kind == .game
        if pet.peeking { return }
        if !gameBubbleVisible { pet.settleInPlace() }
        bubbleButton.show(text, in: bubble, near: gameBubbleVisible ? pet.characterFrame : pet.panel.frame, desktop: screen.visibleFrame)
        let opensChat = bubbleButton.isTruncated || Self.videoSummaryClickOpensChat
        if gameBubbleVisible {
            bubbleButton.action = #selector(dismissBubble)
            bubbleButton.setAccessibilityHelp("收起游戏气泡")
        } else if kind == .videoSummary {
            bubbleButton.action = #selector(summaryBubbleClicked)
            bubbleButton.setAccessibilityHelp(opensChat ? "打开聊天，查看完整内容" : "收起视频总结")
        } else {
            bubbleButton.action = #selector(showChat)
            bubbleButton.setAccessibilityHelp("打开聊天，查看完整消息")
        }
        bubble.deskPetDropFadeGhost()
        if testing {
            bubble.alphaValue = 1
            bubble.orderFrontRegardless()
        } else {
            bubble.deskPetFadeIn()
        }
        bubbleDeadline = Date().addingTimeInterval(gameBubbleVisible ? 2.3 : 60)
        if kind == .greeting { ignored += 1 }
    }

    // MARK: - Agenda Bubbles

    @objc func toggleAgenda() {
        guard let store else { return }
        let enabled = agendaItem.state != .on
        do {
            try store.set(Data([enabled ? 1 : 0]), for: "agenda.enabled")
            agendaItem.state = enabled ? .on : .off
            refreshAgendaBubbles()
            if enabled { checkAgenda() }
            else { agendaItem.toolTip = nil }
            syncChatReminders()
        } catch { reportStoreError(error) }
    }

    private var canShowAgenda: Bool {
        agendaItem.state == .on && !pet.systemResting && !pet.activity.isSleeping && !pet.view.pressed
    }

    func checkAgenda() {
        guard canShowAgenda else { return }
        Task { @MainActor in
            await agendaMonitor.check { [self] notices, status in
                guard agendaItem.state == .on else { return }
                agendaItem.toolTip = status
                presentAgenda(notices)
            }
        }
    }

    func presentAgenda(_ notices: [AgendaNotice], now: Date = Date()) {
        guard canShowAgenda else { return }
        var next = agendaInbox
        if next.add(notices, now: now) {
            saveAgenda(next)
            if !testing && miniGames == nil && pet.perch == nil {
                pet.react(.hurryRun)
            }
        }
    }

    @objc private func dismissAgenda(_ button: SpeechBubble) {
        guard let id = button.identifier?.rawValue else { return }
        var next = agendaInbox
        next.pending.removeAll { $0.key == id }
        saveAgenda(next)
    }

    private func saveAgenda(_ next: AgendaInbox) {
        guard let store else { return }
        do {
            try store.setValue(next, for: "agenda.inbox")
            agendaInbox = next
            refreshAgendaBubbles()
        } catch { reportStoreError(error) }
    }

    @objc func positionAgenda() {
        guard agendaBubbles.isVisible, let screen = pet.panel.screen ?? NSScreen.screens.first else { return }
        if pet.activity == .walk || pet.view.pressed {
            let now = ProcessInfo.processInfo.systemUptime
            guard now - lastAgendaPositionAt >= 1.0 / 30.0 else { return }
            lastAgendaPositionAt = now
        }
        agendaBubbles.position(near: pet.characterFrame, desktop: screen.visibleFrame, avoiding: bubble.isVisible ? bubble.frame : nil)
    }

    @objc func refreshAgendaBubbles() {
        guard agendaItem?.state == .on, !pet.peeking, !pet.systemResting, let screen = pet.panel.screen ?? NSScreen.screens.first else {
            agendaBubbles.deskPetOrderOutFading()
            return
        }
        agendaBubbles.show(agendaInbox.pending, near: pet.characterFrame, desktop: screen.visibleFrame,
                           avoiding: bubble.isVisible ? bubble.frame : nil, target: self, action: #selector(dismissAgenda(_:)))
    }

    @objc func refreshAttendance() { library?.attendance.check() }

    // MARK: - System Sleep & Lock Observation

    static let screenLocked = Notification.Name("com.apple.screenIsLocked")
    static let screenUnlocked = Notification.Name("com.apple.screenIsUnlocked")

    var screenIsLocked: Bool {
        (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool == true
    }

    @objc private func screenLockChanged(_ notification: Notification) {
        setSystemRest(reason: Self.screenLocked, active: notification.name == Self.screenLocked, immediate: false)
    }

    func observeSystemRest(workspace: NotificationCenter, screenLock: NotificationCenter) {
        for (begin, end) in [(NSWorkspace.willSleepNotification, NSWorkspace.didWakeNotification),
                             (NSWorkspace.screensDidSleepNotification, NSWorkspace.screensDidWakeNotification)] {
            for name in [begin, end] {
                let token = workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] event in
                    let isBegin = event.name == begin
                    MainActor.assumeIsolated {
                        self?.setSystemRest(reason: begin, active: isBegin, immediate: true)
                    }
                }
                restObserverTokens.append(token)
            }
        }
        for name in [Self.screenLocked, Self.screenUnlocked] {
            if let distributed = screenLock as? DistributedNotificationCenter {
                distributed.addObserver(self, selector: #selector(screenLockChanged(_:)), name: name, object: nil,
                                        suspensionBehavior: .deliverImmediately)
            } else {
                screenLock.addObserver(self, selector: #selector(screenLockChanged(_:)), name: name, object: nil)
            }
        }
    }

    func setSystemRest(reason: Notification.Name, active: Bool, immediate: Bool) {
        if active {
            guard systemRestReasons.insert(reason).inserted else { return }
            miniGames?.close()
            feedingTray.dismissTray()
            if unprompted { cancelRequest() }
            pendingPerchBubble = nil
            dismissBubble()
            agendaBubbles.deskPetOrderOutFading()
            pet.beginSystemRest(immediate: immediate)
        } else if systemRestReasons.remove(reason) != nil && systemRestReasons.isEmpty {
            if !testing && reason != Self.screenLocked && screenIsLocked {
                systemRestReasons.insert(Self.screenLocked)
                return
            }
            pet.endSystemRest()
            refreshAgendaBubbles()
            library?.attendance.check()
            powerMonitor.poll()
            if !testing { checkBirthday() }
            if chat.isVisible { position(chat) }
        }
    }
}
