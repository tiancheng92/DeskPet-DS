import Foundation
import SQLite3

struct SavedMessage: Sendable {
    let id: Int64
    let turn: Turn
    let delivered: Bool
}

// The transcript is local. Pending/failed user messages remain visible but do not enter model context.
@MainActor
final class ChatStore {
    static let maxMemories = 64
    static let maxMemoryLength = 240
    nonisolated(unsafe) let db: OpaquePointer
    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    static func openLocal() throws -> ChatStore {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("DeskPet", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let path = dir.appendingPathComponent("Chat.sqlite3").path
        let store = try ChatStore(path: path)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        return store
    }

    init(path: String) throws {
        var connection: OpaquePointer?
        let result = sqlite3_open_v2(path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil)
        guard result == SQLITE_OK, let connection else {
            sqlite3_close(connection)
            throw ExtensionError("无法打开本机聊天记录。")
        }
        db = connection
        sqlite3_busy_timeout(db, 2500)
        try execute("CREATE TABLE IF NOT EXISTS messages (id INTEGER PRIMARY KEY, role TEXT NOT NULL, content TEXT NOT NULL, delivered INTEGER NOT NULL)")
        try execute("CREATE TABLE IF NOT EXISTS cache_usage (id INTEGER PRIMARY KEY, hit INTEGER NOT NULL, miss INTEGER NOT NULL)")
        try execute("CREATE TABLE IF NOT EXISTS memories (fact TEXT PRIMARY KEY NOT NULL)")
        try execute("CREATE TABLE IF NOT EXISTS settings (name TEXT PRIMARY KEY, value BLOB NOT NULL)")
        try execute("""
            CREATE TABLE IF NOT EXISTS bili_seen_videos (
                bvid TEXT PRIMARY KEY NOT NULL,
                title TEXT NOT NULL DEFAULT '',
                up_name TEXT NOT NULL DEFAULT '',
                cover_url TEXT NOT NULL DEFAULT '',
                tier TEXT NOT NULL DEFAULT '可以看',
                status TEXT NOT NULL DEFAULT '挑了',
                reason TEXT NOT NULL DEFAULT '',
                one_liner TEXT NOT NULL DEFAULT '',
                play_count INTEGER NOT NULL DEFAULT 0,
                duration_text TEXT NOT NULL DEFAULT '',
                run_date TEXT NOT NULL DEFAULT '',
                created_at REAL NOT NULL DEFAULT 0,
                comment_text TEXT NOT NULL DEFAULT ''
            )
            """)
        try execute("""
            CREATE TABLE IF NOT EXISTS bili_scroll_runs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                started_at REAL NOT NULL,
                finished_at REAL NOT NULL,
                status TEXT NOT NULL,
                scanned_count INTEGER NOT NULL DEFAULT 0,
                picked_count INTEGER NOT NULL DEFAULT 0,
                skipped_no_subtitle INTEGER NOT NULL DEFAULT 0,
                skipped_seen INTEGER NOT NULL DEFAULT 0,
                summary TEXT NOT NULL DEFAULT '',
                error_message TEXT NOT NULL DEFAULT ''
            )
            """)
    }

    deinit { sqlite3_close(db) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }

    func failure() -> ExtensionError {
        ExtensionError("本机聊天记录读写失败：" + String(cString: sqlite3_errmsg(db)))
    }

    func statement(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw failure() }
        return stmt
    }

    func setting(_ name: String) throws -> Data? {
        let stmt = try statement("SELECT value FROM settings WHERE name=?")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, name, -1, Self.transient)
        switch sqlite3_step(stmt) {
        case SQLITE_DONE: return nil
        case SQLITE_ROW:
            guard let ptr = sqlite3_column_blob(stmt, 0) else { return Data() }
            return Data(bytes: ptr, count: Int(sqlite3_column_bytes(stmt, 0)))
        default: throw failure()
        }
    }

    func set(_ data: Data, for name: String) throws {
        let stmt = try statement("INSERT INTO settings(name,value) VALUES(?,?) ON CONFLICT(name) DO UPDATE SET value=excluded.value")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, name, -1, Self.transient)
        let code = data.withUnsafeBytes { sqlite3_bind_blob(stmt, 2, $0.baseAddress, Int32($0.count), Self.transient) }
        guard code == SQLITE_OK, sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
    }

    @discardableResult
    func append(_ turn: Turn, delivered: Bool) throws -> Int64 {
        try insert(turn, delivery: delivered ? 1 : 0)
    }

    @discardableResult
    private func insert(_ turn: Turn, delivery: Int32) throws -> Int64 {
        let stmt = try statement("INSERT INTO messages(role,content,delivered) VALUES(?,?,?)")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_text(stmt, 1, turn.role, Int32(turn.role.utf8.count), Self.transient) == SQLITE_OK,
              sqlite3_bind_text(stmt, 2, turn.content, Int32(turn.content.utf8.count), Self.transient) == SQLITE_OK,
              sqlite3_bind_int(stmt, 3, delivery) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
        return sqlite3_last_insert_rowid(db)
    }

    func recordCache(hit: Int64, miss: Int64) throws {
        let stmt = try statement("INSERT INTO cache_usage(id,hit,miss) VALUES(1,?,?) ON CONFLICT(id) DO UPDATE SET hit=hit+excluded.hit, miss=miss+excluded.miss")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, hit)
        sqlite3_bind_int64(stmt, 2, miss)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
    }

    func cacheSummary() throws -> String {
        let stmt = try statement("SELECT hit,miss FROM cache_usage WHERE id=1")
        defer { sqlite3_finalize(stmt) }
        switch sqlite3_step(stmt) {
        case SQLITE_ROW:
            let hit = sqlite3_column_int64(stmt, 0), miss = sqlite3_column_int64(stmt, 1)
            let total = Double(hit) + Double(miss)
            if total > 0 {
                let rate = String(format: "%.1f%%", 100 * Double(hit) / total)
                return "本机累计输入缓存命中率 " + rate + "（命中 \(hit)，未命中 \(miss) token）"
            }
        case SQLITE_DONE: break
        default: throw failure()
        }
        return "本机尚无输入缓存统计。"
    }

    func memories() throws -> [String] {
        let stmt = try statement("SELECT fact FROM memories ORDER BY rowid")
        defer { sqlite3_finalize(stmt) }
        var facts: [String] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW: facts.append(String(cString: sqlite3_column_text(stmt, 0)))
            case SQLITE_DONE: return facts
            default: throw failure()
            }
        }
    }

    func addMemory(_ raw: String) throws {
        let fact = Self.normalizeFact(raw)
        guard !fact.isEmpty else { throw ExtensionError("记忆内容不能为空。") }
        let existing = try memories()
        guard !existing.contains(fact) else { throw ExtensionError("这条记忆已经存在。") }
        guard fact.count <= Self.maxMemoryLength, existing.count < Self.maxMemories else {
            throw ExtensionError("每条记忆最多 \(Self.maxMemoryLength) 字，最多保存 \(Self.maxMemories) 条。")
        }
        let stmt = try statement("INSERT INTO memories(fact) VALUES(?)")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_text(stmt, 1, fact, -1, Self.transient) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
    }

    func removeMemory(_ fact: String) throws {
        let stmt = try statement("DELETE FROM memories WHERE fact=?")
        defer { sqlite3_finalize(stmt) }
        guard sqlite3_bind_text(stmt, 1, fact, -1, Self.transient) == SQLITE_OK,
              sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
    }

    func clearMemories() throws {
        try execute("DELETE FROM memories")
    }

    private static func normalizeFact(_ raw: String) -> String {
        raw.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "，,：:。！!")))
    }

    // Explicit slash commands keep natural conversation from accidentally mutating long-term memory.
    func memoryCommand(_ input: String) throws -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.hasPrefix("/") else { return nil }
        let body = String(trimmed.dropFirst())
        let listCommands = ["记忆", "memories"]
        if listCommands.contains(body) {
            try execute("BEGIN IMMEDIATE")
            do {
                let facts = try memories()
                let reply = facts.isEmpty
                    ? "我还没有保存任何长期记忆。发送「/记住 内容」或在桌宠设置里添加。"
                    : "我记住的长期记忆（共 \(facts.count) 条）：\n" + facts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
                for turn in [Turn(role: "user", content: input), Turn(role: "assistant", content: reply)] {
                    try insert(turn, delivery: 2)
                }
                try execute("COMMIT")
                return reply
            } catch { try? execute("ROLLBACK"); throw error }
        }
        let commands = ["记住", "忘掉", "忘记"]
        guard let command = commands.first(where: { body.hasPrefix($0) }) else { return nil }
        let remainder = String(body.dropFirst(command.count))
        if let first = remainder.first, !first.isWhitespace && !CharacterSet(charactersIn: "，,：:。！!").contains(first.unicodeScalars.first!) {
            return nil
        }
        let fact = Self.normalizeFact(remainder)
        try execute("BEGIN IMMEDIATE")
        do {
            let facts = try memories()
            let reply: String
            var sql: String?
            var value = fact
            if fact.isEmpty {
                reply = "想让我记住或忘掉哪件事？用法：/记住 内容 或 /忘掉 关键词。"
            } else if command == "记住" {
                if facts.contains(fact) { reply = "这件事我还记得。" }
                else if fact.count > Self.maxMemoryLength || facts.count >= Self.maxMemories {
                    reply = "每条记忆最多 \(Self.maxMemoryLength) 字，最多保存 \(Self.maxMemories) 条。"
                } else {
                    sql = "INSERT INTO memories(fact) VALUES(?)"
                    reply = "记住啦，下次聊天我也记得。"
                }
            } else {
                let matches = facts.contains(fact) ? [fact] : facts.filter { $0.contains(fact) }
                if matches.count == 1 {
                    value = matches[0]
                    sql = "DELETE FROM memories WHERE fact=?"
                    reply = "好，已经从长期记忆里忘掉了。"
                } else {
                    reply = matches.isEmpty ? "我的长期记忆里没找到这件事。" : "有好几条都符合，再说具体一点，或到桌宠设置里直接管理。"
                }
            }
            if let sql {
                let stmt = try statement(sql)
                defer { sqlite3_finalize(stmt) }
                guard sqlite3_bind_text(stmt, 1, value, -1, Self.transient) == SQLITE_OK,
                      sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
            }
            for turn in [Turn(role: "user", content: input), Turn(role: "assistant", content: reply)] {
                try insert(turn, delivery: 2)
            }
            try execute("COMMIT")
            return reply
        } catch { try? execute("ROLLBACK"); throw error }
    }

    func videoSummary(_ video: String) throws -> String? {
        try setting("video.summary." + video).flatMap { String(data: $0, encoding: .utf8) }
    }

    @discardableResult
    func complete(_ text: String, userID: Int64?, files: [ChatFileRef] = [], video: String? = nil) throws -> Bool {
        try execute("BEGIN IMMEDIATE")
        do {
            if let video {
                if userID == nil, try videoSummary(video) != nil { try execute("COMMIT"); return false }
                try set(Data(text.utf8), for: "video.summary." + video)
            }
            if let userID {
                if !files.isEmpty { try set(JSONEncoder().encode(files), for: "attachments.\(userID)") }
                let stmt = try statement("UPDATE messages SET delivered=1 WHERE id=? AND role='user'")
                defer { sqlite3_finalize(stmt) }
                sqlite3_bind_int64(stmt, 1, userID)
                guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw failure() }
            }
            try append(Turn(role: "assistant", content: text), delivered: true)
            try execute("COMMIT")
            return true
        } catch { try? execute("ROLLBACK"); throw error }
    }

    func searchMessages(query: String, limit: Int = 50) throws -> [SavedMessage] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try page(limit: limit) }
        let escaped = trimmed.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        let pattern = "%\(escaped)%"
        let stmt = try statement("SELECT id,role,content,delivered,settings.value FROM messages LEFT JOIN settings ON settings.name='attachments.' || messages.id WHERE content LIKE ? ESCAPE '\\' ORDER BY id DESC LIMIT ?")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, pattern, -1, Self.transient)
        sqlite3_bind_int64(stmt, 2, Int64(limit))
        return try readMessageRows(stmt)
    }

    func allMessages() throws -> [SavedMessage] {
        let stmt = try statement("SELECT id,role,content,delivered,settings.value FROM messages LEFT JOIN settings ON settings.name='attachments.' || messages.id ORDER BY id DESC")
        defer { sqlite3_finalize(stmt) }
        return try readMessageRows(stmt)
    }

    func clearMessages() throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try execute("DELETE FROM messages")
            try execute("DELETE FROM settings WHERE name LIKE 'attachments.%'")
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func exportMarkdown() throws -> String {
        let rows = try allMessages()
        var lines = ["# 蓝色大肥鱼聊天记录", ""]
        if rows.isEmpty {
            lines.append("（暂无聊天记录）")
        } else {
            for row in rows {
                let speaker = row.turn.role == "user" ? "你" : "大肥鱼"
                lines.append("### \(speaker)")
                lines.append("")
                lines.append(row.turn.content)
                lines.append("")
            }
        }
        return lines.joined(separator: "\n")
    }

    func page(before: Int64 = .max, limit: Int = 50, deliveredOnly: Bool = false) throws -> [SavedMessage] {
        let filter = deliveredOnly ? " AND delivered=1" : ""
        let stmt = try statement("SELECT id,role,content,delivered,settings.value FROM messages LEFT JOIN settings ON settings.name='attachments.' || messages.id WHERE id<?" + filter + " ORDER BY id DESC LIMIT ?")
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_int64(stmt, 1, before); sqlite3_bind_int64(stmt, 2, Int64(limit))
        return try readMessageRows(stmt)
    }

    private func readMessageRows(_ stmt: OpaquePointer) throws -> [SavedMessage] {
        var rows: [SavedMessage] = []
        while true {
            switch sqlite3_step(stmt) {
            case SQLITE_ROW:
                func string(_ column: Int32) -> String {
                    String(decoding: UnsafeBufferPointer(start: sqlite3_column_text(stmt, column), count: Int(sqlite3_column_bytes(stmt, column))), as: UTF8.self)
                }
                let id = sqlite3_column_int64(stmt, 0)
                let refs: [ChatFileRef]
                if let bytes = sqlite3_column_blob(stmt, 4) {
                    refs = try JSONDecoder().decode([ChatFileRef].self, from: Data(bytes: bytes, count: Int(sqlite3_column_bytes(stmt, 4))))
                } else { refs = [] }
                rows.append(SavedMessage(id: id, turn: Turn(role: string(1), content: string(2), files: refs), delivered: sqlite3_column_int(stmt, 3) != 0))
            case SQLITE_DONE: return rows.reversed()
            default: throw failure()
            }
        }
    }
}
