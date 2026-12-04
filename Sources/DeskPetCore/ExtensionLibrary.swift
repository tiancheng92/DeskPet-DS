import AppKit
import SwiftUI

/// Chat & reminder switches shown in the 「聊天与提醒」 settings pane.
/// The app delegate owns their state and persistence; the pane only mirrors it.
enum ChatReminderToggle: String, CaseIterable, Sendable {
    /// 「陪看 Chrome 画中画」 — `DeskPet.toggleWatch()` / `watch.enabled`.
    case chromeWatch
    /// 「读取 B 站字幕并自动总结」 — `DeskPet.toggleSubtitles()` / `watch.subtitles`.
    case biliSubtitles
    /// 「日历和待办气泡提醒」 — `DeskPet.toggleAgenda()` / `agendaItem.state == .on`.
    case agendaBubbles
    /// 「暂停主动搭话」 — `DeskPet.togglePause()` / `paused`.
    case greetingsPaused

    var title: String {
        switch self {
        case .chromeWatch: return "陪看 Chrome 画中画"
        case .biliSubtitles: return "读取 B 站字幕并自动总结"
        case .agendaBubbles: return "日历和待办气泡提醒"
        case .greetingsPaused: return "暂停主动搭话"
        }
    }

    var subtitle: String {
        switch self {
        case .chromeWatch: return "Chrome 画中画播放视频时陪你一起看（需要屏幕录制权限）"
        case .biliSubtitles: return "陪看 B 站时读取字幕，看完自动总结要点（会同时开启陪看）"
        case .agendaBubbles: return "日程开始前和待办到期时冒出气泡提醒"
        case .greetingsPaused: return "暂时不主动搭话、不冒问候气泡，专心工作时很好用"
        }
    }

    var symbol: String {
        switch self {
        case .chromeWatch: return "pip"
        case .biliSubtitles: return "captions.bubble"
        case .agendaBubbles: return "calendar"
        case .greetingsPaused: return "bell.slash"
        }
    }
}

@MainActor
final class ExtensionLibrary: ObservableObject {
    @Published private(set) var config: ExtensionConfig
    @Published private(set) var sizePercent: Int
    @Published private(set) var memories: [String]
    @Published private(set) var affection: AffectionState
    @Published private(set) var hotKeys: HotKeyConfig
    @Published private(set) var companion: CompanionConfig
    @Published private(set) var birthday: BirthdayDate?
    @Published private(set) var weatherEnabled: Bool
    @Published private(set) var anyWindowPerch: Bool
    @Published private(set) var performanceMode: PerformanceMode
    @Published private(set) var autonomyLevel: AutonomyLevel
    @Published private(set) var rememberPosition: Bool
    @Published private(set) var desktopSummonEnabled: Bool
    @Published private(set) var focusStats: FocusStats
    @Published private(set) var miniGameStats: MiniGameStats
    @Published var weatherSummary: String = ""

    // Inline DeskPet form states (replaces modal gray NSAlerts; zero SwiftUI @State).
    @Published var isEditingBirthday = false
    @Published var birthdayInput = ""
    @Published var isAddingMemory = false
    @Published var memoryInput = ""
    @Published var confirmClearMemories = false
    @Published var isEditingServer = false
    @Published var editingServerID: UUID?
    @Published var serverNameInput = ""
    @Published var serverURLInput = ""
    @Published var serverTokenInput = ""
    @Published var serverClearToken = false

    var sizeChanged: ((Int) -> Void)?
    var performanceModeChanged: ((PerformanceMode) -> Void)?
    var autonomyLevelChanged: ((AutonomyLevel) -> Void)?
    var hotKeysChanged: ((HotKeyConfig) -> Void)?
    var weatherChanged: ((Bool) -> Void)?
    var anyWindowPerchChanged: ((Bool) -> Void)?
    var affectionChanged: ((AffectionState) -> Void)?
    var companionChanged: ((CompanionConfig) -> Void)?
    var changed: (() -> Void)?
    var biliHasAPIKey: (() -> Bool)?
    var biliRunToggle: (() -> Void)?
    var biliOpenWall: (() -> Void)?

    // MARK: Chat & reminders (state and persistence owned by the app delegate)
    //
    // The app mirrors its current state in with `setChatReminder(_:_:)` / `setChatFontScale(_:)`,
    // which never call the hooks back. When the user flips a switch in settings, the pane updates the
    // value optimistically and calls the hook; the app applies it and mirrors the real state back
    // (e.g. Chrome watching stays off when screen-recording permission is denied).
    // `DeskPet.getLibrary()` wires the reminder, DeepSeek-key and store-error hooks; the chat font
    // scale hook stays nil (and the slider disabled) until the chat window supports scaling.

    /// 「陪看 Chrome 画中画」.
    @Published private(set) var chromeWatch = false
    /// 「读取 B 站字幕并自动总结」.
    @Published private(set) var biliSubtitles = false
    /// 「日历和待办气泡提醒」.
    @Published private(set) var agendaBubbles = true
    /// 「暂停主动搭话」.
    @Published private(set) var greetingsPaused = false
    /// Chat transcript / composer font scale, always within `chatFontScaleRange`.
    @Published private(set) var chatFontScale: Double = 1
    nonisolated static let chatFontScaleRange: ClosedRange<Double> = 0.85...1.4

    /// The user flipped a chat/reminder switch in settings; the Bool is the requested new value.
    var onChatReminderToggle: ((ChatReminderToggle, Bool) -> Void)?
    /// The 「设置 DeepSeek 密钥…」 button was pressed (the app shows its key dialog, `DeskPet.setKey()`).
    var onSetDeepSeekKey: (() -> Void)?
    /// The user changed the chat font scale (already clamped to `chatFontScaleRange`).
    var onChatFontScaleChange: ((Double) -> Void)?
    /// A settings write failed; lets the app surface it as well (e.g. `DeskPet.reportStoreError`).
    var onStoreError: ((Error) -> Void)?
    private var lastStoreErrorMessage: String?

    @Published var tab = 0
    @Published var selected: UUID?
    @Published var selectedMemory: String?
    @Published var feedback = ""
    @Published var testing: UUID?
    @Published var check: Task<Void, Never>?
    @Published var launchAtLogin = LaunchAtLogin.isEnabled
    @Published var recordingHotKey: String?
    private var hotKeyMonitor: Any?

    func beginRecordingHotKey(id: String, onCapture: @escaping @MainActor (HotKeySpec) -> Void) {
        stopRecordingHotKey()
        recordingHotKey = id
        hotKeyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            if event.keyCode == 53 && event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty {
                Task { @MainActor [weak self] in self?.stopRecordingHotKey() }
                return nil
            }
            if let captured = HotKeySpec.from(event: event) {
                Task { @MainActor [weak self] in
                    self?.stopRecordingHotKey()
                    onCapture(captured)
                }
                return nil
            }
            NSSound.beep()
            return nil
        }
    }

    func stopRecordingHotKey() {
        recordingHotKey = nil
        if let hotKeyMonitor {
            NSEvent.removeMonitor(hotKeyMonitor)
            self.hotKeyMonitor = nil
        }
    }

    let attendance: AttendanceReminder
    let biliScroll: BiliScrollManager
    let biliDraft = BiliSettingsDraft()
    let store: ChatStore

    init(store: ChatStore) throws {
        self.store = store
        attendance = try AttendanceReminder(store: store)
        biliScroll = BiliScrollManager(store: store)
        let saved = try store.setting("pet.sizePercent").flatMap { Int(String(decoding: $0, as: UTF8.self)) } ?? 100
        sizePercent = min(200, max(50, saved))
        var loadedConfig = try store.value(ExtensionConfig.self, for: "extensions.v1") ?? ExtensionConfig()
        try Self.registerDefaultSkillFolder(store: store, config: &loadedConfig)
        config = loadedConfig
        memories = try store.memories()
        affection = try store.value(AffectionState.self, for: "pet.affection.v1") ?? AffectionState()
        hotKeys = try store.value(HotKeyConfig.self, for: "pet.hotkeys.v1") ?? HotKeyConfig()
        let rawCompanion = try store.value(CompanionConfig.self, for: "pet.companion.v1") ?? CompanionConfig()
        var loadedCompanion = rawCompanion
        loadedCompanion.prune()
        var pruneError: Error?
        if loadedCompanion != rawCompanion {
            // Pruning is idempotent, so a failed write only means it runs again next launch.
            do { try store.setValue(loadedCompanion, for: "pet.companion.v1") }
            catch { pruneError = error }
        }
        companion = loadedCompanion
        birthday = try store.setting("pet.birthday.v1").flatMap { try? JSONDecoder().decode(BirthdayDate.self, from: $0) }
        weatherEnabled = try store.setting("pet.weather.enabled") == Data([1])
        anyWindowPerch = try store.setting("pet.anyWindowPerch") == Data([1])
        let savedPerf = try store.setting("pet.performanceMode").flatMap { String(decoding: $0, as: UTF8.self) }
        performanceMode = savedPerf.flatMap(PerformanceMode.init(rawValue:)) ?? .smooth60
        let savedAutonomy = try store.setting("pet.autonomyLevel").flatMap { String(decoding: $0, as: UTF8.self) }
        autonomyLevel = savedAutonomy.flatMap(AutonomyLevel.init(rawValue:)) ?? .standard
        rememberPosition = try store.setting("pet.rememberPosition") != Data([0])
        desktopSummonEnabled = try store.setting("pet.desktopSummon.enabled") != Data([0])
        focusStats = try store.setting("pet.focus.stats.v1").flatMap { try? JSONDecoder().decode(FocusStats.self, from: $0) } ?? FocusStats()
        miniGameStats = try store.setting("pet.minigames.stats.v1").flatMap { try? JSONDecoder().decode(MiniGameStats.self, from: $0) } ?? MiniGameStats()
        if let pruneError { reportStoreError(pruneError) }
    }

    /// Shows a failed background write in the settings status line and forwards it to `onStoreError`.
    /// Repeats of the same message are swallowed until a later write succeeds, so a broken
    /// database does not spam the user on every focus session or game result.
    func reportStoreError(_ error: Error) {
        let message = error.localizedDescription
        guard message != lastStoreErrorMessage else { return }
        lastStoreErrorMessage = message
        feedback = "保存失败：" + message
        onStoreError?(error)
    }

    private func write(_ data: Data, for key: String) -> Bool {
        do {
            try store.set(data, for: key)
            lastStoreErrorMessage = nil
            return true
        } catch {
            reportStoreError(error)
            return false
        }
    }

    /// Records a finished focus session. If the write fails the in-memory stats stay unchanged,
    /// so the UI never shows progress that would vanish on relaunch, and the error is reported.
    func recordFocusCompleted(minutes: Int, now: Date = Date()) {
        var next = focusStats
        next.record(minutes: minutes, now: now)
        guard let data = try? JSONEncoder().encode(next), write(data, for: "pet.focus.stats.v1") else { return }
        focusStats = next
    }

    /// Applies a mini-game result. Stats and the optional +1 affection only change in memory once
    /// they were written; a failed write is reported and counts as "no bond granted".
    func updateMiniGameStats(_ mutate: (inout MiniGameStats) -> Bool) -> (leveledUp: Bool, tier: BondTier, grantedBond: Bool) {
        var next = miniGameStats
        let grantBond = mutate(&next)
        guard let stats = try? JSONEncoder().encode(next), write(stats, for: "pet.minigames.stats.v1") else {
            return (false, affection.tier, false)
        }
        miniGameStats = next
        if grantBond {
            var aff = affection
            let prevLevel = aff.tier.level
            aff.points += 1
            guard let data = try? JSONEncoder().encode(aff), write(data, for: "pet.affection.v1") else {
                return (false, affection.tier, false)
            }
            affection = aff
            affectionChanged?(aff)
            return (aff.tier.level > prevLevel, aff.tier, true)
        }
        return (false, affection.tier, false)
    }

    // MARK: Chat & reminders

    func chatReminder(_ toggle: ChatReminderToggle) -> Bool {
        switch toggle {
        case .chromeWatch: return chromeWatch
        case .biliSubtitles: return biliSubtitles
        case .agendaBubbles: return agendaBubbles
        case .greetingsPaused: return greetingsPaused
        }
    }

    /// Mirrors the app's current state into settings. Never calls `onChatReminderToggle`.
    func setChatReminder(_ toggle: ChatReminderToggle, _ value: Bool) {
        guard chatReminder(toggle) != value else { return }
        switch toggle {
        case .chromeWatch: chromeWatch = value
        case .biliSubtitles: biliSubtitles = value
        case .agendaBubbles: agendaBubbles = value
        case .greetingsPaused: greetingsPaused = value
        }
    }

    /// The user flipped a switch in settings: update optimistically and ask the app to apply it.
    /// Returns `false` (leaving the value alone) while the app has not wired the hook.
    @discardableResult
    func requestChatReminder(_ toggle: ChatReminderToggle, _ value: Bool) -> Bool {
        guard let onChatReminderToggle else { return false }
        setChatReminder(toggle, value)
        onChatReminderToggle(toggle, value)
        return true
    }

    /// Mirrors the app's chat font scale into settings (clamped). Never calls `onChatFontScaleChange`.
    func setChatFontScale(_ scale: Double) {
        let clamped = Self.clampedChatFontScale(scale)
        if clamped != chatFontScale { chatFontScale = clamped }
    }

    /// The user changed the chat font size in settings. Returns `false` while the hook is not wired.
    @discardableResult
    func requestChatFontScale(_ scale: Double) -> Bool {
        guard let onChatFontScaleChange else { return false }
        let clamped = Self.clampedChatFontScale(scale)
        guard clamped != chatFontScale else { return true }
        chatFontScale = clamped
        onChatFontScaleChange(clamped)
        return true
    }

    /// Clamps to `chatFontScaleRange` and rounds to whole percents.
    nonisolated static func clampedChatFontScale(_ scale: Double) -> Double {
        guard scale.isFinite else { return 1 }
        let clamped = min(chatFontScaleRange.upperBound, max(chatFontScaleRange.lowerBound, scale))
        return (clamped * 100).rounded() / 100
    }

    func setPerformanceMode(_ mode: PerformanceMode) throws {
        guard mode != performanceMode else { return }
        try store.set(Data(mode.rawValue.utf8), for: "pet.performanceMode")
        performanceMode = mode
        performanceModeChanged?(mode)
    }

    func setAutonomyLevel(_ level: AutonomyLevel) throws {
        guard level != autonomyLevel else { return }
        try store.set(Data(level.rawValue.utf8), for: "pet.autonomyLevel")
        autonomyLevel = level
        autonomyLevelChanged?(level)
    }

    func setRememberPosition(_ enabled: Bool) throws {
        try store.set(Data([enabled ? 1 : 0]), for: "pet.rememberPosition")
        rememberPosition = enabled
    }

    func setDesktopSummonEnabled(_ enabled: Bool) throws {
        try store.set(Data([enabled ? 1 : 0]), for: "pet.desktopSummon.enabled")
        desktopSummonEnabled = enabled
    }

    func setSize(_ percent: Int) throws {
        let value = min(200, max(50, percent))
        guard value != sizePercent else { return }
        try store.set(Data(String(value).utf8), for: "pet.sizePercent")
        sizePercent = value
        sizeChanged?(value)
    }

    /// `~/.agents/skills` is the default skills folder: created and listed once, so a user who removes it keeps it removed.
    private static func registerDefaultSkillFolder(store: ChatStore, config: inout ExtensionConfig) throws {
        let flag = "extensions.defaultSkillFolder.v1"
        guard try store.setting(flag) == nil else { return }
        let root = SkillInstaller.defaultRoot
        try? FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.standardizedFileURL.resolvingSymlinksInPath().path
        if !config.folders.contains(where: { $0.path == path }) {
            config.folders.append(SkillDirectory(path: path))
            try store.setValue(config, for: "extensions.v1")
        }
        try store.set(Data([1]), for: flag)
    }

    func update(_ modify: (inout ExtensionConfig) -> Void) throws {
        var next = config
        modify(&next)
        try store.setValue(next, for: "extensions.v1")
        config = next
        changed?()
    }

    func feed(_ snack: SnackItem, now: Date = Date()) throws -> (leveledUp: Bool, tier: BondTier) {
        var next = affection
        let result = next.feed(snack, now: now)
        try store.setValue(next, for: "pet.affection.v1")
        affection = next
        affectionChanged?(next)
        return result
    }

    func markBirthdayGreeted(year: Int) throws {
        var next = affection
        next.lastBirthdayGreetedYear = year
        try store.setValue(next, for: "pet.affection.v1")
        affection = next
    }

    func setHotKeys(_ next: HotKeyConfig) throws {
        try store.setValue(next, for: "pet.hotkeys.v1")
        hotKeys = next
        hotKeysChanged?(next)
    }

    func updateCompanion(_ modify: (inout CompanionConfig) -> Void) throws {
        var next = companion
        modify(&next)
        next.prune()
        try store.setValue(next, for: "pet.companion.v1")
        companion = next
        companionChanged?(next)
    }

    func setBirthday(_ value: BirthdayDate?) throws {
        if let value {
            try store.setValue(value, for: "pet.birthday.v1")
        } else {
            try store.set(Data(), for: "pet.birthday.v1")
        }
        birthday = value
    }

    func setWeatherEnabled(_ enabled: Bool) throws {
        try store.set(Data([enabled ? 1 : 0]), for: "pet.weather.enabled")
        weatherEnabled = enabled
        weatherChanged?(enabled)
    }

    func setAnyWindowPerch(_ enabled: Bool) throws {
        try store.set(Data([enabled ? 1 : 0]), for: "pet.anyWindowPerch")
        anyWindowPerch = enabled
        anyWindowPerchChanged?(enabled)
    }

    func refreshMemories() {
        do {
            memories = try store.memories()
        } catch {
            feedback = error.localizedDescription
        }
    }

    func addMemory(_ fact: String) throws {
        try store.addMemory(fact)
        memories = try store.memories()
    }

    func removeMemory(_ fact: String) throws {
        try store.removeMemory(fact)
        memories = try store.memories()
        if selectedMemory == fact { selectedMemory = nil }
    }

    func clearMemories() throws {
        try store.clearMemories()
        memories = []
        selectedMemory = nil
    }
}
