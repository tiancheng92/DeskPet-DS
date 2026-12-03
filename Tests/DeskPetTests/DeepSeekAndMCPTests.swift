import Foundation
import CoreLocation
import MapKit
import AI
import Testing
@testable import DeskPetCore

private final class LocationFixture: CLLocationManager {
    var timestamp = Date.distantPast
    var permission: CLAuthorizationStatus = .denied
    var requested = false
    override var authorizationStatus: CLAuthorizationStatus { permission }
    override func requestWhenInUseAuthorization() { requested = true }
    override func requestLocation() {
        let old = CLLocation(coordinate: CLLocationCoordinate2D(latitude: 0, longitude: 0), altitude: 0,
                             horizontalAccuracy: 500, verticalAccuracy: -1, timestamp: timestamp)
        delegate?.locationManager?(self, didUpdateLocations: [old])
    }
}

private final class NetworkFixture: URLProtocol, @unchecked Sendable {
    static let lotteryQuestion = "查一下上一期双色球的中奖号码"
    static let lookupAnnouncement = "本鲸这就去翻一下最新开奖结果。"
    static let streamingQuestion = "用流式告诉我晚饭吃什么"

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let server = request.url!.host == "tools.invalid"
        var bodyData = request.httpBody
        if bodyData == nil, let stream = request.httpBodyStream {
            stream.open()
            defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 4096), data = Data()
            while true {
                let size = stream.read(&bytes, maxLength: bytes.count)
                if size <= 0 { break }
                data.append(contentsOf: bytes.prefix(size))
            }
            bodyData = data
        }
        let body = bodyData.flatMap { try? JSONSerialization.jsonObject(with: $0) as? JSONObject } ?? [:]
        var headers = ["Content-Type": "application/json"], status = 200, stream = false
        var output: JSONObject = [:]
        var sseEvents: [String]?

        if server {
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer test-mcp")
            let method = body["method"] as? String ?? "DELETE"
            var result: JSONObject = [:]
            if method != "initialize" {
                precondition(request.value(forHTTPHeaderField: "Mcp-Session-Id") == "fixture-session")
                precondition(request.value(forHTTPHeaderField: "MCP-Protocol-Version") == "2025-06-18")
            }
            switch method {
            case "initialize":
                headers["Mcp-Session-Id"] = "fixture-session"
                result = ["protocolVersion": "2025-06-18", "capabilities": ["tools": JSONObject()]]
            case "notifications/initialized", "DELETE": status = 202
            case "tools/list":
                let params = body["params"] as! JSONObject
                if params["cursor"] as? String == "next" {
                    result = ["tools": [["name": "calendar.today", "inputSchema": ["type": "object"], "annotations": ["readOnlyHint": true]] as JSONObject]]
                } else { result = ["tools": [], "nextCursor": "next"] }
            case "tools/call":
                let params = body["params"] as! JSONObject
                precondition(params["name"] as? String == "calendar.today")
                precondition((params["arguments"] as? JSONObject)?["zone"] as? String == "local")
                result = ["content": [["type": "text", "text": "星期三"]]]
                stream = true
            default: preconditionFailure("意外的 MCP 方法")
            }
            if status == 200 { output = ["jsonrpc": "2.0", "id": body["id"]!, "result": result] }
        } else if request.url!.path == "/user/balance" {
            precondition(request.httpMethod == "GET" && request.value(forHTTPHeaderField: "Authorization") == "Bearer test-model")
            output = ["is_available": false, "balance_infos": [["currency": "CNY", "total_balance": "0.00", "granted_balance": "0.00", "topped_up_balance": "0.00"]]]
        } else if request.url!.path == "/v1/tools/search" {
            precondition(request.httpMethod == "POST" && request.value(forHTTPHeaderField: "Authorization") == "Bearer test-model")
            precondition(body["count"] as? Int == 3)
            if body["query"] as? String == "无匹配的测试关键词" { output = ["results": []] }
            else if body["query"] as? String == "双色球 上一期 开奖号码" {
                output = ["results": [["title": "开奖测试公告", "url": "https://example.org/draw", "snippet": "测试期红球 01 02 03 04 05 06，蓝球 07"]]]
            } else {
                precondition(body["query"] as? String == "测试新闻")
                output = ["results": [["title": "示例新闻", "url": "https://example.org/story", "snippet": "已发布", "date": "2026-12-01"], ["title": "无效链接", "url": "file:///tmp/test", "snippet": "忽略"]]]
            }
        } else {
            precondition(request.url!.host == "api.deepseek.com" && request.value(forHTTPHeaderField: "Authorization") == "Bearer test-model")
            let messages = body["messages"] as! [JSONObject]
            let question = messages.last { $0["role"] as? String == "user" }?["content"] as? String
            if question == Self.streamingQuestion {
                sseEvents = [
                    #"{"choices":[{"delta":{"content":"{\"text\":\"今晚"}}]}"#,
                    #"{"choices":[{"delta":{"content":"吃**热腾腾**的大白饭！"}}]}"#,
                    #"{"choices":[{"delta":{"content":"\",\"actions\":[\"rice\"]}"},"finish_reason":"stop"}]}"#,
                    #"{"choices":[],"usage":{"prompt_cache_hit_tokens":12,"prompt_cache_miss_tokens":8}}"#,
                    "[DONE]"
                ]
            } else if question == Self.lotteryQuestion || question == "测试空搜索" {
                let empty = question == "测试空搜索"
                let msg: JSONObject
                if let result = messages.last(where: { $0["role"] as? String == "tool" }) {
                    precondition(body["tools"] == nil && body["tool_choice"] == nil)
                    let evidence = result["content"] as! String
                    precondition(empty ? evidence.contains("没有找到") : evidence.contains("红球 01 02 03 04 05 06"))
                    let answered = messages.last?["role"] as? String == "system" && !empty
                    msg = ["role": "assistant", "content": answered ? evidence : "稍等一下。"]
                } else if messages.last?["role"] as? String == "system" {
                    precondition(body["tools"] != nil && (body["tool_choice"] as? String == "required") == !empty)
                    let args = empty ? #"{"query":"无匹配的测试关键词"}"# : #"{"query":"双色球 上一期 开奖号码"}"#
                    msg = ["role": "assistant", "tool_calls": [["id": "query", "type": "function", "function": ["name": "search_web", "arguments": args]]]]
                } else {
                    msg = ["role": "assistant", "content": empty ? #"{"actions":[]}"# : Self.lookupAnnouncement]
                }
                output = ["choices": [["message": msg]], "usage": ["prompt_cache_hit_tokens": 30, "prompt_cache_miss_tokens": 10]]
            } else if messages.contains(where: { $0["content"] as? String == "联网查测试新闻" }) {
                let msg: JSONObject
                if messages.last?["role"] as? String == "tool" {
                    let result = messages.last?["content"] as! String
                    precondition(result.contains("已发布") && result.contains("https://example.org/story") && !result.contains("file:///"))
                    msg = ["role": "assistant", "content": "示例新闻已发布。来源 https://example.org/story"]
                } else {
                    msg = ["role": "assistant", "tool_calls": [["id": "search", "type": "function", "function": ["name": "search_web", "arguments": #"{"query":"测试新闻"}"#]]]]
                }
                output = ["choices": [["message": msg]], "usage": ["prompt_cache_hit_tokens": 30, "prompt_cache_miss_tokens": 10]]
            } else if messages.contains(where: { $0["content"] as? String == "本机工具联测" }) {
                let msg: JSONObject
                if messages.last?["role"] as? String == "tool" {
                    let results = Dictionary(uniqueKeysWithValues: messages.suffix(6).map { ($0["tool_call_id"] as! String, $0["content"] as! String) })
                    precondition(body["tools"] == nil && results.count == 6)
                    precondition(results["get_current_time"]!.contains("Asia/Tokyo") && !results["get_power_status"]!.isEmpty)
                    precondition(results["get_current_location"]!.contains("unexpected") && results["search_nearby_places"]!.contains("query"))
                    precondition(results["get_calendar_events"]!.contains("日期") && results["get_reminders"]!.contains("filter"))
                    msg = ["role": "assistant", "content": "本机工具验证完成。"]
                } else {
                    let names = (body["tools"] as! [JSONObject]).compactMap { ($0["function"] as? JSONObject)?["name"] as? String }
                    precondition(names == DesktopTool.allCases.map(\.rawValue))
                    let args = [#"{"timezone":"Asia/Tokyo"}"#, #"{"unexpected":true}"#, "{}", "{}", #"{"start":"不是日期"}"#, #"{"filter":"invalid"}"#]
                    let calls: [JSONObject] = zip(names, args).map { name, arguments in
                        ["id": name, "type": "function", "function": ["name": name, "arguments": arguments]]
                    }
                    msg = ["role": "assistant", "tool_calls": calls]
                }
                output = ["choices": [["message": msg]], "usage": ["prompt_cache_hit_tokens": 30, "prompt_cache_miss_tokens": 10]]
            } else if body["response_format"] == nil {
                precondition(messages.last?["content"] as? String == "整条字幕：开头、中段、结尾")
                output = ["choices": [["message": ["role": "assistant", "content": "一个包含开头到结尾的完整故事。"]]], "usage": ["prompt_cache_hit_tokens": 30, "prompt_cache_miss_tokens": 10]]
            } else {
                precondition(messages.contains { ($0["content"] as? String)?.contains("用茶杯作为例子") == true })
                precondition(messages.contains { ($0["content"] as? String)?.contains("下班叫退朝") == true })
                let msg: JSONObject
                if let last = messages.last, last["role"] as? String == "tool" {
                    precondition(last["content"] as? String == "星期三" && last["tool_call_id"] as? String == "turn-1")
                    msg = ["role": "assistant", "content": #"{"text":"周三，先走再吃饭。","actions":["left","rice"]}"#]
                } else {
                    let tools = body["tools"] as! [JSONObject]
                    let alias = (tools[0]["function"] as! JSONObject)["name"]!
                    msg = ["role": "assistant", "tool_calls": [["id": "turn-1", "type": "function", "function": ["name": alias, "arguments": #"{"zone":"local"}"#]]]]
                }
                output = ["choices": [["message": msg]], "usage": ["prompt_cache_hit_tokens": 30, "prompt_cache_miss_tokens": 10]]
            }
        }

        if let sseEvents {
            headers["Content-Type"] = "text/event-stream"
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: nil, headerFields: headers)!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for event in sseEvents {
                client?.urlProtocol(self, didLoad: Data("data: \(event)\n\n".utf8))
            }
            client?.urlProtocolDidFinishLoading(self)
            return
        }

        if stream { headers["Content-Type"] = "text/event-stream" }
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        if status == 200 {
            let json = try! JSONSerialization.data(withJSONObject: output)
            if stream {
                client?.urlProtocol(self, didLoad: Data("event: message\r\ndata: ".utf8))
                client?.urlProtocol(self, didLoad: json)
                client?.urlProtocol(self, didLoad: Data("\r\n\r\n".utf8))
            } else { client?.urlProtocol(self, didLoad: json) }
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@Suite("DeepSeek, Streaming & MCP")
struct DeepSeekAndMCPTests {
    @Test func replyStreamExtractorIncrementalJSONAndPlainText() {
        var extractor = ReplyStreamExtractor()
        #expect(extractor.append("{") == nil)
        #expect(extractor.append("\"actions\":[\"rice\"],\"te") == nil)
        #expect(extractor.append("xt\":\"") == nil)
        #expect(extractor.append("你好") == "你好")
        #expect(extractor.append("\\n世界\\u0021") == "你好\n世界!")
        #expect(extractor.append("\",\"extra\":1}") == "你好\n世界!")

        var plain = ReplyStreamExtractor()
        #expect(plain.append("直接说") == "直接说")
        #expect(plain.append("大白话") == "直接说大白话")

        var fenced = ReplyStreamExtractor()
        #expect(fenced.append("```json\n{\"text\":\"") == nil)
        #expect(fenced.append("围栏正文") == "围栏正文")
    }

    @Test func pendingWorkDetection() {
        for finalText in ["我帮你查到了官方公告。", "本鲸这就去翻一下。红球见下文。", "本期尚未开奖。"] {
            #expect(Reply.parse(finalText)?.pendingWork == nil)
        }
        for progress in ["我查一下。", "稍等，我帮你查一下，查完告诉你。", "我来看看今天的日程。", "稍等一下。"] {
            #expect(Reply.parse(progress)?.pendingWork != nil)
        }
    }

    @Test @MainActor func sseStreamingResponseAndUsageAccounting() async throws {
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [NetworkFixture.self]
        let session = URLSession(configuration: cfg)
        let store = try ChatStore(path: ":memory:")
        var partials: [String] = []
        let reply = try await DeepSeek.respond(
            key: "test-model", history: [], activity: .idle, input: NetworkFixture.streamingQuestion,
            skill: nil, client: nil, session: session, store: store,
            status: { _ in }, authorize: { _, _, _ in false },
            onPartialText: { partials.append($0) }
        )
        #expect(reply.text == "今晚吃**热腾腾**的大白饭！")
        #expect(reply.actions == ["rice"])
        #expect(partials.count >= 2)
        #expect(partials.first == "今晚")
        #expect(partials.last == "今晚吃**热腾腾**的大白饭！")
        #expect(try store.cacheSummary().contains("60.0%"))
    }

    @Test @MainActor func locationLookupAndCancellation() async throws {
        let manager = LocationFixture()
        let denied = try await LocationLookup(manager: manager).read()
        #expect(denied.contains("定位服务"))
        #expect(!manager.requested)

        manager.permission = .authorizedAlways
        let stale = try await LocationLookup(manager: manager).read()
        #expect(stale.contains("近期位置"))

        manager.timestamp = Date()
        let imprecise = try await LocationLookup(manager: manager).read(query: "咖啡馆", radius: 200)
        #expect(imprecise.contains("超过 200 米"))

        if #available(macOS 26, *) {
            let origin = CLLocation(latitude: 31.23, longitude: 121.47)
            func place(_ longitude: Double, _ name: String) -> MKMapItem {
                let item = MKMapItem(location: CLLocation(latitude: 31.23, longitude: longitude), address: nil)
                item.name = name
                return item
            }
            let results = LocationLookup.nearbyResults([place(122, "范围外"), place(121.472, "公园"), place(121.4701, "咖啡馆")], near: origin, radius: 1000)
            #expect(results.count == 2)
            #expect(results[0].hasPrefix("咖啡馆"))
            #expect(results[1].hasPrefix("公园"))
        }

        manager.permission = .notDetermined
        let waiting = Task { try await LocationLookup(manager: manager).read() }
        while !manager.requested { await Task.yield() }
        waiting.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await waiting.value
        }
    }

    @Test @MainActor func mcpAndToolsAndSearchEndToEnd() async throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let skillRoot = root.appendingPathComponent("skills/sample")
        try fm.createDirectory(at: skillRoot, withIntermediateDirectories: true)
        try "---\nname: sample\n---\n用茶杯作为例子。".write(to: skillRoot.appendingPathComponent("SKILL.md"), atomically: true, encoding: .utf8)
        let folder = SkillDirectory(path: skillRoot.deletingLastPathComponent().path)
        let skills = try LocalSkill.discover(folder)
        #expect(skills.count == 1)
        #expect(skills[0].name == "sample")

        let server = MCPServer(name: "测试", endpoint: try MCPServer.url("https://tools.invalid/mcp"))
        let cfg = URLSessionConfiguration.ephemeral
        cfg.protocolClasses = [NetworkFixture.self]
        let session = URLSession(configuration: cfg)
        let client = MCPClient(server, token: "test-mcp", session: session)

        let videoSummary = try await DeepSeek.summarize("整条字幕：开头、中段、结尾", key: "test-model", session: session)
        #expect(videoSummary.hasPrefix("视频总结 · "))

        let reply = try await DeepSeek.respond(
            key: "test-model", history: [], activity: .idle, input: "今天周几？",
            facts: ["下班叫退朝"], skill: skills[0], client: client, session: session,
            status: { _ in }, authorize: { _, _, _ in false }
        )
        #expect(reply.text == "周三，先走再吃饭。")
        await client.finish()

        let desktop = try await DeepSeek.respond(
            key: "test-model", history: [], activity: .idle, input: "本机工具联测",
            skill: nil, client: nil, session: session,
            status: { _ in }, authorize: { _, _, _ in false }
        )
        #expect(desktop.text == "本机工具验证完成。")

        let noHits = try await DeepSeek.respond(
            key: "test-model", history: [], activity: .idle, input: "测试空搜索",
            skill: nil, client: nil, session: session,
            status: { _ in }, authorize: { _, _, _ in false }
        )
        #expect(noHits.text == "没有找到相关网页。")

        let draw = try await DeepSeek.respond(
            key: "test-model", history: [], activity: .idle, input: NetworkFixture.lotteryQuestion,
            skill: nil, client: nil, session: session,
            status: { _ in }, authorize: { _, _, _ in false }
        )
        #expect(draw.text.contains("蓝球 07") && draw.text.contains("https://example.org/draw"))

        let badZone = try await DesktopTool.time.call(["timezone": .string("Mars/Crater")], key: "test-model", session: session, store: nil)
        #expect(badZone.contains("无效"))

        let balance = try await DeepSeek.balance(key: "test-model", session: session)
        #expect(balance.text.contains("CNY 0.00"))
        #expect(balance.action == Activity.brokePurse.file)

        let searchReply = try await DeepSeek.respond(
            key: "test-model", history: [], activity: .think, input: "联网查测试新闻",
            skill: nil, client: nil, session: session,
            status: { _ in }, authorize: { _, _, _ in false }
        )
        #expect(searchReply.text.contains("https://example.org/story"))
    }

    @Test func streamingMultipartFileWriter() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let src = root.appendingPathComponent("note.txt")
        try Data("hello whale".utf8).write(to: src)
        let dest = root.appendingPathComponent("body.multipart")
        try ChatAttachment.writeMultipartBody(
            to: dest, boundary: "B123", purpose: "user_data",
            filename: "note.txt", sourceURL: src, pastedData: nil,
            limit: 1024, displayName: "note.txt"
        )
        let text = try String(contentsOf: dest, encoding: .utf8)
        #expect(text.contains("--B123\r\n"))
        #expect(text.contains("filename=\"note.txt\""))
        #expect(text.contains("hello whale"))
        #expect(text.hasSuffix("--B123--\r\n"))
    }
}
