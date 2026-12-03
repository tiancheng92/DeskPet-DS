import Foundation
import SQLite3

// MARK: - BiliScroll Domain Models

enum BiliVideoTier: String, Codable, CaseIterable, Sendable {
    case worthWatching = "值得看"
    case okay = "可以看"
    case notWorth = "不值当"

    static func parse(_ raw: String) -> BiliVideoTier {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = BiliVideoTier(rawValue: trimmed) { return exact }
        if trimmed.contains("值得") { return .worthWatching }
        if trimmed.contains("不值") || trimmed.contains("跳过") { return .notWorth }
        return .okay
    }
}

enum BiliVideoStatus: String, Codable, CaseIterable, Sendable {
    case picked = "挑了"
    case skipped = "跳过"
    case commented = "评论"

    static func parse(_ raw: String) -> BiliVideoStatus {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let exact = BiliVideoStatus(rawValue: trimmed) { return exact }
        if trimmed.contains("评论") { return .commented }
        if trimmed.contains("跳过") { return .skipped }
        return .picked
    }
}

enum BiliDeliveryMode: String, Codable, CaseIterable, Sendable {
    case deskPetOnly
    case dmOnly
    case commentOnly
    case dmAndComment

    var title: String {
        switch self {
        case .deskPetOnly: return "仅桌宠内（推荐）"
        case .dmOnly: return "桌宠 + B 站私信"
        case .commentOnly: return "桌宠 + 评论区 @"
        case .dmAndComment: return "桌宠 + 私信 + 评论区 @"
        }
    }

    var allowsDM: Bool {
        self == .dmOnly || self == .dmAndComment
    }

    var allowsComment: Bool {
        self == .commentOnly || self == .dmAndComment
    }
}

struct BiliScheduleSlot: Codable, Equatable, Hashable, Comparable, Identifiable, Sendable {
    var hour: Int
    var minute: Int

    var id: String { formatted }
    var totalMinutes: Int { hour * 60 + minute }
    var formatted: String { String(format: "%02d:%02d", hour, minute) }

    init(hour: Int, minute: Int) {
        self.hour = min(23, max(0, hour))
        self.minute = min(59, max(0, minute))
    }

    static func < (lhs: BiliScheduleSlot, rhs: BiliScheduleSlot) -> Bool {
        lhs.totalMinutes < rhs.totalMinutes
    }

    static func parse(_ raw: String) -> BiliScheduleSlot? {
        let normalized = raw
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "：", with: ":")
            .replacingOccurrences(of: "点", with: ":")
            .replacingOccurrences(of: "分", with: "")
        let parts = normalized.split(separator: ":", omittingEmptySubsequences: false)
        guard !parts.isEmpty, parts.count <= 2, let h = Int(parts[0]), (0...23).contains(h) else {
            return nil
        }
        let m: Int
        if parts.count == 2 {
            let mStr = String(parts[1]).trimmingCharacters(in: .whitespaces)
            if mStr.isEmpty { m = 0 }
            else if mStr == "半" { m = 30 }
            else if let parsed = Int(mStr), (0...59).contains(parsed) { m = parsed }
            else { return nil }
        } else {
            m = 0
        }
        return BiliScheduleSlot(hour: h, minute: m)
    }
}

struct BiliScrollConfig: Codable, Equatable, Sendable {
    var keywords: [String] = []
    var dailyTarget: Int = 4
    var recentDays: Int = 7
    var customPersona: String = ""
    var scheduleEnabled: Bool = false
    var scheduleTimes: [BiliScheduleSlot] = [BiliScheduleSlot(hour: 0, minute: 35)]
    var triggeredSlotKeys: [String] = []
    var deliveryMode: BiliDeliveryMode = .deskPetOnly
    var dmReceiverUID: String = ""
    var dmBidirectionalEnabled: Bool = false
    var commentMentionName: String = ""
    var maxCommentsPerRun: Int = 1
    var lastDMTimestamp: Int64 = 0

    enum CodingKeys: String, CodingKey {
        case keywords, dailyTarget, recentDays, customPersona
        case scheduleEnabled, scheduleTimes, triggeredSlotKeys
        case scheduleHour, scheduleMinute, lastScheduledRunDate // legacy v1 keys
        case deliveryMode, dmReceiverUID, dmBidirectionalEnabled
        case commentMentionName, maxCommentsPerRun, lastDMTimestamp
    }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        keywords = try c.decodeIfPresent([String].self, forKey: .keywords) ?? []
        dailyTarget = try c.decodeIfPresent(Int.self, forKey: .dailyTarget) ?? 4
        recentDays = try c.decodeIfPresent(Int.self, forKey: .recentDays) ?? 7
        customPersona = try c.decodeIfPresent(String.self, forKey: .customPersona) ?? ""
        scheduleEnabled = try c.decodeIfPresent(Bool.self, forKey: .scheduleEnabled) ?? false
        if let decodedTimes = try c.decodeIfPresent([BiliScheduleSlot].self, forKey: .scheduleTimes) {
            scheduleTimes = decodedTimes
        } else {
            let legacyHour = try c.decodeIfPresent(Int.self, forKey: .scheduleHour) ?? 0
            let legacyMinute = try c.decodeIfPresent(Int.self, forKey: .scheduleMinute) ?? 35
            scheduleTimes = [BiliScheduleSlot(hour: legacyHour, minute: legacyMinute)]
        }
        if let decodedKeys = try c.decodeIfPresent([String].self, forKey: .triggeredSlotKeys) {
            triggeredSlotKeys = decodedKeys
        } else if let legacyDate = try c.decodeIfPresent(String.self, forKey: .lastScheduledRunDate),
                  let first = scheduleTimes.first {
            triggeredSlotKeys = ["\(legacyDate)@\(first.formatted)"]
        } else {
            triggeredSlotKeys = []
        }
        deliveryMode = try c.decodeIfPresent(BiliDeliveryMode.self, forKey: .deliveryMode) ?? .deskPetOnly
        dmReceiverUID = try c.decodeIfPresent(String.self, forKey: .dmReceiverUID) ?? ""
        dmBidirectionalEnabled = try c.decodeIfPresent(Bool.self, forKey: .dmBidirectionalEnabled) ?? false
        commentMentionName = try c.decodeIfPresent(String.self, forKey: .commentMentionName) ?? ""
        maxCommentsPerRun = try c.decodeIfPresent(Int.self, forKey: .maxCommentsPerRun) ?? 1
        lastDMTimestamp = try c.decodeIfPresent(Int64.self, forKey: .lastDMTimestamp) ?? 0
        clamp()
    }

    func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(keywords, forKey: .keywords)
        try c.encode(dailyTarget, forKey: .dailyTarget)
        try c.encode(recentDays, forKey: .recentDays)
        try c.encode(customPersona, forKey: .customPersona)
        try c.encode(scheduleEnabled, forKey: .scheduleEnabled)
        try c.encode(scheduleTimes, forKey: .scheduleTimes)
        try c.encode(triggeredSlotKeys, forKey: .triggeredSlotKeys)
        try c.encode(deliveryMode, forKey: .deliveryMode)
        try c.encode(dmReceiverUID, forKey: .dmReceiverUID)
        try c.encode(dmBidirectionalEnabled, forKey: .dmBidirectionalEnabled)
        try c.encode(commentMentionName, forKey: .commentMentionName)
        try c.encode(maxCommentsPerRun, forKey: .maxCommentsPerRun)
        try c.encode(lastDMTimestamp, forKey: .lastDMTimestamp)
    }

    mutating func clamp() {
        dailyTarget = min(10, max(1, dailyTarget))
        recentDays = min(30, max(1, recentDays))
        maxCommentsPerRun = min(3, max(0, maxCommentsPerRun))
        keywords = keywords
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        dmReceiverUID = dmReceiverUID.trimmingCharacters(in: .whitespacesAndNewlines)
        commentMentionName = commentMentionName.trimmingCharacters(in: .whitespacesAndNewlines)
        // Deduplicate & sort schedule slots (cap at 12 slots/day)
        var uniqueSlots: [BiliScheduleSlot] = []
        var seenSlots = Set<BiliScheduleSlot>()
        for raw in scheduleTimes {
            let clean = BiliScheduleSlot(hour: raw.hour, minute: raw.minute)
            if seenSlots.insert(clean).inserted {
                uniqueSlots.append(clean)
            }
        }
        scheduleTimes = Array(uniqueSlots.sorted().prefix(12))
        if triggeredSlotKeys.count > 64 {
            triggeredSlotKeys = Array(triggeredSlotKeys.suffix(64))
        }
    }

    mutating func addScheduleSlot(_ slot: BiliScheduleSlot) {
        scheduleTimes.append(slot)
        clamp()
    }

    mutating func removeScheduleSlot(_ slot: BiliScheduleSlot) {
        scheduleTimes.removeAll { $0 == slot }
    }

    static func slotTriggerKey(day: String, slot: BiliScheduleSlot) -> String {
        "\(day)@\(slot.formatted)"
    }

    func hasTriggeredSlot(_ slot: BiliScheduleSlot, day: String) -> Bool {
        triggeredSlotKeys.contains(Self.slotTriggerKey(day: day, slot: slot))
    }

    mutating func markSlotTriggered(_ slot: BiliScheduleSlot, day: String) {
        let key = Self.slotTriggerKey(day: day, slot: slot)
        if !triggeredSlotKeys.contains(key) {
            triggeredSlotKeys.append(key)
        }
        clamp()
    }

    var formattedScheduleTimes: String {
        scheduleTimes.isEmpty ? "未设置" : scheduleTimes.map(\.formatted).joined(separator: "、")
    }

    var keywordsText: String {
        keywords.joined(separator: "，")
    }

    static func parseKeywords(_ raw: String) -> [String] {
        let separators = CharacterSet(charactersIn: ",，、;\n\t")
        var result: [String] = []
        var seen = Set<String>()
        for part in raw.components(separatedBy: separators) {
            let trimmed = part.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty, seen.insert(trimmed).inserted {
                result.append(trimmed)
            }
        }
        return result
    }
}

struct BiliSeenVideo: Identifiable, Codable, Equatable, Sendable {
    var id: String { bvid }
    let bvid: String
    let title: String
    let upName: String
    let coverURL: String
    let tier: BiliVideoTier
    let status: BiliVideoStatus
    let reason: String
    let oneLiner: String
    let playCount: Int
    let durationText: String
    let runDate: String
    let createdAt: Date
    let commentText: String

    var webURL: URL? {
        URL(string: "https://www.bilibili.com/video/\(bvid)")
    }
}

struct BiliScrollRunRecord: Identifiable, Codable, Equatable, Sendable {
    let id: Int64
    let startedAt: Date
    let finishedAt: Date
    let status: String
    let scannedCount: Int
    let pickedCount: Int
    let skippedNoSubtitle: Int
    let skippedSeen: Int
    let summary: String
    let errorMessage: String
}

// MARK: - ChatStore BiliScroll Persistence

extension ChatStore {
    private static let biliConfigKey = "bili.scroll.config.v1"
    private static let biliCredentialKey = "bili.scroll.credential.v1"

    func biliScrollConfig() throws -> BiliScrollConfig {
        guard var config = try value(BiliScrollConfig.self, for: Self.biliConfigKey) else { return BiliScrollConfig() }
        config.clamp()
        return config
    }

    func setBiliScrollConfig(_ config: BiliScrollConfig) throws {
        var normalized = config
        normalized.clamp()
        try setValue(normalized, for: Self.biliConfigKey)
    }

    func biliCredential() throws -> BiliCredential? {
        guard let credential = try value(BiliCredential.self, for: Self.biliCredentialKey) else { return nil }
        return credential.isValid ? credential : nil
    }

    func setBiliCredential(_ credential: BiliCredential?) throws {
        if let credential, credential.isValid {
            try setValue(credential, for: Self.biliCredentialKey)
        } else {
            try set(Data(), for: Self.biliCredentialKey)
        }
    }

    func verifyBiliTablesReadable() throws {
        let stmt = try statement("SELECT COUNT(*) FROM bili_seen_videos")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw failure() }
    }

    func upsertBiliSeenVideo(_ video: BiliSeenVideo) throws {
        try upsertBiliSeenVideos([video])
    }

    /// Upserts every video in a single transaction, reusing one prepared statement; all-or-nothing.
    func upsertBiliSeenVideos(_ videos: [BiliSeenVideo]) throws {
        guard !videos.isEmpty else { return }
        let sql = """
            INSERT INTO bili_seen_videos(
                bvid, title, up_name, cover_url, tier, status, reason, one_liner,
                play_count, duration_text, run_date, created_at, comment_text
            ) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(bvid) DO UPDATE SET
                title=excluded.title,
                up_name=excluded.up_name,
                cover_url=CASE WHEN excluded.cover_url != '' THEN excluded.cover_url ELSE bili_seen_videos.cover_url END,
                tier=excluded.tier,
                status=excluded.status,
                reason=excluded.reason,
                one_liner=excluded.one_liner,
                play_count=CASE WHEN excluded.play_count > 0 THEN excluded.play_count ELSE bili_seen_videos.play_count END,
                duration_text=CASE WHEN excluded.duration_text != '' THEN excluded.duration_text ELSE bili_seen_videos.duration_text END,
                run_date=excluded.run_date,
                created_at=excluded.created_at,
                comment_text=CASE WHEN excluded.comment_text != '' THEN excluded.comment_text ELSE bili_seen_videos.comment_text END
            """
        let stmt = try statement(sql)
        defer { sqlite3_finalize(stmt) }
        try transaction {
            for video in videos {
                sqlite3_reset(stmt)
                try bind(stmt, [
                    .text(video.bvid), .text(video.title), .text(video.upName), .text(video.coverURL),
                    .text(video.tier.rawValue), .text(video.status.rawValue), .text(video.reason), .text(video.oneLiner),
                    .int(Int64(video.playCount)), .text(video.durationText), .text(video.runDate),
                    .double(video.createdAt.timeIntervalSince1970), .text(video.commentText)
                ])
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
            }
        }
    }

    func biliSeenVideo(bvid: String) throws -> BiliSeenVideo? {
        let stmt = try statement("""
            SELECT bvid, title, up_name, cover_url, tier, status, reason, one_liner,
                   play_count, duration_text, run_date, created_at, comment_text
            FROM bili_seen_videos WHERE bvid=?
            """)
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, [.text(bvid)])
        switch sqlite3_step(stmt) {
        case SQLITE_DONE: return nil
        case SQLITE_ROW: return Self.readSeenVideoRow(stmt)
        default: throw failure()
        }
    }

    func biliSeenBVIDs(withinDays days: Int? = nil, now: Date = Date()) throws -> Set<String> {
        var sql = "SELECT bvid FROM bili_seen_videos"
        var values: [SQLiteValue] = []
        if let days, days > 0 {
            sql += " WHERE created_at >= ?"
            values.append(.double(now.timeIntervalSince1970 - Double(days) * 86_400))
        }
        let stmt = try statement(sql)
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, values)
        var seen = Set<String>()
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                if let ptr = sqlite3_column_text(stmt, 0) {
                    seen.insert(String(cString: ptr))
                }
            case SQLITE_DONE: return seen
            default: throw failure()
            }
        }
    }

    /// Permanent cross-feature exclusion set: every BVID ever recommended/skipped in BiliScroll + every BVID watched & summarized in Chrome.
    func biliAllExcludedBVIDs() throws -> Set<String> {
        var excluded = try biliSeenBVIDs(withinDays: nil)
        let stmt = try statement("SELECT name FROM settings WHERE name LIKE 'video.summary.%'")
        defer { sqlite3_finalize(stmt) }
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                if let ptr = sqlite3_column_text(stmt, 0) {
                    let key = String(cString: ptr)
                    if let bvid = BiliURLHelper.extractBVID(from: key) {
                        excluded.insert(bvid)
                    }
                }
            case SQLITE_DONE: return excluded
            default: throw failure()
            }
        }
    }

    func biliSeenVideos(
        tier: BiliVideoTier? = nil,
        status: BiliVideoStatus? = nil,
        query: String = "",
        limit: Int = 200,
        offset: Int = 0
    ) throws -> [BiliSeenVideo] {
        var clauses: [String] = []
        var bindings: [String] = []
        if let tier {
            clauses.append("tier = ?")
            bindings.append(tier.rawValue)
        }
        if let status {
            clauses.append("status = ?")
            bindings.append(status.rawValue)
        }
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !trimmedQuery.isEmpty {
            clauses.append("(title LIKE ? OR up_name LIKE ? OR reason LIKE ? OR one_liner LIKE ? OR bvid LIKE ?)")
            let pattern = "%\(trimmedQuery)%"
            bindings.append(contentsOf: [pattern, pattern, pattern, pattern, pattern])
        }
        let whereSQL = clauses.isEmpty ? "" : "WHERE " + clauses.joined(separator: " AND ")
        let sql = """
            SELECT bvid, title, up_name, cover_url, tier, status, reason, one_liner,
                   play_count, duration_text, run_date, created_at, comment_text
            FROM bili_seen_videos
            \(whereSQL)
            ORDER BY created_at DESC
            LIMIT ? OFFSET ?
            """
        let stmt = try statement(sql)
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, bindings.map(SQLiteValue.text) + [.int(Int64(max(1, limit))), .int(Int64(max(0, offset)))])
        var rows: [BiliSeenVideo] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: rows.append(Self.readSeenVideoRow(stmt))
            case SQLITE_DONE: return rows
            default: throw failure()
            }
        }
    }

    func biliRecentComments(limit: Int = 20) throws -> [String] {
        let stmt = try statement("SELECT comment_text FROM bili_seen_videos WHERE comment_text != '' ORDER BY created_at DESC LIMIT ?")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, [.int(Int64(max(1, limit)))])
        var items: [String] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                if let ptr = sqlite3_column_text(stmt, 0) {
                    let text = String(cString: ptr)
                    if !text.isEmpty { items.append(text) }
                }
            case SQLITE_DONE: return items
            default: throw failure()
            }
        }
    }

    func deleteBiliSeenVideo(bvid: String) throws {
        try run("DELETE FROM bili_seen_videos WHERE bvid=?", [.text(bvid)])
    }

    func biliSeenVideoCount() throws -> Int {
        let stmt = try statement("SELECT COUNT(*) FROM bili_seen_videos")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw failure() }
        return Int(sqlite3_column_int64(stmt, 0))
    }

    func clearBiliSeenVideos() throws {
        try execute("DELETE FROM bili_seen_videos")
    }

    @discardableResult
    func recordBiliScrollRun(_ run: BiliScrollRunRecord) throws -> Int64 {
        try self.run("""
            INSERT INTO bili_scroll_runs(
                started_at, finished_at, status, scanned_count, picked_count,
                skipped_no_subtitle, skipped_seen, summary, error_message
            ) VALUES(?,?,?,?,?,?,?,?,?)
            """, [
                .double(run.startedAt.timeIntervalSince1970), .double(run.finishedAt.timeIntervalSince1970),
                .text(run.status), .int(Int64(run.scannedCount)), .int(Int64(run.pickedCount)),
                .int(Int64(run.skippedNoSubtitle)), .int(Int64(run.skippedSeen)),
                .text(run.summary), .text(run.errorMessage)
            ])
        return sqlite3_last_insert_rowid(db)
    }

    func biliScrollRuns(limit: Int = 20) throws -> [BiliScrollRunRecord] {
        let stmt = try statement("""
            SELECT id, started_at, finished_at, status, scanned_count, picked_count,
                   skipped_no_subtitle, skipped_seen, summary, error_message
            FROM bili_scroll_runs
            ORDER BY started_at DESC
            LIMIT ?
            """)
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, [.int(Int64(max(1, limit)))])
        var rows: [BiliScrollRunRecord] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                rows.append(BiliScrollRunRecord(
                    id: sqlite3_column_int64(stmt, 0),
                    startedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 1)),
                    finishedAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 2)),
                    status: Self.columnText(stmt, 3),
                    scannedCount: Int(sqlite3_column_int64(stmt, 4)),
                    pickedCount: Int(sqlite3_column_int64(stmt, 5)),
                    skippedNoSubtitle: Int(sqlite3_column_int64(stmt, 6)),
                    skippedSeen: Int(sqlite3_column_int64(stmt, 7)),
                    summary: Self.columnText(stmt, 8),
                    errorMessage: Self.columnText(stmt, 9)
                ))
            case SQLITE_DONE: return rows
            default: throw failure()
            }
        }
    }

    private static func columnText(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let ptr = sqlite3_column_text(stmt, index) else { return "" }
        return String(cString: ptr)
    }

    private static func readSeenVideoRow(_ stmt: OpaquePointer) -> BiliSeenVideo {
        BiliSeenVideo(
            bvid: columnText(stmt, 0),
            title: columnText(stmt, 1),
            upName: columnText(stmt, 2),
            coverURL: columnText(stmt, 3),
            tier: BiliVideoTier.parse(columnText(stmt, 4)),
            status: BiliVideoStatus.parse(columnText(stmt, 5)),
            reason: columnText(stmt, 6),
            oneLiner: columnText(stmt, 7),
            playCount: Int(sqlite3_column_int64(stmt, 8)),
            durationText: columnText(stmt, 9),
            runDate: columnText(stmt, 10),
            createdAt: Date(timeIntervalSince1970: sqlite3_column_double(stmt, 11)),
            commentText: columnText(stmt, 12)
        )
    }
}

// MARK: - Formatting Helpers

enum BiliMarkdownExporter {
    // Configured once and never mutated afterwards (DateFormatter is Sendable and thread-safe for formatting).
    // The auto-updating time zone keeps day keys in step with `Calendar.current` if the user changes zones.
    private static let dayFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .autoupdatingCurrent
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()

    static func dateString(_ date: Date = Date()) -> String {
        dayFormatter.string(from: date)
    }

    static func formatVideoNoteMarkdown(video: BiliSeenVideo, day: String? = nil) -> String {
        let resolvedDay = day ?? (video.runDate.isEmpty ? dateString(video.createdAt) : video.runDate)
        var lines: [String] = [
            "【\(video.tier.rawValue)】\(video.title)",
            "UP 主：\(video.upName) · 日期：\(resolvedDay)",
            "链接：https://www.bilibili.com/video/\(video.bvid)"
        ]
        if video.playCount > 0 || !video.durationText.isEmpty {
            let parts = [
                video.playCount > 0 ? "播放 \(formatPlayCount(video.playCount))" : nil,
                !video.durationText.isEmpty ? "时长 \(video.durationText)" : nil
            ].compactMap { $0 }
            lines.append("数据：\(parts.joined(separator: " · "))")
        }
        if !video.oneLiner.isEmpty {
            lines.append("一句话：\(video.oneLiner)")
        }
        if !video.reason.isEmpty {
            lines.append("推荐理由：\(video.reason)")
        }
        if !video.commentText.isEmpty {
            lines.append("已发评论：\(video.commentText)")
        }
        return lines.joined(separator: "\n")
    }

    static func formatPlayCount(_ count: Int) -> String {
        if count >= 100_000_000 {
            return String(format: "%.1f亿", Double(count) / 100_000_000.0)
        }
        if count >= 10_000 {
            return String(format: "%.1f万", Double(count) / 10_000.0)
        }
        return "\(count)"
    }

    static func formatChatSummary(videos: [BiliSeenVideo], skippedNoSubtitle: Int, skippedSeen: Int, note: String = "") -> String {
        var lines: [String] = []
        if videos.isEmpty {
            lines.append("本轮刷 B 站没有发现新的值得推荐视频（已自动跳过 \(skippedSeen) 条看过/推荐过的视频、\(skippedNoSubtitle) 条无字幕视频）。")
            if !note.isEmpty { lines.append(note) }
            return lines.joined(separator: "\n")
        }
        lines.append("本轮刷 B 站挑出 \(videos.count) 条新视频（已自动去重跳过 \(skippedSeen) 条看过/推过的视频）：")
        for (idx, v) in videos.enumerated() {
            var meta: [String] = []
            if !v.upName.isEmpty { meta.append("UP：\(v.upName)") }
            if v.playCount > 0 { meta.append("播放 \(formatPlayCount(v.playCount))") }
            if !v.durationText.isEmpty { meta.append("时长 \(v.durationText)") }
            lines.append("")
            lines.append("\(idx + 1). 【\(v.tier.rawValue)】\(v.title)")
            if !meta.isEmpty { lines.append("   \(meta.joined(separator: " · "))") }
            if !v.oneLiner.isEmpty { lines.append("   一句话：\(v.oneLiner)") }
            if !v.reason.isEmpty { lines.append("   推荐理由：\(v.reason)") }
            lines.append("   链接：https://www.bilibili.com/video/\(v.bvid)")
        }
        if !note.isEmpty {
            lines.append("")
            lines.append("小结：\(note)")
        }
        return lines.joined(separator: "\n")
    }
}
