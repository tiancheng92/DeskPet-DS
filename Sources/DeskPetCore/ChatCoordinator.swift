import AppKit

/// Which backend answers a chat turn. Pure (no app state) so the routing is unit tested.
enum ChatRoute: Equatable, Sendable {
    /// Codex/GPT remaining quota ("防御龙的能量").
    case energy
    /// DeepSeek balance; the menu's account query also appends the local cache summary.
    case balance(includeCache: Bool)
    /// Summary of the Bilibili video playing in Chrome.
    case summary
    /// Regular DeepSeek conversation with tools.
    case conversation
    /// A pasted MCP config, installed locally without the model (and without sending its secrets anywhere).
    case installMCP

    static let accountQuery = "查询 DeepSeek 余额和缓存命中率"

    /// - Parameters:
    ///   - summaryVideo: set for the automatic summary of the watched video (no user input).
    ///   - watchingVideo: a subtitled video is being watched, so a bare "总结一下" refers to it.
    static func classify(input: String?, hasAttachments: Bool, summaryVideo: String? = nil, watchingVideo: Bool = false) -> ChatRoute {
        if !hasAttachments, let input {
            if MCPInstallSpec.isInstallRequest(input) { return .installMCP }
            if CodexUsage.isQuestion(input) { return .energy }
            if input == accountQuery || DeepSeek.isBalanceQuestion(input) { return .balance(includeCache: input == accountQuery) }
        }
        if summaryVideo != nil { return .summary }
        if !hasAttachments, let input, isSummaryRequest(input, watchingVideo: watchingVideo) { return .summary }
        return .conversation
    }

    /// "总结/概括/摘要" plus "视频/字幕", or one of the bare short forms while a video is being watched.
    static func isSummaryRequest(_ text: String, watchingVideo: Bool) -> Bool {
        guard ["总结", "概括", "摘要"].contains(where: text.contains) else { return false }
        if text.contains("视频") || text.contains("字幕") { return true }
        return watchingVideo && ["总结一下", "帮我总结一下", "概括一下", "总结下"].contains(text)
    }

    /// Pet animation for a DeepSeek progress line. Desktop tool lines map through `DesktopTool.statusText`;
    /// other lines (MCP "正在调用 …", tool-internal progress) keep the keyword heuristics.
    static func workingPose(forStatus message: String) -> Activity? {
        if let tool = DesktopTool.running(statusText: message) { return tool.workingPose }
        if message.contains("搜索") || message.contains("周边") || message.contains("B 站") || message.contains("B站") { return .paceSearch }
        if message.hasPrefix("正在调用") || message.hasPrefix("正在查询") { return .busyTyping }
        return nil
    }
}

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
        if let input, attachments.isEmpty, handleMemoryCommand(input) { return }
        let currentVideo = watch.subtitles && watch.cue?.video.isEmpty == false ? watch.cue?.video : nil
        let route = ChatRoute.classify(input: input, hasAttachments: !attachments.isEmpty, summaryVideo: summaryVideo,
                                       watchingVideo: currentVideo != nil)
        let key = self.key ?? ""
        guard route == .energy || route == .installMCP || !key.isEmpty else {
            if input != nil { chat.status.stringValue = "点右下角钥匙图标，设置 DeepSeek 密钥" }
            return
        }
        let retrying = input != nil && input == failedInput && userMessageID != nil && attachments.elementsEqual(requestAttachments, by: { $0 === $1 })
        // The transcript (and later model context) records only which servers were installed, never env values or tokens.
        let installing = route == .installMCP ? input.flatMap { try? MCPInstallSpec.parse($0) } : nil
        let message = input.map { text in
            if route == .installMCP { return "安装 MCP 服务" + (installing.map { "：" + $0.map(\.name).joined(separator: "、") } ?? "") }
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
                switch route {
                case .energy:
                    try await answerEnergy(input: input, id: id)
                case .installMCP:
                    chat.status.stringValue = "正在安装 MCP 服务…"
                    chat.updateThinkingStatus("正在安装 MCP 服务")
                    let servers = try MCPInstallSpec.parse(input ?? "")
                    let text = await installMCPServers(servers)
                    try Task.checkCancellation()
                    if generation == id { receive(Reply(text: text, action: nil, actions: nil), input: message) }
                case .balance(let includeCache):
                    try await answerBalance(input: input, includeCache: includeCache, key: key, id: id)
                case .summary:
                    try await answerSummary(input: input, video: summaryVideo ?? currentVideo, scheduled: summaryVideo != nil, key: key, id: id)
                case .conversation:
                    if let server {
                        try Task.checkCancellation()
                        client = MCPClient(server, token: server.token, session: requestSession)
                    }
                    try await answerConversation(input: input, message: message, attachments: attachments, occasion: occasion,
                                                 activity: currentAction, skill: skill, client: client, key: key, id: id)
                }
            } catch {
                handleAskFailure(error, input: input, summaryVideo: summaryVideo, id: id)
            }
            if generation == id {
                if pet.activity == .think { pet.play(.idle) }
                task = nil; activeInput = nil; unprompted = false; chat.waiting = false
            }
            if let client { await client.finish() }
        }
    }

    /// Local long-term memory commands ("记住…" etc.) answer without the network. Returns true when handled.
    private func handleMemoryCommand(_ input: String) -> Bool {
        guard let store else { return false }
        do {
            guard let reply = try store.memoryCommand(input) else { return false }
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
        } catch { reportStoreError(error) }
        return true
    }

    private func answerEnergy(input: String?, id: Int) async throws {
        chat.status.stringValue = "正在查防御龙的能量…"
        chat.updateThinkingStatus("正在查防御龙的能量")
        pet.working(.archiving)
        let text = try await CodexUsage.read()
        try Task.checkCancellation()
        if generation == id {
            receive(Reply(text: text, action: nil, actions: nil), input: input)
            chat.status.stringValue = storeError ?? "Codex 用量"
        }
    }

    private func answerBalance(input: String?, includeCache: Bool, key: String, id: Int) async throws {
        chat.status.stringValue = "正在查询 DeepSeek 余额…"
        chat.updateThinkingStatus("正在查询 DeepSeek 余额")
        pet.working(.archiving)
        let balance = try await DeepSeek.balance(key: key, session: requestSession)
        try Task.checkCancellation()
        if generation == id, let store {
            let text = includeCache ? balance.text + "\n" + (try store.cacheSummary()) : balance.text
            receive(Reply(text: text, action: balance.action, actions: nil), input: input)
        }
    }

    /// `scheduled` is true for the automatic summary of the watched video (no user input).
    private func answerSummary(input: String?, video: String?, scheduled: Bool, key: String, id: Int) async throws {
        let (route, text) = try await watch.summary(for: video, store: store) { transcript in
            try await DeepSeek.summarize(transcript, key: key, session: self.requestSession, store: self.store)
        }
        try Task.checkCancellation()
        if generation == id, watch.subtitles, !scheduled || (watch.cue?.video == route && !paused && !pet.activity.isSleeping) {
            receive(Reply(text: text, action: nil, actions: nil), input: input, event: true, summary: route)
        }
    }

    private func answerConversation(input: String?, message: String?, attachments: [ChatAttachment], occasion: String?,
                                    activity: Activity, skill: LocalSkill?, client: MCPClient?, key: String, id: Int) async throws {
        var refs: [ChatFileRef] = []
        for (index, attachment) in attachments.enumerated() {
            try Task.checkCancellation()
            pet.working(.archiving)
            chat.status.stringValue = "正在上传 \(index + 1)/\(attachments.count) · " + attachment.name
            refs.append(try await attachment.upload(key: key, session: requestSession))
        }
        try Task.checkCancellation()
        let thinking = ThinkingPolicy.effort(input: input, hasAttachments: !attachments.isEmpty,
                                             usesSkill: skill != nil, usesMCP: client != nil)
        let reply = try await DeepSeek.respond(
            key: key, history: history, activity: activity, input: message, files: refs,
            facts: try store?.memories() ?? [], occasion: occasion, bondContext: library?.affection.promptContext,
            skill: skill, client: client,
            session: requestSession, store: store, thinking: thinking, host: self,
            status: { message in
                if self.generation == id && input != nil {
                    self.chat.status.stringValue = message
                    self.chat.updateThinkingStatus(message)
                    if let pose = ChatRoute.workingPose(forStatus: message) { self.pet.working(pose) }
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

    private func handleAskFailure(_ error: Error, input: String?, summaryVideo: String?, id: Int) {
        guard generation == id else { return }
        chat.cancelStreamingReply()
        if let summaryVideo {
            failedVideo = summaryVideo
            retryVideoAt = Date().addingTimeInterval(60)
            chat.status.stringValue = error.localizedDescription
        }
        if let input {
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

    func receive(_ reply: Reply, input: String?, files: [ChatFileRef] = [], event: Bool = false, summary: String? = nil) {
        if input == nil && summary == nil && (reply.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || paused || pet.activity.isSleeping || chat.isVisible) {
            chat.cancelStreamingReply()
            return
        }
        do {
            let inserted = try store?.complete(reply.text, userID: input == nil ? nil : userMessageID, files: files, video: summary,
                                               reasoning: reply.reasoning)
            if let summary { completedVideo = summary; if inserted != true { chat.cancelStreamingReply(); return } }
            storeError = nil
        } catch { reportStoreError(error); if summary != nil { chat.cancelStreamingReply(); return } }
        if input != nil { userMessageID = nil; requestAttachments = [] }
        if let input { history.append(Turn(role: "user", content: input, files: files)) }
        history.append(Turn(role: "assistant", content: reply.text, reasoning: reply.reasoning))
        history = ChatContext.trimmed(history)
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

// The built-in tools' bridge into the app (see `DesktopToolHost`; the conformance is declared next to the class).
extension DeskPet {
    func memoriesChanged(saved: String?, forgot: String?) {
        library?.refreshMemories()
        if let saved {
            PetToast.shared.show("已记住：" + saved, symbol: "brain.head.profile")
        } else if let forgot {
            PetToast.shared.show("已忘掉：" + forgot, symbol: "eraser")
        }
    }

    func focusTimerTool(action: String, minutes: Int?) -> String {
        let clock = DateFormatter()
        clock.dateFormat = "HH:mm"
        switch action {
        case "start":
            let length = min(240, max(1, minutes ?? 25))
            beginFocus(minutes: length)
            return "已开始 \(length) 分钟专注，预计 \(clock.string(from: focusTimer.endDate ?? Date())) 结束。"
        case "break":
            let length = min(240, max(1, minutes ?? 5))
            focusTimer.startBreak(minutes: length)
            if !pet.systemResting && !pet.activity.isSleeping && pet.perch == nil {
                pet.perform([Activity.stretch.file, Activity.yawning.file])
            }
            return "已开始 \(length) 分钟休息，预计 \(clock.string(from: focusTimer.endDate ?? Date())) 结束。"
        case "stop":
            guard focusTimer.isActive else { return "现在没有进行中的专注或休息计时。" }
            let wasBreak = focusTimer.isBreak
            stopFocus()
            return wasBreak ? "已结束休息计时。" : "已结束专注计时（提前结束的这段不计入专注时长）。"
        default:
            let today = library?.focusStats.todayMinutesValue() ?? 0
            let total = library?.focusStats.totalMinutes ?? 0
            let stats = "今日已专注 \(today) 分钟，累计 \(total) 分钟。"
            guard focusTimer.isActive, let remaining = focusTimer.formattedRemaining() else { return "现在没有计时。" + stats }
            return (focusTimer.isBreak ? "正在休息" : "正在专注") + "，剩余 \(remaining)（共 \(focusTimer.plannedMinutes) 分钟）。" + stats
        }
    }

    func openMiniGameTool(_ mode: MiniGameMode) -> String {
        guard !pet.systemResting else { return "现在屏幕锁定或休眠，没法打开小游戏。" }
        openMiniGame(named: mode.rawValue)
        return miniGames == nil ? "小游戏没有打开。" : "已打开「\(mode.title)」。"
    }
}
