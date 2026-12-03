import Foundation
@preconcurrency import EventKit
import AI
import Testing
@testable import DeskPetCore

private final class OfflineURLProtocol: URLProtocol, @unchecked Sendable {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

@Suite("Agenda & Attendance")
struct AgendaAndAttendanceTests {
    @Test func agendaQueryDSTAndReminders() throws {
        let zone = TimeZone(identifier: "America/New_York")!
        let query = try AgendaQuery(["start": .string("2026-03-08")], reminders: false, zone: zone)
        #expect(query.range.duration == 23 * 3600)

        let now = query.range.start.addingTimeInterval(8 * 3600)
        let store = EKEventStore()
        let event = EKEvent(eventStore: store)
        event.title = "全天样例"
        let localDay = try AgendaQuery(["start": .string("2026-03-08")], reminders: false)
        event.isAllDay = true
        event.startDate = localDay.range.start
        event.endDate = localDay.range.end.addingTimeInterval(-1)
        let row = localDay.events([event])
        #expect(row.contains("全天样例") && !row.contains(" 至 "))

        func item(_ title: String, _ day: Int?) -> EKReminder {
            let reminder = EKReminder(eventStore: store)
            reminder.title = title
            if let day { reminder.dueDateComponents = DateComponents(year: 2026, month: 3, day: day) }
            return reminder
        }
        let done = item("已完成", 7)
        done.isCompleted = true
        let records = [done, item("昨天", 7), item("当天", 8), item("明天", 9), item("无日期", nil)]
        for (filter, expected) in [("overdue", "昨天"), ("undated", "无日期"), ("range", "当天")] {
            let request = try AgendaQuery(["filter": .string(filter)], reminders: true, now: now, zone: zone)
            let rows = request.reminders(records, now: now)
            #expect(rows.contains(expected) && !rows.contains("\n"))
        }
        #expect(throws: ExtensionError.self) {
            _ = try AgendaQuery(["start": .string("2026-02-30")], reminders: false)
        }

        let notices = AgendaNotice.reminders(records, calendar: query.calendar)
        #expect(notices.count == 3)
        let morning = query.calendar.date(bySettingHour: 9, minute: 0, second: 0, of: now)!
        let today = AgendaNotice.due(notices, now: morning, seen: [:])
        #expect(today.count == 1)
        #expect(today[0].text.contains("当天"))
        #expect(AgendaNotice.due(notices, now: morning.addingTimeInterval(-1), seen: [:]).isEmpty)
        #expect(AgendaNotice.due(notices, now: morning, seen: [today[0].key: today[0].expires]).isEmpty)

        let meeting = AgendaNotice(id: "meeting", title: "讨论", date: now, allDay: false, event: true, calendar: query.calendar)
        let task = AgendaNotice(id: "task", title: "交稿", date: now, allDay: false, event: false, calendar: query.calendar)
        #expect(AgendaNotice.due([meeting, task], now: now.addingTimeInterval(-300), seen: [:]).map(\.key) == [meeting.key])
        #expect(AgendaNotice.due([meeting, task], now: now, seen: [:]).count == 2)
        #expect(AgendaNotice.due([meeting, task], now: now.addingTimeInterval(300), seen: [:]).isEmpty)
    }

    @Test @MainActor func attendanceOfflineHolidayFallbackSnoozeAndSkip() throws {
        let db = try ChatStore(path: ":memory:")
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [OfflineURLProtocol.self]
        let session = URLSession(configuration: config)

        let reminder = try AttendanceReminder(store: db, session: session)
        let shift = try AttendanceShift(start: "09:00", end: "18:00")
        func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso + "+08:00")! }

        for invalid in ["", "24:00", "09:60", "aa:00", "09:0"] {
            #expect(throws: ExtensionError.self) {
                _ = try AttendanceShift(start: invalid, end: "18:00")
            }
        }

        try reminder.configure(shift, now: at("2026-01-01T08:00:00"))
        reminder.check(now: at("2026-01-01T18:00:00"))
        #expect(reminder.state.pending.isEmpty)

        reminder.check(now: at("2026-01-04T08:49:59"))
        #expect(reminder.state.pending.isEmpty)
        reminder.check(now: at("2026-01-04T08:50:00"))
        #expect(reminder.activePending(at: at("2026-01-04T08:50:00")).count == 1)

        let morning = reminder.state.pending[0]
        reminder.snooze(morning, minutes: 5, now: at("2026-01-04T08:50:00"))
        #expect(reminder.activePending(at: at("2026-01-04T08:54:59")).isEmpty)
        #expect(reminder.activePending(at: at("2026-01-04T08:55:00")).count == 1)

        reminder.skip(morning, now: at("2026-01-04T08:55:00"))
        #expect(reminder.state.pending.isEmpty)

        reminder.check(now: at("2026-02-14T08:55:00"))
        #expect(reminder.state.pending.count == 1)
        reminder.confirm(reminder.state.pending[0], now: at("2026-02-14T08:55:00"))
        reminder.check(now: at("2026-02-17T09:00:00"))
        #expect(reminder.state.pending.isEmpty)

        try reminder.configure(nil)

        let overnight = try AttendanceShift(start: "22:00", end: "06:00")
        let punches = AttendanceReminder.punches(for: at("2026-01-04T12:00:00"), shift: overnight)
        #expect(punches[1].trigger == at("2026-01-05T05:59:50"))
    }
}
