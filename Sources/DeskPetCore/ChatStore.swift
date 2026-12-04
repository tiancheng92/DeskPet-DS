import Foundation
import SQLite3

struct SavedMessage: Sendable {
    let id: Int64
    let turn: Turn
    let delivered: Bool
}

/// A value bound to a `?` placeholder of a prepared SQLite statement.
enum SQLiteValue: Sendable, Equatable {
    case text(String)
    case int(Int64)
    case double(Double)
    case blob(Data)
    case null
}

// The transcript is local. Pending/failed user messages remain visible but do not enter model context.
@MainActor
final class ChatStore {
    static let maxMemories = 64
    nonisolated static let maxMemoryLength = 240
    nonisolated(unsafe) let db: OpaquePointer
    static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    /// Cached statement for the hot `setting(_:)` lookup; finalized in `deinit` before the connection closes.
    nonisolated(unsafe) private var settingStatement: OpaquePointer?
    private var savepointDepth = 0

    static func openLocal() throws -> ChatStore {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
            .appendingPathComponent("DeskPet", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: dir.path)
        let path = dir.appendingPathComponent("Chat.sqlite3").path
        let store = try ChatStore(path: path)
        try restrictPermissions(databasePath: path)
        return store
    }

    /// Restricts the database and its WAL sidecars to the owner. SQLite creates later `-wal`/`-shm` files with the
    /// database file's own mode, so tightening the main file also covers sidecars recreated after a checkpoint.
    static func restrictPermissions(databasePath path: String) throws {
        let fm = FileManager.default
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: path)
        for sidecar in [path + "-wal", path + "-shm"] where fm.fileExists(atPath: sidecar) {
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: sidecar)
        }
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
        // WAL lets readers and the single writer proceed without blocking each other; NORMAL stays crash-safe in WAL mode.
        // Both are performance settings only, so a failure (e.g. a busy lock) keeps the default rollback journal.
        try? execute("PRAGMA journal_mode=WAL")
        try? execute("PRAGMA synchronous=NORMAL")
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
        try execute("CREATE INDEX IF NOT EXISTS bili_seen_videos_created_at ON bili_seen_videos(created_at)")
    }

    deinit {
        sqlite3_finalize(settingStatement)
        sqlite3_close(db)
    }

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

    /// Binds `values` to placeholders 1...n of `stmt`, throwing on the first non-OK return code.
    func bind(_ stmt: OpaquePointer, _ values: [SQLiteValue]) throws {
        for (offset, value) in values.enumerated() {
            let index = Int32(offset + 1)
            let code: Int32
            switch value {
            case .text(let text):
                code = sqlite3_bind_text(stmt, index, text, Int32(text.utf8.count), Self.transient)
            case .int(let number):
                code = sqlite3_bind_int64(stmt, index, number)
            case .double(let number):
                code = sqlite3_bind_double(stmt, index, number)
            case .blob(let data):
                // A nil pointer would bind SQL NULL, so empty data binds an explicit zero-length blob.
                code = data.isEmpty
                    ? sqlite3_bind_zeroblob(stmt, index, 0)
                    : data.withUnsafeBytes { sqlite3_bind_blob(stmt, index, $0.baseAddress, Int32($0.count), Self.transient) }
            case .null:
                code = sqlite3_bind_null(stmt, index)
            }
            guard code == SQLITE_OK else { throw failure() }
        }
    }

    /// Prepares `sql`, binds `values`, and steps once expecting `SQLITE_DONE`.
    func run(_ sql: String, _ values: [SQLiteValue] = []) throws {
        let stmt = try statement(sql)
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, values)
        guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
    }

    /// Runs `body` atomically and returns its result; any thrown error rolls the work back and is rethrown.
    /// Calls made while a transaction is already open (including nested `transaction` calls) use a savepoint,
    /// so an inner failure undoes only the inner work.
    @discardableResult
    func transaction<T>(_ body: () throws -> T) throws -> T {
        guard sqlite3_get_autocommit(db) != 0 else {
            savepointDepth += 1
            defer { savepointDepth -= 1 }
            let name = "deskpet_sp_\(savepointDepth)"
            try execute("SAVEPOINT " + name)
            do {
                let result = try body()
                try execute("RELEASE " + name)
                return result
            } catch {
                try? execute("ROLLBACK TO " + name)
                try? execute("RELEASE " + name)
                throw error
            }
        }
        try execute("BEGIN IMMEDIATE")
        do {
            let result = try body()
            try execute("COMMIT")
            return result
        } catch {
            if sqlite3_get_autocommit(db) == 0 { try? execute("ROLLBACK") }
            throw error
        }
    }

    func setting(_ name: String) throws -> Data? {
        let stmt: OpaquePointer
        if let cached = settingStatement {
            stmt = cached
        } else {
            stmt = try statement("SELECT value FROM settings WHERE name=?")
            settingStatement = stmt
        }
        defer {
            sqlite3_reset(stmt)
            sqlite3_clear_bindings(stmt)
        }
        try bind(stmt, [.text(name)])
        switch sqlite3_step(stmt) {
        case SQLITE_DONE: return nil
        case SQLITE_ROW:
            guard let ptr = sqlite3_column_blob(stmt, 0) else { return Data() }
            return Data(bytes: ptr, count: Int(sqlite3_column_bytes(stmt, 0)))
        default: throw failure()
        }
    }

    func set(_ data: Data, for name: String) throws {
        try run("INSERT INTO settings(name,value) VALUES(?,?) ON CONFLICT(name) DO UPDATE SET value=excluded.value",
                [.text(name), .blob(data)])
    }

    /// Decodes the JSON stored under `key`. Returns `nil` when the key is missing or holds an empty value
    /// (the convention used to clear a setting); throws when the stored bytes do not decode as `T`.
    func value<T: Decodable>(_ type: T.Type, for key: String) throws -> T? {
        guard let data = try setting(key), !data.isEmpty else { return nil }
        return try JSONDecoder().decode(T.self, from: data)
    }

    /// Stores `value` JSON-encoded under `key`, replacing any previous value.
    func setValue<T: Encodable>(_ value: T, for key: String) throws {
        try set(JSONEncoder().encode(value), for: key)
    }

    @discardableResult
    func append(_ turn: Turn, delivered: Bool) throws -> Int64 {
        try insert(turn, delivery: delivered ? 1 : 0)
    }

    @discardableResult
    private func insert(_ turn: Turn, delivery: Int64) throws -> Int64 {
        try run("INSERT INTO messages(role,content,delivered) VALUES(?,?,?)", [.text(turn.role), .text(turn.content), .int(delivery)])
        return sqlite3_last_insert_rowid(db)
    }

    func recordCache(hit: Int64, miss: Int64) throws {
        try run("INSERT INTO cache_usage(id,hit,miss) VALUES(1,?,?) ON CONFLICT(id) DO UPDATE SET hit=hit+excluded.hit, miss=miss+excluded.miss",
                [.int(hit), .int(miss)])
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
        try run("INSERT INTO memories(fact) VALUES(?)", [.text(fact)])
    }

    func removeMemory(_ fact: String) throws {
        try run("DELETE FROM memories WHERE fact=?", [.text(fact)])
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
            return try transaction {
                let facts = try memories()
                let reply = facts.isEmpty
                    ? "我还没有保存任何长期记忆。发送「/记住 内容」或在桌宠设置里添加。"
                    : "我记住的长期记忆（共 \(facts.count) 条）：\n" + facts.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n")
                for turn in [Turn(role: "user", content: input), Turn(role: "assistant", content: reply)] {
                    try insert(turn, delivery: 2)
                }
                return reply
            }
        }
        let commands = ["记住", "忘掉", "忘记"]
        guard let command = commands.first(where: { body.hasPrefix($0) }) else { return nil }
        let remainder = String(body.dropFirst(command.count))
        if let first = remainder.first, !first.isWhitespace && !CharacterSet(charactersIn: "，,：:。！!").contains(first.unicodeScalars.first!) {
            return nil
        }
        let fact = Self.normalizeFact(remainder)
        return try transaction {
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
            if let sql { try run(sql, [.text(value)]) }
            for turn in [Turn(role: "user", content: input), Turn(role: "assistant", content: reply)] {
                try insert(turn, delivery: 2)
            }
            return reply
        }
    }

    func videoSummary(_ video: String) throws -> String? {
        try setting("video.summary." + video).flatMap { String(data: $0, encoding: .utf8) }
    }

    @discardableResult
    func complete(_ text: String, userID: Int64?, files: [ChatFileRef] = [], video: String? = nil, reasoning: String? = nil) throws -> Bool {
        try transaction {
            if let video {
                if userID == nil, try videoSummary(video) != nil { return false }
                try set(Data(text.utf8), for: "video.summary." + video)
            }
            if let userID {
                if !files.isEmpty { try set(JSONEncoder().encode(files), for: "attachments.\(userID)") }
                try run("UPDATE messages SET delivered=1 WHERE id=? AND role='user'", [.int(userID)])
                guard sqlite3_changes(db) == 1 else { throw failure() }
            }
            let id = try append(Turn(role: "assistant", content: text), delivered: true)
            if let reasoning, !reasoning.isEmpty { try set(Data(reasoning.utf8), for: "reasoning.\(id)") }
            return true
        }
    }

    func searchMessages(query: String, limit: Int = 50) throws -> [SavedMessage] {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return try page(limit: limit) }
        let escaped = trimmed.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "%", with: "\\%")
            .replacingOccurrences(of: "_", with: "\\_")
        let pattern = "%\(escaped)%"
        let stmt = try statement("SELECT id,role,content,delivered,settings.value,thought.value FROM messages LEFT JOIN settings ON settings.name='attachments.' || messages.id LEFT JOIN settings AS thought ON thought.name='reasoning.' || messages.id WHERE content LIKE ? ESCAPE '\\' ORDER BY id DESC LIMIT ?")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, [.text(pattern), .int(Int64(limit))])
        return try readMessageRows(stmt)
    }

    func allMessages() throws -> [SavedMessage] {
        let stmt = try statement("SELECT id,role,content,delivered,settings.value,thought.value FROM messages LEFT JOIN settings ON settings.name='attachments.' || messages.id LEFT JOIN settings AS thought ON thought.name='reasoning.' || messages.id ORDER BY id DESC")
        defer { sqlite3_finalize(stmt) }
        return try readMessageRows(stmt)
    }

    func clearMessages() throws {
        try transaction {
            try execute("DELETE FROM messages")
            try execute("DELETE FROM settings WHERE name LIKE 'attachments.%' OR name LIKE 'reasoning.%'")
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
        let stmt = try statement("SELECT id,role,content,delivered,settings.value,thought.value FROM messages LEFT JOIN settings ON settings.name='attachments.' || messages.id LEFT JOIN settings AS thought ON thought.name='reasoning.' || messages.id WHERE id<?" + filter + " ORDER BY id DESC LIMIT ?")
        defer { sqlite3_finalize(stmt) }
        try bind(stmt, [.int(before), .int(Int64(limit))])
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
                let reasoning = sqlite3_column_type(stmt, 5) == SQLITE_NULL ? nil
                    : sqlite3_column_blob(stmt, 5).map { String(decoding: Data(bytes: $0, count: Int(sqlite3_column_bytes(stmt, 5))), as: UTF8.self) }
                rows.append(SavedMessage(id: id, turn: Turn(role: string(1), content: string(2), files: refs, reasoning: reasoning),
                                         delivered: sqlite3_column_int(stmt, 3) != 0))
            case SQLITE_DONE: return rows.reversed()
            default: throw failure()
            }
        }
    }
}
