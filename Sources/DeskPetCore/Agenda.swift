@preconcurrency import EventKit
import AI

struct AgendaQuery: Sendable {
    let range: DateInterval
    let filter: String
    let calendar: Calendar

    init(_ args: [String: JSONValue], reminders: Bool, now: Date = Date(), zone: TimeZone = .current) throws {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = zone
        self.calendar = calendar
        let keys = reminders ? ["start", "days", "filter"] : ["start", "days"]
        guard args.keys.allSatisfy(keys.contains) else { throw ExtensionError("不支持的日程查询参数。") }
        let today = calendar.startOfDay(for: now)
        let start: Date
        if let rawStart = args["start"] {
            guard let value = rawStart.stringValue else { throw ExtensionError("起始日期参数无效。") }
            switch value {
            case "today": start = today
            case "tomorrow": start = calendar.date(byAdding: .day, value: 1, to: today)!
            case "yesterday": start = calendar.date(byAdding: .day, value: -1, to: today)!
            default:
                let parser = DateFormatter()
                parser.locale = Locale(identifier: "en_US_POSIX")
                parser.calendar = calendar
                parser.timeZone = zone
                parser.dateFormat = "yyyy-MM-dd"
                guard let date = parser.date(from: value), parser.string(from: date) == value else {
                    throw ExtensionError("日期需要使用 YYYY-MM-DD。")
                }
                start = date
            }
        } else {
            start = today
        }
        let days: Int?
        if let rawDays = args["days"] {
            days = rawDays.intValue
        } else {
            days = 1
        }
        guard let days, (1...366).contains(days),
              let end = calendar.date(byAdding: .day, value: days, to: start) else {
            throw ExtensionError("查询天数应为 1 至 366 的整数。")
        }
        range = DateInterval(start: start, end: end)
        let bounded = args["start"] != nil || args["days"] != nil
        let filterValue: String
        if let rawFilter = args["filter"] {
            guard let text = rawFilter.stringValue else { throw ExtensionError("筛选参数无效。") }
            filterValue = text
        } else {
            filterValue = bounded ? "range" : "all"
        }
        guard ["all", "overdue", "undated", "range"].contains(filterValue),
              !reminders || !bounded || filterValue == "range" else {
            throw ExtensionError("按指定日期查询待办时，请使用 range 筛选。")
        }
        self.filter = filterValue
    }

    func events(_ items: [EKEvent]) -> String {
        let rows = items.sorted { $0.startDate < $1.startDate }.map { event in
            let slot: String
            if event.isAllDay {
                let last = event.endDate.addingTimeInterval(-1)
                let firstDay = format(event.startDate, dateOnly: true)
                let lastDay = format(max(event.startDate, last), dateOnly: true)
                slot = (firstDay == lastDay ? firstDay : firstDay + " 至 " + lastDay) + " 全天"
            } else { slot = format(event.startDate) + " 至 " + format(event.endDate) }
            return slot + " · " + (event.title ?? "未命名日程")
        }
        return Self.list(rows, empty: "指定日期范围内没有日程。")
    }

    func reminders(_ items: [EKReminder], now: Date = Date()) -> String {
        var rows: [(Date, String)] = []
        for item in items where !item.isCompleted {
            let components = item.dueDateComponents
            let allDay = components?.hour == nil
            let due = components.flatMap { stored -> Date? in
                var value = stored
                value.timeZone = allDay ? calendar.timeZone : (stored.timeZone ?? calendar.timeZone)
                return calendar.date(from: value)
            }
            switch filter {
            case "overdue":
                guard let due, due < (allDay ? calendar.startOfDay(for: now) : now) else { continue }
            case "undated": guard due == nil else { continue }
            case "range": guard let due, due >= range.start && due < range.end else { continue }
            default: break
            }
            let label = due.map { format($0, dateOnly: allDay) } ?? "无截止日期"
            rows.append((due ?? .distantFuture, label + " · " + (item.title ?? "未命名待办")))
        }
        return Self.list(rows.sorted { $0.0 < $1.0 }.map { $0.1 }, empty: "没有符合条件的未完成待办。")
    }

    private func format(_ date: Date, dateOnly: Bool = false) -> String {
        date.formatted(Date.FormatStyle(date: .numeric, time: dateOnly ? .omitted : .shortened,
                                        locale: Locale(identifier: "zh_CN"), calendar: calendar, timeZone: calendar.timeZone))
    }

    private static func list(_ rows: [String], empty: String) -> String {
        if rows.isEmpty { return empty }
        return (rows.count > 30 ? "共 \(rows.count) 项，显示前 30 项。\n" : "") + rows.prefix(30).joined(separator: "\n")
    }

    @MainActor
    static let sharedStore = EKEventStore()

    @MainActor
    static func canRead(_ entity: EKEntityType, using store: EKEventStore) async -> Bool {
        switch EKEventStore.authorizationStatus(for: entity) {
        case .fullAccess: return true
        case .notDetermined, .writeOnly:
            return (try? await (entity == .reminder ? store.requestFullAccessToReminders() : store.requestFullAccessToEvents())) == true
        default: return false
        }
    }

    @MainActor
    static func read(_ args: [String: JSONValue], reminders: Bool) async throws -> String {
        let query: AgendaQuery
        do { query = try AgendaQuery(args, reminders: reminders) } catch { return error.localizedDescription }
        let store = sharedStore
        let entity: EKEntityType = reminders ? .reminder : .event
        guard await canRead(entity, using: store) else {
            let name = reminders ? "提醒事项" : "日历"
            return "无法读取" + name + "，请检查系统设置 → 隐私与安全性 → " + name + "中的权限。"
        }
        try Task.checkCancellation()
        if reminders {
            let start = query.filter == "range" ? query.range.start : nil
            let end = query.filter == "range" ? query.range.end : (query.filter == "overdue" ? Date() : nil)
            let predicate = store.predicateForIncompleteReminders(withDueDateStarting: start, ending: end, calendars: nil)
            let summary: String = await withCheckedContinuation { continuation in
                store.fetchReminders(matching: predicate) { items in
                    guard let items else {
                        continuation.resume(returning: "系统暂时无法读取提醒事项。")
                        return
                    }
                    continuation.resume(returning: query.reminders(items))
                }
            }
            try Task.checkCancellation()
            return summary
        }
        let predicate = store.predicateForEvents(withStart: query.range.start, end: query.range.end, calendars: nil)
        return query.events(store.events(matching: predicate))
    }
}

struct AgendaCreation: Sendable {
    let isReminder: Bool
    let title: String
    let start: Date?
    let end: Date?
    let allDay: Bool
    let notes: String?

    init(args: [String: JSONValue], reminder: Bool, zone: TimeZone = .current) throws {
        isReminder = reminder
        let allowed = reminder ? ["title", "due", "notes"] : ["title", "start", "duration_minutes", "all_day", "notes"]
        guard args.keys.allSatisfy(allowed.contains) else { throw ExtensionError("不支持的创建参数。") }
        guard let rawTitle = args["title"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              !rawTitle.isEmpty, rawTitle.count <= 200 else {
            throw ExtensionError("请提供 1 至 200 字的标题。")
        }
        title = rawTitle
        notes = args["notes"]?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines)

        func parseDateTime(_ text: String) -> (date: Date, dateOnly: Bool)? {
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            var calendar = Calendar(identifier: .gregorian)
            calendar.timeZone = zone
            let formats: [(String, Bool)] = [
                ("yyyy-MM-dd HH:mm", false),
                ("yyyy-MM-dd'T'HH:mm", false),
                ("yyyy-MM-dd'T'HH:mm:ss", false),
                ("yyyy-MM-dd", true)
            ]
            for (fmt, dateOnly) in formats {
                let parser = DateFormatter()
                parser.locale = Locale(identifier: "en_US_POSIX")
                parser.calendar = calendar
                parser.timeZone = zone
                parser.dateFormat = fmt
                if let date = parser.date(from: trimmed) {
                    return (date, dateOnly)
                }
            }
            return nil
        }

        if reminder {
            if let dueText = args["due"]?.stringValue, !dueText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                guard let parsed = parseDateTime(dueText) else {
                    throw ExtensionError("截止时间请使用 YYYY-MM-DD 或 YYYY-MM-DD HH:mm。")
                }
                start = parsed.date
                end = nil
                allDay = parsed.dateOnly
            } else {
                start = nil
                end = nil
                allDay = false
            }
        } else {
            guard let startText = args["start"]?.stringValue, let parsed = parseDateTime(startText) else {
                throw ExtensionError("日程开始时间请使用 YYYY-MM-DD HH:mm 或 YYYY-MM-DD。")
            }
            let wantsAllDay = args["all_day"]?.boolValue ?? parsed.dateOnly
            allDay = wantsAllDay
            start = parsed.date
            let duration = args["duration_minutes"]?.intValue ?? 60
            guard (5...1440).contains(duration) else { throw ExtensionError("日程时长需在 5 至 1440 分钟之间。") }
            if wantsAllDay {
                var calendar = Calendar(identifier: .gregorian)
                calendar.timeZone = zone
                let dayStart = calendar.startOfDay(for: parsed.date)
                end = calendar.date(byAdding: .day, value: 1, to: dayStart)?.addingTimeInterval(-1) ?? parsed.date.addingTimeInterval(3600)
            } else {
                end = parsed.date.addingTimeInterval(Double(duration * 60))
            }
        }
    }

    var confirmationDescription: String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = allDay ? "yyyy-MM-dd" : "yyyy-MM-dd HH:mm"
        var lines = [isReminder ? "类型：系统提醒事项" : "类型：系统日历日程", "标题：\(title)"]
        if let start {
            lines.append((isReminder ? "截止：" : "开始：") + formatter.string(from: start) + (allDay ? "（全天）" : ""))
        }
        if let end, !allDay {
            lines.append("结束：" + formatter.string(from: end))
        }
        if let notes, !notes.isEmpty {
            lines.append("备注：" + notes)
        }
        return lines.joined(separator: "\n")
    }

    @MainActor
    func save(using store: EKEventStore = AgendaQuery.sharedStore) async throws -> String {
        let entity: EKEntityType = isReminder ? .reminder : .event
        guard await AgendaQuery.canRead(entity, using: store) else {
            let name = isReminder ? "提醒事项" : "日历"
            return "无法写入\(name)，请检查系统设置 → 隐私与安全性 → \(name)中的权限。"
        }
        if isReminder {
            guard let list = store.defaultCalendarForNewReminders() else {
                return "系统提醒事项没有可用的默认列表。"
            }
            let item = EKReminder(eventStore: store)
            item.calendar = list
            item.title = title
            if let notes, !notes.isEmpty { item.notes = notes }
            if let start {
                let cal = Calendar.current
                let comps: Set<Calendar.Component> = allDay ? [.year, .month, .day] : [.year, .month, .day, .hour, .minute]
                var due = cal.dateComponents(comps, from: start)
                due.timeZone = cal.timeZone
                item.dueDateComponents = due
            }
            try store.save(item, commit: true)
            return "已创建提醒事项：「\(title)」。"
        } else {
            guard let calendar = store.defaultCalendarForNewEvents else {
                return "系统日历没有可用的默认日历。"
            }
            let event = EKEvent(eventStore: store)
            event.calendar = calendar
            event.title = title
            event.isAllDay = allDay
            event.startDate = start ?? Date()
            event.endDate = end ?? event.startDate.addingTimeInterval(3600)
            if let notes, !notes.isEmpty { event.notes = notes }
            try store.save(event, span: .thisEvent, commit: true)
            return "已创建日历日程：「\(title)」。"
        }
    }
}
