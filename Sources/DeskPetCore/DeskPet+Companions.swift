import AppKit

// Feeding tray, hot keys, power, weather, focus timer, window perch, birthday and companion hooks.
extension DeskPet {
    func wireCompanionsAndTray() {
        feedingTray.onQuickFeed = { [weak self] snack in
            _ = self?.feedPet(snack)
        }
        feedingTray.onDragMove = { [weak self] _, screenPoint in
            guard let self else { return }
            let over = pet.panel.frame.insetBy(dx: -16, dy: -16).contains(screenPoint)
            if over != feedingHoveringPet {
                feedingHoveringPet = over
                if over && !pet.activity.isSleeping && !pet.systemResting {
                    pet.react(.waitForFood)
                }
            }
        }
        feedingTray.onDragCancel = { [weak self] in
            self?.feedingHoveringPet = false
        }
        feedingTray.onDropOnPet = { [weak self] snack, screenPoint in
            guard let self else { return false }
            guard pet.panel.frame.insetBy(dx: -20, dy: -20).contains(screenPoint) else { return false }
            return feedPet(snack)
        }

        hotKeys.onToggleChat = { [weak self] in
            guard let self else { return }
            if chat.isVisible { chat.orderOut(nil) } else { showChat() }
        }
        hotKeys.onScreenshotAsk = { [weak self] in
            self?.screenshotAndAsk()
        }
        hotKeys.onToggleVisibility = { [weak self] in
            self?.togglePetVisibility()
        }
        hotKeys.onToggleFeeding = { [weak self] in
            self?.toggleFeedingTray()
        }

        powerMonitor.onEvent = { [weak self] event in
            guard let self, !pet.systemResting, !pet.activity.isSleeping, miniGames == nil else { return }
            switch event {
            case .lowBattery(let percent):
                pet.react(.yawning)
                if !chat.isVisible {
                    showBubble("电量只剩 \(percent)% 啦，快插上电源，本鲸也要没电了…", kind: .videoSummary)
                }
            case .pluggedIn:
                pet.react(.eatToken)
                if !chat.isVisible {
                    showBubble("插上电啦！本鲸立刻满血复活！", kind: .videoSummary)
                }
            }
        }

        weatherWatch.onUpdate = { [weak self] snapshot in
            self?.library?.weatherSummary = snapshot.summary
        }

        focusTimer.onTick = { [weak self] remaining in
            guard let self else { return }
            focusRemainingText = remaining
            statusMenu.setFocusRemaining(remaining, isBreak: focusTimer.isBreak)
            updateStatusBarBadge()
        }
        focusTimer.onComplete = { [weak self] minutes in
            guard let self else { return }
            self.library?.recordFocusCompleted(minutes: minutes)
            NSSound(named: .init("Glass"))?.play()
            let today = self.library?.focusStats.todayMinutesValue() ?? minutes
            if !pet.systemResting && !pet.activity.isSleeping {
                pet.perform([Activity.celebrate.file, Activity.stretch.file])
                showBubble("完成了 \(minutes) 分钟专注（今日累计 \(today) 分钟）！点菜单栏「休息 5 分钟」一起放松吧～", kind: .videoSummary)
            }
        }
        focusTimer.onBreakComplete = { [weak self] minutes in
            guard let self else { return }
            NSSound(named: .init("Purr"))?.play()
            if !pet.systemResting && !pet.activity.isSleeping {
                pet.react(.wave)
                showBubble("休息 \(minutes) 分钟结束啦，元气满满继续加油！", kind: .videoSummary)
            }
        }
    }

    // MARK: - Feeding & Affection

    @objc func toggleFeedingTray() {
        guard !pet.systemResting else { return }
        if petHidden { togglePetVisibility() }
        if feedingTray.isVisible {
            feedingTray.dismissTray()
            return
        }
        if pet.activity.isSleeping { pet.play(.wake) }
        guard let screen = pet.panel.screen ?? NSScreen.main else { return }
        let aff = (try? getLibrary().affection) ?? AffectionState()
        let trayFrame = feedingTray.present(on: screen.visibleFrame, affection: aff)
        pet.stepAside(from: trayFrame, on: screen.visibleFrame)
    }

    @discardableResult
    func feedPet(_ snack: SnackItem) -> Bool {
        guard !pet.systemResting, !pet.activity.isSleeping else { return false }
        do {
            let lib = try getLibrary()
            let (leveledUp, tier) = try lib.feed(snack)
            if leveledUp {
                pet.perform([snack.activity.file, Activity.spinShow.file])
            } else {
                pet.play(snack.activity)
            }
            pet.spawnAffectionSparkle(text: leveledUp ? "Lv.\(tier.level) ♥" : "+1 ♥")
            let line: String
            if leveledUp {
                line = "亲密度升到 Lv.\(tier.level)「\(tier.title)」啦！解锁：\(tier.perkSummary)"
            } else {
                line = snack.reactionLines.randomElement()!
            }
            if !chat.isVisible {
                showBubble(line, kind: .videoSummary)
            }
            return true
        } catch {
            reportStoreError(error)
            return false
        }
    }

    // MARK: - Focus Pomodoro, Window Perch, Birthday & Companion Hook

    @objc func startFocusPreset(_ sender: NSMenuItem) {
        beginFocus(minutes: sender.tag)
    }

    @objc func startCustomFocus() {
        guard let raw = PetDialog.prompt(
            title: "自定义专注时长",
            message: "请输入专注分钟数（1 至 240 分钟）：",
            placeholder: "例如 30",
            initialValue: "30",
            secure: false,
            confirmTitle: "开始专注",
            cancelTitle: "取消",
            symbol: "timer"
        ) else { return }
        guard let minutes = Int(raw.trimmingCharacters(in: .whitespacesAndNewlines)), (1...240).contains(minutes) else {
            PetToast.shared.show("请输入 1 至 240 之间的整数分钟", isError: true)
            return
        }
        beginFocus(minutes: minutes)
    }

    func beginFocus(minutes: Int) {
        if unprompted { cancelRequest() }
        focusTimer.start(minutes: minutes)
        if !pet.systemResting && !pet.activity.isSleeping {
            pet.play(.writeCode)
            if !chat.isVisible { showBubble("开始 \(minutes) 分钟专注啦，期间本鲸安安静静陪你！", kind: .videoSummary) }
        }
    }

    @objc func startFocusBreak() {
        if petHidden { togglePetVisibility() }
        focusTimer.startBreak(minutes: 5)
        if !pet.systemResting && !pet.activity.isSleeping {
            pet.perform([Activity.stretch.file, Activity.yawning.file])
            showBubble("休息 5 分钟，伸个大懒腰、喝口水看看远方吧～", kind: .videoSummary)
        }
    }

    @objc func stopFocus() {
        guard focusTimer.isActive else { return }
        focusTimer.stop()
        if !chat.isVisible && !pet.systemResting {
            showBubble("已结束专注计时，辛苦啦！", kind: .videoSummary)
        }
    }

    @objc func toggleWindowPerch() {
        if windowPerch.followFrontmostWindow {
            windowPerch.stopFollowingFrontmost()
            watchQuery.invalidate() // Drop an in-flight watch snapshot taken while still following.
            updateWindowPerchMenuItem()
            pet.follow(nil, on: .zero)
            return
        }
        guard !pet.systemResting else { return }
        if pet.activity.isSleeping { pet.play(.wake) }
        // A one-off, user-initiated synchronous snapshot: the menu needs the answer to show the "no window" bubble.
        if windowPerch.startFollowingFrontmost() != nil {
            updateWindowPerchMenuItem()
            watch.nextPoll = .distantPast
            updateWatch()
        } else {
            windowPerch.stopFollowingFrontmost()
            updateWindowPerchMenuItem()
            if !chat.isVisible {
                showBubble("没有找到可以趴上去的普通窗口呢。", kind: .videoSummary)
            }
        }
    }

    func checkBirthday(now: Date = Date()) {
        guard let library, let birthday = library.birthday, birthday.matches(now) else { return }
        let year = Calendar.current.component(.year, from: now)
        guard library.affection.lastBirthdayGreetedYear < year else { return }
        try? library.markBirthdayGreeted(year: year)
        guard !pet.systemResting, !pet.activity.isSleeping else { return }
        pet.perform([Activity.eatLongevityNoodles.file, Activity.openGift.file, Activity.fireworks.file])
        if !chat.isVisible {
            showBubble("生日快乐！！本鲸给你煮了长寿面还准备了烟花，新的一岁继续一起干饭！", kind: .videoSummary)
        }
    }

    @objc func handleCompanionNotification(_ notification: Notification) {
        if let event = CompanionHookEvent.parse(userInfo: notification.userInfo) {
            handleCompanionEvent(event)
        }
    }

    func handleCompanionEvent(_ event: CompanionHookEvent) {
        guard !pet.systemResting, !pet.activity.isSleeping else { return }
        pet.react(event.activity)
        if let message = event.message, !chat.isVisible {
            showBubble(message, kind: .videoSummary)
        }
    }
}
