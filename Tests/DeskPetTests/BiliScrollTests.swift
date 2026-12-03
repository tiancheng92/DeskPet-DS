import AppKit
import Foundation
import Testing
@testable import DeskPetCore

private final class BiliMockURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

private func makeMockSession() -> URLSession {
    let config = URLSessionConfiguration.ephemeral
    config.protocolClasses = [BiliMockURLProtocol.self]
    return URLSession(configuration: config)
}

private func readRequestBody(_ req: URLRequest) -> Data? {
    if let body = req.httpBody { return body }
    guard let stream = req.httpBodyStream else { return nil }
    stream.open()
    defer { stream.close() }
    var data = Data()
    var buffer = [UInt8](repeating: 0, count: 4096)
    while stream.hasBytesAvailable {
        let count = stream.read(&buffer, maxLength: buffer.count)
        if count <= 0 { break }
        data.append(buffer, count: count)
    }
    return data
}

private func jsonResponse(url: URL, status: Int = 200, headers: [String: String] = [:], object: Any) throws -> (HTTPURLResponse, Data) {
    var allHeaders = headers
    if allHeaders["Content-Type"] == nil {
        allHeaders["Content-Type"] = "application/json; charset=utf-8"
    }
    let data = try JSONSerialization.data(withJSONObject: object)
    let resp = HTTPURLResponse(url: url, statusCode: status, httpVersion: "HTTP/1.1", headerFields: allHeaders)!
    return (resp, data)
}

@Suite("BiliScroll", .serialized)
struct BiliScrollTests {

    @Test("WBI mixin key & MD5 signing are deterministic and strip unsafe characters")
    func wbiSigning() {
        let img = "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png"
        let sub = "https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"
        let mk = BiliWBISigner.mixinKey(imgURL: img, subURL: sub)
        #expect(mk.count == 32)
        #expect(mk == "ea1db124af3c7062474693fa704f4ff8")

        let q1 = BiliWBISigner.signedQuery(params: ["keyword": "Swift!()*'开发", "page": "1"], mixinKey: mk, timestamp: 1_700_000_000)
        let q2 = BiliWBISigner.signedQuery(params: ["page": "1", "keyword": "Swift!()*'开发"], mixinKey: mk, timestamp: 1_700_000_000)
        #expect(q1 == q2)
        #expect(q1.contains("wts=1700000000"))
        #expect(q1.contains("w_rid="))
        #expect(!q1.contains("!"))
    }

    @Test("URL, subtitle allowlist, empty credit detection, and QR image helpers")
    func helpersAndQR() {
        #expect(BiliURLHelper.normalizeHTTPS("//aisubtitle.hdslb.com/a.json") == "https://aisubtitle.hdslb.com/a.json")
        #expect(BiliURLHelper.isAllowedSubtitleHost(URL(string: "https://aisubtitle.hdslb.com/x.json")!))
        #expect(!BiliURLHelper.isAllowedSubtitleHost(URL(string: "https://evil.example.com/x.json")!))
        #expect(!BiliURLHelper.isAllowedSubtitleHost(URL(string: "http://aisubtitle.hdslb.com/x.json")!))
        #expect(BiliURLHelper.stripHTMLTags("<em class=\"keyword\">Swift</em> 6 &amp; Mac") == "Swift 6 & Mac")
        #expect(BiliURLHelper.extractBVID(from: "看这个 https://www.bilibili.com/video/BV1Ab411c7De/?p=1") == "BV1Ab411c7De")
        #expect(BiliURLHelper.extractAllBVIDs(from: "1. BV1Am1az8En8 2. BV1uT1QzbEmM 3. BV1Am1az8En8") == ["BV1Am1az8En8", "BV1uT1QzbEmM"])

        let creditOnly = BiliSubtitleResult(text: "字幕by小蓝鲸", sampled: false, trackLang: "ai-zh")
        #expect(creditOnly.isEmpty)
        let realSub = BiliSubtitleResult(text: "大家好今天来拆解 Swift 并发\n第二句细节展开", sampled: false, trackLang: "zh-CN")
        #expect(!realSub.isEmpty)

        let qr = BiliQRImage.generate(from: "https://passport.bilibili.com/h5-app/passport/login/scan?navhide=1", size: 160)
        #expect(qr != nil)
        #expect(Int(qr?.size.width ?? 0) == 160)
    }

    @Test("Style gate blocks clichés, short replies, and similar comments")
    func styleGate() {
        #expect(BiliStyleGate.rejectionReason(text: "不错", recentLedger: [], existingComments: []) != nil)
        #expect(BiliStyleGate.rejectionReason(text: "讲得真好，今天又学到了很多东西", recentLedger: [], existingComments: []) != nil)
        let recent = ["第 4 分钟讲内存对齐那段把 Struct padding 拆得很透彻"]
        #expect(BiliStyleGate.rejectionReason(
            text: "第 4 分钟讲内存对齐那段把 Struct padding 拆得很透彻！",
            recentLedger: recent,
            existingComments: []
        ) != nil)
        #expect(BiliStyleGate.rejectionReason(
            text: "开头把旧版渲染管线的纹理复制开销拿 Instruments 截图对比出来很直观",
            recentLedger: recent,
            existingComments: ["前排打卡支持UP主"]
        ) == nil)
    }

    @Test("SQLite persistence, deduplication, schedule window, and Markdown export")
    @MainActor
    func storeAndExport() throws {
        let store = try ChatStore(path: ":memory:")
        try store.verifyBiliTablesReadable()

        var cfg = BiliScrollConfig()
        cfg.keywords = BiliScrollConfig.parseKeywords("Swift，AI编程, Swift")
        cfg.dailyTarget = 5
        cfg.scheduleEnabled = true
        cfg.scheduleTimes = [BiliScheduleSlot(hour: 0, minute: 35), BiliScheduleSlot(hour: 21, minute: 0)]
        try store.setBiliScrollConfig(cfg)
        let loaded = try store.biliScrollConfig()
        #expect(loaded.keywords == ["Swift", "AI编程"])
        #expect(loaded.dailyTarget == 5)
        #expect(loaded.scheduleTimes.map(\.formatted) == ["00:35", "21:00"])
        #expect(loaded.deliveryMode == .deskPetOnly)
        #expect(!loaded.dmBidirectionalEnabled)

        // Legacy v1 single-time config migration check
        let legacyJSON = Data("{\"scheduleEnabled\":true,\"scheduleHour\":7,\"scheduleMinute\":45,\"lastScheduledRunDate\":\"2026-12-03\"}".utf8)
        let migrated = try JSONDecoder().decode(BiliScrollConfig.self, from: legacyJSON)
        #expect(migrated.scheduleTimes == [BiliScheduleSlot(hour: 7, minute: 45)])
        #expect(migrated.hasTriggeredSlot(BiliScheduleSlot(hour: 7, minute: 45), day: "2026-12-03"))

        let cred = BiliCredential(sessdata: "s123", biliJct: "j456", dedeUserID: "10001", buvid3: "b789", username: "鲸鱼", uid: 10001)
        try store.setBiliCredential(cred)
        #expect(try store.biliCredential() == cred)

        let now = Date()
        let v1 = BiliSeenVideo(
            bvid: "BV1Test000001", title: "Swift 6 并发实战", upName: "代码鲸",
            coverURL: "https://i0.hdslb.com/cover1.jpg", tier: .worthWatching, status: .picked,
            reason: "从 actor 隔离到 Sendable 讲得很扎实", oneLiner: "用真实工程重构演示 Swift 6 零数据竞争",
            playCount: 45_200, durationText: "12:30", runDate: "2026-12-03", createdAt: now, commentText: ""
        )
        try store.upsertBiliSeenVideo(v1)
        // Simulate a video watched & summarized in Chrome
        try store.set(Data("总结正文".utf8), for: "video.summary./video/BV1Chrome009/?1")
        let allExcluded = try store.biliAllExcludedBVIDs()
        #expect(allExcluded.contains("BV1Test000001"))
        #expect(allExcluded.contains("BV1Chrome009"))
        #expect(try store.biliSeenVideos(tier: .worthWatching).count == 1)
        #expect(try store.biliSeenVideos(tier: .notWorth).isEmpty)

        // Multi-slot schedule window check
        let cal = Calendar.current
        let at0040 = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 0, minute: 40))!
        let at0110 = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 1, minute: 10))!
        let at2105 = cal.date(from: DateComponents(year: 2026, month: 12, day: 3, hour: 21, minute: 5))!
        #expect(BiliScrollRunner.shouldTriggerSchedule(config: loaded, now: at0040) == BiliScheduleSlot(hour: 0, minute: 35))
        #expect(BiliScrollRunner.shouldTriggerSchedule(config: loaded, now: at0110) == nil)
        #expect(BiliScrollRunner.shouldTriggerSchedule(config: loaded, now: at2105) == BiliScheduleSlot(hour: 21, minute: 0))

        // Marking 00:35 triggered does NOT block 21:00 on the same day!
        var partialRan = loaded
        partialRan.markSlotTriggered(BiliScheduleSlot(hour: 0, minute: 35), day: "2026-12-03")
        #expect(BiliScrollRunner.shouldTriggerSchedule(config: partialRan, now: at0040) == nil)
        #expect(BiliScrollRunner.shouldTriggerSchedule(config: partialRan, now: at2105) == BiliScheduleSlot(hour: 21, minute: 0))

        // Video copy summary formatting
        let noteText = BiliMarkdownExporter.formatVideoNoteMarkdown(video: v1, day: "2026-12-03")
        #expect(noteText.contains("BV1Test000001"))
        #expect(noteText.contains("值得看"))
    }

    @Test("QR login poll extracts Set-Cookie and verifies nav identity")
    func qrLoginFlow() async throws {
        var pollCount = 0
        BiliMockURLProtocol.handler = { req in
            let url = req.url!
            if url.path.contains("/qrcode/generate") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": ["qrcode_key": "qk_abc", "url": "https://passport.bilibili.com/scan?k=qk_abc"]
                ])
            }
            if url.path.contains("/qrcode/poll") {
                pollCount += 1
                if pollCount == 1 {
                    return try jsonResponse(url: url, object: ["code": 0, "data": ["code": 86101, "message": "未扫码"]])
                }
                if pollCount == 2 {
                    return try jsonResponse(url: url, object: ["code": 0, "data": ["code": 86090, "message": "已扫码"]])
                }
                return try jsonResponse(
                    url: url,
                    headers: ["Set-Cookie": "SESSDATA=tok_sess; Path=/, bili_jct=tok_jct; Path=/, DedeUserID=998877; Path=/, buvid3=tok_buvid; Path=/"],
                    object: ["code": 0, "data": ["code": 0, "message": ""]]
                )
            }
            if url.path.contains("/web-interface/nav") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": [
                        "isLogin": true,
                        "uname": "测试鲸",
                        "mid": 998877,
                        "wbi_img": [
                            "img_url": "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png",
                            "sub_url": "https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"
                        ]
                    ]
                ])
            }
            throw URLError(.unsupportedURL)
        }
        defer { BiliMockURLProtocol.handler = nil }

        let client = BiliScrollClient(session: makeMockSession(), minInterval: 0)
        let session = try await client.startQRLogin()
        #expect(session.qrcodeKey == "qk_abc")
        #expect(try await client.pollQRLogin(key: session.qrcodeKey) == .waiting)
        #expect(try await client.pollQRLogin(key: session.qrcodeKey) == .scanned)
        let final = try await client.pollQRLogin(key: session.qrcodeKey)
        if case .succeeded(let cred) = final {
            #expect(cred.sessdata == "tok_sess")
            #expect(cred.biliJct == "tok_jct")
            #expect(cred.username == "测试鲸")
            #expect(cred.resolvedUID == 998877)
        } else {
            Issue.record("Expected succeeded QR login, got \(final)")
        }
    }

    @Test("End-to-end BiliScrollRunner enforces subtitle evidence rule, skips no-subtitle, exports Markdown, and sends opt-in DM")
    @MainActor
    func runnerEndToEnd() async throws {
        var deepseekStep = 0
        var sentDMCount = 0

        BiliMockURLProtocol.handler = { req in
            let url = req.url!
            let host = url.host ?? ""

            if host.contains("deepseek.com") {
                deepseekStep += 1
                switch deepseekStep {
                case 1:
                    // Step 1: call bili_search
                    return try jsonResponse(url: url, object: [
                        "choices": [[
                            "finish_reason": "tool_calls",
                            "message": [
                                "role": "assistant",
                                "content": NSNull(),
                                "tool_calls": [[
                                    "id": "call_1",
                                    "type": "function",
                                    "function": ["name": "bili_search", "arguments": "{\"keyword\":\"Swift\"}"]
                                ]]
                            ]
                        ]]
                    ])
                case 2:
                    // Step 2: fetch subtitles for BV1Good000001 (has sub) and BV1NoSub00002 (no sub)
                    return try jsonResponse(url: url, object: [
                        "choices": [[
                            "finish_reason": "tool_calls",
                            "message": [
                                "role": "assistant",
                                "content": NSNull(),
                                "tool_calls": [
                                    [
                                        "id": "call_2",
                                        "type": "function",
                                        "function": ["name": "bili_subtitle", "arguments": "{\"bvid\":\"BV1Good000001\"}"]
                                    ],
                                    [
                                        "id": "call_3",
                                        "type": "function",
                                        "function": ["name": "bili_subtitle", "arguments": "{\"bvid\":\"BV1NoSub00002\"}"]
                                    ]
                                ]
                            ]
                        ]]
                    ])
                case 3:
                    // Step 3: pick BV1Good000001 as 值得看, and try picking BV1NoRead0003 as 值得看 WITHOUT reading subtitle (should downgrade!)
                    return try jsonResponse(url: url, object: [
                        "choices": [[
                            "finish_reason": "tool_calls",
                            "message": [
                                "role": "assistant",
                                "content": NSNull(),
                                "tool_calls": [
                                    [
                                        "id": "call_4",
                                        "type": "function",
                                        "function": ["name": "bili_record_pick", "arguments": "{\"bvid\":\"BV1Good000001\",\"tier\":\"值得看\",\"reason\":\"字幕里详细拆解了 SpriteKit 着色器优化\",\"one_liner\":\"手把手优化 Mac 桌宠 GPU 渲染管线\"}"]
                                    ],
                                    [
                                        "id": "call_5",
                                        "type": "function",
                                        "function": ["name": "bili_record_pick", "arguments": "{\"bvid\":\"BV1NoRead0003\",\"tier\":\"值得看\",\"reason\":\"只看了标题觉得不错\",\"one_liner\":\"标题很吸引人\"}"]
                                    ]
                                ]
                            ]
                        ]]
                    ])
                default:
                    return try jsonResponse(url: url, object: [
                        "choices": [[
                            "finish_reason": "stop",
                            "message": [
                                "role": "assistant",
                                "content": "今天给你挑了 2 条和 Swift 开发相关的视频，其中第一条实操很扎实。"
                            ]
                        ]]
                    ])
                }
            }

            if url.path.contains("/web-interface/nav") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": [
                        "wbi_img": [
                            "img_url": "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png",
                            "sub_url": "https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"
                        ]
                    ]
                ])
            }
            if url.path.contains("/wbi/search/type") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": [
                        "result": [
                            ["bvid": "BV1Good000001", "aid": 101, "title": "<em>Swift</em> GPU 渲染优化", "author": "深蓝鲸", "mid": 1, "pic": "//i0.hdslb.com/1.jpg", "duration": "10:20", "play": 12000, "pubdate": 1764000000, "description": "实测数据"],
                            ["bvid": "BV1NoSub00002", "aid": 102, "title": "纯音乐无字幕演示", "author": "音乐人", "mid": 2, "pic": "//i0.hdslb.com/2.jpg", "duration": "03:00", "play": 5000, "pubdate": 1764000000, "description": "纯背景音"],
                            ["bvid": "BV1NoRead0003", "aid": 103, "title": "另一条 Swift 标题党", "author": "路人", "mid": 3, "pic": "//i0.hdslb.com/3.jpg", "duration": "05:00", "play": 3000, "pubdate": 1764000000, "description": "简介"]
                        ]
                    ]
                ])
            }
            if url.path.contains("/web-interface/view") {
                let isGood = url.query?.contains("BV1Good000001") == true
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": [
                        "bvid": isGood ? "BV1Good000001" : "BV1NoSub00002",
                        "aid": isGood ? 101 : 102,
                        "cid": isGood ? 201 : 202,
                        "title": isGood ? "Swift GPU 渲染优化" : "纯音乐无字幕演示",
                        "owner": ["name": isGood ? "深蓝鲸" : "音乐人", "mid": 1],
                        "pic": "https://i0.hdslb.com/1.jpg",
                        "duration": 620,
                        "stat": ["view": 12000],
                        "pubdate": 1764000000,
                        "desc": "简介"
                    ]
                ])
            }
            if url.path.contains("/x/player/wbi/v2") {
                if url.query?.contains("BV1Good000001") == true {
                    return try jsonResponse(url: url, object: [
                        "code": 0,
                        "data": ["subtitle": ["subtitles": [["lan": "zh-CN", "subtitle_url": "//aisubtitle.hdslb.com/good.json"]]]]
                    ])
                }
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": ["subtitle": ["subtitles": []]]
                ])
            }
            if host.contains("hdslb.com") && url.path.contains("good.json") {
                return try jsonResponse(url: url, object: [
                    "body": [
                        ["content": "今天我们把 CPU 端的纹理拷贝挪到 Metal 着色器里"],
                        ["content": "实测内存从 257MB 降到了 158MB"]
                    ]
                ])
            }
            if url.path.contains("/web_im/v1/web_im/send_msg") {
                sentDMCount += 1
                return try jsonResponse(url: url, object: ["code": 0, "data": [:]])
            }
            throw URLError(.unsupportedURL)
        }
        defer { BiliMockURLProtocol.handler = nil }

        let store = try ChatStore(path: ":memory:")

        var cfg = BiliScrollConfig()
        cfg.keywords = ["Swift"]
        cfg.dailyTarget = 2
        cfg.deliveryMode = .dmOnly
        cfg.dmReceiverUID = "888888"

        let cred = BiliCredential(sessdata: "s", biliJct: "j", dedeUserID: "12345", buvid3: "b", username: "小号", uid: 12345)
        let session = makeMockSession()
        let client = BiliScrollClient(session: session, minInterval: 0)

        let outcome = try await BiliScrollRunner.run(
            apiKey: "sk-test",
            credential: cred,
            config: cfg,
            memories: ["喜欢 Swift 性能优化"],
            client: client,
            deepseekSession: session,
            store: store,
            onProgress: { _ in }
        )

        #expect(outcome.pickedVideos.count == 2)
        #expect(outcome.skippedNoSubtitle == 1)
        let good = outcome.pickedVideos.first { $0.bvid == "BV1Good000001" }
        let noRead = outcome.pickedVideos.first { $0.bvid == "BV1NoRead0003" }
        #expect(good?.tier == .worthWatching)
        // Evidence rule auto-downgrade verified!
        #expect(noRead?.tier == .okay)
        #expect(sentDMCount == 1)
        #expect(try store.biliScrollRuns().count == 1)
    }

    @Test("Bidirectional DM listener replies ONLY to owner UID and parses shared video cards")
    @MainActor
    func bidirectionalDMRepliesOnlyToOwner() async throws {
        var sentTexts: [String] = []
        BiliMockURLProtocol.handler = { req in
            let url = req.url!
            let host = url.host ?? ""
            if url.path.contains("/fetch_session_msgs") {
                let cardJSON = "{\"bvid\":\"BV1Card000009\",\"title\":\"深海鲸鱼科普\",\"author\":\"海洋馆\"}"
                let strangerJSON = "{\"content\":\"陌生人消息\"}"
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": [
                        "messages": [
                            ["msg_type": 7, "sender_uid": 77777, "timestamp": 2000, "msg_key": 20001, "content": cardJSON],
                            ["msg_type": 1, "sender_uid": 99999, "timestamp": 2001, "msg_key": 20002, "content": strangerJSON]
                        ]
                    ]
                ])
            }
            if url.path.contains("/web-interface/view") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": ["bvid": "BV1Card000009", "aid": 9, "cid": 99, "title": "深海鲸鱼科普", "owner": ["name": "海洋馆", "mid": 9], "pic": "", "duration": 180, "stat": ["view": 100], "pubdate": 1764000000, "desc": ""]
                ])
            }
            if url.path.contains("/web-interface/nav") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": ["wbi_img": ["img_url": "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png", "sub_url": "https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"]]
                ])
            }
            if url.path.contains("/x/player/wbi/v2") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": ["subtitle": ["subtitles": [["lan": "zh-CN", "subtitle_url": "//aisubtitle.hdslb.com/whale.json"]]]]
                ])
            }
            if host.contains("hdslb.com") {
                return try jsonResponse(url: url, object: ["body": [["content": "蓝鲸可以潜到水下五百米"]]])
            }
            if host.contains("deepseek.com") {
                return try jsonResponse(url: url, object: [
                    "choices": [[
                        "finish_reason": "stop",
                        "message": ["role": "assistant", "content": "这条科普讲蓝鲸能潜到水下五百米，本鲸觉得挺长见识的！"]
                    ]]
                ])
            }
            if url.path.contains("/web_im/v1/web_im/send_msg") {
                if let body = readRequestBody(req), let s = String(data: body, encoding: .utf8) {
                    sentTexts.append(s)
                }
                return try jsonResponse(url: url, object: ["code": 0, "data": [:]])
            }
            throw URLError(.unsupportedURL)
        }
        defer { BiliMockURLProtocol.handler = nil }

        let store = try ChatStore(path: ":memory:")
        let session = makeMockSession()
        let client = BiliScrollClient(session: session, minInterval: 0)
        let cred = BiliCredential(sessdata: "s", biliJct: "j", dedeUserID: "12345", buvid3: "b", username: "小号", uid: 12345)

        var cfg = BiliScrollConfig()
        cfg.dmBidirectionalEnabled = true
        cfg.dmReceiverUID = "77777"
        cfg.lastDMTimestamp = 0

        // First poll initializes watermark without sending any DM
        let first = try await BiliScrollRunner.pollAndReplyOwnerDM(
            apiKey: "sk-test", credential: cred, config: cfg,
            client: client, deepseekSession: session, store: store
        )
        #expect(first.replied == 0)
        #expect(first.latestTimestamp == 2001)
        #expect(sentTexts.isEmpty)

        // Second poll with earlier watermark replies ONLY to owner (77777), ignoring stranger (99999)
        cfg.lastDMTimestamp = 1500
        let second = try await BiliScrollRunner.pollAndReplyOwnerDM(
            apiKey: "sk-test", credential: cred, config: cfg,
            client: client, deepseekSession: session, store: store
        )
        #expect(second.replied == 1)
        #expect(sentTexts.count == 1)
        #expect(sentTexts[0].contains("receiver_id%5D=77777") || sentTexts[0].contains("77777"))
    }

    @Test("Chat tools manage multi-slot schedule and scroll_bilibili blocks watched/recommended videos while returning concrete chat list")
    @MainActor
    func chatToolsAndPermanentDeduplication() async throws {
        let store = try ChatStore(path: ":memory:")
        let session = makeMockSession()

        // 1. Test manage_bilibili_schedule chat tool (set / add / remove / list)
        let setRes = try await DesktopTool.biliSchedule.call(
            ["action": "set", "times": ["08:30", "21:00"]],
            key: "sk-test", session: session, store: store
        )
        #expect(setRes.contains("08:30"))
        #expect(setRes.contains("21:00"))

        _ = try await DesktopTool.biliSchedule.call(
            ["action": "add", "times": ["00:35", "8点半"]],
            key: "sk-test", session: session, store: store
        )
        let afterAdd = try store.biliScrollConfig()
        #expect(afterAdd.scheduleEnabled)
        #expect(afterAdd.scheduleTimes.map(\.formatted) == ["00:35", "08:30", "21:00"])

        _ = try await DesktopTool.biliSchedule.call(
            ["action": "remove", "times": ["08:30"]],
            key: "sk-test", session: session, store: store
        )
        #expect(try store.biliScrollConfig().scheduleTimes.map(\.formatted) == ["00:35", "21:00"])

        // 2. Seed already-recommended & Chrome-watched videos + remote watch history video
        try store.upsertBiliSeenVideo(BiliSeenVideo(
            bvid: "BV1OldRec0001", title: "旧推荐", upName: "UP", coverURL: "",
            tier: .worthWatching, status: .picked, reason: "旧", oneLiner: "旧",
            playCount: 100, durationText: "05:00", runDate: "2026-01-01",
            createdAt: Date(timeIntervalSince1970: 1_000_000), commentText: ""
        ))
        try store.set(Data("chrome summary".utf8), for: "video.summary./video/BV1Chrome002/?1")
        try store.setBiliCredential(BiliCredential(sessdata: "s", biliJct: "j", dedeUserID: "100", buvid3: "b", username: "u", uid: 100))

        var dsStep = 0
        BiliMockURLProtocol.handler = { req in
            let url = req.url!
            let host = url.host ?? ""
            if url.path.contains("/history/cursor") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": ["list": [["history": ["bvid": "BV1Remote0003"]]]]
                ])
            }
            if url.path.contains("/web-interface/nav") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": ["wbi_img": [
                        "img_url": "https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png",
                        "sub_url": "https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"
                    ]]
                ])
            }
            if url.path.contains("/wbi/search/type") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": ["result": [
                        ["bvid": "BV1OldRec0001", "aid": 1, "title": "旧推荐", "author": "A", "mid": 1, "pic": "", "duration": "05:00", "play": 1000, "pubdate": 1764000000, "description": ""],
                        ["bvid": "BV1Chrome002", "aid": 2, "title": "Chrome看过的", "author": "B", "mid": 2, "pic": "", "duration": "06:00", "play": 2000, "pubdate": 1764000000, "description": ""],
                        ["bvid": "BV1Remote0003", "aid": 3, "title": "账号历史看过的", "author": "C", "mid": 3, "pic": "", "duration": "07:00", "play": 3000, "pubdate": 1764000000, "description": ""],
                        ["bvid": "BV1Fresh00004", "aid": 4, "title": "全新硬核 Swift 教程", "author": "新UP", "mid": 4, "pic": "//i0.hdslb.com/fresh.jpg", "duration": "15:00", "play": 88000, "pubdate": 1764000000, "description": "干货"]
                    ]]
                ])
            }
            if url.path.contains("/web-interface/view") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": ["bvid": "BV1Fresh00004", "aid": 4, "cid": 44, "title": "全新硬核 Swift 教程", "owner": ["name": "新UP", "mid": 4], "pic": "https://i0.hdslb.com/fresh.jpg", "duration": 900, "stat": ["view": 88000], "pubdate": 1764000000, "desc": "干货"]
                ])
            }
            if url.path.contains("/x/player/wbi/v2") {
                return try jsonResponse(url: url, object: [
                    "code": 0,
                    "data": ["subtitle": ["subtitles": [["lan": "zh-CN", "subtitle_url": "//aisubtitle.hdslb.com/fresh.json"]]]]
                ])
            }
            if host.contains("hdslb.com") {
                return try jsonResponse(url: url, object: ["body": [["content": "手把手演示 Swift 6 零复制优化"]]])
            }
            if host.contains("deepseek.com") {
                dsStep += 1
                switch dsStep {
                case 1:
                    return try jsonResponse(url: url, object: [
                        "choices": [[
                            "finish_reason": "tool_calls",
                            "message": ["role": "assistant", "content": NSNull(), "tool_calls": [[
                                "id": "c1", "type": "function",
                                "function": ["name": "bili_search", "arguments": "{\"keyword\":\"Swift\"}"]
                            ]]]
                        ]]
                    ])
                case 2:
                    // Model tries to read subtitle of BV1Fresh00004 AND maliciously/accidentally tries to re-pick BV1OldRec0001 & BV1Remote0003!
                    return try jsonResponse(url: url, object: [
                        "choices": [[
                            "finish_reason": "tool_calls",
                            "message": ["role": "assistant", "content": NSNull(), "tool_calls": [
                                ["id": "c2", "type": "function", "function": ["name": "bili_subtitle", "arguments": "{\"bvid\":\"BV1Fresh00004\"}"]],
                                ["id": "c3", "type": "function", "function": ["name": "bili_record_pick", "arguments": "{\"bvid\":\"BV1OldRec0001\",\"tier\":\"值得看\",\"reason\":\"重复\",\"one_liner\":\"重复\"}"]],
                                ["id": "c4", "type": "function", "function": ["name": "bili_record_pick", "arguments": "{\"bvid\":\"BV1Remote0003\",\"tier\":\"值得看\",\"reason\":\"看过\",\"one_liner\":\"看过\"}"]]
                            ]]
                        ]]
                    ])
                case 3:
                    return try jsonResponse(url: url, object: [
                        "choices": [[
                            "finish_reason": "tool_calls",
                            "message": ["role": "assistant", "content": NSNull(), "tool_calls": [[
                                "id": "c5", "type": "function",
                                "function": ["name": "bili_record_pick", "arguments": "{\"bvid\":\"BV1Fresh00004\",\"tier\":\"值得看\",\"reason\":\"详细演示了零复制优化\",\"one_liner\":\"Swift 6 性能调优实战\"}"]
                            ]]]
                        ]]
                    ])
                default:
                    return try jsonResponse(url: url, object: [
                        "choices": [["finish_reason": "stop", "message": ["role": "assistant", "content": "挑到了 1 条全新的 Swift 干货视频。"]]]
                    ])
                }
            }
            throw URLError(.unsupportedURL)
        }
        defer { BiliMockURLProtocol.handler = nil }

        let chatOutput = try await DesktopTool.biliScroll.call(
            ["keywords": "Swift", "count": 1],
            key: "sk-test", session: session, store: store
        )
        #expect(chatOutput.contains("全新硬核 Swift 教程"))
        #expect(chatOutput.contains("https://www.bilibili.com/video/BV1Fresh00004"))
        #expect(chatOutput.contains("值得看"))
        #expect(!chatOutput.contains("BV1OldRec0001"))
        #expect(!chatOutput.contains("BV1Chrome002"))
        #expect(!chatOutput.contains("BV1Remote0003"))
    }
}
