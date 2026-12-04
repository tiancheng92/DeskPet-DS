import AppKit

extension DeskPet {
    func getLibrary() throws -> ExtensionLibrary {
        if let library { return library }
        guard let store else { throw ExtensionError(storeError ?? "本机数据库不可用。") }
        let loaded = try ExtensionLibrary(store:store)
        library = loaded
        loaded.sizeChanged = { [weak self] percent in
            guard let self else { return }
            pet.resize(percent: percent)
            if !testing && !pet.activity.isSleeping && !pet.systemResting && pet.perch == nil {
                pet.react(.spinShow)
            }
            if chat.isVisible { position(chat) }
            if bubble.isVisible { position(bubble) }
        }
        loaded.attendance.onAlert = { [weak self] in
            guard let self, !testing, !pet.systemResting, !pet.activity.isSleeping, miniGames == nil else { return }
            pet.react(.hurryRun)
        }
        loaded.performanceModeChanged = { [weak self] mode in
            self?.pet.performanceMode = mode
        }
        loaded.autonomyLevelChanged = { [weak self] level in
            self?.pet.autonomyLevel = level
        }
        loaded.hotKeysChanged = { [weak self] config in
            self?.hotKeys.apply(config)
        }
        loaded.weatherChanged = { [weak self] enabled in
            self?.weatherWatch.refreshIfNeeded(enabled: enabled, force: true)
        }
        loaded.anyWindowPerchChanged = { [weak self] enabled in
            guard let self else { return }
            windowPerch.anyWindowThrowEnabled = enabled
            if !enabled {
                watch.nextPoll = .distantPast
                updateWatch()
            }
        }
        loaded.affectionChanged = { [weak self] affection in
            self?.updateBondBadge(affection)
            self?.feedingTray.update(affection: affection)
        }
        loaded.companionChanged = { [weak self] config in
            guard let self else { return }
            if !config.enabled {
                windowPerch.activeCompanionPID = nil
                if !windowPerch.followFrontmostWindow {
                    pet.follow(nil, on: .zero)
                }
            }
            watch.nextPoll = .distantPast
            updateWatch()
        }
        loaded.changed = { [weak self, weak loaded] in
            guard let self, let loaded else { return }
            if let server = selectedServer { selectedServer = loaded.config.servers.first { $0.id == server.id && $0.enabled } }
            if let skill = selectedSkill, !loaded.config.folders.contains(skill.folder) { selectedSkill = nil }
            if activeInput != nil && task != nil && !extensionInstallInProgress { stopAnswer() }
            updateExtensionButton()
        }
        loaded.biliHasAPIKey = { [weak self] in
            guard let key = self?.key else { return false }
            return !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        loaded.biliRunToggle = { [weak self] in
            self?.toggleBiliScrollRun()
        }
        loaded.biliOpenWall = { [weak self] in
            self?.showBiliWall()
        }
        loaded.biliScroll.onRunStarted = { [weak self] in
            guard let self else { return }
            self.biliRunItem?.title = "停止本轮刷 B 站"
            self.updateStatusBarBadge()
            if !self.pet.systemResting && !self.pet.activity.isSleeping && self.miniGames == nil && !self.chat.isVisible {
                self.pet.play(.paceSearch)
            }
        }
        loaded.biliScroll.onRunFinished = { [weak self] outcome in
            guard let self else { return }
            self.biliRunItem?.title = "现在刷一轮 B 站"
            self.updateStatusBarBadge()
            if !outcome.pickedVideos.isEmpty {
                let chatBody = BiliMarkdownExporter.formatChatSummary(
                    videos: outcome.pickedVideos,
                    skippedNoSubtitle: outcome.skippedNoSubtitle,
                    skippedSeen: outcome.skippedSeen,
                    note: outcome.summary
                )
                if let store = self.store, (try? store.complete(chatBody, userID: nil)) == true {
                    self.history.append(Turn(role: "assistant", content: chatBody))
                    if self.history.count > 12 { self.history.removeFirst(self.history.count - 12) }
                    self.chat.append("大肥鱼", chatBody)
                }
            }
            if !self.pet.systemResting && !self.pet.activity.isSleeping && self.miniGames == nil {
                self.pet.react(.celebrate)
                if !self.chat.isVisible {
                    let msg = outcome.pickedVideos.isEmpty
                        ? "本轮 B 站刷完啦，暂时没发现特别值得留存的新视频。"
                        : "本轮 B 站刷完啦，给你挑出 \(outcome.pickedVideos.count) 条新视频！点我打开聊天框或视频墙看看吧～"
                    self.showBubble(msg, kind: .greeting)
                }
            }
        }
        loaded.biliScroll.onRunFailed = { [weak self] errorMsg in
            guard let self else { return }
            self.biliRunItem?.title = "现在刷一轮 B 站"
            self.updateStatusBarBadge()
            if !self.chat.isVisible && !self.pet.systemResting && !self.pet.activity.isSleeping {
                self.showBubble("刷 B 站中断了：\(String(errorMsg.prefix(48)))", kind: .videoSummary)
            }
        }
        loaded.biliScroll.onDMReplied = { [weak self] _ in
            guard let self, !self.chat.isVisible, !self.pet.systemResting, !self.pet.activity.isSleeping else { return }
            self.showBubble("刚在 B 站私信里回复你啦～", kind: .videoSummary)
        }
        loaded.onChatReminderToggle = { [weak self] toggle, value in
            self?.applyChatReminder(toggle, value)
        }
        loaded.onSetDeepSeekKey = { [weak self, weak loaded] in
            self?.setKey()
            loaded?.objectWillChange.send() // refresh the 已配置 / 未配置 badge
        }
        loaded.onStoreError = { [weak self] error in
            self?.reportStoreError(error)
        }
        loaded.onChatFontScaleChange = { [weak self] scale in
            self?.chat.chatFontScale = CGFloat(scale)
            self?.persistChatFontScale(scale)
        }
        loaded.setChatFontScale(Double(chat.chatFontScale))
        // The 更多开关 menu actions call `syncChatReminders()` themselves, so an open pane stays in sync.
        syncChatReminders()
        return loaded
    }

    /// Applies a switch flipped in the 「聊天与提醒」 settings pane through the same actions as the
    /// 更多开关 menu items (which persist and update the menu), then mirrors the resulting state back.
    func applyChatReminder(_ toggle: ChatReminderToggle, _ value: Bool) {
        switch toggle {
        case .chromeWatch: if watch.enabled != value { toggleWatch() }
        case .biliSubtitles: if watch.subtitles != value { toggleSubtitles() }
        case .agendaBubbles: if (agendaItem?.state == .on) != value { toggleAgenda() }
        case .greetingsPaused: if paused != value { togglePause() }
        }
        syncChatReminders()
    }

    /// Mirrors the app's chat & reminder state into the settings model (never triggers the hooks).
    func syncChatReminders() {
        guard let library else { return }
        library.setChatReminder(.chromeWatch, watch.enabled)
        library.setChatReminder(.biliSubtitles, watch.subtitles)
        library.setChatReminder(.agendaBubbles, agendaItem?.state == .on)
        library.setChatReminder(.greetingsPaused, paused)
    }

    @objc func showExtensions() {
        do {
            let library = try getLibrary()
            syncChatReminders()
            if settingsPanel == nil {
                settingsPanel = PetInfoPanel(
                    title: "桌宠设置",
                    heading: "蓝色大肥鱼",
                    size: NSSize(width: 780, height: 600),
                    minSize: ExtensionSettings.minimumWindowSize,
                    content: ExtensionSettings(library: library)
                )
            }
            (settingsPanel as? PetInfoPanel)?.present()
        } catch { PetToast.shared.show(error.localizedDescription, isError: true) }
    }

    @objc func showBiliSettings() {
        do {
            let library = try getLibrary()
            library.tab = 5
            library.biliScroll.reloadFromStore()
            library.biliDraft.sync(from: library.biliScroll.config)
            showExtensions()
        } catch { PetToast.shared.show(error.localizedDescription, isError: true) }
    }

    @objc func showBiliWall() {
        do {
            let library = try getLibrary()
            library.biliScroll.reloadFromStore()
            if biliWallPanel == nil {
                let panel = PetInfoPanel(
                    title: "刷过的 B 站视频墙",
                    heading: "大肥鱼刷 B 站",
                    size: NSSize(width: 820, height: 620),
                    minSize: BiliScrollWallView.minimumWindowSize,
                    content: BiliScrollWallView(
                        manager: library.biliScroll,
                        wallState: biliWallState,
                        onRunToggle: { [weak self] in self?.toggleBiliScrollRun() },
                        onOpenSettings: { [weak self] in self?.showBiliSettings() },
                        onAskPet: { [weak self] video in self?.askAboutBiliVideo(video) }
                    )
                )
                NotificationCenter.default.addObserver(
                    forName: NSWindow.willCloseNotification,
                    object: panel,
                    queue: .main
                ) { [weak self] _ in
                    Task { @MainActor in self?.scheduleBiliCoverTrim() }
                }
                biliWallPanel = panel
            }
            cancelBiliCoverTrim()
            (biliWallPanel as? PetInfoPanel)?.present()
        } catch { PetToast.shared.show(error.localizedDescription, isError: true) }
    }

    @objc func toggleBiliScrollRun() {
        do {
            let library = try getLibrary()
            if library.biliScroll.isRunning {
                library.biliScroll.stopRun()
                biliRunItem?.title = "现在刷一轮 B 站"
                updateStatusBarBadge()
                return
            }
            guard let key, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                showBiliSettings()
                library.biliScroll.feedbackText = "请先在菜单栏「更多开关 → 设置 DeepSeek 密钥…」配置密钥后再刷 B 站。"
                return
            }
            library.biliScroll.startRun(apiKey: key, memories: library.memories)
        } catch { PetToast.shared.show(error.localizedDescription, isError: true) }
    }

    func askAboutBiliVideo(_ video: BiliSeenVideo) {
        showChat()
        guard task == nil else { NSSound.beep(); return }
        let prompt = """
        你之前刷 B 站给我挑了这条视频，帮我再细讲讲它值不值得点开看：
        标题：\(video.title)
        UP 主：\(video.upName)
        BV 号：\(video.bvid)
        档位：\(video.tier.rawValue)
        一句话：\(video.oneLiner)
        理由：\(video.reason)
        """
        ask(prompt)
    }

    func updateExtensionButton() {
        let names = [selectedServer?.name, selectedSkill?.name].compactMap { $0 }
        chat.extensionsButton.title = names.isEmpty ? "扩展" : "扩展 · \(names.count)"
        chat.extensionsButton.toolTip = names.isEmpty ? "选择 MCP 服务和本地技能" : names.joined(separator:"、")
    }

    func pickExtensions() {
        do {
            let config = try getLibrary().config
            let menu = NSMenu()
            func item(_ title: String, _ selector: Selector, _ object: Any? = nil, checked: Bool = false) {
                let i = menu.addItem(withTitle:title, action:selector, keyEquivalent:"")
                i.target = self; i.representedObject = object; i.state = checked ? .on : .off
            }
            menu.addItem(.sectionHeader(title:"MCP 服务"))
            item("不使用 MCP", #selector(pickServer(_:)), checked:selectedServer == nil)
            for server in config.servers where server.enabled {
                item(server.name, #selector(pickServer(_:)), server, checked:selectedServer?.id == server.id)
            }
            menu.addItem(.sectionHeader(title:"本地技能"))
            item("不使用技能", #selector(pickSkill(_:)), checked:selectedSkill == nil)
            for dir in config.folders where dir.enabled {
                do {
                    for skill in try LocalSkill.discover(dir) {
                        item(skill.label, #selector(pickSkill(_:)), skill, checked:selectedSkill?.file == skill.file)
                    }
                } catch { menu.addItem(withTitle:"目录无法读取：" + dir.path, action:nil, keyEquivalent:"").isEnabled = false }
            }
            menu.addItem(.separator())
            item("管理 MCP 与 Skills…", #selector(showExtensions))
            menu.popUp(positioning:nil, at:NSPoint(x:0,y:chat.extensionsButton.bounds.maxY), in:chat.extensionsButton)
        } catch { PetToast.shared.show(error.localizedDescription, isError: true) }
    }
    @objc private func pickServer(_ sender: NSMenuItem) { selectedServer = sender.representedObject as? MCPServer; updateExtensionButton() }
    @objc private func pickSkill(_ sender: NSMenuItem) { selectedSkill = sender.representedObject as? LocalSkill; updateExtensionButton() }

    func approveTool(server: String, tool: String, arguments: String) -> Bool {
        PetDialog.approveTool(server: server, tool: tool, arguments: arguments)
    }
}
