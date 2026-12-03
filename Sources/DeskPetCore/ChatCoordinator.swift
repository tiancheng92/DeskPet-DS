import AppKit

extension DeskPet {
    func reportStoreError(_ error: Error) {
        storeError = error.localizedDescription
        chat.status.stringValue = error.localizedDescription
        chat.status.toolTip = error.localizedDescription
    }

    func loadTranscriptIfNeeded() {
        if !transcriptLoaded { loadEarlier() }
    }

    func loadEarlier() {
        guard let store else { return }
        transcriptLoaded = true
        do {
            let rows = try store.page(before: oldestMessage ?? transcriptBound ?? .max, limit: 51)
            let page = Array(rows.suffix(50))
            chat.restore(page, older: oldestMessage != nil)
            oldestMessage = page.first?.id ?? oldestMessage
            chat.olderButton.isHidden = rows.count <= 50
        } catch { reportStoreError(error) }
    }

    func cancelRequest() {
        generation += 1
        task?.cancel()
        task = nil
        activeInput = nil
        unprompted = false
        chat.waiting = false
        chat.cancelStreamingReply()
        if pet.activity == .think { pet.play(.idle) }
    }

    func stopAnswer() {
        guard let input = activeInput else { return }
        cancelRequest()
        failedInput = input
        restoreDraft(input)
        chat.status.stringValue = "已停止回复"
    }

    func restoreDraft(_ input: String) {
        if chat.draft.isEmpty && chat.attachments.isEmpty {
            chat.draft = input
            chat.attachments = requestAttachments
        }
    }

    func ask(_ input: String?, attachments: [ChatAttachment] = [], occasion: String? = nil, summaryVideo: String? = nil) {
        guard !pet.systemResting else { return }
        if input != nil && unprompted { cancelRequest() }
        guard task == nil else { return }
        if let input, attachments.isEmpty, let store {
            do {
                if let reply = try store.memoryCommand(input) {
                    chat.append("你", input)
                    chat.append("大肥鱼", reply)
                    if chat.draft.trimmingCharacters(in: .whitespacesAndNewlines) == input { chat.draft = "" }
                    chat.showError(nil)
                    failedInput = nil
                    requestAttachments = []
                    userMessageID = nil
                    library?.refreshMemories()
                    if pet.perch == nil { pet.play(.lightRecord) }
                    chat.status.stringValue = "本机长期记忆"
                    return
                }
            } catch { reportStoreError(error); return }
        }
        let energyQuery = attachments.isEmpty && input.map(CodexUsage.isQuestion) == true
        let key = self.key ?? ""
        guard energyQuery || !key.isEmpty else {
            if input != nil { chat.status.stringValue = "点右下角钥匙图标，设置 DeepSeek 密钥" }
            return
        }
        let retrying = input != nil && input == failedInput && userMessageID != nil && attachments.elementsEqual(requestAttachments, by: { $0 === $1 })
        let message = input.map { text in
            guard !attachments.isEmpty else { return text }
            return [text, "附件：" + attachments.map(\.name).joined(separator: "、")].filter { !$0.isEmpty }.joined(separator: "\n")
        }
        if let message, !retrying {
            guard let store else { chat.status.stringValue = storeError ?? "本机聊天记录不可用"; return }
            do { userMessageID = try store.append(Turn(role: "user", content: message), delivered: false) }
            catch { reportStoreError(error); return }
        }
        let id = generation
        unprompted = input == nil
        activeInput = input
        let currentAction = pet.activity
        let currentVideo = watch.subtitles && watch.cue?.video.isEmpty == false ? watch.cue?.video : nil
        let wantsSummary = summaryVideo != nil || attachments.isEmpty && input.map { text in
            ["总结", "概括", "摘要"].contains(where: text.contains) && (text.contains("视频") || text.contains("字幕") || currentVideo != nil && ["总结一下", "帮我总结一下", "概括一下", "总结下"].contains(text))
        } == true
        let server = input == nil ? nil : selectedServer
        let skill = input == nil ? nil : selectedSkill
        if let input, let message {
            if !retrying { chat.append("你", message) }
            if chat.draft.trimmingCharacters(in: .whitespacesAndNewlines) == input && chat.attachments.elementsEqual(attachments, by: { $0 === $1 }) {
                chat.draft = ""
                chat.attachments = []
            }
            requestAttachments = attachments
            failedInput = nil
            chat.showError(nil)
            chat.waiting = true
            if pet.perch == nil { pet.play(.think) }
        }
        task = Task { @MainActor in
            var client: MCPClient?
            do {
                if energyQuery {
                    chat.status.stringValue = "正在查防御龙的能量…"
                    chat.updateThinkingStatus("正在查防御龙的能量")
                    pet.working(.archiving)
                    let text = try await CodexUsage.read()
                    try Task.checkCancellation()
                    if generation == id {
                        receive(Reply(text: text, action: nil, actions: nil), input: input)
                        chat.status.stringValue = storeError ?? "Codex 用量"
                    }
                } else if let input, attachments.isEmpty, input == Self.accountQuery || DeepSeek.isBalanceQuestion(input) {
                    chat.status.stringValue = "正在查询 DeepSeek 余额…"
                    chat.updateThinkingStatus("正在查询 DeepSeek 余额")
                    pet.working(.archiving)
                    let balance = try await DeepSeek.balance(key: key, session: requestSession)
                    try Task.checkCancellation()
                    if generation == id, let store {
                        let text = input == Self.accountQuery ? balance.text + "\n" + (try store.cacheSummary()) : balance.text
                        receive(Reply(text: text, action: balance.action, actions: nil), input: input)
                    }
                } else if wantsSummary {
                    let (route, text) = try await watch.summary(for: summaryVideo ?? currentVideo, store: store) { transcript in
                        try await DeepSeek.summarize(transcript, key: key, session: self.requestSession, store: self.store)
                    }
                    try Task.checkCancellation()
                    if generation == id, watch.subtitles, summaryVideo == nil || (watch.cue?.video == route && !paused && !pet.activity.isSleeping) {
                        receive(Reply(text: text, action: nil, actions: nil), input: input, event: true, summary: route)
                    }
                } else {
                    if let server {
                        try Task.checkCancellation()
                        client = MCPClient(server, token: server.token, session: requestSession)
                    }
                    var refs: [ChatFileRef] = []
                    for (index, attachment) in attachments.enumerated() {
                        try Task.checkCancellation()
                        pet.working(.archiving)
                        chat.status.stringValue = "正在上传 \(index + 1)/\(attachments.count) · " + attachment.name
                        refs.append(try await attachment.upload(key: key, session: requestSession))
                    }
                    try Task.checkCancellation()
                    let reply = try await DeepSeek.respond(
                        key: key, history: history, activity: currentAction, input: message, files: refs,
                        facts: try store?.memories() ?? [], occasion: occasion, bondContext: library?.affection.promptContext,
                        skill: skill, client: client,
                        session: requestSession, store: store,
                        status: { message in
                            if self.generation == id && input != nil {
                                self.chat.status.stringValue = message
                                self.chat.updateThinkingStatus(message)
                                if message == "正在查询DeepSeek 余额…" || message == "正在查询本机缓存命中率…" {
                                    self.pet.working(.archiving)
                                } else if message.contains("搜索") || message.contains("周边") || message.contains("B 站") || message.contains("B站") {
                                    self.pet.working(.paceSearch)
                                } else if message.hasPrefix("正在调用") || message.hasPrefix("正在查询") {
                                    self.pet.working(.busyTyping)
                                }
                            }
                        },
                        authorize: { server, tool, args in
                            self.generation == id && self.approveTool(server: server, tool: tool, arguments: args)
                        },
                        onPartialText: { partial in
                            if self.generation == id && input != nil {
                                self.chat.updateStreamingReply(partial)
                            }
                        }
                    )
                    if generation == id {
                        library?.biliScroll.reloadFromStore()
                        receive(reply, input: message, files: refs, event: occasion != nil)
                    }
                }
            } catch {
                if generation == id {
                    chat.cancelStreamingReply()
                }
                if generation == id, let summaryVideo {
                    failedVideo = summaryVideo
                    retryVideoAt = Date().addingTimeInterval(60)
                    chat.status.stringValue = error.localizedDescription
                }
                if generation == id, let input {
                    failedInput = input
                    if pet.activity == .think {
                        let failure = error as NSError
                        let emptyPurse = failure.domain == "DeskPet.DeepSeek" && failure.code == 402
                        pet.play(emptyPurse ? .brokePurse : .sighSweat)
                    }
                    chat.status.stringValue = "发送失败"
                    chat.showError(error.localizedDescription)
                    restoreDraft(input)
                }
            }
            if generation == id {
                if pet.activity == .think { pet.play(.idle) }
                task = nil; activeInput = nil; unprompted = false; chat.waiting = false
            }
            if let client { await client.finish() }
        }
    }

    func receive(_ reply: Reply, input: String?, files: [ChatFileRef] = [], event: Bool = false, summary: String? = nil) {
        if input == nil && summary == nil && (reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || paused || pet.activity.isSleeping || chat.isVisible) {
            chat.cancelStreamingReply()
            return
        }
        do {
            let inserted = try store?.complete(reply.text, userID: input == nil ? nil : userMessageID, files: files, video: summary)
            if let summary { completedVideo = summary; if inserted != true { chat.cancelStreamingReply(); return } }
            storeError = nil
        } catch { reportStoreError(error); if summary != nil { chat.cancelStreamingReply(); return } }
        if input != nil { userMessageID = nil; requestAttachments = [] }
        if let input { history.append(Turn(role: "user", content: input, files: files)) }
        history.append(Turn(role: "assistant", content: reply.text))
        history = Array(history.suffix(12))
        chat.finishStreamingReply(reply.text)
        chat.status.stringValue = storeError ?? "DeepSeek"
        let actions = event ? [] : reply.sequence
        if actions.contains("quiet"), !paused { togglePause() }
        if pet.perch == nil {
            if input == nil && !event && !actions.contains("quiet") {
                pet.play([.tidy, .screenMumble, .deepMumble].randomElement()!)
            } else if !actions.isEmpty { pet.perform(actions) }
        }
        if !chat.isVisible && !pet.systemResting && !pet.activity.isSleeping && !actions.contains("quiet") {
            let kind: BubbleKind = summary != nil ? .videoSummary : (input == nil ? .greeting : .message)
            if pet.perch != nil && !pet.perchedPose {
                pendingPerchBubble = (reply.text, kind)
            } else {
                showBubble(reply.text, kind: kind)
            }
        }
        scheduleGreeting()
    }
}
