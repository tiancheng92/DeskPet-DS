import Foundation
import SQLite3
import Testing
@testable import DeskPetCore

@Suite("Store helpers")
@MainActor
struct StoreHelperTests {
    private struct Sample: Codable, Equatable {
        var name: String
        var count: Int
    }

    private static func video(_ bvid: String, createdAt: Date = Date()) -> BiliSeenVideo {
        BiliSeenVideo(
            bvid: bvid, title: "标题 \(bvid)", upName: "UP", coverURL: "", tier: .okay, status: .picked,
            reason: "理由", oneLiner: "一句话", playCount: 10, durationText: "01:00", runDate: "2026-12-04",
            createdAt: createdAt, commentText: ""
        )
    }

    @Test func typedSettingsRoundTripAndEmptyMeansNil() throws {
        let store = try ChatStore(path: ":memory:")
        #expect(try store.value(Sample.self, for: "sample") == nil)

        try store.setValue(Sample(name: "鲸", count: 3), for: "sample")
        #expect(try store.value(Sample.self, for: "sample") == Sample(name: "鲸", count: 3))

        // Overwrite and reread through the cached `setting` statement.
        try store.setValue(Sample(name: "鱼", count: 4), for: "sample")
        #expect(try store.value(Sample.self, for: "sample") == Sample(name: "鱼", count: 4))
        #expect(try store.value([String].self, for: "missing") == nil)

        // An empty blob is the "cleared" convention (e.g. logout) and must not violate NOT NULL.
        try store.set(Data(), for: "sample")
        #expect(try store.setting("sample") == Data())
        #expect(try store.value(Sample.self, for: "sample") == nil)

        try store.set(Data("not json".utf8), for: "broken")
        #expect(throws: (any Error).self) { try store.value(Sample.self, for: "broken") }

        try store.setBiliCredential(BiliCredential(sessdata: "s", biliJct: "j", dedeUserID: "1", buvid3: "b", username: nil, uid: 1))
        #expect(try store.biliCredential()?.sessdata == "s")
        try store.setBiliCredential(nil)
        #expect(try store.biliCredential() == nil)
    }

    @Test func transactionCommitsRollsBackAndNests() throws {
        let store = try ChatStore(path: ":memory:")

        let returned = try store.transaction {
            try store.upsertBiliSeenVideo(Self.video("BV1Commit0001"))
            return 42
        }
        #expect(returned == 42)
        #expect(try store.biliSeenVideo(bvid: "BV1Commit0001") != nil)

        struct Boom: Error {}
        #expect(throws: Boom.self) {
            try store.transaction {
                try store.upsertBiliSeenVideo(Self.video("BV1Rollback01"))
                try store.setValue(Sample(name: "x", count: 1), for: "inside")
                throw Boom()
            }
        }
        #expect(try store.biliSeenVideo(bvid: "BV1Rollback01") == nil)
        #expect(try store.value(Sample.self, for: "inside") == nil)
        #expect(sqlite3_get_autocommit(store.db) != 0)

        // A failing nested transaction only undoes its own work.
        try store.transaction {
            try store.upsertBiliSeenVideo(Self.video("BV1Outer00001"))
            #expect(throws: Boom.self) {
                try store.transaction {
                    try store.upsertBiliSeenVideo(Self.video("BV1Inner00001"))
                    throw Boom()
                }
            }
        }
        #expect(try store.biliSeenVideo(bvid: "BV1Outer00001") != nil)
        #expect(try store.biliSeenVideo(bvid: "BV1Inner00001") == nil)

        // Existing transactional APIs still work when called inside an outer transaction.
        let id = try store.append(Turn(role: "user", content: "你好"), delivered: false)
        try store.transaction {
            try store.complete("回复", userID: id)
        }
        #expect(try store.page().map(\.delivered) == [true, true])
        #expect(sqlite3_get_autocommit(store.db) != 0)
    }

    @Test func batchUpsertIsAllOrNothingAndKeepsMergeRules() throws {
        let store = try ChatStore(path: ":memory:")
        let base = Date(timeIntervalSince1970: 1_764_000_000)
        try store.upsertBiliSeenVideos((0..<5).map { Self.video("BV1Batch0000\($0)", createdAt: base.addingTimeInterval(Double($0))) })
        #expect(try store.biliSeenVideoCount() == 5)
        #expect(try store.biliSeenVideos(limit: 2).map(\.bvid) == ["BV1Batch00004", "BV1Batch00003"])
        #expect(try store.biliSeenBVIDs(withinDays: 1, now: base.addingTimeInterval(3600)).count == 5)
        #expect(try store.biliSeenBVIDs(withinDays: 1, now: base.addingTimeInterval(3 * 86_400)).isEmpty)

        // The upsert keeps a non-empty stored comment when the update carries none.
        let commented = BiliSeenVideo(
            bvid: "BV1Batch00000", title: "t", upName: "u", coverURL: "c", tier: .worthWatching, status: .commented,
            reason: "r", oneLiner: "o", playCount: 5, durationText: "", runDate: "d", createdAt: base, commentText: "具体的评论"
        )
        try store.upsertBiliSeenVideo(commented)
        try store.upsertBiliSeenVideos([Self.video("BV1Batch00000", createdAt: base)])
        #expect(try store.biliSeenVideo(bvid: "BV1Batch00000")?.commentText == "具体的评论")
        #expect(try store.biliRecentComments() == ["具体的评论"])

        try store.execute("CREATE TRIGGER reject_bad BEFORE INSERT ON bili_seen_videos WHEN NEW.bvid = 'BV1Reject0001' BEGIN SELECT RAISE(ABORT, 'rejected'); END")
        #expect(throws: (any Error).self) {
            try store.upsertBiliSeenVideos([Self.video("BV1Batch00009"), Self.video("BV1Reject0001")])
        }
        #expect(try store.biliSeenVideo(bvid: "BV1Batch00009") == nil)
        #expect(try store.biliSeenVideoCount() == 5)
    }

    @Test func onDiskStoreUsesWALIndexAndOwnerOnlyPermissions() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }
        let path = root.appendingPathComponent("chat.sqlite3").path

        let store = try ChatStore(path: path)
        try store.setValue(Sample(name: "wal", count: 1), for: "k")
        try ChatStore.restrictPermissions(databasePath: path)

        func pragma(_ sql: String) throws -> String {
            let stmt = try store.statement(sql)
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW, let text = sqlite3_column_text(stmt, 0) else { return "" }
            return String(cString: text)
        }
        #expect(try pragma("PRAGMA journal_mode") == "wal")
        #expect(try pragma("PRAGMA synchronous") == "1") // NORMAL
        #expect(try pragma("SELECT name FROM sqlite_master WHERE type='index' AND name='bili_seen_videos_created_at'") == "bili_seen_videos_created_at")

        for file in [path, path + "-wal", path + "-shm"] where fm.fileExists(atPath: file) {
            let mode = try fm.attributesOfItem(atPath: file)[.posixPermissions] as? NSNumber
            #expect(mode?.intValue == 0o600, "\(file) should be owner-only")
        }
        #expect(fm.fileExists(atPath: path + "-wal"))

        // Reopening an existing database is idempotent (index/table creation uses IF NOT EXISTS).
        _ = try ChatStore(path: path)
    }
}
