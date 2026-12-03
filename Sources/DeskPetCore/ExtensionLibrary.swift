import AppKit
import SwiftUI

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
        config = try store.setting("extensions.v1").map { try JSONDecoder().decode(ExtensionConfig.self, from: $0) } ?? ExtensionConfig()
        memories = try store.memories()
        affection = try store.setting("pet.affection.v1").map { try JSONDecoder().decode(AffectionState.self, from: $0) } ?? AffectionState()
        hotKeys = try store.setting("pet.hotkeys.v1").map { try JSONDecoder().decode(HotKeyConfig.self, from: $0) } ?? HotKeyConfig()
        let rawCompanion = try store.setting("pet.companion.v1").map { try JSONDecoder().decode(CompanionConfig.self, from: $0) } ?? CompanionConfig()
        var loadedCompanion = rawCompanion
        loadedCompanion.prune()
        if loadedCompanion != rawCompanion {
            try? store.set(JSONEncoder().encode(loadedCompanion), for: "pet.companion.v1")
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
    }

    func recordFocusCompleted(minutes: Int, now: Date = Date()) {
        var next = focusStats
        next.record(minutes: minutes, now: now)
        try? store.set(JSONEncoder().encode(next), for: "pet.focus.stats.v1")
        focusStats = next
    }

    func updateMiniGameStats(_ mutate: (inout MiniGameStats) -> Bool) -> (leveledUp: Bool, tier: BondTier, grantedBond: Bool) {
        var next = miniGameStats
        let grantBond = mutate(&next)
        try? store.set(JSONEncoder().encode(next), for: "pet.minigames.stats.v1")
        miniGameStats = next
        if grantBond {
            var aff = affection
            let prevLevel = aff.tier.level
            aff.points += 1
            try? store.set(JSONEncoder().encode(aff), for: "pet.affection.v1")
            affection = aff
            affectionChanged?(aff)
            return (aff.tier.level > prevLevel, aff.tier, true)
        }
        return (false, affection.tier, false)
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

    func update(_ modify: (inout ExtensionConfig) -> Void) throws {
        var next = config
        modify(&next)
        try store.set(JSONEncoder().encode(next), for: "extensions.v1")
        config = next
        changed?()
    }

    func feed(_ snack: SnackItem, now: Date = Date()) throws -> (leveledUp: Bool, tier: BondTier) {
        var next = affection
        let result = next.feed(snack, now: now)
        try store.set(JSONEncoder().encode(next), for: "pet.affection.v1")
        affection = next
        affectionChanged?(next)
        return result
    }

    func markBirthdayGreeted(year: Int) throws {
        var next = affection
        next.lastBirthdayGreetedYear = year
        try store.set(JSONEncoder().encode(next), for: "pet.affection.v1")
        affection = next
    }

    func setHotKeys(_ next: HotKeyConfig) throws {
        try store.set(JSONEncoder().encode(next), for: "pet.hotkeys.v1")
        hotKeys = next
        hotKeysChanged?(next)
    }

    func updateCompanion(_ modify: (inout CompanionConfig) -> Void) throws {
        var next = companion
        modify(&next)
        next.prune()
        try store.set(JSONEncoder().encode(next), for: "pet.companion.v1")
        companion = next
        companionChanged?(next)
    }

    func setBirthday(_ value: BirthdayDate?) throws {
        if let value {
            try store.set(JSONEncoder().encode(value), for: "pet.birthday.v1")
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
