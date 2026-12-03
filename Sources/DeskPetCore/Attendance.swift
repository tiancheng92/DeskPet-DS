import AppKit
import SwiftUI

struct AttendanceShift: Codable, Equatable, Sendable {
    let start: Int
    let end: Int

    init(start: String, end: String) throws {
        func minutes(_ text: String) throws -> Int {
            let parts = text.trimmingCharacters(in: .whitespaces).split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, (1...2).contains(parts[0].count), parts[1].count == 2,
                  parts.allSatisfy({ $0.allSatisfy { ("0"..."9").contains(String($0)) } }),
                  let h = Int(parts[0]), let m = Int(parts[1]), (0..<24).contains(h), (0..<60).contains(m)
            else { throw ExtensionError("请用 24 小时制填写两项时间，例如 09:00。") }
            return h * 60 + m
        }
        self.start = try minutes(start)
        self.end = try minutes(end)
        guard self.start != self.end else { throw ExtensionError("上班和下班时间不能相同。") }
    }

    static func time(_ minutes: Int) -> String { String(format: "%02d:%02d", minutes / 60, minutes % 60) }
}

struct Punch: Codable, Identifiable, Equatable, Sendable {
    let shiftDay: String
    let leaving: Bool
    let at: Date
    var snoozedUntil: Date?
    var id: String { shiftDay + (leaving ? ".end" : ".start") }
    var trigger: Date { at.addingTimeInterval(leaving ? -10 : -600) }
    private static let arrivals = [
        "打上班卡啦！本鲸要点名了。",
        "笔借你，先把上班卡打了。",
        "上班卡打了吗？本鲸替你盯着钟呢。",
        "先打上班卡，本鲸再给你让座。",
        "上班卡！差点只顾着记早饭了。",
        "本鲸到岗了，你的上班卡呢？"
    ]
    private static let departures = [
        "先打下班卡！饭给你留着呢。",
        "下班卡打了没？本鲸都端上碗了。",
        "尾巴收好了，下班卡别落下。",
        "本鲸数到三，记得打下班卡。",
        "先打下班卡，再说晚饭吃什么。",
        "碗都摆好了，就差你的下班卡。"
    ]
    private(set) var line: String?
    private var lines: [String] { leaving ? Self.departures : Self.arrivals }
    var title: String { line ?? lines[0] }

    mutating func chooseLine() { line = lines.randomElement() }
}

struct HolidayYear: Codable, Sendable {
    struct Day: Codable, Sendable { let date: String; let isOffDay: Bool }
    let year: Int
    let papers: [String]
    let days: [Day]

    // Built-in offline fallback for 2026 China statutory holidays & adjusted workdays (State Council 2026 schedule).
    static let bundled: [Int: HolidayYear] = [
        2026: HolidayYear(year: 2026, papers: ["bundled-2026"], days: [
            // 元旦：1/1-1/3 放假，1/4(周日) 补班
            Day(date: "2026-01-01", isOffDay: true), Day(date: "2026-01-02", isOffDay: true), Day(date: "2026-01-03", isOffDay: true),
            Day(date: "2026-01-04", isOffDay: false),
            // 春节：2/15-2/23 放假，2/14(周六)、2/28(周六) 补班
            Day(date: "2026-02-14", isOffDay: false),
            Day(date: "2026-02-15", isOffDay: true), Day(date: "2026-02-16", isOffDay: true), Day(date: "2026-02-17", isOffDay: true),
            Day(date: "2026-02-18", isOffDay: true), Day(date: "2026-02-19", isOffDay: true), Day(date: "2026-02-20", isOffDay: true),
            Day(date: "2026-02-21", isOffDay: true), Day(date: "2026-02-22", isOffDay: true), Day(date: "2026-02-23", isOffDay: true),
            Day(date: "2026-02-28", isOffDay: false),
            // 清明节：4/4-4/6 放假
            Day(date: "2026-04-04", isOffDay: true), Day(date: "2026-04-05", isOffDay: true), Day(date: "2026-04-06", isOffDay: true),
            // 劳动节：5/1-5/5 放假，5/9(周六) 补班
            Day(date: "2026-05-01", isOffDay: true), Day(date: "2026-05-02", isOffDay: true), Day(date: "2026-05-03", isOffDay: true),
            Day(date: "2026-05-04", isOffDay: true), Day(date: "2026-05-05", isOffDay: true),
            Day(date: "2026-05-09", isOffDay: false),
            // 端午节：6/19-6/21 放假
            Day(date: "2026-06-19", isOffDay: true), Day(date: "2026-06-20", isOffDay: true), Day(date: "2026-06-21", isOffDay: true),
            // 中秋节：9/25-9/27 放假
            Day(date: "2026-09-25", isOffDay: true), Day(date: "2026-09-26", isOffDay: true), Day(date: "2026-09-27", isOffDay: true),
            // 国庆节：10/1-10/7 放假，9/20(周日)、10/10(周六) 补班
            Day(date: "2026-09-20", isOffDay: false),
            Day(date: "2026-10-01", isOffDay: true), Day(date: "2026-10-02", isOffDay: true), Day(date: "2026-10-03", isOffDay: true),
            Day(date: "2026-10-04", isOffDay: true), Day(date: "2026-10-05", isOffDay: true), Day(date: "2026-10-06", isOffDay: true),
            Day(date: "2026-10-07", isOffDay: true),
            Day(date: "2026-10-10", isOffDay: false)
        ])
    ]
}

private final class PunchOverlayPanel: NSPanel {
    var onEscape: (() -> Void)?
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 53,
           event.modifierFlags.intersection([.command, .control, .option, .shift]).isEmpty {
            onEscape?()
            return
        }
        super.sendEvent(event)
    }
}

@MainActor
final class AttendanceReminder: ObservableObject {
    static let calendar: Calendar = {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }()

    struct State: Codable, Sendable {
        var shift: AttendanceShift?
        var since = Date.distantPast
        var pending: [Punch] = []
        var lastStart = ""
        var lastEnd = ""
    }

    @Published private(set) var state: State
    @Published private(set) var status = ""
    @Published var isEditingShift = false
    @Published var shiftStartInput = "09:00"
    @Published var shiftEndInput = "18:00"
    @Published var shiftEditError = ""
    var onAlert: (() -> Void)?
    private let store: ChatStore
    private let session: URLSession
    private var years: [Int: HolidayYear] = [:]
    private var unpublished = Set<Int>()
    private var refreshing = Set<Int>()
    private var retryAfter: [Int: Date] = [:]
    private var timer: Timer?
    private var panel: PunchOverlayPanel?

    init(store: ChatStore, session: URLSession = .shared) throws {
        self.store = store
        self.session = session
        state = try store.setting("attendance.v1").map { try JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    private func save(_ next: State) throws {
        try store.set(JSONEncoder().encode(next), for: "attendance.v1")
        state = next
    }

    func activePending(at now: Date = Date()) -> [Punch] {
        state.pending.filter { ($0.snoozedUntil ?? .distantPast) <= now }
    }

    func configure(_ shift: AttendanceShift?, now: Date = Date()) throws {
        var next = state
        next.shift = shift
        next.since = now
        if shift == nil { next.pending = [] }
        try save(next)
        check(now: now)
    }

    func confirm(_ punch: Punch, now: Date = Date()) {
        var next = state
        next.pending.removeAll { $0.id == punch.id }
        do { try save(next); present(now: now) }
        catch { status = "打卡确认保存失败：" + error.localizedDescription }
    }

    func skip(_ punch: Punch, now: Date = Date()) {
        confirm(punch, now: now)
    }

    func snooze(_ punch: Punch, minutes: Int = 5, now: Date = Date()) {
        var next = state
        let until = now.addingTimeInterval(Double(minutes * 60))
        if let index = next.pending.firstIndex(where: { $0.id == punch.id }) {
            next.pending[index].snoozedUntil = until
        }
        do {
            try save(next)
            check(now: now)
        } catch {
            status = "稍后提醒保存失败：" + error.localizedDescription
        }
    }

    func snoozeAllVisible(minutes: Int = 5, now: Date = Date()) {
        let visibleIDs = Set(activePending(at: now).map(\.id))
        guard !visibleIDs.isEmpty else { return }
        var next = state
        let until = now.addingTimeInterval(Double(minutes * 60))
        for i in next.pending.indices where visibleIDs.contains(next.pending[i].id) {
            next.pending[i].snoozedUntil = until
        }
        do {
            try save(next)
            check(now: now)
        } catch {
            status = "稍后提醒保存失败：" + error.localizedDescription
        }
    }

    static func punches(for day: Date, shift: AttendanceShift) -> [Punch] {
        let midnight = calendar.startOfDay(for: day)
        let c = calendar.dateComponents([.year, .month, .day], from: midnight)
        let key = String(format: "%04d-%02d-%02d", c.year!, c.month!, c.day!)
        let end = shift.end + (shift.end < shift.start ? 1440 : 0)
        return [Punch(shiftDay: key, leaving: false, at: midnight.addingTimeInterval(Double(shift.start * 60))),
                Punch(shiftDay: key, leaving: true, at: midnight.addingTimeInterval(Double(end * 60)))]
    }

    private func loadYear(_ year: Int, now: Date) {
        if years[year] == nil {
            if let data = try? store.setting("attendance.calendar.\(year)"),
               let cached = try? JSONDecoder().decode(HolidayYear.self, from: data), cached.year == year {
                years[year] = cached
            } else if let bundled = HolidayYear.bundled[year] {
                years[year] = bundled
            }
        }
        guard now >= retryAfter[year, default: .distantPast], refreshing.insert(year).inserted else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            defer { refreshing.remove(year); check() }
            let url = URL(string: "https://cdn.jsdelivr.net/gh/NateScarlet/holiday-cn@master/\(year).json")!
            do {
                let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 10))
                let code = (response as? HTTPURLResponse)?.statusCode
                if code == 404 {
                    unpublished.insert(year)
                    retryAfter[year] = Date().addingTimeInterval(3600)
                    return
                }
                guard code == 200 else { throw URLError(.badServerResponse) }
                let file = try JSONDecoder().decode(HolidayYear.self, from: data)
                guard file.year == year, !file.papers.isEmpty, !file.days.isEmpty else { throw URLError(.cannotParseResponse) }
                try store.set(data, for: "attendance.calendar.\(year)")
                years[year] = file
                unpublished.remove(year)
                retryAfter[year] = Date().addingTimeInterval(86400)
            } catch {
                retryAfter[year] = Date().addingTimeInterval(300)
            }
        }
    }

    private func workday(_ day: Date, key: String, now: Date) -> Bool? {
        let c = Self.calendar.dateComponents([.year, .month, .weekday], from: day)
        let year = c.year!
        loadYear(year, now: now)
        if c.month == 12 {
            loadYear(year + 1, now: now)
            if let override = years[year + 1]?.days.first(where: { $0.date == key }) { return !override.isOffDay }
            guard years[year + 1] != nil || unpublished.contains(year + 1) else {
                // Fall back to current year's table / weekday if next year's schedule hasn't loaded yet.
                if let file = years[year], let override = file.days.first(where: { $0.date == key }) { return !override.isOffDay }
                return years[year] != nil ? (c.weekday != 1 && c.weekday != 7) : nil
            }
        }
        guard let file = years[year] else { return nil }
        if let override = file.days.first(where: { $0.date == key }) { return !override.isOffDay }
        return c.weekday != 1 && c.weekday != 7
    }

    func check(now: Date = Date()) {
        timer?.invalidate()
        guard let shift = state.shift else { status = ""; present(now: now); return }
        let calendar = Self.calendar
        let today = calendar.startOfDay(for: now)
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: today)!
        var nextCheck = tomorrow
        var missing = false
        var next = state
        for offset in -1...1 {
            let day = calendar.date(byAdding: .day, value: offset, to: today)!
            for var punch in Self.punches(for: day, shift: shift) {
                guard punch.at >= max(today, state.since), (punch.trigger < tomorrow),
                      punch.shiftDay > (punch.leaving ? next.lastEnd : next.lastStart) else { continue }
                guard let working = workday(day, key: punch.shiftDay, now: now) else { missing = true; continue }
                guard working else { continue }
                if punch.trigger > now { nextCheck = min(nextCheck, punch.trigger); continue }
                punch.chooseLine()
                next.pending.append(punch)
                if punch.leaving { next.lastEnd = punch.shiftDay } else { next.lastStart = punch.shiftDay }
            }
        }
        for punch in next.pending {
            if let snooze = punch.snoozedUntil, snooze > now {
                nextCheck = min(nextCheck, snooze)
            }
        }
        status = missing ? (refreshing.isEmpty ? "工作日日历暂不可用，将自动重试。" : "正在查询工作日日历…") : ""
        if next.pending != state.pending {
            do { try save(next) }
            catch { status = "保存打卡提醒失败：" + error.localizedDescription; nextCheck = min(nextCheck, now.addingTimeInterval(10)) }
        }
        present(now: now)
        if missing { nextCheck = min(nextCheck, now.addingTimeInterval(60)) }
        let alarm = Timer(fire: nextCheck, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor [weak self] in self?.check() }
        }
        timer = alarm
        RunLoop.main.add(alarm, forMode: .common)
    }

    private func present(now: Date = Date()) {
        let visible = activePending(at: now)
        guard !visible.isEmpty else { panel?.orderOut(nil); panel = nil; return }
        if panel == nil {
            let window = PunchOverlayPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
            window.title = "打卡提醒"
            window.isReleasedWhenClosed = false
            window.hidesOnDeactivate = false
            window.worksWhenModal = true
            window.level = .screenSaver
            window.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            window.isOpaque = false
            window.backgroundColor = .clear
            window.hasShadow = true
            window.onEscape = { [weak self] in self?.snoozeAllVisible(minutes: 5) }
            window.contentView = NSHostingView(rootView: PunchClock(reminder: self))
            panel = window
            onAlert?()
        }
        guard let panel else { return }
        let screen = NSScreen.screens.first { $0.frame.contains(NSEvent.mouseLocation) } ?? NSScreen.main
        if let area = screen?.visibleFrame {
            let width = min(900, max(640, area.width * 0.62), area.width - 24)
            let height = min(area.height - 24, width * 0.31 + CGFloat(min(3, visible.count)) * 102 + 30)
            let size = CGSize(width: width, height: height)
            panel.setFrame(CGRect(x: area.midX - size.width / 2, y: area.midY - size.height / 2, width: size.width, height: size.height), display: true)
        }
        panel.orderFrontRegardless()
    }
}

private struct PunchTide: NSViewRepresentable {
    func makeNSView(context: Context) -> RollingTide { RollingTide(wavelength: 660, depth: 16, period: 9) }
    func updateNSView(_ view: RollingTide, context: Context) {}
}

private struct PunchClock: View {
    @ObservedObject var reminder: AttendanceReminder
    private static let clock: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = AttendanceReminder.calendar.timeZone
        f.dateFormat = "HH:mm:ss"
        return f
    }()
    private static func candy(_ size: CGFloat) -> Font {
        Font(NSFontManager.shared.convert(.speechBubbleText, toSize: size))
    }

    private static func portrait(_ action: Activity, frame: Int) -> NSImage? {
        guard let clip = try? Clip(action), let picture = clip.image(at: frame),
              let crop = picture.cropping(to: CGRect(x: 156, y: 0, width: 456, height: 420)) else {
            return Bundle.main.image(forResource: "AppIcon")
        }
        return NSImage(cgImage: crop, size: CGSize(width: crop.width, height: crop.height))
    }
    private static let morning = portrait(.archiving, frame: 48)
    private static let evening = portrait(.rice, frame: 22)

    var body: some View {
        let visible = reminder.activePending()
        GeometryReader { geo in
            let width = geo.size.width
            let hero = min(width * 0.31, geo.size.height * 0.7)
            VStack(spacing: 0) {
                ZStack {
                    PunchTide().allowsHitTesting(false).accessibilityHidden(true)
                    HStack(spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label("北京时间", systemImage: "clock").font(Self.candy(18))
                                .foregroundStyle(.white.opacity(0.85))
                            TimelineView(.periodic(from: .now, by: 1)) { tick in
                                Text(Self.clock.string(from: tick.date)).font(Self.candy(width * 0.106))
                                    .lineLimit(1).minimumScaleFactor(0.65).foregroundStyle(.white)
                            }
                        }
                        Spacer(minLength: 0)
                        if let portrait = visible.last?.leaving == true ? Self.evening : Self.morning {
                            Image(nsImage: portrait).resizable().scaledToFit()
                                .frame(width: width * 0.29, height: hero * 0.94)
                                .background(Circle().fill(Color(nsColor: ChatPalette.sky)).padding(hero * 0.07))
                                .accessibilityHidden(true)
                        }
                    }.padding(.horizontal, width * 0.045).padding(.bottom, 10)
                }.frame(height: hero)
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(visible) { punch in
                            HStack(spacing: 12) {
                                VStack(alignment: .leading, spacing: 6) {
                                    Text(punch.title).font(Self.candy(28))
                                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                                    Text(punch.shiftDay + " 班次 · " + String(Self.clock.string(from: punch.at).prefix(5)))
                                        .font(Self.candy(16)).foregroundStyle(.secondary)
                                }
                                Spacer()
                                Button { reminder.snooze(punch, minutes: 5) } label: {
                                    Text("稍后 5 分钟")
                                        .font(Self.candy(16)).padding(.horizontal, 12).frame(height: 40)
                                        .foregroundStyle(Color(nsColor: ChatPalette.ink))
                                        .background(Color(nsColor: ChatPalette.sky), in: Capsule())
                                }.buttonStyle(.plain).help("5 分钟后再提醒（也可按 Esc）")
                                Button { reminder.skip(punch) } label: {
                                    Text("今日跳过")
                                        .font(Self.candy(16)).padding(.horizontal, 12).frame(height: 40)
                                        .foregroundStyle(.secondary)
                                        .background(Color(nsColor: ChatPalette.paper), in: Capsule())
                                }.buttonStyle(.plain).help("请假或今日无需本次打卡")
                                Button { reminder.confirm(punch) } label: {
                                    Label("我已打卡", systemImage: "checkmark.circle.fill")
                                        .font(Self.candy(20)).padding(.horizontal, 18).frame(height: 46)
                                        .foregroundStyle(.white).background(Color(nsColor: ChatPalette.ocean), in: Capsule())
                                }.buttonStyle(.plain)
                            }.frame(minHeight: 102)
                        }
                    }.padding(.horizontal, width * 0.045)
                }
                if !reminder.status.isEmpty { Text(reminder.status).font(Self.candy(14)).padding(.bottom, 4) }
            }.background(Color(nsColor: ChatPalette.rice))
        }.clipShape(RoundedRectangle(cornerRadius: 28))
        .overlay { RoundedRectangle(cornerRadius: 28).strokeBorder(Color(nsColor: ChatPalette.seam), lineWidth: 1) }
    }
}

struct AttendanceSettings: View {
    @ObservedObject var reminder: AttendanceReminder
    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Toggle("打卡提醒", isOn: Binding(get: { reminder.state.shift != nil || reminder.isEditingShift }, set: { enabled in
                    if enabled { beginEdit() }
                    else {
                        reminder.isEditingShift = false
                        reminder.shiftEditError = ""
                        do { try reminder.configure(nil) } catch { PetToast.shared.show(error.localizedDescription, isError: true) }
                    }
                })).toggleStyle(.switch).accessibilityLabel("打卡提醒")
                Spacer()
                if let shift = reminder.state.shift, !reminder.isEditingShift {
                    Text(AttendanceShift.time(shift.start) + " – " + AttendanceShift.time(shift.end) + "（北京时间）")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                    Button("修改时间") { beginEdit() }
                        .controlSize(.small)
                }
            }
            if reminder.isEditingShift {
                VStack(alignment: .leading, spacing: 8) {
                    Text("按北京时间填写。工作日上班前 10 分钟、下班前 10 秒提醒，含调休补班与离线节假日兜底。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    HStack(spacing: 10) {
                        HStack(spacing: 6) {
                            Text("上班").font(.caption).foregroundStyle(.secondary)
                            TextField("09:00", text: $reminder.shiftStartInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 13).monospacedDigit())
                                .frame(width: 78)
                                .accessibilityLabel("上班时间")
                        }
                        HStack(spacing: 6) {
                            Text("下班").font(.caption).foregroundStyle(.secondary)
                            TextField("18:00", text: $reminder.shiftEndInput)
                                .textFieldStyle(.roundedBorder)
                                .font(.system(size: 13).monospacedDigit())
                                .frame(width: 78)
                                .accessibilityLabel("下班时间")
                        }
                        Spacer()
                        Button("取消") {
                            reminder.isEditingShift = false
                            reminder.shiftEditError = ""
                        }
                        .controlSize(.small)
                        Button("保存") { saveEdit() }
                            .buttonStyle(.borderedProminent)
                            .tint(Color(nsColor: ChatPalette.ocean))
                            .controlSize(.small)
                    }
                    if !reminder.shiftEditError.isEmpty {
                        Text(reminder.shiftEditError)
                            .font(.caption)
                            .foregroundStyle(.red)
                    }
                }
                .padding(10)
                .background(Color(nsColor: ChatPalette.codePaper).opacity(0.75), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color(nsColor: ChatPalette.seam).opacity(0.8), lineWidth: 1)
                        .allowsHitTesting(false)
                }
            }
            if !reminder.status.isEmpty { Text(reminder.status).font(.caption).foregroundStyle(.secondary) }
        }
    }

    private func beginEdit() {
        let shift = reminder.state.shift
        reminder.shiftStartInput = shift.map { AttendanceShift.time($0.start) } ?? "09:00"
        reminder.shiftEndInput = shift.map { AttendanceShift.time($0.end) } ?? "18:00"
        reminder.shiftEditError = ""
        reminder.isEditingShift = true
    }

    private func saveEdit() {
        do {
            try reminder.configure(AttendanceShift(start: reminder.shiftStartInput, end: reminder.shiftEndInput))
            reminder.shiftEditError = ""
            reminder.isEditingShift = false
            PetToast.shared.show("已保存打卡提醒时间", symbol: "clock.badge.checkmark")
        } catch {
            reminder.shiftEditError = error.localizedDescription
        }
    }
}
