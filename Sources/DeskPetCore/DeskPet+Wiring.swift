import AppKit

// Connects pet gestures and the chat panel to the app delegate.
extension DeskPet {
    func wirePetAndChat() {
        pet.sleepChanged = { [weak self] sleeping in
            guard let self else { return }
            statusMenu.setSleeping(sleeping)
            if sleeping {
                feedingTray.dismissTray()
                if unprompted { cancelRequest() }
                dismissBubble()
            } else { scheduleGreeting() }
            guard !pet.systemResting else { return }
            do { try store?.set(Data([sleeping ? 1 : 0]), for: "pet.sleeping") }
            catch { reportStoreError(error) }
        }
        pet.chatVisible = { [weak self] in self?.chat.isVisible == true }
        pet.positionLocked = { [weak self] in
            self?.miniGames != nil || self?.chat.isVisible == true || self?.bubble.isVisible == true || self?.feedingTray.isVisible == true
        }
        pet.dailyContext = { [weak self] in
            guard let self else { return (false, false, 1, nil, nil) }
            let frontID = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
            let coding = library?.companion.matches(bundleID: frontID) == true || windowPerch.activeCompanionPID != nil
            return (
                coding: coding,
                focusing: focusTimer.isActive,
                bondLevel: library?.affection.tier.level ?? 1,
                birthday: library?.birthday,
                weather: library?.weatherEnabled == true ? weatherWatch.current?.kind : nil
            )
        }
        pet.refreshThrowSurface = { [weak self] in
            self?.watch.nextPoll = .distantPast
            self?.updateWatch()
        }
        pet.caught = { [weak self] in
            guard let self, canGreet, Date() >= nextCatchRemark else { return }
            nextCatchRemark = Date().addingTimeInterval(600)
            ask(nil, occasion: "刚被用户甩飞又在空中接住了。可以就这一件事吐槽一句。")
        }
        pet.rapidPoked = { [weak self] in
            guard let self, !chat.isVisible, !pet.activity.isSleeping, !pet.systemResting else { return }
            let lines = ["别戳啦！本鲸的尾巴都要炸毛了！", "喂！再戳本鲸就不给你盛饭了！", "哎呀吓一跳！轻点戳嘛～"]
            showBubble(lines.randomElement()!, kind: .videoSummary)
        }
        pet.view.onFileDrop = { [weak self] pasteboard in
            guard let self else { return false }
            showChat()
            return chat.acceptAttachments(pasteboard)
        }
        pet.view.doubleClicked = { [weak self] in
            guard let self else { return }
            if let game = miniGames { game.pat(); return }
            if chat.isVisible { chat.orderOut(nil) } else { showChat() }
        }
        pet.view.onMenu = { [weak self] event in
            guard let self else { return }
            NSMenu.popUpContextMenu(menu, with: event, for: pet.view)
        }
        if !testing { chat.latencySession = requestSession }
        chat.submit = { [weak self] message in
            guard let self else { return }
            ask(message, attachments: chat.attachments)
        }
        if let image = pet.idleClip.image(at: 0)?.cropping(to: CGRect(x: 180, y: 56, width: 408, height: 328)) {
            chat.portrait.image = NSImage(cgImage: image, size: NSSize(width: 204, height: 164))
        }
        chat.synthesize = { [weak self] text in
            guard let self, let key, !key.isEmpty else { throw ExtensionError("请先设置 DeepSeek 密钥。") }
            return try await DeepSeek.speech(text, key: key, session: requestSession)
        }
        chat.retryLast = { [weak self] in
            guard let self, let failedInput else { return }
            ask(failedInput, attachments: requestAttachments)
        }
        chat.stop = { [weak self] in self?.stopAnswer() }
        chat.pickExtensions = { [weak self] in self?.pickExtensions() }
        chat.configure = { [weak self] in self?.setKey() }
        chat.captureScreenshot = { [weak self] in self?.screenshotAndAsk() }
        chat.searchHistory = { [weak self] query in
            guard let self, let store else { return [] }
            do {
                let results = try store.searchMessages(query: query, limit: 80)
                chat.status.stringValue = query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ? "DeepSeek" : "找到 \(results.count) 条匹配记录"
                return results
            } catch {
                reportStoreError(error)
                return []
            }
        }
        chat.exportHistory = { [weak self] in self?.exportChatMarkdown() }
        chat.clearHistory = { [weak self] in self?.clearChatHistory() }
        chat.lookupBiliVideo = { [weak self] bvid in
            try? self?.store?.biliSeenVideo(bvid: bvid)
        }
        chat.setQuickActions([
            ChatQuickAction(title: "刷 B 站", symbol: "play.tv", toolTip: "让大肥鱼现在去刷一轮 B 站并带图推荐", requiresIdleChat: true) { [weak self] in
                self?.ask("帮我刷一轮 B 站，挑几条没看过的好视频并给出链接")
            },
            ChatQuickAction(title: "视频墙", symbol: "rectangle.grid.2x2", toolTip: "打开刷过的 B 站视频卡片墙", requiresIdleChat: false) { [weak self] in
                self?.showBiliWall()
            },
            ChatQuickAction(title: "查余额", symbol: "creditcard", toolTip: "查询 DeepSeek 余额与本机缓存命中率", requiresIdleChat: true) { [weak self] in
                self?.ask(Self.accountQuery)
            },
            ChatQuickAction(title: "防御龙", symbol: "bolt.circle", toolTip: "查询 Codex GPT 剩余配额", requiresIdleChat: true) { [weak self] in
                self?.ask("查一下防御龙现在的能量还剩多少")
            },
            ChatQuickAction(title: "今日日程", symbol: "calendar", toolTip: "查看今天的日历日程和待办", requiresIdleChat: true) { [weak self] in
                self?.ask("帮我看看今天有什么日程和未完成待办")
            },
            ChatQuickAction(title: "总结视频", symbol: "captions.bubble", toolTip: "总结当前 Chrome 正在播放的 B 站视频", requiresIdleChat: true) { [weak self] in
                self?.ask("帮我总结一下当前正在看的视频")
            }
        ])
        chat.status.stringValue = key == nil ? "配置 DeepSeek 密钥后即可聊天" : "DeepSeek 已配置"
        chat.olderMessages = { [weak self] in self?.loadEarlier() }
    }

    // MARK: - Screenshot Ask, Export & Clear History

    @objc func screenshotAndAsk() {
        Task { @MainActor in
            do {
                guard let png = try await ScreenshotCapture.captureInteractivePNG() else { return }
                let attachment = try ChatAttachment(png: png)
                showChat()
                chat.attachments.append(attachment)
                chat.status.stringValue = "截图已添加，输入问题或直接回车发送"
            } catch {
                showChat()
                chat.status.stringValue = error.localizedDescription
            }
        }
    }

    private func exportChatMarkdown() {
        guard let store else { return }
        do {
            let markdown = try store.exportMarkdown()
            let panel = NSSavePanel()
            panel.allowedContentTypes = [.plainText]
            panel.nameFieldStringValue = "蓝色大肥鱼聊天记录.md"
            panel.beginSheetModal(for: chat) { [weak self] result in
                guard result == .OK, let url = panel.url else { return }
                do {
                    try Data(markdown.utf8).write(to: url, options: .atomic)
                    self?.chat.status.stringValue = "已导出聊天记录"
                } catch {
                    self?.chat.status.stringValue = "导出失败：" + error.localizedDescription
                }
            }
        } catch { reportStoreError(error) }
    }

    private func clearChatHistory() {
        guard let store else { return }
        guard PetDialog.confirm(
            title: "清空全部聊天记录？",
            message: "长期记忆、密钥和设置会保留，仅清空历史对话消息。",
            confirmTitle: "清空",
            cancelTitle: "取消",
            symbol: "trash",
            destructive: true
        ) else { return }
        do {
            try store.clearMessages()
            history = []
            oldestMessage = nil
            transcriptBound = nil
            transcriptLoaded = true
            userMessageID = nil
            failedInput = nil
            chat.clearDisplayedMessages()
            chat.status.stringValue = "已清空聊天记录"
            PetToast.shared.show("已清空历史聊天记录", symbol: "trash")
        } catch { reportStoreError(error) }
    }
}
