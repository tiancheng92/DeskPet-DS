import Foundation
import Testing
@testable import DeskPetCore

@Suite("Store & Memory")
@MainActor
struct StoreAndMemoryTests {
    @Test func slashMemoryCommandsAvoidNaturalSpeechFalsePositives() throws {
        let store = try ChatStore(path: ":memory:")

        #expect(try store.memoryCommand("记住这个密码太难了") == nil)
        #expect(try store.memoryCommand("忘记带伞了怎么办") == nil)
        #expect(try store.memoryCommand("忘掉烦恼去吃饭") == nil)
        #expect(try store.memoryCommand("请帮我记住明天提醒我") == nil)

        let emptyList = try store.memoryCommand("/记忆")
        #expect(emptyList?.contains("还没有保存") == true)

        let saved = try store.memoryCommand("/记住 我管下班叫退朝")
        #expect(saved?.contains("记住啦") == true)
        #expect(try store.memories() == ["我管下班叫退朝"])

        let duplicate = try store.memoryCommand("/记住 我管下班叫退朝")
        #expect(duplicate?.contains("还记得") == true)

        let listed = try store.memoryCommand("/记忆")
        #expect(listed?.contains("1. 我管下班叫退朝") == true)

        let forgot = try store.memoryCommand("/忘掉 退朝")
        #expect(forgot?.contains("忘掉了") == true)
        #expect(try store.memories().isEmpty)
    }

    @Test func extensionLibraryMemoryManagementAndPersistence() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: root) }

        let file = root.appendingPathComponent("chat.sqlite3").path
        do {
            let store = try ChatStore(path: file)
            let library = try ExtensionLibrary(store: store)
            #expect(library.sizePercent == 100)
            try library.setSize(150)
            try library.addMemory("爱吃番茄炒蛋")
            try library.addMemory("喜欢蓝色")
            #expect(library.memories == ["爱吃番茄炒蛋", "喜欢蓝色"])

            try library.removeMemory("喜欢蓝色")
            #expect(library.memories == ["爱吃番茄炒蛋"])

            let server = MCPServer(name: "测试", endpoint: try MCPServer.url("https://tools.invalid/mcp"), token: "fixture-only")
            try library.update { $0.servers = [server] }
            try store.set(Data("fixture-key".utf8), for: "deepseek.key")

            _ = try store.append(Turn(role: "user", content: "未完成的消息"), delivered: false)
            let id = try store.append(Turn(role: "user", content: "今天周几？"), delivered: false)
            try store.complete("周三", userID: id)
            try store.complete("主动搭话", userID: nil)
            let first = try store.complete("视频总结 · 测试", userID: nil, video: "视频/P1")
            let second = try store.complete("视频总结 · 测试", userID: nil, video: "视频/P1")
            #expect(first)
            #expect(!second)
            try store.recordCache(hit: 60, miss: 60)
        }

        let reopened = try ChatStore(path: file)
        let usage = try reopened.cacheSummary()
        #expect(usage.contains("50.0%"))
        #expect(usage.contains("命中 60，未命中 60"))
        #expect(try reopened.videoSummary("视频/P1") == "视频总结 · 测试")
        #expect(try reopened.videoSummary("视频/P2") == nil)

        let restoredLibrary = try ExtensionLibrary(store: reopened)
        #expect(restoredLibrary.sizePercent == 150)
        #expect(restoredLibrary.memories == ["爱吃番茄炒蛋"])
        #expect(restoredLibrary.config.servers.first?.token == "fixture-only")
        #expect(try reopened.setting("deepseek.key") == Data("fixture-key".utf8))

        try restoredLibrary.clearMemories()
        #expect(restoredLibrary.memories.isEmpty)
        #expect(try reopened.memories().isEmpty)

        let all = try reopened.page()
        let recent = try reopened.page(limit: 2)
        let older = try reopened.page(before: recent.first!.id)
        let context = try reopened.page(deliveredOnly: true)
        #expect(all.count == 5)
        #expect(recent.count == 2)
        #expect(older.count == 3)
        #expect(all.contains { !$0.delivered && $0.turn.content == "未完成的消息" })
        #expect(context.map(\.turn.role) == ["user", "assistant", "assistant", "assistant"])
    }

    @Test func mcpServerTokenHTTPSPolicy() throws {
        let httpsURL = try MCPServer.url("https://tools.example.com/mcp")
        let localURL = try MCPServer.url("http://localhost:8080/mcp")
        let loopbackURL = try MCPServer.url("http://127.0.0.1:8080/mcp")
        let remoteHTTP = try MCPServer.url("http://tools.example.com/mcp")

        try MCPServer.validateToken("secret", for: httpsURL)
        try MCPServer.validateToken("secret", for: localURL)
        try MCPServer.validateToken("secret", for: loopbackURL)
        try MCPServer.validateToken(nil, for: remoteHTTP)
        #expect(throws: ExtensionError.self) {
            try MCPServer.validateToken("secret", for: remoteHTTP)
        }
    }
}
