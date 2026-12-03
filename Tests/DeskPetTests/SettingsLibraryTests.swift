import Testing
@testable import DeskPetCore

@Suite("设置：聊天与提醒")
@MainActor
struct SettingsLibraryTests {
    @Test("应用同步状态不回调；设置页切换会乐观更新并回调")
    func chatReminderMirrorsAndRequests() throws {
        let library = try ExtensionLibrary(store: ChatStore(path: ":memory:"))
        var calls: [(ChatReminderToggle, Bool)] = []

        #expect(!library.requestChatReminder(.chromeWatch, true))
        #expect(!library.chromeWatch)

        library.onChatReminderToggle = { calls.append(($0, $1)) }
        library.setChatReminder(.agendaBubbles, false)
        #expect(!library.agendaBubbles && calls.isEmpty)

        #expect(library.requestChatReminder(.greetingsPaused, true))
        #expect(library.greetingsPaused && library.chatReminder(.greetingsPaused))
        #expect(calls.count == 1 && calls[0].0 == .greetingsPaused && calls[0].1)

        // The app may refuse (e.g. no screen-recording permission) and mirror the real state back.
        library.onChatReminderToggle = { toggle, _ in library.setChatReminder(toggle, false) }
        library.requestChatReminder(.chromeWatch, true)
        #expect(!library.chromeWatch)
    }

    @Test("聊天字号限制在 85%–140%，只在变化时回调")
    func chatFontScaleIsClamped() throws {
        let library = try ExtensionLibrary(store: ChatStore(path: ":memory:"))
        var scales: [Double] = []
        #expect(!library.requestChatFontScale(1.2))
        #expect(library.chatFontScale == 1)

        library.onChatFontScaleChange = { scales.append($0) }
        library.requestChatFontScale(3)
        library.requestChatFontScale(1.4)
        library.requestChatFontScale(0.1)
        #expect(scales == [1.4, 0.85])
        #expect(library.chatFontScale == 0.85)

        library.setChatFontScale(1.234)
        #expect(library.chatFontScale == 1.23 && scales.count == 2)
        #expect(ExtensionLibrary.clampedChatFontScale(.nan) == 1)
    }

    @Test("小游戏战绩写入成功后才计入内存并加亲密度")
    func miniGameStatsPersist() throws {
        let store = try ChatStore(path: ":memory:")
        let library = try ExtensionLibrary(store: store)
        let before = library.affection.points
        let outcome = library.updateMiniGameStats { $0.recordBoard(.tic, playerWon: true, draw: false) }
        #expect(outcome.grantedBond == (library.affection.points == before + 1))
        let reloaded = try ExtensionLibrary(store: store)
        #expect(reloaded.miniGameStats.totalWinsAndClears == library.miniGameStats.totalWinsAndClears)
        #expect(reloaded.affection.points == library.affection.points)
        #expect(library.feedback.isEmpty)
    }
}
