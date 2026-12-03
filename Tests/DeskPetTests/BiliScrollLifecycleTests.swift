import Foundation
import os
import Testing
@testable import DeskPetCore

/// Holds every DeepSeek request open until URLSession cancels it, so a run stays "in flight" for the test.
private final class HangingDeepSeekProtocol: URLProtocol, @unchecked Sendable {
    struct Counters { var started = 0; var stopped = 0 }
    static let counters = OSAllocatedUnfairLock(initialState: Counters())

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        if request.url?.host?.contains("deepseek.com") == true {
            Self.counters.withLock { $0.started += 1 }
            return // never respond
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data("{}".utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {
        if request.url?.host?.contains("deepseek.com") == true {
            Self.counters.withLock { $0.stopped += 1 }
        }
    }
}

/// Scripted DeepSeek: first reply asks for `bili_record_skip`, every later reply ends the run.
private final class ScriptedSkipProtocol: URLProtocol, @unchecked Sendable {
    static let step = OSAllocatedUnfairLock(initialState: 0)

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let body: String
        if request.url?.host?.contains("deepseek.com") == true {
            let step = Self.step.withLock { value -> Int in value += 1; return value }
            body = step == 1
                ? #"{"choices":[{"finish_reason":"tool_calls","message":{"role":"assistant","content":null,"tool_calls":[{"id":"c1","type":"function","function":{"name":"bili_record_skip","arguments":"{\"bvid\":\"BV1Skip00001\",\"reason\":\"水视频\"}"}}]}}]}"#
                : #"{"choices":[{"finish_reason":"stop","message":{"role":"assistant","content":"本轮结束。"}}]}"#
        } else {
            body = "{}"
        }
        let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: ["Content-Type": "application/json"])!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

@MainActor
private func waitUntil(_ what: String, timeout: Duration = .seconds(5), _ condition: () -> Bool) async throws {
    let deadline = ContinuousClock.now + timeout
    while !condition() {
        guard ContinuousClock.now < deadline else {
            Issue.record("Timed out waiting for \(what)")
            return
        }
        try await Task.sleep(for: .milliseconds(10))
    }
}

@Suite("BiliScroll run lifecycle", .serialized)
@MainActor
struct BiliScrollLifecycleTests {
    private final class Events {
        var failures: [String] = []
        var finished = 0
        var started = 0
    }

    private func makeManager(session: URLSession) throws -> (BiliScrollManager, ChatStore, Events) {
        HangingDeepSeekProtocol.counters.withLock { $0 = .init() }
        let store = try ChatStore(path: ":memory:")
        let manager = BiliScrollManager(store: store, client: BiliScrollClient(session: session, minInterval: 0), deepseekSession: session)
        let events = Events()
        manager.onRunFailed = { events.failures.append($0) }
        manager.onRunFinished = { _ in events.finished += 1 }
        manager.onRunStarted = { events.started += 1 }
        return (manager, store, events)
    }

    private func makeSession() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [HangingDeepSeekProtocol.self]
        return URLSession(configuration: config)
    }

    private var counters: HangingDeepSeekProtocol.Counters { HangingDeepSeekProtocol.counters.withLock { $0 } }

    @Test func cancellationClassification() {
        #expect(BiliScrollRunner.isCancellation(CancellationError()))
        #expect(BiliScrollRunner.isCancellation(URLError(.cancelled)))
        #expect(BiliScrollRunner.isCancellation(NSError(domain: NSURLErrorDomain, code: NSURLErrorCancelled)))
        #expect(!BiliScrollRunner.isCancellation(URLError(.timedOut)))
        #expect(!BiliScrollRunner.isCancellation(ExtensionError("失败")))
    }

    @Test func stopThenImmediateRestartKeepsTheNewRun() async throws {
        let (manager, store, events) = try makeManager(session: makeSession())

        manager.startRun(apiKey: "sk-test", memories: [])
        #expect(manager.isRunning)
        try await waitUntil("first DeepSeek request") { counters.started == 1 }

        manager.stopRun()
        #expect(!manager.isRunning)
        #expect(manager.progressText == "已停止本轮刷 B 站。")

        // Restart right away, before the cancelled task has unwound.
        manager.startRun(apiKey: "sk-test", memories: [])
        #expect(manager.isRunning)
        try await waitUntil("second run in flight and first request cancelled") { counters.started == 2 && counters.stopped >= 1 }
        try await Task.sleep(for: .milliseconds(300))

        #expect(manager.isRunning, "the cancelled first run must not clear the new run's state")
        #expect(events.failures.isEmpty, "a user stop must not be reported as a failure")
        #expect(try store.biliScrollRuns().isEmpty)

        // While the second run is active, another start (e.g. the 15 s scheduler) is refused: no concurrent runs.
        manager.startRun(apiKey: "sk-test", memories: [])
        try await Task.sleep(for: .milliseconds(100))
        #expect(counters.started == 2)
        #expect(events.started == 2)

        manager.stopRun()
        try await waitUntil("second request cancelled") { counters.stopped == 2 }
        try await Task.sleep(for: .milliseconds(300))
        #expect(!manager.isRunning)
        #expect(events.failures.isEmpty)
        #expect(events.finished == 0)
        #expect(try store.biliScrollRuns().isEmpty, "no 失败 record for stopped runs")
        #expect(manager.progressText == "已停止本轮刷 B 站。")
        #expect(!manager.logLines.contains { $0.contains("刷站失败") })
    }

    @Test func urlSessionCancellationIsNotAFailure() async throws {
        let session = makeSession()
        let (manager, store, events) = try makeManager(session: session)

        manager.startRun(apiKey: "sk-test", memories: [])
        try await waitUntil("DeepSeek request") { counters.started == 1 }

        // Cancelling the transport (not the task) surfaces URLError(.cancelled) inside the run.
        session.invalidateAndCancel()
        try await waitUntil("run to wind down") { !manager.isRunning }

        #expect(events.failures.isEmpty)
        #expect(events.finished == 0)
        #expect(try store.biliScrollRuns().isEmpty)
        #expect(manager.progressText == "已停止本轮刷 B 站。")
    }

    @Test func failedSeenWritesAreLoggedAndRetriedWhenTheRunEnds() async throws {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [ScriptedSkipProtocol.self]
        let session = URLSession(configuration: config)
        let client = BiliScrollClient(session: session, minInterval: 0)
        let store = try ChatStore(path: ":memory:")
        try store.execute("""
            CREATE TRIGGER block_seen BEFORE INSERT ON bili_seen_videos
            WHEN EXISTS (SELECT 1 FROM settings WHERE name = 'test.block')
            BEGIN SELECT RAISE(ABORT, 'disk I/O error'); END
            """)

        final class Log { var lines: [String] = [] }
        func run(unblockOnFailure: Bool) async throws -> [String] {
            ScriptedSkipProtocol.step.withLock { $0 = 0 }
            try store.set(Data("1".utf8), for: "test.block")
            let log = Log()
            _ = try await BiliScrollRunner.run(
                apiKey: "sk-test", credential: nil, config: BiliScrollConfig(), memories: [],
                client: client, deepseekSession: session, store: store,
                onProgress: { text in
                    log.lines.append(text)
                    if unblockOnFailure, text.contains("写入本地失败") {
                        try? store.execute("DELETE FROM settings WHERE name = 'test.block'")
                    }
                }
            )
            return log.lines
        }

        // The immediate write fails, is logged once, and the end-of-run batch persists it.
        let recovered = try await run(unblockOnFailure: true)
        #expect(recovered.filter { $0.contains("记录 BV1Skip00001 写入本地失败") }.count == 1)
        #expect(try store.biliSeenVideo(bvid: "BV1Skip00001")?.status == .skipped)
        #expect(!recovered.contains { $0.contains("仍有") })

        // If the retry fails too, the user is told the video may be recommended again.
        try store.deleteBiliSeenVideo(bvid: "BV1Skip00001")
        let lost = try await run(unblockOnFailure: false)
        #expect(lost.contains { $0.contains("仍有 1 条刷过的视频未能写入本地") })
        #expect(try store.biliSeenVideo(bvid: "BV1Skip00001") == nil)
        #expect(try store.biliScrollRuns().count == 2)
    }

    @Test func historyIsLoadedLazilyAndReloadKeepsDataOnFailure() throws {
        let store = try ChatStore(path: ":memory:")
        try store.upsertBiliSeenVideo(BiliSeenVideo(
            bvid: "BV1Lazy00001", title: "懒加载", upName: "UP", coverURL: "", tier: .okay, status: .picked,
            reason: "", oneLiner: "", playCount: 0, durationText: "", runDate: "", createdAt: Date(), commentText: ""
        ))
        var cfg = BiliScrollConfig()
        cfg.dailyTarget = 6
        try store.setBiliScrollConfig(cfg)

        let manager = BiliScrollManager(store: store)
        #expect(manager.config.dailyTarget == 6)
        #expect(!manager.hasLoadedHistory)
        #expect(manager.seenVideos.isEmpty)

        manager.loadHistoryIfNeeded()
        #expect(manager.hasLoadedHistory)
        #expect(manager.seenVideos.map(\.bvid) == ["BV1Lazy00001"])
        #expect(manager.diagnosticReport(hasAPIKey: true).contains("本地已记录视频数: 1"))

        // A read failure keeps the loaded lists and is surfaced exactly once.
        try store.execute("ALTER TABLE bili_seen_videos RENAME TO bili_seen_videos_moved")
        manager.reloadFromStore()
        #expect(manager.seenVideos.map(\.bvid) == ["BV1Lazy00001"])
        #expect(manager.feedbackText.contains("读取本地刷 B 站数据失败"))
        let failureLogs = manager.logLines.filter { $0.contains("读取本地刷 B 站数据失败") }.count
        manager.reloadFromStore()
        #expect(manager.logLines.filter { $0.contains("读取本地刷 B 站数据失败") }.count == failureLogs)
        #expect(failureLogs == 1)
    }

    @Test func logoutReportsAStoreFailure() throws {
        let store = try ChatStore(path: ":memory:")
        try store.setBiliCredential(BiliCredential(sessdata: "s", biliJct: "j", dedeUserID: "1", buvid3: "b", username: "u", uid: 1))
        let manager = BiliScrollManager(store: store)
        #expect(manager.isLoggedIn)

        try store.execute("CREATE TRIGGER block_logout BEFORE UPDATE ON settings WHEN NEW.name = 'bili.scroll.credential.v1' BEGIN SELECT RAISE(ABORT, 'disk full'); END")
        manager.logout()
        #expect(!manager.isLoggedIn)
        #expect(manager.feedbackText.contains("本地 Cookie 清除失败"))
        #expect(manager.feedbackText.contains("disk full"))
        #expect(try store.biliCredential() != nil)

        try store.execute("DROP TRIGGER block_logout")
        manager.logout()
        #expect(manager.feedbackText == "已退出 B 站账号并清除本地 Cookie。")
        #expect(try store.biliCredential() == nil)
    }
}
