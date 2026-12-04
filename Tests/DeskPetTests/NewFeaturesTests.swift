import Foundation
import Carbon.HIToolbox
import AI
import Testing
@testable import DeskPetCore

@Suite("New Features")
struct NewFeaturesTests {
    @Test func sixTierBalanceAnimations() throws {
        func balanceAction(available: Bool, total: String) throws -> String {
            let json = #"{"is_available":\#(available),"balance_infos":[{"currency":"CNY","total_balance":"\#(total)","granted_balance":"0","topped_up_balance":"\#(total)"}]}"#
            return try JSONDecoder().decode(DeepSeek.Balance.self, from: Data(json.utf8)).action
        }
        #expect(try balanceAction(available: false, total: "0.00") == Activity.brokePurse.file)
        #expect(try balanceAction(available: true, total: "0.00") == Activity.brokePurse.file)
        #expect(try balanceAction(available: true, total: "3.50") == Activity.emptyPurse.file)
        #expect(try balanceAction(available: true, total: "12.34") == Activity.countingGold.file)
        #expect(try balanceAction(available: true, total: "55.00") == Activity.normalPurse.file)
        #expect(try balanceAction(available: true, total: "280.00") == Activity.jinglingPurse.file)
        #expect(try balanceAction(available: true, total: "999.99") == Activity.overflowPurse.file)
    }

    @Test func affectionFeedingAndBondTiers() {
        var state = AffectionState()
        #expect(state.tier.level == 1)
        #expect(state.tier.title == "桌面初遇")

        var leveledAt: [Int] = []
        for i in 1...60 {
            let snack = SnackItem.allCases[i % SnackItem.allCases.count]
            let res = state.feed(snack)
            if res.leveledUp { leveledAt.append(res.tier.level) }
        }
        #expect(state.points == 60)
        #expect(state.totalFed == 60)
        #expect(leveledAt == [2, 3, 4, 5])
        #expect(state.tier.level == 5)
        #expect(state.tier.title == "灵魂伴鲸")
        #expect(state.promptContext.contains("灵魂伴鲸"))
    }

    @Test func birthdayAndWeatherSeasonalActivities() {
        let bday = BirthdayDate(mmdd: "05-20")
        #expect(bday != nil)
        #expect(bday?.formatted == "05-20")
        #expect(BirthdayDate(mmdd: "02-30") == nil)

        let may20 = ISO8601DateFormatter().date(from: "2026-05-20T10:00:00+08:00")!
        #expect(bday?.matches(may20) == true)
        let bdayActs = Activity.seasonal(on: may20, birthday: bday)
        #expect(bdayActs.contains(.eatLongevityNoodles))
        #expect(bdayActs.contains(.openGift))

        #expect(WeatherWatch.classify(weatherCode: 73, temperatureC: -2, windKmh: 10) == .snow)
        #expect(WeatherWatch.classify(weatherCode: 61, temperatureC: 18, windKmh: 12) == .rain)
        #expect(WeatherWatch.classify(weatherCode: 0, temperatureC: 34, windKmh: 5) == .hot)
        #expect(WeatherWatch.classify(weatherCode: 0, temperatureC: 20, windKmh: 30) == .windy)
        #expect(WeatherWatch.classify(weatherCode: 0, temperatureC: 22, windKmh: 8) == .clear)

        let hotActs = Activity.seasonal(on: may20, weather: .hot)
        #expect(hotActs.contains(.eatWatermelon))
    }

    @Test func hotKeysDisabledByDefaultAndDisplayFormat() {
        let config = HotKeyConfig()
        #expect(config.toggleChat == nil)
        #expect(config.screenshotAsk == nil)

        let spec = HotKeySpec(keyCode: 49, carbonModifiers: UInt32(optionKey))
        #expect(spec.displayTitle == "⌥Space")
        let spec2 = HotKeySpec(keyCode: 1, carbonModifiers: UInt32(cmdKey | shiftKey))
        #expect(spec2.displayTitle == "⇧⌘S")
    }

    @Test func companionMultiSelectAndHookParsing() {
        var config = CompanionConfig()
        #expect(!config.enabled)
        #expect(!config.matches(bundleID: "com.apple.dt.Xcode"))

        config.enabled = true
        let addedXcode = config.addApp(CompanionApp(bundleID: "com.apple.dt.Xcode", name: "Xcode"), excludingBundleID: "lab.deskpet.whale")
        let addedZed = config.addApp(CompanionApp(bundleID: "dev.zed.Zed", name: "Zed"), excludingBundleID: "lab.deskpet.whale")
        // Strict case-insensitive deduplication
        let dupZed = config.addApp(CompanionApp(bundleID: "DEV.ZED.ZED", name: "Zed"), excludingBundleID: "lab.deskpet.whale")
        // Reject self bundle ID
        let addedSelf = config.addApp(CompanionApp(bundleID: "lab.deskpet.whale", name: "蓝色大肥鱼"), excludingBundleID: "lab.deskpet.whale")
        #expect(addedXcode)
        #expect(addedZed)
        #expect(!dupZed)
        #expect(!addedSelf)
        #expect(config.deduplicatedApps(excludingBundleID: "lab.deskpet.whale").count == 2)

        #expect(config.matches(bundleID: "com.apple.dt.Xcode"))
        #expect(config.matches(bundleID: "dev.zed.Zed"))
        #expect(!config.matches(bundleID: "com.apple.Safari"))

        config.setSelected(false, for: "dev.zed.Zed")
        #expect(!config.matches(bundleID: "dev.zed.Zed"))
        config.removeApp(bundleID: "com.apple.dt.Xcode")
        #expect(config.deduplicatedApps(excludingBundleID: "lab.deskpet.whale").count == 1)

        let ok = CompanionHookEvent.parse(url: URL(string: "deskpet://notify?event=success&text=%E6%9E%84%E5%BB%BA%E9%80%9A%E8%BF%87")!)
        #expect(ok?.activity == .celebrate)
        #expect(ok?.message == "构建通过")

        let fail = CompanionHookEvent.parse(url: URL(string: "deskpet://notify?event=fail&text=TestsFailed")!)
        #expect(fail?.activity == .sighSweat)
        #expect(fail?.message == "TestsFailed")

        let attention = CompanionHookEvent.parse(userInfo: ["event": "attention", "text": "需要确认"])
        #expect(attention?.activity == .deskTap)
        #expect(attention?.message == "需要确认")
    }

    @Test func powerMonitorTransitions() {
        var alerted = false
        let full = PowerSnapshot(onAC: false, percent: 50, isCharging: false)
        let low = PowerSnapshot(onAC: false, percent: 18, isCharging: false)
        let stillLow = PowerSnapshot(onAC: false, percent: 15, isCharging: false)
        let plugged = PowerSnapshot(onAC: true, percent: 15, isCharging: true)

        #expect(PowerMonitor.evaluate(previous: nil, current: full, lowAlerted: &alerted) == nil)
        #expect(PowerMonitor.evaluate(previous: full, current: low, lowAlerted: &alerted) == .lowBattery(18))
        // Should not spam repeatedly while staying low
        #expect(PowerMonitor.evaluate(previous: low, current: stillLow, lowAlerted: &alerted) == nil)
        // Plugging in resets alert and emits pluggedIn
        #expect(PowerMonitor.evaluate(previous: stillLow, current: plugged, lowAlerted: &alerted) == .pluggedIn)
        #expect(!alerted)
    }

    @Test @MainActor func focusTimerLifecycle() {
        let timer = FocusTimer()
        var completedMinutes: Int?
        timer.onComplete = { completedMinutes = $0 }
        let start = Date()
        timer.start(minutes: 25, now: start)
        #expect(timer.isActive)
        #expect(timer.formattedRemaining(at: start) == "25:00")
        timer.check(now: start.addingTimeInterval(25 * 60 + 1))
        #expect(!timer.isActive)
        #expect(completedMinutes == 25)
    }

    @Test func windowPerchCandidateSelection() {
        let selfPID: pid_t = 100
        let rows: [[String: Any]] = [
            [
                kCGWindowOwnerPID as String: selfPID,
                kCGWindowLayer as String: 0,
                kCGWindowNumber as String: CGWindowID(1),
                kCGWindowOwnerName as String: "DeskPet",
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 300, height: 300).dictionaryRepresentation
            ],
            [
                kCGWindowOwnerPID as String: pid_t(200),
                kCGWindowLayer as String: 0,
                kCGWindowNumber as String: CGWindowID(2),
                kCGWindowOwnerName as String: "Xcode",
                kCGWindowBounds as String: CGRect(x: 100, y: 80, width: 800, height: 600).dictionaryRepresentation
            ]
        ]
        let snapshot = WindowInfo.list(from: rows)
        let found = WindowPerch.findWindow(id: nil, in: snapshot, excludingPID: selfPID, desktopTop: 900)
        #expect(found?.id == 2)
        #expect(found?.ownerName == "Xcode")
        #expect(found?.ownerPID == 200)
        #expect(found?.frame == CGRect(x: 100, y: 220, width: 800, height: 600))

        let byPID = WindowPerch.findWindow(ownerPID: 200, in: snapshot, excludingPID: selfPID, desktopTop: 900)
        #expect(byPID?.id == 2)
        #expect(WindowPerch.findWindow(ownerPID: 999, in: snapshot, excludingPID: selfPID, desktopTop: 900) == nil)

        // Placement: floating window with room on top -> topEdge; maximized window -> bottomRightCorner
        let screen = CGRect(x: 0, y: 70, width: 1512, height: 874)
        let petSize = CGSize(width: 276, height: 161)
        let floating = CGRect(x: 120, y: 120, width: 900, height: 600) // maxY = 720, headroom = 224
        #expect(WindowPerch.placement(for: floating, on: screen, petSize: petSize) == .topEdge)

        let maximized = screen // maxY = 944, headroom = 0
        if case .bottomRightCorner(let pt) = WindowPerch.placement(for: maximized, on: screen, petSize: petSize) {
            #expect(pt.x == screen.maxX - petSize.width - 12)
            #expect(pt.y == screen.minY + 12)
        } else {
            Issue.record("Expected bottomRightCorner placement for maximized window")
        }

        let nearMenuBar = CGRect(x: 100, y: 200, width: 900, height: 720) // maxY = 920, headroom = 24 < needed
        if case .bottomRightCorner = WindowPerch.placement(for: nearMenuBar, on: screen, petSize: petSize) {
            // ok
        } else {
            Issue.record("Expected bottomRightCorner placement when top headroom is insufficient")
        }
    }

    @Test func agendaCreationValidation() throws {
        let event = try AgendaCreation(args: [
            "title": .string("周会"),
            "start": .string("2026-12-03 15:00"),
            "duration_minutes": 45
        ], reminder: false)
        #expect(!event.isReminder)
        #expect(event.title == "周会")
        #expect(event.confirmationDescription.contains("周会"))

        let rem = try AgendaCreation(args: [
            "title": .string("买牛奶"),
            "due": .string("2026-12-03")
        ], reminder: true)
        #expect(rem.isReminder)
        #expect(rem.allDay)

        #expect(throws: ExtensionError.self) {
            _ = try AgendaCreation(args: ["title": .string(""), "start": .string("2026-12-03 15:00")], reminder: false)
        }
    }

    @Test @MainActor func chatStoreSearchExportAndClear() throws {
        let store = try ChatStore(path: ":memory:")
        _ = try store.append(Turn(role: "user", content: "今天吃什么火锅"), delivered: true)
        _ = try store.append(Turn(role: "assistant", content: "推荐番茄牛腩锅！"), delivered: true)
        _ = try store.append(Turn(role: "user", content: "帮我查一下天气"), delivered: true)

        let hits = try store.searchMessages(query: "火锅")
        #expect(hits.count == 1)
        #expect(hits[0].turn.content.contains("火锅"))

        let md = try store.exportMarkdown()
        #expect(md.contains("# 蓝色大肥鱼聊天记录"))
        #expect(md.contains("番茄牛腩锅"))

        try store.clearMessages()
        #expect(try store.allMessages().isEmpty)
    }

    @Test @MainActor func performanceModeCodeBlocksAndExtendedHotKeys() throws {
        let store = try ChatStore(path: ":memory:")
        let lib = try ExtensionLibrary(store: store)
        #expect(lib.performanceMode == .smooth60)
        try lib.setPerformanceMode(.smartPower)
        let reloaded = try ExtensionLibrary(store: store)
        #expect(reloaded.performanceMode == .smartPower)

        // Legacy 2-key JSON decodes cleanly with nil boss-key & quick-feed slots.
        let legacyJSON = #"{"toggleChat":null,"screenshotAsk":null}"#
        let decoded = try JSONDecoder().decode(HotKeyConfig.self, from: Data(legacyJSON.utf8))
        #expect(decoded.toggleVisibility == nil && decoded.toggleFeeding == nil)

        let md = """
        这是示例代码：
        ```swift
        let whale = "蓝色大肥鱼"
        print(whale)
        ```
        还有命令行：
        ```bash
        echo ok
        ```
        """
        let blocks = MarkdownRenderer.extractCodeBlocks(from: md)
        #expect(blocks.count == 2)
        #expect(blocks[0].language == "swift" && blocks[0].code.contains("蓝色大肥鱼"))
        #expect(blocks[1].language == "bash" && blocks[1].code == "echo ok")
    }

    @Test @MainActor func focusStatsAndMiniGameBondCap() throws {
        let store = try ChatStore(path: ":memory:")
        let lib = try ExtensionLibrary(store: store)
        lib.recordFocusCompleted(minutes: 25)
        lib.recordFocusCompleted(minutes: 45)
        #expect(lib.focusStats.totalMinutes == 70 && lib.focusStats.totalSessions == 2)
        #expect(lib.focusStats.todayMinutesValue() == 70)

        let timer = FocusTimer()
        let t0 = Date(timeIntervalSince1970: 1_760_000_000)
        var breakDone = 0
        timer.onBreakComplete = { breakDone = $0 }
        timer.startBreak(minutes: 5, now: t0)
        #expect(timer.isBreak && timer.formattedRemaining(at: t0) == "05:00")
        timer.check(now: t0.addingTimeInterval(301))
        #expect(breakDone == 5 && !timer.isActive)

        // Daily mini-game bond reward is capped at 3 points/day.
        var grantedCount = 0
        for _ in 0..<5 {
            let outcome = lib.updateMiniGameStats { $0.recordBoard(.gomoku, playerWon: true, draw: false, now: t0) }
            if outcome.grantedBond { grantedCount += 1 }
        }
        #expect(grantedCount == MiniGameStats.maxDailyBondRewards)
        #expect(lib.miniGameStats.gomokuWins == 5)
        #expect(lib.miniGameStats.hudBadge(for: .gomoku) == "战绩 5胜 0负 0平")
        #expect(lib.affection.points == MiniGameStats.maxDailyBondRewards)
    }
}
