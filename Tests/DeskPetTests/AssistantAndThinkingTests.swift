import Foundation
import Testing
import AI
import os
@testable import DeskPetCore

@Suite("Thinking mode, context window and assistant tools", .serialized)
struct AssistantAndThinkingTests {
    // MARK: Thinking policy

    @Test func simpleChatSkipsThinking() {
        for input in ["你好呀", "今天天气怎么样", "现在几点了", "你今天如何", "陪我聊聊天吧", "帮我记住我对香菜过敏"] {
            #expect(ThinkingPolicy.effort(input: input, hasAttachments: false, usesSkill: false, usesMCP: false) == .none, "\(input)")
        }
        #expect(ThinkingPolicy.effort(input: nil, hasAttachments: true, usesSkill: true, usesMCP: true) == .none)
    }

    @Test func complexTasksThink() {
        #expect(ThinkingPolicy.effort(input: "为什么天空是蓝色的", hasAttachments: false, usesSkill: false, usesMCP: false) == .low)
        #expect(ThinkingPolicy.effort(input: "帮我对比一下这两款手机的优缺点", hasAttachments: false, usesSkill: false, usesMCP: false) == .low)
        #expect(ThinkingPolicy.effort(input: "37*48+125/5 等于多少", hasAttachments: false, usesSkill: false, usesMCP: false) == .low)
        #expect(ThinkingPolicy.effort(input: "如果明天下雨，我们的出游该怎么办才好", hasAttachments: false, usesSkill: false, usesMCP: false) == .low)
        #expect(ThinkingPolicy.effort(input: "帮我写代码实现快速排序", hasAttachments: false, usesSkill: false, usesMCP: false) == .high)
        #expect(ThinkingPolicy.effort(input: "```swift\nlet x = 1\n```", hasAttachments: false, usesSkill: false, usesMCP: false) == .high)
        #expect(ThinkingPolicy.effort(input: String(repeating: "长", count: 220), hasAttachments: false, usesSkill: false, usesMCP: false) == .high)
        #expect(ThinkingPolicy.effort(input: "看看", hasAttachments: true, usesSkill: false, usesMCP: false) == .high)
        #expect(ThinkingPolicy.effort(input: "开始", hasAttachments: false, usesSkill: true, usesMCP: false) == .high)
        #expect(ThinkingPolicy.maxOutputTokens(for: .none, base: 1536) == 1536)
        #expect(ThinkingPolicy.maxOutputTokens(for: .low, base: 1536) == 6144)
        #expect(ThinkingPolicy.maxOutputTokens(for: .high, base: 2048) == 12288)
    }

    // MARK: Replies without JSON mode

    @Test func proseFollowedByItsJSONCopyParsesAsTheJSON() throws {
        let raw = "WebM 和 MOV 是两回事。\n\n- WebM：网页用\n\n{\"text\":\"WebM 和 MOV 是两回事。\\n\\n- WebM：网页用\",\"actions\":[\"idle\"]}"
        let reply = try #require(Reply.parse(raw))
        #expect(reply.text == "WebM 和 MOV 是两回事。\n\n- WebM：网页用")
        #expect(reply.actions == ["idle"])
        let fenced = "答案在这。\n```json\n{\"text\":\"答案在这。\",\"actions\":[]}\n```"
        #expect(Reply.parse(fenced)?.text == "答案在这。")
        // Prose that merely mentions JSON stays prose.
        #expect(Reply.parse("用 {\"text\": 开头的对象就行")?.text == "用 {\"text\": 开头的对象就行")
        #expect(Reply.parse("纯文字回答")?.text == "纯文字回答")
    }

    @Test func streamingStopsBeforeTheJSONCopy() {
        #expect(ReplyStreamExtractor.extractVisibleText(from: "第一段\n\n{\"text\":\"第一") == "第一段")
        #expect(ReplyStreamExtractor.extractVisibleText(from: "第一段\n```json\n{\"te") == "第一段\n```json\n{\"te")
        #expect(ReplyStreamExtractor.extractVisibleText(from: "第一段\n```json\n{\"text\": \"x") == "第一段")
        #expect(ReplyStreamExtractor.extractVisibleText(from: "{\"text\":\"直接 JSON") == "直接 JSON")
    }

    // MARK: Context window

    @Test func historyIsCutInChunksNotSlid() {
        let turns = (0..<24).map { Turn(role: $0 % 2 == 0 ? "user" : "assistant", content: "\($0)") }
        #expect(ChatContext.trimmed(turns).count == 24, "the window grows up to maxTurns unchanged")
        let cut = ChatContext.trimmed(turns + [Turn(role: "user", content: "24")])
        #expect(cut.count == ChatContext.keptTurns)
        #expect(cut.last?.content == "24")
    }

    // MARK: Request encoding

    @Test func thinkingRequestShape() throws {
        let messages = [DeepSeek.WireChatMessage(role: "user", text: "hi")]
        let body = try Self.body(DeepSeek.makeChatRequest(key: "k", messages: messages, tools: [], plainText: false,
                                                          requireTool: false, maxTokens: 6144, stream: true, thinkingEffort: "low"))
        #expect((body["thinking"] as? [String: Any])?["type"] as? String == "enabled")
        #expect(body["reasoning_effort"] as? String == "low")
        #expect(body["response_format"] == nil, "thinking requests drop JSON mode")
        #expect(body["max_tokens"] as? Int == 6144)
        let plain = try Self.body(DeepSeek.makeChatRequest(key: "k", messages: messages, tools: [], plainText: false,
                                                           requireTool: false, stream: true))
        #expect((plain["thinking"] as? [String: Any])?["type"] as? String == "disabled")
        #expect(plain["reasoning_effort"] == nil)
    }

    @Test func assistantMessagesCarryReasoningOnlyOnThinkingRequests() throws {
        let ledger = ReasoningLedger()
        ledger.record("先想想", forCalls: ["call-1"])
        ledger.record("旧思考", forReply: "上次的回答")
        let toolStep = Message(role: .assistant, content: [.toolCall(ToolCall(id: "call-1", name: "get_weather", arguments: [:]))])
        #expect(try DeskPetModel.wireMessages(toolStep, thinking: true, ledger: ledger)[0].reasoning_content == "先想想")
        #expect(try DeskPetModel.wireMessages(.assistant("上次的回答"), thinking: true, ledger: ledger)[0].reasoning_content == "旧思考")
        #expect(try DeskPetModel.wireMessages(.assistant("没想过"), thinking: true, ledger: ledger)[0].reasoning_content == "")
        #expect(try DeskPetModel.wireMessages(.assistant("上次的回答"), thinking: false, ledger: ledger)[0].reasoning_content == nil)
        #expect(try DeskPetModel.wireMessages(.user("问题"), thinking: true, ledger: ledger)[0].reasoning_content == nil)
        let encoded = try JSONSerialization.jsonObject(with: JSONEncoder().encode(DeskPetModel.wireMessages(.assistant("x"))[0])) as? [String: Any]
        #expect(encoded?.keys.contains("reasoning_content") == false, "omitted, not null, on normal requests")
    }

    // MARK: Model adapter

    @Test func rejectedThinkingRequestFallsBackOnce() async throws {
        let session = ScriptedDeepSeek.session(rejectThinking: true)
        let model = DeskPetModel(key: "k", session: session) { _, _ in }
        var text = ""
        for try await part in try await model.stream(LanguageModelRequest(messages: [.user("hi")], maxOutputTokens: 12288, reasoning: .high)) {
            if case .textDelta(let delta) = part { text += delta }
        }
        #expect(text.contains("好的"))
        let bodies = ScriptedDeepSeek.bodies
        #expect(bodies.count == 2)
        #expect((bodies.first?["thinking"] as? [String: Any])?["type"] as? String == "enabled")
        #expect((bodies.last?["thinking"] as? [String: Any])?["type"] as? String == "disabled")
        #expect(bodies.last?["max_tokens"] as? Int == DeskPetModel.fallbackMaxTokens)
        #expect(model.ledger.thinkingRejected)
    }

    @Test func streamedReasoningIsRecordedForToolCalls() async throws {
        let session = ScriptedDeepSeek.session(rejectThinking: false)
        let model = DeskPetModel(key: "k", session: session) { _, _ in }
        let tool = Tool(name: "get_weather", description: "天气", parameters: ["type": "object"]) { _ in .string("晴") }
        var reasoning = ""
        var calls: [String] = []
        for try await part in try await model.stream(LanguageModelRequest(messages: [.user("天气")], tools: [tool], maxOutputTokens: 6144, reasoning: .low)) {
            if case .reasoningDelta(let delta) = part { reasoning += delta }
            if case .toolCall(let call) = part { calls.append(call.id) }
        }
        #expect(reasoning == "要查天气")
        #expect(calls == ["call-9"])
        #expect(model.ledger.reasoning(forCalls: ["call-9"], text: "") == "要查天气")
    }

    // MARK: Store

    @MainActor @Test func replyReasoningPersistsWithTheTranscript() throws {
        let store = try ChatStore(path: ":memory:")
        let userID = try store.append(Turn(role: "user", content: "为什么"), delivered: false)
        try store.complete("因为", userID: userID, reasoning: "推理过程")
        let rows = try store.page(limit: 10, deliveredOnly: true)
        #expect(rows.map(\.turn.content) == ["为什么", "因为"])
        #expect(rows.last?.turn.reasoning == "推理过程")
        #expect(rows.first?.turn.reasoning == nil)
        try store.clearMessages()
        #expect(try store.setting("reasoning.\(rows[1].id)") == nil)
    }

    @MainActor @Test func historySearchReturnsHitsWithTheirAnswers() throws {
        let store = try ChatStore(path: ":memory:")
        for (question, answer) in [("我家猫叫什么来着", "你家猫叫团子"), ("明天去哪玩", "去西湖吧"), ("团子爱吃什么", "团子爱吃小鱼干")] {
            let id = try store.append(Turn(role: "user", content: question), delivered: false)
            try store.complete(answer, userID: id)
        }
        try store.append(Turn(role: "user", content: "团子的问题还没发出去"), delivered: false)
        let result = try ChatHistorySearch.run("团子", store: store)
        #expect(result.contains("用户：我家猫叫什么来着"), "the question a matching answer replied to")
        #expect(result.contains("大肥鱼：团子爱吃小鱼干"))
        #expect(!result.contains("西湖"))
        #expect(!result.contains("还没发出去"), "undelivered messages stay out")
        #expect(try ChatHistorySearch.run("火星", store: store).contains("没有找到"))
    }

    @MainActor @Test func memoryToolsSaveAndForget() async throws {
        let store = try ChatStore(path: ":memory:")
        let saved = try await DesktopTool.saveMemory.call(["fact": "用户对香菜过敏"], key: "", session: .shared, store: store)
        #expect(saved.contains("已保存"))
        #expect(try store.memories() == ["用户对香菜过敏"])
        let duplicate = try await DesktopTool.saveMemory.call(["fact": "用户对香菜过敏"], key: "", session: .shared, store: store)
        #expect(duplicate.contains("没有保存"))
        try store.addMemory("用户喜欢香菜味薯片")
        let ambiguous = try await DesktopTool.forgetMemory.call(["keyword": "香菜"], key: "", session: .shared, store: store)
        #expect(ambiguous.contains("2 条"))
        let forgot = try await DesktopTool.forgetMemory.call(["keyword": "过敏"], key: "", session: .shared, store: store)
        #expect(forgot.contains("已从长期记忆中删除"))
        #expect(try store.memories() == ["用户喜欢香菜味薯片"])
    }

    // MARK: Tool catalogue

    @Test func newToolsHaveValidDefinitions() {
        #expect(Set(DesktopTool.allCases.map(\.statusText)).count == DesktopTool.allCases.count, "status lines map back to one tool each")
        for tool in [DesktopTool.saveMemory, .forgetMemory, .searchHistory, .focusTimer, .weather, .miniGame] {
            let definition = tool.definition
            #expect(!definition.description.isEmpty)
            #expect(definition.parameters.objectValue?["type"]?.stringValue == "object")
            #expect(DesktopTool.running(statusText: tool.statusText) == tool)
        }
        let games = DesktopTool.miniGame.definition.parameters.objectValue?["properties"]?.objectValue?["game"]?.objectValue?["enum"]?.arrayValue
        #expect(games?.compactMap(\.stringValue) == MiniGameMode.allCases.map(\.rawValue))
        #expect(Array(DesktopTool.allCases.prefix(14)).last == .biliSchedule, "original tools keep their order")
    }

    @Test func weatherIsDescribedInChinese() throws {
        let json = #"""
        {"current":{"temperature_2m":12.34,"apparent_temperature":10.0,"relative_humidity_2m":70,"precipitation":0,"weather_code":3,"wind_speed_10m":8.2},
         "daily":{"time":["2026-12-04","2026-12-05"],"weather_code":[61,null],"temperature_2m_max":[14.2,15],"temperature_2m_min":[8.4,9],"precipitation_probability_max":[80,null]}}
        """#
        let forecast = try JSONDecoder().decode(WeatherLookup.Forecast.self, from: Data(json.utf8))
        let text = WeatherLookup.describe(forecast, label: "杭州")
        #expect(text.contains("现在：阴，12.3°C，体感 10.0°C，湿度 70%"))
        #expect(text.contains("小雨 8～14°C 降水概率 80%"))
        #expect(text.contains("9～15°C"))
        #expect(WeatherLookup.condition(95) == "雷阵雨")
    }

    static func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try #require(request.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }
}

/// Answers chat requests: rejects thinking ones with HTTP 400 when asked to, otherwise streams a short SSE reply
/// (with reasoning and a tool call when the request has tools).
private final class ScriptedDeepSeek: URLProtocol, @unchecked Sendable {
    static let rawBodies = OSAllocatedUnfairLock<[Data]>(initialState: [])
    static var bodies: [[String: Any]] {
        rawBodies.withLock { $0 }.map { (try? JSONSerialization.jsonObject(with: $0) as? [String: Any]) ?? [:] }
    }
    nonisolated(unsafe) static var rejectThinking = false

    static func session(rejectThinking: Bool) -> URLSession {
        rawBodies.withLock { $0 = [] }
        Self.rejectThinking = rejectThinking
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedDeepSeek.self]
        return URLSession(configuration: config)
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open()
            var buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let read = stream.read(&buffer, maxLength: buffer.count)
                if read <= 0 { break }
                data.append(buffer, count: read)
            }
            stream.close()
        }
        let body = (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        let captured = data
        Self.rawBodies.withLock { $0.append(captured) }
        let thinking = (body["thinking"] as? [String: Any])?["type"] as? String == "enabled"
        if thinking && Self.rejectThinking {
            let response = HTTPURLResponse(url: request.url!, statusCode: 400, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: Data(#"{"error":{"message":"bad"}}"#.utf8))
            client?.urlProtocolDidFinishLoading(self)
            return
        }
        let events: [String]
        if body["tools"] != nil {
            events = [
                #"{"choices":[{"delta":{"reasoning_content":"要查"}}]}"#,
                #"{"choices":[{"delta":{"reasoning_content":"天气"}}]}"#,
                #"{"choices":[{"delta":{"tool_calls":[{"index":0,"id":"call-9","function":{"name":"get_weather","arguments":"{}"}}]}}]}"#,
                #"{"choices":[{"delta":{},"finish_reason":"tool_calls"}]}"#
            ]
        } else {
            events = [
                #"{"choices":[{"delta":{"content":"{\"text\":\"好的\"}"}}]}"#,
                #"{"choices":[{"delta":{},"finish_reason":"stop"}]}"#
            ]
        }
        let sse = events.map { "data: " + $0 + "\n\n" }.joined() + "data: [DONE]\n\n"
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "text/event-stream"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(sse.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
