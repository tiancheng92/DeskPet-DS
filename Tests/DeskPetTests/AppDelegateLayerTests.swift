import Foundation
import CoreGraphics
import Testing
@testable import DeskPetCore

@Suite("App delegate layer")
struct AppDelegateLayerTests {
    @Test func fullScreenWindowMatchingFromSnapshots() {
        let screen = CGRect(x: 0, y: 0, width: 1512, height: 982)
        let row: [String: Any] = [
            kCGWindowOwnerPID as String: pid_t(123),
            kCGWindowLayer as String: 0,
            kCGWindowNumber as String: UInt32(77),
            kCGWindowBounds as String: CGRect(origin: .zero, size: screen.size).dictionaryRepresentation
        ]
        var smaller = row
        smaller[kCGWindowNumber as String] = UInt32(78)
        smaller[kCGWindowBounds as String] = CGRect(x: 0, y: 24, width: screen.width, height: screen.height - 24).dictionaryRepresentation
        var menuLevel = row
        menuLevel[kCGWindowLayer as String] = 24

        #expect(fullScreenDisplay(rows: [row], pid: 123, screens: [screen]) == screen)
        #expect(fullScreenDisplay(rows: [row], pid: 321, screens: [screen]) == nil)
        #expect(fullScreenDisplay(rows: [smaller], pid: 123, screens: [screen]) == nil)
        #expect(fullScreenDisplay(rows: [menuLevel], pid: 123, screens: [screen]) == nil)

        let match = matchFullScreenWindow(in: WindowInfo.list(from: [smaller, row] as NSArray), pid: 123, screens: [screen])
        #expect(match == FullScreenWindow(screen: screen, windowID: 77, bounds: CGRect(origin: .zero, size: screen.size)))
        #expect(matchFullScreenWindow(in: WindowInfo.list(from: [row]), pid: 123, screens: []) == nil)
    }

    @Test func desktopSummonQueriesWindowsOnlyForCompletedGesture() {
        var tracker = DesktopSummonTracker()
        let spot = CGPoint(x: 300, y: 200)
        var queries = 0
        func click(_ now: TimeInterval, empty: Bool) -> CGPoint? {
            tracker.recordDesktopClick(at: spot, now: now) {
                queries += 1
                return empty
            }
        }
        for i in 0..<4 { #expect(click(1 + Double(i) * 0.2, empty: true) == nil) }
        #expect(queries == 0)
        // The fifth click lands on a window: no summon, and no cooldown afterwards.
        #expect(click(1.8, empty: false) == nil)
        #expect(queries == 1)
        for i in 0..<4 { #expect(click(2 + Double(i) * 0.2, empty: true) == nil) }
        #expect(click(2.8, empty: true) == spot)
        #expect(queries == 2)
        // A successful summon still starts the cooldown.
        for i in 0..<5 { #expect(click(3 + Double(i) * 0.1, empty: true) == nil) }
        #expect(queries == 2)
    }
}

extension AppDelegateLayerTests {
    @Test func weatherRetryBackoffIsExponentialAndCapped() {
        #expect(WeatherWatch.retryDelay(afterFailures: 0) == 0)
        #expect(WeatherWatch.retryDelay(afterFailures: 1) == 30)
        #expect(WeatherWatch.retryDelay(afterFailures: 2) == 60)
        #expect(WeatherWatch.retryDelay(afterFailures: 5) == 480)
        #expect(WeatherWatch.retryDelay(afterFailures: 7) == 1800)
        #expect(WeatherWatch.retryDelay(afterFailures: 1000) == 1800)
    }
}

extension AgendaAndAttendanceTests {
    @Test func agendaSchedulesNextReadAtUpcomingTrigger() {
        let calendar = Calendar(identifier: .gregorian)
        let now = Date(timeIntervalSince1970: 1_800_000_000)
        let meeting = AgendaNotice(id: "m", title: "会议", date: now.addingTimeInterval(800), allDay: false, event: true, calendar: calendar)
        let todo = AgendaNotice(id: "t", title: "交稿", date: now.addingTimeInterval(400), allDay: false, event: false, calendar: calendar)
        let past = AgendaNotice(id: "p", title: "早会", date: now.addingTimeInterval(-60), allDay: false, event: true, calendar: calendar)
        // Events wake 5 minutes before they start, reminders at their due time; already-triggered notices are ignored.
        #expect(AgendaMonitor.nextCheck(after: now, notices: [meeting, past]) == now.addingTimeInterval(500))
        #expect(AgendaMonitor.nextCheck(after: now, notices: [meeting, todo, past]) == now.addingTimeInterval(400))
        // Nothing upcoming (or far away): fall back to the slow refresh.
        #expect(AgendaMonitor.nextCheck(after: now, notices: [past]) == now.addingTimeInterval(AgendaMonitor.fallbackRefresh))
        let later = AgendaNotice(id: "l", title: "晚会", date: now.addingTimeInterval(7200), allDay: false, event: true, calendar: calendar)
        #expect(AgendaMonitor.nextCheck(after: now, notices: [later]) == now.addingTimeInterval(AgendaMonitor.fallbackRefresh))
        #expect(AgendaMonitor.lookahead > AgendaMonitor.fallbackRefresh + 300)
    }
}
