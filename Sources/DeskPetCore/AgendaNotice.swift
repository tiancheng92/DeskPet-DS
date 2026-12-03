@preconcurrency import EventKit

struct AgendaNotice: Codable, Sendable, Equatable {
    let event: Bool
    let key: String
    let text: String
    let trigger, expires: Date

    init(id: String, title: String, date: Date, allDay: Bool, event: Bool, calendar: Calendar) {
        self.event = event
        let day = calendar.startOfDay(for: date)
        let time = date.formatted(Date.FormatStyle(date: .omitted, time: .shortened, locale: Locale(identifier: "zh_CN"), calendar: calendar, timeZone: calendar.timeZone))
        let kind = event ? "日程" : "待办"
        key = "\(kind):\(id):\(Int(date.timeIntervalSince1970))"
        if allDay {
            trigger = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day)!
            expires = calendar.date(byAdding: .day, value: 1, to: day)!
            text = "今天的\(kind) · \(title)"
        } else {
            trigger = date.addingTimeInterval(event ? -300 : 0)
            expires = date.addingTimeInterval(300)
            text = "\(time) \(event ? "开始" : "到期") · \(title)"
        }
    }

    static func due(_ notices: [Self], now: Date, seen: [String: Date]) -> [Self] {
        notices.filter { $0.trigger <= now && now < $0.expires && seen[$0.key] == nil }
            .sorted { ($0.trigger, $0.key) < ($1.trigger, $1.key) }
    }

    static func events(_ events: [EKEvent], calendar: Calendar) -> [Self] {
        events.compactMap { item in
            guard item.status != .canceled, let start = item.startDate else { return nil }
            return Self(id: item.calendarItemIdentifier, title: item.title ?? "未命名日程", date: start,
                        allDay: item.isAllDay, event: true, calendar: calendar)
        }
    }

    static func reminders(_ reminders: [EKReminder], calendar: Calendar) -> [Self] {
        reminders.compactMap { item in
            guard !item.isCompleted, var due = item.dueDateComponents else { return nil }
            let allDay = due.hour == nil
            if allDay || due.timeZone == nil { due.timeZone = calendar.timeZone }
            guard let date = calendar.date(from: due) else { return nil }
            return Self(id: item.calendarItemIdentifier, title: item.title ?? "未命名待办", date: date,
                        allDay: allDay, event: false, calendar: calendar)
        }
    }
}

struct AgendaInbox: Codable, Sendable {
    var pending: [AgendaNotice] = []
    var seen: [String: Date] = [:]

    mutating func add(_ notices: [AgendaNotice], now: Date) -> Bool {
        let due = AgendaNotice.due(notices, now: now, seen: seen)
        guard !due.isEmpty else { return false }
        seen = seen.filter { $0.value > now }
        for notice in due where seen[notice.key] == nil {
            pending.append(notice)
            seen[notice.key] = notice.expires
        }
        return true
    }
}

@MainActor
final class AgendaMonitor {
    private let events = AgendaQuery.sharedStore
    private var reading = false
    private var requested = Set<EKEntityType>()

    private func authorized(_ entity: EKEntityType) async -> Bool {
        if EKEventStore.authorizationStatus(for: entity) == .fullAccess { return true }
        guard requested.insert(entity).inserted else { return false }
        return await AgendaQuery.canRead(entity, using: events)
    }

    func check(present: @escaping @MainActor ([AgendaNotice], String) -> Void) async {
        guard !reading else { return }
        reading = true
        defer { reading = false }
        let canReadEvents = await authorized(.event)
        let canReadReminders = await authorized(.reminder)
        let now = Date(), calendar = Calendar.current
        let start = calendar.startOfDay(for: now)
        let end = now.addingTimeInterval(301)
        var notices: [AgendaNotice] = []
        if canReadEvents {
            let predicate = events.predicateForEvents(withStart: min(start, now.addingTimeInterval(-300)), end: end, calendars: nil)
            notices = AgendaNotice.events(events.events(matching: predicate), calendar: calendar)
        }
        var unavailable: [String] = []
        if !canReadEvents { unavailable.append("日历") }
        if canReadReminders {
            // Date-only items can be indexed under a different time zone by their provider.
            let predicate = events.predicateForIncompleteReminders(withDueDateStarting: start.addingTimeInterval(-86400), ending: end.addingTimeInterval(86400), calendars: nil)
            let fetched: [AgendaNotice]? = await withCheckedContinuation { continuation in
                events.fetchReminders(matching: predicate) { items in
                    continuation.resume(returning: items.map { AgendaNotice.reminders($0, calendar: calendar) })
                }
            }
            if let fetched { notices += fetched }
            else { unavailable.append("提醒事项") }
        } else { unavailable.append("提醒事项") }
        let status = unavailable.isEmpty ? "日程提前 5 分钟，待办到点提醒" : "暂时无法读取" + unavailable.joined(separator: "和") + "，请检查系统权限。"
        present(notices, status)
    }
}
