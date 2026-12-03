import Foundation
import os
import Testing
@testable import DeskPetCore

@Suite("DeepSeek requests & status mapping")
struct DeepSeekRequestTests {
    private static func body(_ request: URLRequest) throws -> [String: Any] {
        let data = try #require(request.httpBody)
        return try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    private static func errorMessage(_ body: () throws -> Void) -> String? {
        do { try body(); return nil } catch { return error.localizedDescription }
    }

    @Test func jsonRequestHelperHeaders() throws {
        let url = URL(string: "https://api.example.com/v1")!
        let post = try URLRequest.json(url: url, bearer: "k1", payload: ["a": 1], timeout: 12)
        #expect(post.httpMethod == "POST")
        #expect(post.timeoutInterval == 12)
        #expect(post.value(forHTTPHeaderField: "Authorization") == "Bearer k1")
        #expect(post.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(try Self.body(post)["a"] as? Int == 1)

        let get = URLRequest.json(url: url, method: "GET", bearer: "k2", timeout: 5)
        #expect(get.httpMethod == "GET")
        #expect(get.value(forHTTPHeaderField: "Content-Type") == nil)
        #expect(get.value(forHTTPHeaderField: "Authorization") == "Bearer k2")
        #expect(get.httpBody == nil)

        let anonymous = URLRequest.json(url: url, method: "DELETE", timeout: 3)
        #expect(anonymous.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(anonymous.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(anonymous.allHTTPHeaderFields?.count == 1)
    }

    @Test func checkStatusMapsHTTPCodes() {
        #expect(Self.errorMessage { try DeepSeek.checkStatus(200) } == nil)
        #expect(Self.errorMessage { try DeepSeek.checkStatus(204) } == nil)
        #expect(Self.errorMessage { try DeepSeek.checkStatus(401) } == "DeepSeek 拒绝了密钥，请重新配置。")
        #expect(Self.errorMessage { try DeepSeek.checkStatus(403) } == "DeepSeek 拒绝了密钥，请重新配置。")
        #expect(Self.errorMessage { try DeepSeek.checkStatus(402) } == "DeepSeek 账户余额不足。")
        #expect(Self.errorMessage { try DeepSeek.checkStatus(429) } == "请求太频繁，请稍后重试。")
        #expect(Self.errorMessage { try DeepSeek.checkStatus(503) } == "DeepSeek 请求失败（HTTP 503）。")
        #expect(Self.errorMessage { try DeepSeek.checkStatus(0) } == "DeepSeek 请求失败（HTTP 0）。")
        do {
            try DeepSeek.checkStatus(429)
        } catch let error as NSError {
            #expect(error.domain == "DeskPet.DeepSeek")
            #expect(error.code == 429)
        }
    }

    @Test func speechStatusMapping() throws {
        var wav = Data("RIFF".utf8)
        wav.append(contentsOf: [0, 0, 0, 0])
        wav.append(Data("WAVEfmt ".utf8))
        #expect(try DeepSeek.checkSpeechResponse(status: 200, data: wav) == wav)
        #expect(Self.errorMessage { _ = try DeepSeek.checkSpeechResponse(status: 200, data: Data("{}".utf8)) } == "语音服务返回的音频无效。")
        #expect(Self.errorMessage { _ = try DeepSeek.checkSpeechResponse(status: 400, data: Data()) } == "这条回复无法合成，请检查文本长度或内容。")
        #expect(Self.errorMessage { _ = try DeepSeek.checkSpeechResponse(status: 413, data: Data()) } == "这条回复无法合成，请检查文本长度或内容。")
        #expect(Self.errorMessage { _ = try DeepSeek.checkSpeechResponse(status: 401, data: Data()) } == "语音服务拒绝了密钥，请检查 DeepSeek 配置。")
        #expect(Self.errorMessage { _ = try DeepSeek.checkSpeechResponse(status: 403, data: Data()) } == "语音服务拒绝了密钥，请检查 DeepSeek 配置。")
        #expect(Self.errorMessage { _ = try DeepSeek.checkSpeechResponse(status: 402, data: Data()) } == "DeepSeek 账户余额不足。")
        #expect(Self.errorMessage { _ = try DeepSeek.checkSpeechResponse(status: 429, data: Data()) } == "语音请求太频繁，请稍后重试。")
        #expect(Self.errorMessage { _ = try DeepSeek.checkSpeechResponse(status: 500, data: wav) } == "语音服务暂时不可用（HTTP 500）。")
    }

    @Test func chatRequestBodyShape() throws {
        let tool = DeepSeek.WireToolDefinition(function: .init(name: "get_time", description: "时间", parameters: ["type": "object"]))
        let messages = [
            DeepSeek.WireChatMessage(role: "system", text: "你是大肥鱼"),
            DeepSeek.WireChatMessage(role: "user", blocks: [.init(type: "text", text: "看附件", file_id: nil), .init(type: "file", text: nil, file_id: "file-1")])
        ]

        let json = try DeepSeek.makeChatRequest(key: "sk-x", messages: messages, tools: [tool], plainText: false, requireTool: true, stream: true)
        #expect(json.url == DeepSeekConfig.chatCompletionsURL)
        #expect(json.httpMethod == "POST")
        #expect(json.timeoutInterval == DeepSeekConfig.chatTimeout)
        #expect(json.value(forHTTPHeaderField: "Authorization") == "Bearer sk-x")
        #expect(json.value(forHTTPHeaderField: "Content-Type") == "application/json")
        let body = try Self.body(json)
        #expect(body["model"] as? String == DeepSeekConfig.model)
        #expect(body["max_tokens"] as? Int == 1024)
        #expect((body["thinking"] as? [String: Any])?["type"] as? String == "disabled")
        #expect((body["response_format"] as? [String: Any])?["type"] as? String == "json_object")
        #expect(body["tool_choice"] as? String == "required")
        #expect(body["stream"] as? Bool == true)
        #expect((body["stream_options"] as? [String: Any])?["include_usage"] as? Bool == true)
        let tools = try #require(body["tools"] as? [[String: Any]])
        #expect(tools.first?["type"] as? String == "function")
        #expect((tools.first?["function"] as? [String: Any])?["name"] as? String == "get_time")
        let wire = try #require(body["messages"] as? [[String: Any]])
        #expect(wire.map { $0["role"] as? String } == ["system", "user"])
        #expect(wire[0]["content"] as? String == "你是大肥鱼")
        let blocks = try #require(wire[1]["content"] as? [[String: Any]])
        #expect(blocks.last?["file_id"] as? String == "file-1")

        let plain = try DeepSeek.makeChatRequest(key: "sk-x", messages: messages, tools: [], plainText: true, requireTool: false, stream: false)
        let plainBody = try Self.body(plain)
        #expect(plainBody["max_tokens"] as? Int == 2048)
        for absent in ["response_format", "tools", "tool_choice", "stream", "stream_options"] {
            #expect(plainBody[absent] == nil, "\(absent) should be omitted")
        }

        let capped = try DeepSeek.makeChatRequest(key: "sk-x", messages: messages, tools: [], plainText: true, requireTool: false, maxTokens: 320, stream: false)
        #expect(try Self.body(capped)["max_tokens"] as? Int == 320)
    }

    @Test func balanceAndSearchHaveExplicitTimeouts() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [CapturingURLProtocol.self]
        let session = URLSession(configuration: config)

        let balance = try await DeepSeek.balance(key: "sk-b", session: session)
        #expect(balance.is_available)
        _ = try await DeepSeek.search(["query": "鲸鱼"], key: "sk-s", session: session)

        let captured = CapturingURLProtocol.requests.withLock { $0 }
        let balanceRequest = try #require(captured.first { $0.url?.path.hasSuffix("user/balance") == true })
        #expect(balanceRequest.httpMethod == "GET")
        #expect(balanceRequest.timeoutInterval == DeepSeekConfig.balanceTimeout)
        #expect(balanceRequest.value(forHTTPHeaderField: "Authorization") == "Bearer sk-b")
        #expect(balanceRequest.value(forHTTPHeaderField: "Content-Type") == nil)
        let searchRequest = try #require(captured.first { $0.url?.path.hasSuffix("tools/search") == true })
        #expect(searchRequest.httpMethod == "POST")
        #expect(searchRequest.timeoutInterval == DeepSeekConfig.searchTimeout)
        #expect(searchRequest.value(forHTTPHeaderField: "Content-Type") == "application/json")
        #expect(DeepSeekConfig.balanceTimeout < 60 && DeepSeekConfig.searchTimeout < 60)
    }
}

private final class CapturingURLProtocol: URLProtocol, @unchecked Sendable {
    static let requests = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        Self.requests.withLock { $0.append(request) }
        let isBalance = request.url?.path.hasSuffix("user/balance") == true
        let json = isBalance
            ? #"{"is_available":true,"balance_infos":[{"currency":"CNY","total_balance":"8.00","granted_balance":"0","topped_up_balance":"8.00"}]}"#
            : #"{"results":[{"title":"鲸鱼","url":"https://example.com/whale","snippet":"蓝鲸"}]}"#
        let data = Data(json.utf8)
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: data)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}
