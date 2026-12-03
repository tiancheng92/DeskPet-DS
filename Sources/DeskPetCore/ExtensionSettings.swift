import AppKit
import SwiftUI
import UniformTypeIdentifiers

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

// MARK: - Unified DeskPet Settings Design Components

struct DeskPetSettingsCard<Content: View>: View {
    let title: String?
    let symbol: String?
    let badge: String?
    let content: Content

    init(title: String? = nil, symbol: String? = nil, badge: String? = nil, @ViewBuilder content: () -> Content) {
        self.title = title
        self.symbol = symbol
        self.badge = badge
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let title {
                HStack(spacing: 6) {
                    if let symbol {
                        Image(systemName: symbol)
                            .font(.system(size: 13, weight: .semibold))
                            .foregroundStyle(Color(nsColor: ChatPalette.ink))
                    }
                    Text(title)
                        .font(.system(size: 13.5, weight: .semibold))
                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                    Spacer()
                    if let badge, !badge.isEmpty {
                        Text(badge)
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(Color(nsColor: ChatPalette.ink))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 2)
                            .background(Color(nsColor: ChatPalette.sky).opacity(0.75), in: Capsule())
                    }
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: ChatPalette.rice), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 13, style: .continuous)
                .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.85), lineWidth: 1)
                .allowsHitTesting(false)
        }
    }
}

private struct DeskPetNavItem: Identifiable {
    let id: Int
    let title: String
    let subtitle: String
    let symbol: String
}

private struct HotKeyRecorderButton: View {
    @ObservedObject var library: ExtensionLibrary
    let id: String
    let label: String
    let spec: HotKeySpec?
    let onChange: (HotKeySpec?) -> Void

    private var recording: Bool { library.recordingHotKey == id }

    var body: some View {
        HStack(spacing: 8) {
            Text(label)
                .font(.subheadline)
            Spacer()
            Button(recording ? "请按下组合键（Esc 取消）…" : (spec?.displayTitle ?? "未设置")) {
                if recording {
                    library.stopRecordingHotKey()
                } else {
                    library.beginRecordingHotKey(id: id) { captured in
                        onChange(captured)
                    }
                }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(recording ? .orange : Color(nsColor: ChatPalette.ink))

            if spec != nil {
                Button("清除") {
                    library.stopRecordingHotKey()
                    onChange(nil)
                }
                .buttonStyle(.borderless)
                .font(.caption)
                .foregroundStyle(.secondary)
            }
        }
    }
}

struct ExtensionSettings: View {
    /// The 174pt sidebar plus the 196pt pickers inside a padded card need at least this much room.
    static let minimumWindowSize = NSSize(width: 680, height: 460)

    @ObservedObject var library: ExtensionLibrary

    private static let navItems: [DeskPetNavItem] = [
        DeskPetNavItem(id: 0, title: "常规与陪伴", subtitle: "外观尺寸、亲密度、日常联动与打卡提醒", symbol: "sparkles"),
        DeskPetNavItem(id: 1, title: "快捷键与伴侣", subtitle: "全局快捷键、应用趴窗陪伴与本地 Hook 通知", symbol: "command"),
        DeskPetNavItem(id: 5, title: "刷 B 站", subtitle: "原生扫码、选片偏好、多时间定时与视频墙", symbol: "play.tv"),
        DeskPetNavItem(id: 4, title: "长期记忆", subtitle: "大肥鱼会记住并主动参考的个性化事实", symbol: "brain.head.profile"),
        DeskPetNavItem(id: 2, title: "远程 MCP", subtitle: "连接 Streamable HTTP 工具服务", symbol: "network"),
        DeskPetNavItem(id: 3, title: "本地 Skills", subtitle: "加载含 SKILL.md 的本地技能目录", symbol: "folder.badge.gearshape")
    ]

    private var activeNav: DeskPetNavItem {
        Self.navItems.first(where: { $0.id == library.tab }) ?? Self.navItems[0]
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar

            Rectangle()
                .fill(Color(nsColor: ChatPalette.seam).opacity(0.7))
                .frame(width: 1)

            detailCanvas
        }
        .background(Color(nsColor: ChatPalette.paper))
        .onAppear {
            library.launchAtLogin = LaunchAtLogin.isEnabled
            library.refreshMemories()
            library.biliScroll.reloadFromStore()
        }
        .onDisappear {
            library.stopRecordingHotKey()
            library.check?.cancel()
            library.testing = nil
            library.biliScroll.cancelQRLogin()
        }
    }

    // MARK: - Left Sidebar

    private var sidebar: some View {
        let aff = library.affection
        let tier = aff.tier
        return VStack(alignment: .leading, spacing: 6) {
            // Whale bond mini header card
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    Text("Lv.\(tier.level)")
                        .font(.caption2.weight(.bold).monospacedDigit())
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 2)
                        .background(Color(nsColor: ChatPalette.ocean), in: Capsule())
                    Text(tier.title)
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                        .lineLimit(1)
                }
                HStack(spacing: 4) {
                    Image(systemName: "heart.fill")
                        .font(.system(size: 9))
                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                    Text("\(aff.points) 亲密度 · 陪伴 \(aff.companionDays) 天")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: ChatPalette.rice).opacity(0.9), in: RoundedRectangle(cornerRadius: 11, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.8), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .padding(.bottom, 6)

            ForEach(Self.navItems) { item in
                sidebarRow(item)
            }

            Spacer()

            Text("蓝色大肥鱼 · 原生 Swift")
                .font(.caption2)
                .foregroundStyle(.secondary.opacity(0.8))
                .frame(maxWidth: .infinity, alignment: .center)
                .padding(.bottom, 2)
        }
        .padding(12)
        .frame(width: 174)
        .background(Color(nsColor: ChatPalette.codePaper).opacity(0.55))
    }

    private func sidebarRow(_ item: DeskPetNavItem) -> some View {
        let selected = library.tab == item.id
        let badgeText = sidebarBadge(for: item.id)
        return Button {
            selectTab(item.id)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: item.symbol)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color(nsColor: ChatPalette.ink) : .secondary)
                    .frame(width: 18)
                Text(item.title)
                    .font(.system(size: 13, weight: selected ? .semibold : .regular))
                    .foregroundStyle(selected ? Color(nsColor: ChatPalette.ink) : .primary)
                    .lineLimit(1)
                Spacer(minLength: 2)
                if item.id == 5 && library.biliScroll.isRunning {
                    Circle()
                        .fill(Color.orange)
                        .frame(width: 7, height: 7)
                } else if let badgeText {
                    Text(badgeText)
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(selected ? Color(nsColor: ChatPalette.ink) : .secondary)
                        .padding(.horizontal, 5)
                        .padding(.vertical, 1)
                        .background(
                            (selected ? Color(nsColor: ChatPalette.rice).opacity(0.8) : Color.secondary.opacity(0.12)),
                            in: Capsule()
                        )
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7.5)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                selected ? Color(nsColor: ChatPalette.sky).opacity(0.85) : Color.clear,
                in: RoundedRectangle(cornerRadius: 9, style: .continuous)
            )
            .overlay {
                if selected {
                    RoundedRectangle(cornerRadius: 9, style: .continuous)
                        .strokeBorder(Color(nsColor: ChatPalette.ink).opacity(0.22), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
    }

    private func sidebarBadge(for tabID: Int) -> String? {
        switch tabID {
        case 2:
            let count = library.config.servers.filter(\.enabled).count
            return count > 0 ? "\(count)" : nil
        case 3:
            let count = library.config.folders.filter(\.enabled).count
            return count > 0 ? "\(count)" : nil
        case 4:
            return library.memories.isEmpty ? nil : "\(library.memories.count)"
        case 5:
            return library.biliScroll.isLoggedIn ? "已连" : nil
        default:
            return nil
        }
    }

    private func selectTab(_ newTab: Int) {
        library.tab = newTab
        library.stopRecordingHotKey()
        library.selected = nil
        library.selectedMemory = nil
        library.feedback = ""
        if newTab == 4 { library.refreshMemories() }
        if newTab == 5 {
            library.biliScroll.reloadFromStore()
            library.biliDraft.sync(from: library.biliScroll.config)
        }
    }

    // MARK: - Right Detail Canvas

    private var detailCanvas: some View {
        let nav = activeNav
        let activeFeedback = library.tab == 5 && !library.biliScroll.feedbackText.isEmpty
            ? library.biliScroll.feedbackText
            : library.feedback
        let statusMessage = activeFeedback.isEmpty ? defaultHint : activeFeedback

        return VStack(alignment: .leading, spacing: 12) {
            // Section Title Banner
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(nav.title)
                        .font(Font(NSFontManager.shared.convert(.speechBubbleText, toSize: 20)))
                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                    Text(nav.subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer()
            }

            // Tab Content
            Group {
                switch library.tab {
                case 0: generalPane
                case 1: shortcutAndCompanionPane
                case 4: memoryPane
                case 5:
                    BiliScrollSettingsPane(
                        manager: library.biliScroll,
                        draft: library.biliDraft,
                        hasAPIKey: { library.biliHasAPIKey?() ?? false },
                        onRunToggle: { library.biliRunToggle?() },
                        onOpenWall: { library.biliOpenWall?() }
                    )
                default: extensionsPane
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

            // Bottom Unified Status Pill
            HStack(spacing: 7) {
                Image(systemName: activeFeedback.isEmpty ? "info.circle" : "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(Color(nsColor: ChatPalette.ink))
                Text(statusMessage)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .lineLimit(2)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .background(Color(nsColor: ChatPalette.codePaper).opacity(0.75), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.6), lineWidth: 1)
                    .allowsHitTesting(false)
            }
        }
        .padding(16)
    }

    private var defaultHint: String {
        switch library.tab {
        case 0: return "亲密度通过「投喂大肥鱼」提升，不同等级会解锁专属舞蹈、奇观特效和更亲近的语气。"
        case 1: return "全局快捷键默认禁用；本地通知支持 deskpet://notify?event=success&text=完成。"
        case 2: return "添加 Streamable HTTP 服务后，可在聊天框右下角「扩展」中选择（远程携带令牌须使用 HTTPS）。"
        case 3: return "选择包含多个技能的目录，或直接选择含 SKILL.md 的技能目录。"
        case 5: return "纯原生 Swift 刷 B 站：支持聊天口述刷站、多时间点定时与跨源永久去重，对外私信/评论按需开启。"
        default: return "共 \(library.memories.count)/\(ChatStore.maxMemories) 条长期记忆；聊天中可用 /记住、/忘掉、/记忆 快速管理。"
        }
    }

    // MARK: - Pane 0: General & Companion

    private var generalPane: some View {
        let aff = library.affection
        let tier = aff.tier
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                // Card 1: Bond & Growth
                DeskPetSettingsCard(
                    title: "亲密度与成长 · Lv.\(tier.level) \(tier.title)",
                    symbol: "heart.circle.fill",
                    badge: "♥ \(aff.points)" + (tier.nextPoints.map { " / \($0)" } ?? " · 已满级")
                ) {
                    VStack(alignment: .leading, spacing: 7) {
                        if let next = tier.nextPoints {
                            ProgressView(value: Double(aff.points - tier.minPoints), total: Double(max(1, next - tier.minPoints)))
                                .tint(Color(nsColor: ChatPalette.ocean))
                        } else {
                            ProgressView(value: 1, total: 1)
                                .tint(Color(nsColor: ChatPalette.ocean))
                        }
                        HStack {
                            Text("已陪伴 \(aff.companionDays) 天 · 累计投喂 \(aff.totalFed) 次 · 今日投喂 \(aff.todayFed) 次")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer()
                        }
                        if library.focusStats.totalMinutes > 0 || library.miniGameStats.totalWinsAndClears > 0 {
                            Text("今日专注 \(library.focusStats.todayMinutesValue()) 分钟（累计 \(library.focusStats.totalMinutes) 分钟） · 小游戏胜场/通关 \(library.miniGameStats.totalWinsAndClears) 次")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Text("解锁权益：\(tier.perkSummary)")
                            .font(.caption)
                            .foregroundStyle(Color(nsColor: ChatPalette.ink).opacity(0.9))
                    }
                }

                // Card 2: Appearance & Desktop Behavior
                DeskPetSettingsCard(title: "外观与桌面行为", symbol: "macwindow", badge: "\(library.sizePercent)%") {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            Text("桌宠大小")
                                .font(.subheadline)
                            Slider(value: Binding(get: { Double(library.sizePercent) }, set: { value in
                                do { try library.setSize(Int(value)) } catch { library.feedback = error.localizedDescription }
                            }), in: 50...200, step: 5)
                            Text("\(library.sizePercent)%")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 44, alignment: .trailing)
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("渲染帧率与省电")
                                    .font(.subheadline)
                                Spacer()
                                Picker("", selection: Binding(get: { library.performanceMode }, set: { mode in
                                    do {
                                        try library.setPerformanceMode(mode)
                                        library.feedback = "已切换为「\(mode.title)」。"
                                    } catch { library.feedback = error.localizedDescription }
                                })) {
                                    ForEach(PerformanceMode.allCases, id: \.self) { mode in
                                        Text(mode.title).tag(mode)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(width: 196)
                            }
                            Text(library.performanceMode.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Divider()
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text("自主活跃度")
                                    .font(.subheadline)
                                Spacer()
                                Picker("", selection: Binding(get: { library.autonomyLevel }, set: { level in
                                    do {
                                        try library.setAutonomyLevel(level)
                                        library.feedback = "已切换为「\(level.title)」。"
                                    } catch { library.feedback = error.localizedDescription }
                                })) {
                                    ForEach(AutonomyLevel.allCases, id: \.self) { level in
                                        Text(level.title).tag(level)
                                    }
                                }
                                .labelsHidden()
                                .pickerStyle(.menu)
                                .frame(width: 196)
                            }
                            Text(library.autonomyLevel.subtitle)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        Divider()
                        Toggle("登录 Mac 时自动启动蓝色大肥鱼", isOn: Binding(get: { library.launchAtLogin }, set: { enabled in
                            do {
                                try LaunchAtLogin.setEnabled(enabled)
                                library.launchAtLogin = enabled
                                library.feedback = enabled ? "已开启开机自启动。" : "已关闭开机自启动。"
                            } catch {
                                library.feedback = error.localizedDescription
                                library.launchAtLogin = LaunchAtLogin.isEnabled
                            }
                        })).toggleStyle(.switch)
                        Toggle("重启时记住上次停靠位置", isOn: Binding(get: { library.rememberPosition }, set: { enabled in
                            do {
                                try library.setRememberPosition(enabled)
                                library.feedback = enabled ? "已开启位置记忆。" : "已关闭位置记忆（重启回到主屏右下角）。"
                            } catch { library.feedback = error.localizedDescription }
                        })).toggleStyle(.switch)
                        Toggle("桌面空白处连点 5 下召唤大肥鱼（待机时生效）", isOn: Binding(get: { library.desktopSummonEnabled }, set: { enabled in
                            do {
                                try library.setDesktopSummonEnabled(enabled)
                                library.feedback = enabled ? "已开启桌面 5 连击召唤。" : "已关闭桌面 5 连击召唤。"
                            } catch { library.feedback = error.localizedDescription }
                        })).toggleStyle(.switch)
                        Toggle("允许甩向任意窗口顶部停靠趴窗", isOn: Binding(get: { library.anyWindowPerch }, set: { enabled in
                            do { try library.setAnyWindowPerch(enabled) } catch { library.feedback = error.localizedDescription }
                        })).toggleStyle(.switch)
                        Toggle(library.weatherSummary.isEmpty ? "天气感知联动动作" : "天气感知联动动作（\(library.weatherSummary)）",
                               isOn: Binding(get: { library.weatherEnabled }, set: { enabled in
                            do { try library.setWeatherEnabled(enabled) } catch { library.feedback = error.localizedDescription }
                        })).toggleStyle(.switch)
                    }
                }

                // Card 3: Attendance & Birthday
                DeskPetSettingsCard(title: "打卡提醒与生日彩蛋", symbol: "gift.fill") {
                    VStack(alignment: .leading, spacing: 10) {
                        AttendanceSettings(reminder: library.attendance)
                        Divider()
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text("生日彩蛋")
                                    .font(.subheadline)
                                Text("生日当天会端出长寿面和礼物为你庆生")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            Text(library.birthday?.formatted ?? "未设置")
                                .font(.subheadline.monospacedDigit())
                                .foregroundStyle(.secondary)
                            Button(library.birthday == nil ? "设置…" : "修改…") {
                                library.birthdayInput = library.birthday?.formatted ?? ""
                                library.isEditingBirthday = true
                            }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                            if library.birthday != nil {
                                Button("清除") {
                                    do {
                                        try library.setBirthday(nil)
                                        library.isEditingBirthday = false
                                        library.feedback = "已清除生日彩蛋。"
                                    } catch { library.feedback = error.localizedDescription }
                                }
                                .buttonStyle(.borderless)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            }
                        }
                        if library.isEditingBirthday {
                            HStack(spacing: 8) {
                                TextField("MM-DD，例如 05-20", text: $library.birthdayInput)
                                    .textFieldStyle(.roundedBorder)
                                    .frame(width: 170)
                                Button("保存") { saveInlineBirthday() }
                                    .buttonStyle(.borderedProminent)
                                    .tint(Color(nsColor: ChatPalette.ocean))
                                Button("取消") { library.isEditingBirthday = false }
                                    .buttonStyle(.borderless)
                            }
                            .controlSize(.small)
                            .padding(8)
                            .background(Color(nsColor: ChatPalette.codePaper).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                        }
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    // MARK: - Pane 1: Shortcuts & Companion

    private var shortcutAndCompanionPane: some View {
        let apps = library.companion.deduplicatedApps()
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                DeskPetSettingsCard(title: "全局快捷键", symbol: "keyboard", badge: "点击按键即可录制") {
                    VStack(alignment: .leading, spacing: 10) {
                        HotKeyRecorderButton(library: library, id: "toggleChat", label: "开关大肥鱼聊天框", spec: library.hotKeys.toggleChat) { spec in
                            var next = library.hotKeys
                            next.toggleChat = spec
                            do {
                                try library.setHotKeys(next)
                                library.feedback = spec == nil ? "已禁用「开关聊天框」快捷键。" : "已设置「开关聊天框」快捷键：\(spec!.displayTitle)"
                            } catch { library.feedback = error.localizedDescription }
                        }
                        Divider()
                        HotKeyRecorderButton(library: library, id: "screenshotAsk", label: "框选截屏并提问", spec: library.hotKeys.screenshotAsk) { spec in
                            var next = library.hotKeys
                            next.screenshotAsk = spec
                            do {
                                try library.setHotKeys(next)
                                library.feedback = spec == nil ? "已禁用「框选截屏并提问」快捷键。" : "已设置「框选截屏并提问」快捷键：\(spec!.displayTitle)"
                            } catch { library.feedback = error.localizedDescription }
                        }
                        Divider()
                        HotKeyRecorderButton(library: library, id: "toggleVisibility", label: "隐藏 / 显示大肥鱼（老板键）", spec: library.hotKeys.toggleVisibility) { spec in
                            var next = library.hotKeys
                            next.toggleVisibility = spec
                            do {
                                try library.setHotKeys(next)
                                library.feedback = spec == nil ? "已禁用「老板键」快捷键。" : "已设置「老板键」快捷键：\(spec!.displayTitle)"
                            } catch { library.feedback = error.localizedDescription }
                        }
                        Divider()
                        HotKeyRecorderButton(library: library, id: "toggleFeeding", label: "快捷打开投喂托盘", spec: library.hotKeys.toggleFeeding) { spec in
                            var next = library.hotKeys
                            next.toggleFeeding = spec
                            do {
                                try library.setHotKeys(next)
                                library.feedback = spec == nil ? "已禁用「快捷投喂」快捷键。" : "已设置「快捷投喂」快捷键：\(spec!.displayTitle)"
                            } catch { library.feedback = error.localizedDescription }
                        }
                    }
                }

                DeskPetSettingsCard(
                    title: "编程 / AI Agent 伴侣模式",
                    symbol: "laptopcomputer",
                    badge: library.companion.enabled ? "已开启" : "已关闭"
                ) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            Toggle("自动蹦哒到已勾选应用窗口顶部陪伴", isOn: Binding(get: { library.companion.enabled }, set: { enabled in
                                do { try library.updateCompanion { $0.enabled = enabled } }
                                catch { library.feedback = error.localizedDescription }
                            })).toggleStyle(.switch)
                            Spacer()
                            Button("添加 App…") { pickCompanionApp() }
                                .buttonStyle(.borderedProminent)
                                .controlSize(.small)
                                .tint(Color(nsColor: ChatPalette.ocean))
                        }
                        Text("窗口最大化或顶部空间不足时自动贴在右下角；取消勾选或关闭开关即刻离窗。")
                            .font(.caption)
                            .foregroundStyle(.secondary)

                        if apps.isEmpty {
                            HStack {
                                Image(systemName: "plus.app")
                                    .foregroundStyle(.secondary)
                                Text("尚未添加伴侣应用，点击右上角「添加 App…」选择你要陪伴的 .app。")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: ChatPalette.codePaper).opacity(0.6), in: RoundedRectangle(cornerRadius: 8))
                        } else {
                            VStack(alignment: .leading, spacing: 6) {
                                ForEach(apps) { app in
                                    HStack(spacing: 8) {
                                        Toggle(app.name, isOn: Binding(
                                            get: { library.companion.isSelected(app.bundleID) },
                                            set: { selected in
                                                do {
                                                    try library.updateCompanion { $0.setSelected(selected, for: app.bundleID) }
                                                } catch { library.feedback = error.localizedDescription }
                                            }
                                        )).toggleStyle(.checkbox)
                                        Spacer()
                                        Text(app.bundleID)
                                            .font(.caption2.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                        Button {
                                            do {
                                                try library.updateCompanion { $0.removeApp(bundleID: app.bundleID) }
                                                library.feedback = "已移除「\(app.name)」。"
                                            } catch { library.feedback = error.localizedDescription }
                                        } label: {
                                            Image(systemName: "xmark.circle.fill")
                                                .foregroundStyle(.secondary)
                                        }
                                        .buttonStyle(.borderless)
                                        .help("移除 \(app.name)")
                                    }
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color(nsColor: ChatPalette.codePaper).opacity(0.5), in: RoundedRectangle(cornerRadius: 7))
                                }
                            }
                        }
                    }
                }

                DeskPetSettingsCard(title: "本地 Hook 通知", symbol: "bell.badge") {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("支持外部脚本或 AI Agent 通过 URL Scheme 触发大肥鱼气泡与动作：")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Text("open 'deskpet://notify?event=success&text=构建通过'")
                            .font(.system(.caption, design: .monospaced))
                            .foregroundStyle(Color(nsColor: ChatPalette.ink))
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color(nsColor: ChatPalette.codePaper).opacity(0.7), in: RoundedRectangle(cornerRadius: 7))
                            .textSelection(.enabled)
                        Text("可用 event：success / fail / attention / code / token")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .padding(.vertical, 2)
        }
    }

    private func pickCompanionApp() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.applicationBundle]
        panel.directoryURL = URL(fileURLWithPath: "/Applications")
        guard panel.runModal() == .OK, !panel.urls.isEmpty else { return }
        var added: [String] = []
        var duplicates: [String] = []
        var rejectedSelf = false
        do {
            try library.updateCompanion { cfg in
                for url in panel.urls {
                    guard let bundle = Bundle(url: url), let id = bundle.bundleIdentifier else { continue }
                    let lower = id.lowercased()
                    if lower == Bundle.main.bundleIdentifier?.lowercased() || lower == "lab.deskpet.whale" || lower == "lab.deskpet.whale.selftest" {
                        rejectedSelf = true
                        continue
                    }
                    let name = (bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String)
                        ?? (bundle.object(forInfoDictionaryKey: "CFBundleName") as? String)
                        ?? url.deletingPathExtension().lastPathComponent
                    if cfg.addApp(CompanionApp(bundleID: id, name: name)) {
                        added.append(name)
                    } else {
                        duplicates.append(name)
                    }
                }
                if !added.isEmpty { cfg.enabled = true }
            }
            var parts: [String] = []
            if !added.isEmpty { parts.append("已添加：" + added.joined(separator: "、")) }
            if !duplicates.isEmpty { parts.append("已去重跳过：" + duplicates.joined(separator: "、")) }
            if rejectedSelf { parts.append("不能添加蓝色大肥鱼自身") }
            library.feedback = parts.isEmpty ? "未能读取所选应用的 Bundle ID。" : parts.joined(separator: "；") + "。"
        } catch {
            library.feedback = error.localizedDescription
        }
    }

    private func saveInlineBirthday() {
        guard let date = BirthdayDate(mmdd: library.birthdayInput) else {
            library.feedback = "格式无效，请按 MM-DD 填写，例如 05-20。"
            return
        }
        do {
            try library.setBirthday(date)
            library.isEditingBirthday = false
            library.feedback = "已设置生日彩蛋：\(date.formatted)。"
        } catch {
            library.feedback = error.localizedDescription
        }
    }

    private var extensionsPane: some View {
        let isMCP = library.tab == 2
        let isEmpty = isMCP ? library.config.servers.isEmpty : library.config.folders.isEmpty
        return VStack(alignment: .leading, spacing: 10) {
            Group {
                if isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: isMCP ? "network" : "folder.badge.gearshape")
                            .font(.system(size: 28))
                            .foregroundStyle(Color(nsColor: ChatPalette.ink).opacity(0.6))
                        Text(isMCP ? "还没有配置远程 MCP 服务" : "还没有添加本地技能目录")
                            .font(.subheadline.weight(.medium))
                        Text(isMCP ? "点击下方「添加…」填入 Streamable HTTP 服务地址即可接入外部工具。" : "点击下方「添加…」选择包含 SKILL.md 的本地技能文件夹。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $library.selected) {
                        if isMCP {
                            ForEach(library.config.servers) { server in
                                row(server.name, server.endpoint.absoluteString, enabled: server.enabled) {
                                    change { config in
                                        if let i = config.servers.firstIndex(where: { $0.id == server.id }) { config.servers[i].enabled.toggle() }
                                    }
                                }.tag(server.id)
                            }
                        } else {
                            ForEach(library.config.folders) { folder in
                                row(URL(fileURLWithPath: folder.path).lastPathComponent, folder.path, enabled: folder.enabled) {
                                    change { config in
                                        if let i = config.folders.firstIndex(where: { $0.id == folder.id }) { config.folders[i].enabled.toggle() }
                                    }
                                }.tag(folder.id)
                            }
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color(nsColor: ChatPalette.rice), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.85), lineWidth: 1)
                    .allowsHitTesting(false)
            }

            if isMCP && library.isEditingServer {
                VStack(alignment: .leading, spacing: 8) {
                    Text(library.editingServerID == nil ? "添加远程 MCP 服务" : "编辑远程 MCP 服务")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                    TextField("服务名称", text: $library.serverNameInput)
                        .textFieldStyle(.roundedBorder)
                    TextField("https://example.com/mcp", text: $library.serverURLInput)
                        .textFieldStyle(.roundedBorder)
                    SecureField(library.editingServerID == nil ? "Bearer 令牌（可选）" : "新令牌（留空保留同一地址令牌）", text: $library.serverTokenInput)
                        .textFieldStyle(.roundedBorder)
                    if library.editingServerID != nil {
                        Toggle("清除已保存的令牌", isOn: $library.serverClearToken)
                            .toggleStyle(.checkbox)
                            .font(.caption)
                    }
                    HStack(spacing: 8) {
                        Button("保存服务") { saveInlineServer() }
                            .buttonStyle(.borderedProminent)
                            .tint(Color(nsColor: ChatPalette.ocean))
                        Button("取消") { library.isEditingServer = false }
                            .buttonStyle(.borderless)
                    }
                    .controlSize(.small)
                }
                .padding(10)
                .background(Color(nsColor: ChatPalette.codePaper).opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.8), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }

            HStack(spacing: 8) {
                Button("添加…") { isMCP ? beginEditServer(nil) : pickFolders(replacing: nil) }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(nsColor: ChatPalette.ocean))
                Button("编辑…") {
                    if isMCP { beginEditServer(library.config.servers.first { $0.id == library.selected }) }
                    else { pickFolders(replacing: library.selected) }
                }
                .buttonStyle(.bordered)
                .disabled(library.selected == nil)
                Button("移除") { remove() }
                    .buttonStyle(.bordered)
                    .disabled(library.selected == nil)
                Spacer()
                Button(isMCP ? "测试连接" : "扫描技能") { inspect() }
                    .buttonStyle(.bordered)
                    .disabled(library.selected == nil || library.testing != nil)
            }
            .controlSize(.small)
        }
    }

    private var memoryPane: some View {
        VStack(alignment: .leading, spacing: 10) {
            Group {
                if library.memories.isEmpty {
                    VStack(spacing: 8) {
                        Spacer()
                        Image(systemName: "brain.head.profile")
                            .font(.system(size: 28))
                            .foregroundStyle(Color(nsColor: ChatPalette.ink).opacity(0.6))
                        Text("还没有保存长期记忆")
                            .font(.subheadline.weight(.medium))
                        Text("点击下方「添加记忆…」，或在聊天里发送「/记住 内容」让大肥鱼记住你的偏好。")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                } else {
                    List(selection: $library.selectedMemory) {
                        ForEach(library.memories, id: \.self) { fact in
                            HStack(spacing: 8) {
                                Image(systemName: "sparkle")
                                    .font(.caption2)
                                    .foregroundStyle(Color(nsColor: ChatPalette.ink))
                                Text(fact)
                                    .padding(.vertical, 3)
                            }
                            .tag(fact)
                        }
                    }
                    .scrollContentBackground(.hidden)
                }
            }
            .background(Color(nsColor: ChatPalette.rice), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.85), lineWidth: 1)
                    .allowsHitTesting(false)
            }

            if library.isAddingMemory {
                HStack(spacing: 8) {
                    TextField("例如：我管下班叫退朝（最多 \(ChatStore.maxMemoryLength) 字）", text: $library.memoryInput)
                        .textFieldStyle(.roundedBorder)
                    Button("保存") { saveInlineMemory() }
                        .buttonStyle(.borderedProminent)
                        .tint(Color(nsColor: ChatPalette.ocean))
                    Button("取消") {
                        library.isAddingMemory = false
                        library.memoryInput = ""
                    }
                    .buttonStyle(.borderless)
                }
                .controlSize(.small)
                .padding(8)
                .background(Color(nsColor: ChatPalette.codePaper).opacity(0.65), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }

            HStack(spacing: 8) {
                Button("添加记忆…") {
                    library.memoryInput = ""
                    library.isAddingMemory = true
                }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(nsColor: ChatPalette.ocean))
                Button("删除选中") {
                    guard let fact = library.selectedMemory else { return }
                    do { try library.removeMemory(fact); library.feedback = "" }
                    catch { library.feedback = error.localizedDescription }
                }
                .buttonStyle(.bordered)
                .disabled(library.selectedMemory == nil)
                Spacer()
                if library.confirmClearMemories {
                    Button("确认清空(\(library.memories.count))") {
                        library.confirmClearMemories = false
                        do { try library.clearMemories(); library.feedback = "已清空全部长期记忆。" }
                        catch { library.feedback = error.localizedDescription }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    Button("取消") { library.confirmClearMemories = false }
                        .buttonStyle(.borderless)
                } else {
                    Button("清空全部") { library.confirmClearMemories = true }
                        .buttonStyle(.bordered)
                        .disabled(library.memories.isEmpty)
                }
            }
            .controlSize(.small)
        }
    }

    private func saveInlineMemory() {
        do {
            try library.addMemory(library.memoryInput)
            library.memoryInput = ""
            library.isAddingMemory = false
            library.feedback = "已保存一条长期记忆。"
        } catch {
            library.feedback = error.localizedDescription
        }
    }

    private func row(_ title: String, _ detail: String, enabled: Bool, toggle: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading) { Text(title); Text(detail).foregroundStyle(.secondary).lineLimit(1) }
            Spacer()
            Toggle("启用", isOn: Binding(get: { enabled }, set: { _ in toggle() })).toggleStyle(.switch).controlSize(.small)
        }.padding(.vertical, 3)
    }

    private func change(_ modify: (inout ExtensionConfig) -> Void) {
        do { try library.update(modify); library.feedback = "" } catch { library.feedback = error.localizedDescription }
    }

    private func beginEditServer(_ old: MCPServer?) {
        library.editingServerID = old?.id
        library.serverNameInput = old?.name ?? ""
        library.serverURLInput = old?.endpoint.absoluteString ?? ""
        library.serverTokenInput = ""
        library.serverClearToken = false
        library.isEditingServer = true
    }

    private func saveInlineServer() {
        let old = library.editingServerID.flatMap { id in library.config.servers.first(where: { $0.id == id }) }
        do {
            let label = library.serverNameInput.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !label.isEmpty else { throw ExtensionError("请输入服务名称。") }
            let endpoint = try MCPServer.url(library.serverURLInput)
            guard !library.config.servers.contains(where: { $0.id != old?.id && $0.name == label }) else {
                throw ExtensionError("服务名称已存在。")
            }
            var server = old ?? MCPServer(name: label, endpoint: endpoint)
            server.name = label
            server.endpoint = endpoint
            let secret = library.serverTokenInput.trimmingCharacters(in: .whitespacesAndNewlines)
            if !secret.isEmpty { server.token = secret }
            else if library.serverClearToken || old?.endpoint != endpoint { server.token = nil }
            try MCPServer.validateToken(server.token, for: endpoint)
            try library.update { config in
                if let i = config.servers.firstIndex(where: { $0.id == server.id }) { config.servers[i] = server }
                else { config.servers.append(server) }
            }
            library.selected = server.id
            library.isEditingServer = false
            library.feedback = old == nil ? "已添加远程 MCP 服务「\(label)」。" : "已更新远程 MCP 服务「\(label)」。"
        } catch {
            library.feedback = error.localizedDescription
        }
    }

    private func pickFolders(replacing id: UUID?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.allowsMultipleSelection = id == nil
        guard panel.runModal() == .OK else { return }
        let paths = panel.urls.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        change { config in
            for path in paths where !config.folders.contains(where: { $0.id != id && $0.path == path }) {
                if let i = config.folders.firstIndex(where: { $0.id == id }) { config.folders[i].path = path }
                else { config.folders.append(SkillDirectory(path: path)) }
            }
        }
    }

    private func remove() {
        do {
            if library.tab == 2, let server = library.config.servers.first(where: { $0.id == library.selected }) {
                try library.update { $0.servers.removeAll { $0.id == server.id } }
            } else if library.tab == 3 { try library.update { $0.folders.removeAll { $0.id == library.selected } } }
            library.selected = nil; library.feedback = ""
        } catch { library.feedback = error.localizedDescription }
    }

    private func inspect() {
        if library.tab == 3, let dir = library.config.folders.first(where: { $0.id == library.selected }) {
            do {
                let skills = try LocalSkill.discover(dir)
                library.feedback = "找到 \(skills.count) 个技能：" + skills.map(\.name).joined(separator: "、")
            } catch { library.feedback = error.localizedDescription }
        } else if let server = library.config.servers.first(where: { $0.id == library.selected }) {
            library.testing = server.id; library.feedback = "正在连接…"
            library.check = Task { @MainActor in
                let client = MCPClient(server, token: server.token)
                do {
                    let tools = try await client.tools()
                    library.feedback = "已连接，\(tools.count) 个工具：" + tools.map(\.name).joined(separator: "、")
                } catch { library.feedback = error.localizedDescription }
                await client.finish()
                library.testing = nil
            }
        }
    }
}
