import Foundation
import AI
import CoreLocation
import MapKit
import IOKit.ps

enum DesktopTool: String, CaseIterable, Sendable {
    case time = "get_current_time"
    case location = "get_current_location"
    case power = "get_power_status"

    case nearby = "search_nearby_places"
    case events = "get_calendar_events"
    case reminders = "get_reminders"
    case createEvent = "create_calendar_event"
    case createReminder = "create_reminder"

    case codexUsage = "get_codex_usage"
    case balance = "get_deepseek_balance"
    case cache = "get_local_cache_usage"
    case web = "search_web"
    case biliScroll = "scroll_bilibili"
    case biliSchedule = "manage_bilibili_schedule"
    // Appended after the original tools so their order (part of the cached request prefix) stays the same.
    case saveMemory = "save_memory"
    case forgetMemory = "forget_memory"
    case searchHistory = "search_chat_history"
    case focusTimer = "manage_focus_timer"
    case weather = "get_weather"
    case miniGame = "open_mini_game"
    case installMCP = "install_mcp_server"
    case installSkill = "install_skill"
    case listExtensions = "list_extensions"
    case selectExtension = "select_extension"

    var requiresApproval: Bool {
        self == .createEvent || self == .createReminder
    }

    var title: String {
        switch self {
        case .codexUsage: return "防御龙的能量"
        case .balance: return "DeepSeek 余额"
        case .cache: return "本机缓存命中率"
        case .web: return "互联网"
        case .time: return "当前时间"
        case .events: return "日历日程"
        case .reminders: return "未完成待办"
        case .createEvent: return "创建日历日程"
        case .createReminder: return "创建提醒事项"
        case .location: return "当前位置"
        case .nearby: return "周边地点"
        case .power: return "电量与供电状态"
        case .biliScroll: return "B 站视频"
        case .biliSchedule: return "刷 B 站定时计划"
        case .saveMemory: return "保存长期记忆"
        case .forgetMemory: return "删除长期记忆"
        case .searchHistory: return "聊天记录"
        case .focusTimer: return "专注计时"
        case .weather: return "天气"
        case .miniGame: return "小游戏"
        case .installMCP: return "安装 MCP 服务"
        case .installSkill: return "安装技能"
        case .listExtensions: return "已安装的技能与 MCP"
        case .selectExtension: return "选用技能或 MCP"
        }
    }

    /// Progress line shown while this tool runs. DeepSeek.respond currently builds the same string inline;
    /// it should call this instead so the two cannot drift apart.
    var statusText: String {
        switch self {
        case .saveMemory: return "正在记下这件事…"
        case .forgetMemory: return "正在整理长期记忆…"
        case .searchHistory: return "正在翻聊天记录…"
        case .focusTimer: return "正在设置专注计时…"
        case .miniGame: return "正在打开小游戏…"
        case .installMCP: return "正在安装 MCP 服务…"
        case .installSkill: return "正在安装技能…"
        case .selectExtension: return "正在切换技能或 MCP…"
        default: return (requiresApproval ? "正在准备" : (self == .biliScroll ? "正在刷" : "正在查询")) + title + "…"
        }
    }

    /// Working animation while the tool runs; nil leaves the current pose (approval-gated tools wait on a dialog).
    var workingPose: Activity? {
        switch self {
        case .balance, .cache: return .archiving
        case .nearby, .biliScroll, .biliSchedule: return .paceSearch
        case .createEvent, .createReminder, .focusTimer, .miniGame, .installMCP, .installSkill, .selectExtension: return nil
        case .listExtensions: return .archiving
        case .time, .location, .power, .events, .reminders, .codexUsage, .web, .weather: return .busyTyping
        case .saveMemory, .forgetMemory: return .lightRecord
        case .searchHistory: return .archiving
        }
    }

    static func running(statusText: String) -> DesktopTool? {
        statusLookup[statusText]
    }

    private static let statusLookup = Dictionary(uniqueKeysWithValues: allCases.map { ($0.statusText, $0) })

    var definition: (description: String, parameters: JSONValue) {
        let description: String
        var properties: [String: JSONValue] = [:]
        switch self {
        case .codexUsage: description = "查询防御龙（Codex GPT）的实际剩余配额和重置时间。"
        case .balance: description = "读取当前 DeepSeek API 账户余额。"
        case .cache: description = "读取大肥鱼在这台 Mac 上累计的输入 token 缓存命中率。"
        case .web:
            description = "搜索公开互联网，用于联网查询或核对最新信息。仅提交与问题有关的公开关键词。"
            properties["query"] = ["type": "string", "minLength": 1, "maxLength": 128]
        case .time:
            description = "查询实时日期、星期、时间和时区。省略 timezone 使用 Mac 的本地时区。"
            properties["timezone"] = ["type": "string", "description": "可选 IANA 时区，例如 Asia/Tokyo"]
        case .location:
            description = "仅在用户询问当前位置、坐标或地址时，获取这台 Mac 的经纬度、水平精度和可用地址。"
        case .events, .reminders:
            description = self == .events ? "读取用户 Mac 日历中的日程，默认今天。" : "读取用户 Mac 提醒事项中的未完成待办，可按截止日期、逾期或无截止日期筛选。"
            properties["start"] = ["type": "string", "description": "本地日期，today、tomorrow、yesterday 或 YYYY-MM-DD"]
            properties["days"] = ["type": "integer", "minimum": 1, "maximum": 366, "description": "从起始日期起查询多少天，默认一天"]
            if self == .reminders {
                properties["filter"] = ["type": "string", "enum": ["all", "overdue", "undated", "range"], "description": "默认全部未完成；指定日期时默认 range"]
            }
        case .createEvent:
            description = "在用户确认后，在 Mac 系统日历中创建一条新日程。"
            properties["title"] = ["type": "string", "description": "日程标题"]
            properties["start"] = ["type": "string", "description": "开始时间，格式 YYYY-MM-DD HH:mm 或 YYYY-MM-DD"]
            properties["duration_minutes"] = ["type": "integer", "minimum": 5, "maximum": 1440, "description": "持续分钟数，默认 60"]
            properties["all_day"] = ["type": "boolean", "description": "是否全天日程"]
            properties["notes"] = ["type": "string", "description": "可选备注"]
        case .createReminder:
            description = "在用户确认后，在 Mac 系统提醒事项中创建一条新待办。"
            properties["title"] = ["type": "string", "description": "待办标题"]
            properties["due"] = ["type": "string", "description": "可选截止时间，格式 YYYY-MM-DD 或 YYYY-MM-DD HH:mm"]
            properties["notes"] = ["type": "string", "description": "可选备注"]
        case .nearby:
            description = "直接使用 Mac 当前定位在 Apple 地图搜索周边餐厅、咖啡馆、景点等，无需先查询坐标。"
            properties["query"] = ["type": "string", "description": "搜索关键词，例如火锅、博物馆或公园"]
            properties["radius_m"] = ["type": "integer", "minimum": 100, "maximum": 50000, "description": "搜索半径，单位米，默认 3000"]
        case .power:
            description = "读取这台 Mac 的电量、电源和充电状态。"
        case .biliScroll:
            description = "立刻去 B 站刷一轮视频，自动跳过所有已看过、已总结或已推荐过的 BV 号，读字幕筛选后返回具体视频标题、UP主、档位、一句话亮点和完整链接。"
            properties["keywords"] = ["type": "string", "description": "可选，逗号分隔的主题关键词（如 'Swift, AI编程'）；不填则按用户已保存的偏好或全站热门刷"]
            properties["count"] = ["type": "integer", "minimum": 1, "maximum": 10, "description": "可选，本轮希望挑出的视频条数（1-10），默认按用户设置"]
        case .biliSchedule:
            description = "查看或修改每日自动定时刷 B 站的时间点（支持设置多个时间，例如 ['00:35', '08:30', '21:00']）。"
            properties["action"] = ["type": "string", "enum": ["list", "set", "add", "remove", "enable", "disable"], "description": "list=查看，set=替换全部时间并开启，add=追加时间并开启，remove=删除指定时间，enable=开启，disable=关闭"]
            properties["times"] = ["type": "array", "items": ["type": "string"], "description": "24小时制时间列表，如 ['08:30', '21:00']"]
        case .saveMemory:
            description = "仅当用户本轮明确要求记住某件事时，把它作为一条长期记忆保存在本机。"
            properties["fact"] = ["type": "string", "minLength": 1, "maxLength": .number(Double(ChatStore.maxMemoryLength)),
                                  "description": "用一句简洁的陈述句写下用户要求记住的内容，不加推测"]
        case .forgetMemory:
            description = "用户要求忘掉某条长期记忆时，按关键词删除唯一匹配的那一条。"
            properties["keyword"] = ["type": "string", "minLength": 1, "maxLength": 120, "description": "要忘掉的记忆原文或其中的关键词"]
        case .searchHistory:
            description = "检索本机更早的聊天记录，回忆当前对话里没有的往事。返回匹配的消息片段。"
            properties["query"] = ["type": "string", "minLength": 1, "maxLength": 64, "description": "关键词，多个关键词用空格分隔"]
        case .focusTimer:
            description = "开始专注番茄钟、开始休息、结束计时，或查看计时状态与今日专注时长。"
            properties["action"] = ["type": "string", "enum": ["start", "break", "stop", "status"], "description": "start=开始专注，break=开始休息，stop=结束计时，status=查看状态"]
            properties["minutes"] = ["type": "integer", "minimum": 1, "maximum": 240, "description": "专注默认 25 分钟，休息默认 5 分钟"]
        case .weather:
            description = "查询天气实况和未来几天预报。不填 city 时使用这台 Mac 的当前位置。"
            properties["city"] = ["type": "string", "minLength": 1, "maxLength": 64, "description": "可选，城市或地区名，例如 杭州"]
            properties["days"] = ["type": "integer", "minimum": 1, "maximum": 7, "description": "预报天数，默认 3"]
        case .miniGame:
            description = "为用户打开桌面小游戏：" + MiniGameMode.allCases.map { $0.rawValue + "=" + $0.title }.joined(separator: "，") + "。"
            properties["game"] = ["type": "string", "enum": .array(MiniGameMode.allCases.map { .string($0.rawValue) })]
        case .installMCP:
            description = "安装 MCP 服务（本地命令或 HTTP），安装前会弹窗请用户确认。用户贴了配置 JSON 就把原文完整放进 config；用自然语言描述时改填 name 与 command/args/env 或 url。"
            properties["config"] = ["type": "string", "maxLength": 20000, "description": "用户提供的 MCP 配置 JSON 原文"]
            properties["name"] = ["type": "string", "maxLength": 40]
            properties["command"] = ["type": "string", "description": "可执行文件路径或命令名，例如 npx"]
            properties["args"] = ["type": "array", "items": ["type": "string"]]
            properties["env"] = ["type": "object", "additionalProperties": ["type": "string"]]
            properties["url"] = ["type": "string", "description": "Streamable HTTP 服务地址"]
        case .installSkill:
            description = "把技能安装到 ~/.agents/skills，安装前会弹窗请用户确认。提供 SKILL.md 全文、它的 HTTPS 链接，或已有的本地技能目录之一。"
            properties["name"] = ["type": "string", "maxLength": 64, "description": "技能名称；SKILL.md 头部有 name 时可省略"]
            properties["content"] = ["type": "string", "maxLength": 98304, "description": "SKILL.md 全文"]
            properties["url"] = ["type": "string", "description": "SKILL.md 的 HTTPS 链接"]
            properties["path"] = ["type": "string", "description": "本机技能目录路径"]
        case .listExtensions:
            description = "列出本机已安装的 MCP 服务和技能（含技能简介），以及当前对话选用的是哪个。"
        case .selectExtension:
            description = "按名字为当前对话选用或取消技能、MCP 服务。选用技能会立即返回它的说明，本轮即可照做；MCP 工具从下一句开始可用。"
            properties["kind"] = ["type": "string", "enum": ["skill", "mcp"]]
            properties["name"] = ["type": "string", "maxLength": 64, "description": "名称；none 表示取消"]
        }
        var schema: [String: JSONValue] = ["type": "object", "properties": .object(properties), "additionalProperties": false]
        if self == .nearby || self == .web { schema["required"] = ["query"] }
        if self == .createEvent { schema["required"] = ["title", "start"] }
        if self == .createReminder { schema["required"] = ["title"] }
        if self == .biliSchedule || self == .focusTimer { schema["required"] = ["action"] }
        if self == .saveMemory { schema["required"] = ["fact"] }
        if self == .forgetMemory { schema["required"] = ["keyword"] }
        if self == .searchHistory { schema["required"] = ["query"] }
        if self == .miniGame { schema["required"] = ["game"] }
        if self == .selectExtension { schema["required"] = ["kind", "name"] }
        return (description, .object(schema))
    }

    func call(
        _ args: [String: JSONValue],
        key: String,
        session: URLSession,
        store: ChatStore?,
        authorize: (@MainActor (String, String, String) -> Bool)? = nil,
        status: (@MainActor (String) -> Void)? = nil,
        host: (any DesktopToolHost)? = nil
    ) async throws -> String {
        switch self {
        case .saveMemory, .forgetMemory, .searchHistory, .focusTimer, .weather, .miniGame, .installMCP, .installSkill,
             .listExtensions, .selectExtension:
            return try await assistantCall(args, session: session, store: store, host: host)
        case .codexUsage:
            guard args.isEmpty else { throw ExtensionError("用量工具无需参数。") }
            return try await CodexUsage.read()
        case .balance:
            guard args.isEmpty else { throw ExtensionError("余额工具无需参数。") }
            let balance = try await DeepSeek.balance(key: key, session: session)
            return balance.text
        case .cache:
            guard args.isEmpty else { throw ExtensionError("缓存工具无需参数。") }
            guard let store else { throw ExtensionError("本机缓存统计不可用。") }
            return try await store.cacheSummary()
        case .web:
            let hits = try await DeepSeek.search(args, key: key, session: session)
            if hits.isEmpty { return "没有找到相关网页。" }
            return hits.enumerated().map { i, hit in
                "[\(i + 1)] " + hit.title + "\n" + (hit.date ?? "") + " " + String(hit.snippet.prefix(800)) + "\n" + hit.url
            }.joined(separator: "\n\n")
        case .time:
            let zone: TimeZone
            if args.isEmpty { zone = .current }
            else if args.count == 1, let name = args["timezone"]?.stringValue, let requested = TimeZone(identifier: name) { zone = requested }
            else { return "时区参数无效，请使用 IANA 时区名称。" }
            let formatter = DateFormatter()
            formatter.locale = Locale(identifier: "zh_CN")
            formatter.calendar = Calendar(identifier: .gregorian)
            formatter.timeZone = zone
            formatter.dateFormat = "yyyy-MM-dd EEEE HH:mm:ss (OOOO)"
            return formatter.string(from: Date()) + " " + zone.identifier
        case .location:
            guard args.isEmpty else { return "当前位置工具无需参数。" }
            return try await LocationLookup().read()
        case .events, .reminders:
            return try await AgendaQuery.read(args, reminders: self == .reminders)
        case .createEvent, .createReminder:
            let creation: AgendaCreation
            do { creation = try AgendaCreation(args: args, reminder: self == .createReminder) }
            catch { return error.localizedDescription }
            if let authorize {
                let approved = await authorize("本机日历与提醒", title, creation.confirmationDescription)
                guard approved else { return "用户取消了\(title)。" }
            }
            return try await creation.save()
        case .nearby:
            guard args.keys.allSatisfy({ ["query", "radius_m"].contains($0) }),
                  let query = args["query"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !query.isEmpty else { return "请提供周边搜索关键词。" }
            let radius: Int?
            if let value = args["radius_m"] {
                radius = value.intValue
            } else {
                radius = 3000
            }
            guard let radius, (100...50000).contains(radius) else { return "搜索半径必须是 100 至 50000 米的整数。" }
            return try await LocationLookup().read(query: query, radius: radius)
        case .power:
            guard args.isEmpty else { return "电源工具无需参数。" }
            return Self.powerStatus()
        case .biliScroll:
            guard let store else { throw ExtensionError("本机数据库不可用，无法刷 B 站。") }
            var config = try await MainActor.run { try store.biliScrollConfig() }
            if let kwRaw = args["keywords"]?.stringValue {
                let parsed = BiliScrollConfig.parseKeywords(kwRaw)
                if !parsed.isEmpty { config.keywords = parsed }
            }
            if let count = args["count"]?.intValue {
                config.dailyTarget = min(10, max(1, count))
            }
            let cred = try await MainActor.run { try store.biliCredential() }
            let memories = (try? await MainActor.run { try store.memories() }) ?? []
            let client = BiliScrollClient(session: session)
            let outcome = try await BiliScrollRunner.run(
                apiKey: key,
                credential: cred,
                config: config,
                memories: memories,
                client: client,
                deepseekSession: session,
                store: store,
                onProgress: { text in
                    status?(text)
                }
            )
            return BiliMarkdownExporter.formatChatSummary(
                videos: outcome.pickedVideos,
                skippedNoSubtitle: outcome.skippedNoSubtitle,
                skippedSeen: outcome.skippedSeen,
                note: outcome.summary
            )
        case .biliSchedule:
            guard let store else { throw ExtensionError("本机数据库不可用，无法修改定时计划。") }
            let action = args["action"]?.stringValue ?? "list"
            let rawTimes = args["times"]?.arrayValue?.compactMap(\.stringValue) ?? []
            let parsedSlots = rawTimes.compactMap(BiliScheduleSlot.parse)
            return try await MainActor.run {
                var config = try store.biliScrollConfig()
                switch action {
                case "list":
                    let state = config.scheduleEnabled ? "已开启" : "已关闭"
                    return "每日定时刷 B 站当前状态：\(state)；时间点：\(config.formattedScheduleTimes)。"
                case "set":
                    guard !parsedSlots.isEmpty else { return "请提供至少一个有效时间（如 08:30、21:00）。" }
                    config.scheduleTimes = parsedSlots
                    config.scheduleEnabled = true
                    try store.setBiliScrollConfig(config)
                    return "已将每日定时刷 B 站时间设为：\(config.formattedScheduleTimes)（已开启）。"
                case "add":
                    guard !parsedSlots.isEmpty else { return "请提供要添加的有效时间（如 08:30）。" }
                    for slot in parsedSlots { config.addScheduleSlot(slot) }
                    config.scheduleEnabled = true
                    try store.setBiliScrollConfig(config)
                    return "已添加定时刷 B 站时间，当前全部时间点：\(config.formattedScheduleTimes)（已开启）。"
                case "remove":
                    guard !parsedSlots.isEmpty else { return "请提供要删除的时间（如 08:30）。" }
                    for slot in parsedSlots { config.removeScheduleSlot(slot) }
                    try store.setBiliScrollConfig(config)
                    return "已移除指定时间，当前剩余时间点：\(config.formattedScheduleTimes)。"
                case "enable":
                    config.scheduleEnabled = true
                    try store.setBiliScrollConfig(config)
                    return "已开启每日定时刷 B 站，时间点：\(config.formattedScheduleTimes)。"
                case "disable":
                    config.scheduleEnabled = false
                    try store.setBiliScrollConfig(config)
                    return "已关闭每日定时刷 B 站（已保存的时间点：\(config.formattedScheduleTimes)）。"
                default:
                    return "不支持的定时操作：\(action)。"
                }
            }
        }
    }

    private static func powerStatus() -> String {
        guard let snapshot = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let source = IOPSGetProvidingPowerSourceType(snapshot)?.takeUnretainedValue() as String?,
              let devices = IOPSCopyPowerSourcesList(snapshot)?.takeRetainedValue() as? [CFTypeRef] else { return "系统未提供电源信息。" }
        let supply = [kIOPMACPowerKey: "外接电源", kIOPMBatteryPowerKey: "电池供电", kIOPMUPSPowerKey: "UPS 供电"][source] ?? source
        for device in devices {
            guard let info = IOPSGetPowerSourceDescription(snapshot, device)?.takeUnretainedValue() as? JSONObject,
                  info[kIOPSTypeKey] as? String == kIOPSInternalBatteryType else { continue }
            var result = [supply]
            if let value = info[kIOPSCurrentCapacityKey] as? Int, let max = info[kIOPSMaxCapacityKey] as? Int, max > 0 {
                result.append("电量 \(100 * value / max)%")
            }
            if let charging = info[kIOPSIsChargingKey] as? Bool { result.append(charging ? "正在充电" : "未在充电") }
            return result.joined(separator: "，")
        }
        return supply + "，系统未报告内置电池。"
    }
}

@MainActor
final class LocationLookup: NSObject, @preconcurrency CLLocationManagerDelegate {
    private let manager: CLLocationManager

    init(manager: CLLocationManager = CLLocationManager()) { self.manager = manager }
    private var cancelMapRequest: (() -> Void)?
    private var pending: CheckedContinuation<String, Never>?
    private var timeout: Task<Void, Never>?
    private var locating = false

    private var query: String?
    private var radius = 3000
    private var timeoutMessage = "定位超时，请稍后重试。"
    /// `coordinate()` only wants the fix itself, not an address or a map search.
    private var coordinateOnly = false
    private var lastFix: CLLocation?

    /// The Mac's current location, or an error carrying the same user-facing reason `read()` would report.
    func coordinate() async throws -> CLLocation {
        coordinateOnly = true
        let message = try await read()
        guard let lastFix else { throw ExtensionError(message) }
        return lastFix
    }

    func read(query: String? = nil, radius: Int = 3000) async throws -> String {
        self.query = query
        self.radius = radius
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                pending = continuation
                guard !Task.isCancelled else { finish("定位已取消。"); return }
                manager.delegate = self
                manager.desiredAccuracy = kCLLocationAccuracyBest
                timeout = Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: 30_000_000_000)
                    guard let self, !Task.isCancelled else { return }
                    self.finish(self.timeoutMessage)
                }
                if manager.authorizationStatus == .notDetermined { manager.requestWhenInUseAuthorization() }
                else { locationManagerDidChangeAuthorization(manager) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.finish("定位已取消。") }
        }
        try Task.checkCancellation()
        return result
    }

    func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
        guard pending != nil else { return }
        switch manager.authorizationStatus {
        case .authorizedAlways, .authorizedWhenInUse:
            if !locating { locating = true; manager.requestLocation() }
        case .denied, .restricted:
            finish("无法获取当前位置。请检查系统设置中的隐私与安全性 → 定位服务。")
        case .notDetermined: break
        @unknown default: finish("系统未提供定位权限。")
        }
    }

    func locationManager(_ manager: CLLocationManager, didUpdateLocations locations: [CLLocation]) {
        guard pending != nil, cancelMapRequest == nil else { return }
        guard let fix = locations.last(where: { CLLocationCoordinate2DIsValid($0.coordinate) && $0.horizontalAccuracy >= 0 && abs($0.timestamp.timeIntervalSinceNow) < 60 }) else {
            finish("系统未提供近期位置，暂时无法确定当前位置。")
            return
        }
        if coordinateOnly {
            lastFix = fix
            finish("")
            return
        }
        if let query {
            guard fix.horizontalAccuracy <= Double(radius) else {
                finish("系统定位误差约 \(Int(fix.horizontalAccuracy.rounded(.up))) 米，超过 \(radius) 米搜索范围，请扩大范围或改善定位后重试。")
                return
            }
            search(query, near: fix)
            return
        }
        let point = String(format: "纬度 %.5f，经度 %.5f，水平定位误差约 %.0f 米", locale: Locale(identifier: "en_US_POSIX"),
                           fix.coordinate.latitude, fix.coordinate.longitude, fix.horizontalAccuracy.rounded(.up))
        let unavailable = point + "。地图暂未提供地址。"
        timeoutMessage = unavailable
        if #available(macOS 26, *) {
            guard let request = MKReverseGeocodingRequest(location: fix) else { finish(unavailable); return }
            request.preferredLocale = Locale(identifier: "zh_CN")
            cancelMapRequest = { request.cancel() }
            request.getMapItems { [weak self] items, _ in
                let address = items?.first?.address?.fullAddress ?? items?.first?.addressRepresentations?.cityWithContext(.full)
                let text = address.map { point + "。附近地址：" + $0 } ?? unavailable
                Task { @MainActor [weak self] in self?.finish(text) }
            }
        } else {
            let geocoder = CLGeocoder()
            cancelMapRequest = { geocoder.cancelGeocode() }
            geocoder.reverseGeocodeLocation(fix, preferredLocale: Locale(identifier: "zh_CN")) { [weak self] places, _ in
                let address = places?.first.map { place in
                    [place.country, place.administrativeArea, place.locality, place.subLocality, place.thoroughfare, place.subThoroughfare]
                        .compactMap { $0 }.joined(separator: " ")
                }
                let text = address.flatMap { $0.isEmpty ? nil : point + "。附近地址：" + $0 } ?? unavailable
                Task { @MainActor [weak self] in self?.finish(text) }
            }
        }
    }

    private func search(_ query: String, near fix: CLLocation) {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = query
        let diameter = Double(radius) * 2
        request.region = MKCoordinateRegion(center: fix.coordinate, latitudinalMeters: diameter, longitudinalMeters: diameter)
        request.resultTypes = .pointOfInterest
        let search = MKLocalSearch(request: request)
        timeoutMessage = "Apple 地图搜索超时，请稍后再试。"
        cancelMapRequest = { search.cancel() }
        let searchRadius = radius
        search.start { [weak self] response, error in
            let output: String
            if let response {
                let places = Self.nearbyResults(response.mapItems, near: fix, radius: searchRadius)
                if places.isEmpty {
                    output = "Apple 地图在 \(searchRadius) 米内未找到匹配地点。"
                } else {
                    output = "Apple 地图结果，按直线距离从近到远，定位误差约 \(Int(fix.horizontalAccuracy.rounded(.up))) 米：\n" + places.joined(separator: "\n")
                }
            } else {
                output = (error as? MKError)?.code == .placemarkNotFound ? "Apple 地图未找到匹配地点。" : "Apple 地图暂时无法完成周边搜索。"
            }
            Task { @MainActor [weak self] in self?.finish(output) }
        }
    }

    nonisolated static func nearbyResults(_ items: [MKMapItem], near fix: CLLocation, radius: Int) -> [String] {
        let matches: [(distance: Double, label: String)] = items.compactMap { item in
            guard let name = item.name else { return nil }
            let location: CLLocation?
            let address: String?
            if #available(macOS 26, *) {
                location = item.location
                address = item.address?.fullAddress
            } else {
                location = item.placemark.location
                address = item.placemark.title
            }
            guard let location else { return nil }
            let distance = fix.distance(from: location)
            guard distance <= Double(radius) else { return nil }
            return (distance, "\(name) · 约 \(Int(distance.rounded())) 米" + (address.map { " · " + $0 } ?? ""))
        }
        return matches.sorted { $0.distance < $1.distance }.prefix(5).map(\.label)
    }

    func locationManager(_ manager: CLLocationManager, didFailWithError error: Error) {
        finish("暂时无法定位，请检查定位服务后重试。")
    }

    private func finish(_ result: String) {
        guard let continuation = pending else { return }
        pending = nil
        timeout?.cancel()
        timeout = nil
        manager.delegate = nil
        manager.stopUpdatingLocation()
        cancelMapRequest?()
        cancelMapRequest = nil
        continuation.resume(returning: result)
    }
}
