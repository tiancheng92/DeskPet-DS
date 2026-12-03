import Foundation
import os
import Testing
@testable import DeskPetCore

/// Routes requests to a per-test handler keyed by a unique host suffix-free path match.
private final class BiliAPIFixture: URLProtocol, @unchecked Sendable {
    typealias Handler = @Sendable (URLRequest) throws -> (Int, Data)
    static let handler = OSAllocatedUnfairLock<Handler?>(initialState: nil)
    static let captured = OSAllocatedUnfairLock<[URLRequest]>(initialState: [])

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var copy = request
        if copy.httpBody == nil, let stream = copy.httpBodyStream {
            stream.open()
            var data = Data(), buffer = [UInt8](repeating: 0, count: 4096)
            while stream.hasBytesAvailable {
                let count = stream.read(&buffer, maxLength: buffer.count)
                if count <= 0 { break }
                data.append(buffer, count: count)
            }
            stream.close()
            copy.httpBody = data
        }
        let recorded = copy
        Self.captured.withLock { $0.append(recorded) }
        guard let handler = Self.handler.withLock({ $0 }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (status, data) = try handler(copy)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func json(_ object: Any) throws -> Data {
    try JSONSerialization.data(withJSONObject: object)
}

private func contentString(_ object: [String: Any]) throws -> String {
    String(decoding: try json(object), as: UTF8.self)
}

@Suite("Bili API parsing", .serialized)
struct BiliAPIParsingTests {
    private let credential = BiliCredential(sessdata: "s", biliJct: "jct", dedeUserID: "42", buvid3: "b", username: "u", uid: 42)

    private func makeClient(_ handler: @escaping BiliAPIFixture.Handler) -> BiliScrollClient {
        BiliAPIFixture.handler.withLock { $0 = handler }
        BiliAPIFixture.captured.withLock { $0 = [] }
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [BiliAPIFixture.self]
        return BiliScrollClient(session: URLSession(configuration: config), minInterval: 0)
    }

    @Test func looseIntegerFields() {
        #expect(BiliJSON.int64(NSNumber(value: 7)) == 7)
        #expect(BiliJSON.int64(Int64(9_000_000_000)) == 9_000_000_000)
        #expect(BiliJSON.int64(12) == 12)
        #expect(BiliJSON.int64("12") == 0)
        #expect(BiliJSON.int64(nil) == 0)
        #expect(BiliJSON.int64(NSNull()) == 0)
    }

    @Test func parseViewDictFallbacksAndRejection() throws {
        let parsed = try JSONSerialization.jsonObject(with: json([
            "bvid": "BV1View000001", "aid": 5_000_000_001, "cid": 0,
            "pages": [["cid": 777], ["cid": 778]],
            "title": "标题", "owner": ["name": "UP 主", "mid": 9],
            "pic": "//i0.hdslb.com/cover.jpg", "duration": 3725,
            "stat": ["view": 123_456], "pubdate": 1_764_000_000, "desc": "简介"
        ])) as! [String: Any]
        let summary = try #require(BiliScrollClient.parseViewDict(parsed))
        #expect(summary.aid == 5_000_000_001)
        #expect(summary.cid == 777)
        #expect(summary.upName == "UP 主")
        #expect(summary.upMid == 9)
        #expect(summary.coverURL == "https://i0.hdslb.com/cover.jpg")
        #expect(summary.durationText == "1:02:05")
        #expect(summary.playCount == 123_456)
        #expect(summary.pubDate == 1_764_000_000)
        #expect(summary.description == "简介")

        let minimal = try #require(BiliScrollClient.parseViewDict(["bvid": "BV1Min0000001"]))
        #expect(minimal.aid == 0 && minimal.cid == 0 && minimal.playCount == 0)
        #expect(minimal.durationText == "00:00")
        #expect(BiliScrollClient.parseViewDict(["bvid": ""]) == nil)
        #expect(BiliScrollClient.parseViewDict(["title": "no bvid"]) == nil)
    }

    @Test func fetchDMMessagesParsesCardsTextAndKeys() async throws {
        let messages: [[String: Any]] = [
            // Newest first, as returned by the API; the client reverses to chronological order.
            ["msg_type": 1, "sender_uid": 42, "timestamp": 1005, "msg_key": "k-string",
             "content": try contentString(["content": "看看这个 BV1Text00001 吧"])],
            ["msg_type": 8, "sender_uid": 7, "timestamp": 1004, "msg_seqno": 99,
             "content": try contentString(["jump_url": "https://www.bilibili.com/video/BV1Jump00001?p=1", "headline": "跳转卡片"])],
            ["msg_type": 7, "sender_uid": 7, "timestamp": 1003, "msg_key": 30003,
             "content": try contentString(["bvid": "BV1Card00001", "title": String(repeating: "长", count: 100), "author": "作者"])],
            ["msg_type": 2, "sender_uid": 7, "timestamp": 1002, "msg_key": 30002,
             "content": try contentString(["url": "https://i0.hdslb.com/image.png"])],
            ["msg_type": 7, "sender_uid": 7, "timestamp": 1001,
             "content": try contentString(["content": "类型 7 但不是视频卡片"])],
            ["msg_type": 1, "sender_uid": 7, "timestamp": 1000, "msg_key": 30000, "content": "not json"]
        ]
        let payload = try json(["code": 0, "data": ["messages": messages]])
        let client = makeClient { request in
            #expect(request.url?.path.hasSuffix("/fetch_session_msgs") == true)
            #expect(request.url?.query?.contains("talker_id=7") == true)
            #expect(request.url?.query?.contains("size=50") == true)
            #expect(request.value(forHTTPHeaderField: "Referer") == "https://message.bilibili.com/")
            #expect(request.value(forHTTPHeaderField: "Cookie")?.contains("SESSDATA=s") == true)
            return (200, payload)
        }

        let parsed = try await client.fetchDMMessages(talkerID: 7, size: 500, credential: credential)
        #expect(parsed.map(\.timestamp) == [1000, 1001, 1002, 1003, 1004, 1005])

        #expect(parsed[0].text == "[非文字消息]")
        #expect(parsed[0].key == "30000")
        #expect(parsed[0].sharedBVID == nil)

        #expect(parsed[1].isCard == false)
        #expect(parsed[1].text == "类型 7 但不是视频卡片")
        #expect(parsed[1].key == "1001")

        #expect(parsed[2].text == "[非文字消息]")
        #expect(parsed[2].isCard == false)

        #expect(parsed[3].isCard)
        #expect(parsed[3].sharedBVID == "BV1Card00001")
        #expect(parsed[3].text == "[分享视频] \(String(repeating: "长", count: 80)) / 作者 BV1Card00001")
        #expect(parsed[3].key == "30003")

        #expect(parsed[4].isCard)
        #expect(parsed[4].sharedBVID == "BV1Jump00001")
        #expect(parsed[4].text == "[分享视频] 跳转卡片 BV1Jump00001")
        #expect(parsed[4].key == "99")

        #expect(parsed[5].senderUID == 42)
        #expect(parsed[5].sharedBVID == "BV1Text00001")
        #expect(parsed[5].key == "k-string")
    }

    @Test func listDMSessionsParsesPreviewsAndDropsInvalidTalkers() async throws {
        let client = makeClient { request in
            #expect(request.url?.path.hasSuffix("/get_sessions") == true)
            return (200, try json(["code": 0, "data": ["session_list": [
                ["talker_id": 7, "unread_count": 2, "last_msg": ["timestamp": 1700, "content": try contentString(["content": "你好"])]],
                ["talker_id": 8, "unread_count": 0, "last_msg": ["timestamp": 1600, "content": try contentString(["title": String(repeating: "题", count: 90)])]],
                ["talker_id": 9, "last_msg": ["timestamp": 1500, "content": "plain"]],
                ["talker_id": 0, "unread_count": 5],
                ["unread_count": 1]
            ]]]))
        }
        let sessions = try await client.listDMSessions(credential: credential)
        #expect(sessions == [
            BiliDMSession(talkerID: 7, unreadCount: 2, lastTimestamp: 1700, preview: "你好"),
            BiliDMSession(talkerID: 8, unreadCount: 0, lastTimestamp: 1600, preview: String(repeating: "题", count: 80)),
            BiliDMSession(talkerID: 9, unreadCount: 0, lastTimestamp: 1500, preview: "")
        ])
    }

    @Test func biliErrorEnvelopeAndMalformedResponsesThrow() async throws {
        let client = makeClient { request in
            if request.url?.path.contains("get_sessions") == true {
                return (200, try json(["code": -101, "message": "账号未登录"]))
            }
            return (200, Data("<html>".utf8))
        }
        await #expect(throws: ExtensionError.self) { _ = try await client.listDMSessions(credential: credential) }
        do {
            _ = try await client.listDMSessions(credential: credential)
        } catch {
            #expect(error.localizedDescription.contains("账号未登录"))
        }
        await #expect(throws: ExtensionError.self) { _ = try await client.fetchDMMessages(talkerID: 7, credential: credential) }
    }

    @Test func pollQRLoginRejectsMalformedJSONAndHTTPErrors() async throws {
        let client = makeClient { request in
            let key = request.url?.query ?? ""
            if key.contains("bad-json") { return (200, Data("not json".utf8)) }
            if key.contains("no-data") { return (200, try json(["code": -400, "message": "请求错误"])) }
            if key.contains("http-error") { return (502, Data()) }
            return (200, try json(["code": 0, "data": ["code": 86038, "message": "二维码已失效"]]))
        }
        #expect(try await client.pollQRLogin(key: "fine") == .expired)
        await #expect(throws: ExtensionError.self) { _ = try await client.pollQRLogin(key: "bad-json") }
        await #expect(throws: ExtensionError.self) { _ = try await client.pollQRLogin(key: "no-data") }
        await #expect(throws: ExtensionError.self) { _ = try await client.pollQRLogin(key: "http-error") }
    }

    @Test func formPostsShareHeadersAndEnvelopeChecks() async throws {
        let client = makeClient { request in
            if request.url?.path.hasSuffix("/reply/add") == true {
                let body = String(decoding: request.httpBody ?? Data(), as: UTF8.self)
                return body.contains("message=fail")
                    ? (200, try json(["code": 12015, "message": "评论被拦截"]))
                    : (200, try json(["code": 0, "data": [:]]))
            }
            return (500, Data())
        }

        try await client.postComment(bvid: "BV1Post000001", aid: 11, text: "具体 & 评论", credential: credential)
        let comment = try #require(BiliAPIFixture.captured.withLock { $0.last })
        #expect(comment.httpMethod == "POST")
        #expect(comment.value(forHTTPHeaderField: "Origin") == "https://www.bilibili.com")
        #expect(comment.value(forHTTPHeaderField: "Referer") == "https://www.bilibili.com/video/BV1Post000001/")
        #expect(comment.value(forHTTPHeaderField: "Content-Type") == "application/x-www-form-urlencoded; charset=UTF-8")
        let body = String(decoding: comment.httpBody ?? Data(), as: UTF8.self)
        #expect(body == "oid=11&type=1&message=%E5%85%B7%E4%BD%93%20%26%20%E8%AF%84%E8%AE%BA&plat=1&csrf=jct")

        do {
            try await client.postComment(bvid: "BV1Post000001", aid: 11, text: "fail", credential: credential)
            Issue.record("Expected the Bilibili error envelope to throw")
        } catch {
            #expect(error.localizedDescription.contains("评论被拦截"))
        }

        do {
            try await client.sendDM(to: 7, text: "你好", credential: credential)
            Issue.record("Expected HTTP 500 to throw")
        } catch {
            #expect(error.localizedDescription == "发送 B 站私信失败。")
        }
        let dm = try #require(BiliAPIFixture.captured.withLock { $0.last })
        #expect(dm.value(forHTTPHeaderField: "Origin") == "https://message.bilibili.com")
        let dmBody = String(decoding: dm.httpBody ?? Data(), as: UTF8.self)
        #expect(dmBody.contains("msg%5Bsender_uid%5D=42"))
        #expect(dmBody.contains("msg%5Breceiver_id%5D=7"))
        #expect(dmBody.contains("csrf_token=jct"))

        #expect(BiliScrollClient.formEncode([("a b", "c&d"), ("k", "")]) == "a%20b=c%26d&k=")
    }
}
