import AppKit
import CoreGraphics

enum BilibiliScript {
    /// Minimal browser-DOM snippet injected into Chrome's bilibili.com tab via Chrome's Apple Event `execute javascript`.
    /// Runs inside Chrome's page context so it can read PiP/mini-player coordinates and use the user's logged-in Bilibili cookies.
    static let pageScript = #"""
    function currentSubtitle(mode = 'availability', allowInline = false) {
        if (location.origin !== 'https://www.bilibili.com') return ''
        const pip = globalThis.documentPictureInPicture?.window
        const mini = allowInline && !document.hidden && document.querySelector('.bpx-player-container[data-screen="mini"]')
        let rect
        let video = document.pictureInPictureElement
        let kind = 'native'
        if (!video && pip && !pip.closed) {
            video = pip.document.querySelector('video') || document.querySelector('.bpx-player-video-wrap video')
            rect = [pip.screenX, pip.screenY, pip.outerWidth, pip.outerHeight]
            kind = 'document'
        } else if (!video && mini) {
            video = mini.querySelector('video')
            const box = mini.getBoundingClientRect()
            if (!mini.checkVisibility() || box.width <= 0 || box.height <= 0 ||
                box.bottom <= 0 || box.top >= innerHeight || box.right <= 0 || box.left >= innerWidth) return ''
            const zoom = outerWidth / innerWidth
            rect = [screenX + box.left * zoom, screenY + outerHeight - (innerHeight - box.top) * zoom,
                box.width * zoom, box.height * zoom]
            kind = 'mini'
        } else if (!video && mode === 'summary' && allowInline && !document.hidden) {
            video = document.querySelector('.bpx-player-video-wrap video')
            kind = 'page'
        }
        if (!video) return ''
        const state = {video:currentRoute(), kind, rect}
        if (mode === 'geometry') return JSON.stringify(state)
        const route = currentRoute()
        const id = /^\/video\/(BV[a-zA-Z0-9]+|av\d+)(?:\/|$)/i.exec(location.pathname)?.[1]
        async function download() {
            const query = new URLSearchParams(id.startsWith('BV') ? {bvid:id} : {aid:id.slice(2)})
            const get = async path => {
                const response = await fetch('https://api.bilibili.com' + path, {credentials:'include', signal:AbortSignal.timeout(8000)})
                if (!response.ok) throw Error('metadata')
                const payload = await response.json()
                if (payload.code !== 0) throw Error('metadata')
                return payload.data
            }
            const info = await get('/x/web-interface/view?' + query)
            const part = Number(new URLSearchParams(location.search).get('p') || 1)
            const cid = info.pages?.find(page => page.page === part)?.cid
            if (!cid || route !== currentRoute()) return []
            query.set('cid', cid)
            const data = await get('/x/player/wbi/v2?' + query)
            if (String(data.cid) !== String(cid) || String(data.aid) !== String(info.aid)) return []
            const tracks = (data.subtitle?.subtitles || []).filter(track => track.subtitle_url)
            const track = tracks.find(track => /^zh/i.test(track.lan)) || tracks.find(track => /zh/i.test(track.lan)) || tracks[0]
            if (!track) return []
            const url = new URL(track.subtitle_url, location.href)
            if (url.protocol === 'http:') url.protocol = 'https:'
            if (url.protocol !== 'https:' || !/(^|\.)(hdslb|bilibili)\.com$/.test(url.hostname)) return []
            const response = await fetch(url, {credentials:'omit', signal:AbortSignal.timeout(8000)})
            if (!response.ok) throw Error('subtitle')
            const {body} = await response.json()
            return Array.isArray(body) ? body.filter(cue => Number.isFinite(cue.from) && Number.isFinite(cue.to) && typeof cue.content === 'string') : []
        }
        function currentRoute() {
            return location.pathname + '?' + (new URLSearchParams(location.search).get('p') || '1')
        }
        const key = Symbol.for('lab.deskpet.whale.subtitles')
        let cache = video[key]
        if (id && (!cache || cache.route !== route || Date.now() >= cache.retry)) {
            cache = {route, lines:[], pending:true, retry:Infinity}
            if (!video[key]) video.addEventListener('leavepictureinpicture', () => { delete video[key] }, {once:true})
            video[key] = cache
            download().then(lines => {
                cache.lines = lines
                if (!lines.length) cache.retry = Date.now() + 300000
            }).catch(() => { cache.retry = Date.now() + 60000 }).finally(() => { cache.pending = false })
        }
        if (mode === 'summary') {
            let lines = cache?.lines?.map(line => line.content) || []
            if (!lines.length) {
                const track = Array.from(video.textTracks).find(t => ['subtitles','captions'].includes(t.kind) && t.cues?.length)
                lines = Array.from(track?.cues || [], cue => cue.text)
            }
            if (!lines.length) return JSON.stringify({...state, loading:cache?.pending === true})
            const full = lines.join('\n')
            if (full.length <= 24000) return JSON.stringify({...state, transcript:full})
            const count = Math.min(160, lines.length)
            const excerpt = Array.from({length:count}, (_, i) => lines[Math.floor(i * (lines.length-1) / Math.max(1,count-1))].slice(0,140))
            return JSON.stringify({...state, transcript:excerpt.join('\n'), sampled:true})
        }
        const ready = !!cache?.lines.length || Array.from(video.textTracks).some(track =>
            ['subtitles','captions'].includes(track.kind) && track.cues?.length)
        return JSON.stringify({...state, ready})
    }
    """#

    /// Returned by `invocation` when the page does not have this version of the helper yet.
    static let missingHelper = "__deskpet_install__"

    /// Versioned so a page that still holds an older helper (from a previous app build) gets the current one.
    static let helperKey: String = {
        var hash: UInt64 = 0xcbf2_9ce4_8422_2325 // FNV-1a
        for byte in pageScript.utf8 {
            hash = (hash ^ UInt64(byte)) &* 0x100_0000_01b3
        }
        return "lab.deskpet.whale.page." + String(hash, radix: 16)
    }()

    /// Defines the page helper once per page (it survives bilibili's in-page navigation) instead of resending ~5 KB per poll.
    static let installScript = "globalThis[Symbol.for('\(helperKey)')]=(\(pageScript));'installed'"

    /// Small per-poll call; answers `missingHelper` until `installScript` has run in this page.
    static func invocation(mode: String, inline: Bool) -> String {
        let safeMode = ["summary", "geometry", "availability"].contains(mode) ? mode : "geometry"
        return "(()=>{const f=globalThis[Symbol.for('\(helperKey)')];return typeof f==='function'?f('\(safeMode)',\(inline)):'\(missingHelper)'})()"
    }

    /// In-process AppleScript handler compiled once lazily and invoked via Apple Event subroutine dispatch (zero `osascript` subprocess spawns).
    static let chromeBridgeSource = #"""
    on sampleChrome(jsInlineTrue, jsInlineFalse, jsInstall, chromeVisible, hasNative, allowChromeFallback)
        with timeout of 8 seconds
            if application id "com.google.Chrome" is not running then return ""
            tell application id "com.google.Chrome"
                set winList to every window
                set winCount to count of winList
                if winCount is 0 then return ""
                set frontID to id of item 1 of winList
                set normalWins to (every window whose mode is "normal")
                set normalCount to count of normalWins
                set inlineResult to ""
                repeat with w in normalWins
                    set isFront to ((id of w) is frontID) and chromeVisible
                    set activeID to -1
                    if isFront then
                        try
                            set activeID to id of active tab of w
                        end try
                    end if
                    set bTabs to (every tab of w whose URL starts with "https://www.bilibili.com/")
                    repeat with t in bTabs
                        if isFront and ((id of t) is activeID) then
                            set jsCode to jsInlineTrue
                        else
                            set jsCode to jsInlineFalse
                        end if
                        set res to execute t javascript jsCode
                        if res is "__deskpet_install__" then
                            execute t javascript jsInstall
                            set res to execute t javascript jsCode
                        end if
                        if res is not missing value and res is not "" then
                            if res contains "\"kind\":\"native\"" or res contains "\"kind\":\"document\"" then
                                return res
                            end if
                            set inlineResult to res
                        end if
                    end repeat
                end repeat
                if inlineResult is not "" then return inlineResult
                if hasNative and allowChromeFallback and normalCount > 0 and normalCount is winCount then
                    return "{\"video\":\"\",\"kind\":\"chrome\"}"
                end if
                return ""
            end tell
        end timeout
    end sampleChrome
    """#
}

/// Serializes in-process `NSAppleScript` compilation and execution off the main thread.
private final class ChromeAppleScriptRunner: @unchecked Sendable {
    static let shared = ChromeAppleScriptRunner()
    private let queue = DispatchQueue(label: "lab.deskpet.chromewatch.applescript", qos: .utility)
    private var compiledScript: NSAppleScript?
    /// Built once; only forwarded to Chrome for tabs that do not have the helper yet.
    private lazy var installDescriptor = NSAppleEventDescriptor(string: BilibiliScript.installScript)

    private static let kASAppleScriptSuite: AEEventClass = 0x6173_6372 // 'ascr'
    private static let kASSubroutineEvent: AEEventID = 0x7073_6272     // 'psbr'
    private static let keyASSubroutineName: AEKeyword = 0x736e_616d    // 'snam'
    private static let keyDirectObject: AEKeyword = 0x2d2d_2d2d        // '----'

    func sample(mode: String, visible: Bool, native: Bool) async throws -> BiliCue? {
        let jsTrue = BilibiliScript.invocation(mode: mode, inline: true)
        let jsFalse = BilibiliScript.invocation(mode: mode, inline: false)
        let allowFallback = mode != "summary"

        return try await withCheckedThrowingContinuation { continuation in
            queue.async {
                do {
                    let result = try self.runSync(
                        jsTrue: jsTrue,
                        jsFalse: jsFalse,
                        visible: visible,
                        native: native,
                        allowFallback: allowFallback
                    )
                    continuation.resume(returning: result)
                } catch {
                    continuation.resume(throwing: error)
                }
            }
        }
    }

    private func runSync(jsTrue: String, jsFalse: String, visible: Bool, native: Bool, allowFallback: Bool) throws -> BiliCue? {
        if compiledScript == nil {
            guard let script = NSAppleScript(source: BilibiliScript.chromeBridgeSource) else {
                throw ExtensionError("无法初始化 Chrome 控制脚本。")
            }
            var compileError: NSDictionary?
            guard script.compileAndReturnError(&compileError) else {
                throw ExtensionError("请允许蓝色大肥鱼控制 Chrome，并在 Chrome 的「显示 → 开发者」中允许来自 Apple 事件的 JavaScript。")
            }
            compiledScript = script
        }
        guard let script = compiledScript else { return nil }

        let params = NSAppleEventDescriptor.list()
        params.insert(NSAppleEventDescriptor(string: jsTrue), at: 1)
        params.insert(NSAppleEventDescriptor(string: jsFalse), at: 2)
        params.insert(installDescriptor, at: 3)
        params.insert(NSAppleEventDescriptor(boolean: visible), at: 4)
        params.insert(NSAppleEventDescriptor(boolean: native), at: 5)
        params.insert(NSAppleEventDescriptor(boolean: allowFallback), at: 6)

        let event = NSAppleEventDescriptor.appleEvent(
            withEventClass: Self.kASAppleScriptSuite,
            eventID: Self.kASSubroutineEvent,
            targetDescriptor: NSAppleEventDescriptor.null(),
            returnID: AEReturnID(kAutoGenerateReturnID),
            transactionID: AETransactionID(kAnyTransactionID)
        )
        event.setParam(NSAppleEventDescriptor(string: "sampleChrome"), forKeyword: Self.keyASSubroutineName)
        event.setParam(params, forKeyword: Self.keyDirectObject)

        var errorInfo: NSDictionary?
        let reply = script.executeAppleEvent(event, error: &errorInfo)
        if errorInfo != nil {
            throw ExtensionError("请允许蓝色大肥鱼控制 Chrome，并在 Chrome 的「显示 → 开发者」中允许来自 Apple 事件的 JavaScript。")
        }
        guard let text = reply.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else {
            return nil
        }
        return try JSONDecoder().decode(BiliCue.self, from: Data(text.utf8))
    }
}

struct BiliCue: Decodable, Sendable {
    let video: String
    let kind: String
    let rect: [CGFloat]?
    let transcript: String?
    let ready: Bool?
    let sampled: Bool?
    let loading: Bool?

    func frame(desktopTop: CGFloat) -> CGRect? {
        guard let rect, rect.count == 4, rect.allSatisfy(\.isFinite), rect[2] > 0, rect[3] > 0 else { return nil }
        return CGRect(x: rect[0], y: desktopTop - rect[1] - rect[3], width: rect[2], height: rect[3])
    }
}

/// Chrome's running state, kept current from NSWorkspace launch/terminate notifications instead of
/// calling `runningApplications(withBundleIdentifier:)` on every watch cycle.
@MainActor
final class ChromeProcesses {
    nonisolated static let bundleID = "com.google.Chrome"
    static let shared = ChromeProcesses()
    private(set) var pids: Set<pid_t>
    var isRunning: Bool { !pids.isEmpty }
    private var tokens: [NSObjectProtocol] = []

    private init() {
        pids = Set(NSRunningApplication.runningApplications(withBundleIdentifier: Self.bundleID).map(\.processIdentifier))
        let center = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            tokens.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                guard let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == Self.bundleID else { return }
                let pid = app.processIdentifier
                let launched = note.name == NSWorkspace.didLaunchApplicationNotification
                MainActor.assumeIsolated {
                    if launched { self?.pids.insert(pid) } else { self?.pids.remove(pid) }
                }
            })
        }
    }

    static var isFrontmost: Bool {
        NSWorkspace.shared.frontmostApplication?.bundleIdentifier == bundleID
    }
}

@MainActor
final class ChromeWatch {
    enum Mode: String, Sendable { case off, pictureInPicture, withSubtitles }
    var mode: Mode = .off
    var enabled: Bool { mode != .off }
    var subtitles: Bool { mode == .withSubtitles }
    var nextPoll = Date.distantPast
    var nextRead = Date.distantPast
    private(set) var windowID: CGWindowID?
    private(set) var cue: BiliCue?
    private var revision = 0
    private var reading = false
    private var updated = Date.distantPast

    func reset(_ id: CGWindowID?) {
        revision += 1
        windowID = id
        cue = nil
        nextRead = .distantPast
    }

    nonisolated static func frame(in rows: [[String: Any]], pids: Set<pid_t>, desktopTop: CGFloat) -> (id: CGWindowID, rect: CGRect, layer: Int)? {
        frame(in: WindowInfo.list(from: rows), pids: pids, desktopTop: desktopTop)
    }

    nonisolated static func frame(in rows: [WindowInfo], pids: Set<pid_t>, desktopTop: CGFloat) -> (id: CGWindowID, rect: CGRect, layer: Int)? {
        for row in rows {
            guard pids.contains(row.pid), let title = row.name,
                  ["picture in picture", "picture-in-picture", "画中画", "畫中畫", "子母畫面"].contains(title.lowercased()),
                  row.layer > 0, row.id != kCGNullWindowID, !row.bounds.isEmpty else { continue }
            return (row.id, row.appKitFrame(desktopTop: desktopTop), row.layer)
        }
        return nil
    }

    func pollFrame(rows: [WindowInfo]) -> (id: CGWindowID, rect: CGRect, layer: Int)? {
        let pids = ChromeProcesses.shared.pids
        guard !pids.isEmpty, let top = NSScreen.screens.first?.frame.maxY else { return nil }
        return Self.frame(in: rows, pids: pids, desktopTop: top)
    }

    var acceptsNativeFrame: Bool {
        Date().timeIntervalSince(updated) < 4.5 && (cue?.kind == "native" || cue?.kind == "chrome")
    }

    var pageFrame: CGRect? {
        guard Date().timeIntervalSince(updated) < 4.5, let top = NSScreen.screens.first?.frame.maxY else { return nil }
        return cue?.frame(desktopTop: top)
    }

    static func sample(mode: String, native: Bool = false) async throws -> BiliCue? {
        guard ChromeProcesses.shared.isRunning else { return nil }
        try Task.checkCancellation()
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        let visible = front == ChromeProcesses.bundleID || front == Bundle.main.bundleIdentifier
        let cue = try await ChromeAppleScriptRunner.shared.sample(mode: mode, visible: visible, native: native)
        try Task.checkCancellation()
        return cue
    }

    func summary(for expected: String?, store: ChatStore?, generate: (String) async throws -> String) async throws -> (String, String) {
        guard subtitles else { throw ExtensionError("先在蓝色大肥鱼菜单里开启「读取 B 站字幕并自动总结」，再总结当前视频。") }
        if let expected, let saved = try store?.videoSummary(expected) { return (expected, saved) }
        let version = revision
        var route = expected
        for _ in 0..<8 {
            try Task.checkCancellation()
            let sample = try await Self.sample(mode: "summary")
            guard subtitles, revision == version else { throw ExtensionError("陪看窗口已切换，请重新总结当前视频。") }
            guard let sample else { throw ExtensionError("没有找到当前 B 站视频。请在 Chrome 打开视频或开启小窗后重试。") }
            if let route, route != sample.video { throw ExtensionError("视频已切换，请重新总结当前视频。") }
            if route == nil, let saved = try store?.videoSummary(sample.video) { return (sample.video, saved) }
            route = sample.video
            if let transcript = sample.transcript, !transcript.isEmpty {
                let source = sample.sampled == true ? "从整条长视频字幕均匀抽取的片段" : "当前视频整条字幕"
                return (sample.video, try await generate(source + "：\n" + transcript))
            }
            guard sample.loading == true else { throw ExtensionError("当前 B 站视频没有可读取的整条字幕。请检查该视频的字幕轨和 Chrome 中的 B 站登录状态。") }
            try await Task.sleep(nanoseconds: 750_000_000)
        }
        throw ExtensionError("视频字幕仍在加载，稍后可以重试。")
    }

    /// Seconds until the next `execute javascript` round. Fast (1–2.8 s) only while something on screen can move:
    /// Chrome is frontmost (inline mini player), a native PiP window exists, or the last cue was a mini/document/native
    /// player. Otherwise Chrome is in the background with nothing to follow, so back off to 12 s.
    nonisolated static func pollInterval(kind: String?, ready: Bool?, alreadySummarized: Bool, chromeFrontmost: Bool, hasPiPWindow: Bool) -> TimeInterval {
        let following = kind == "mini" || kind == "document" || kind == "native"
        guard chromeFrontmost || hasPiPWindow || following else { return 12 }
        guard let kind else { return 2.8 }
        if kind == "mini" || kind == "document" { return 1.0 }
        return alreadySummarized || ready == true ? 2.5 : 1.0
    }

    /// Adaptive polling interval reduces Apple Event IPC with Chrome when idle or already summarized.
    func readPlayer(alreadySummarized: Bool, completion: @escaping @MainActor (Bool) -> Void) {
        guard !reading, Date() >= nextRead else { return }
        let version = revision
        let mode = subtitles ? "availability" : "geometry"
        reading = true
        Task { @MainActor in
            defer { reading = false }
            do {
                let sample = try await Self.sample(mode: mode, native: windowID != nil)
                guard version == revision, enabled else { return }
                cue = sample
                updated = Date()
                let interval = Self.pollInterval(kind: sample?.kind, ready: sample?.ready, alreadySummarized: alreadySummarized,
                                                 chromeFrontmost: ChromeProcesses.isFrontmost, hasPiPWindow: windowID != nil)
                nextRead = Date().addingTimeInterval(interval)
                completion(false)
            } catch {
                guard version == revision else { return }
                cue = nil
                nextRead = Date().addingTimeInterval(15)
                completion(true)
            }
        }
    }
}

extension DeskPet {
    @objc func toggleWatch() {
        if !watch.enabled && !CGPreflightScreenCaptureAccess() && !CGRequestScreenCaptureAccess() {
            if PetDialog.confirm(
                title: "需要屏幕录制权限",
                message: "请在「系统设置 → 隐私与安全性 → 屏幕录制」中勾选蓝色大肥鱼，以便读取 Chrome 画中画窗口名称，授权后重新打开即可生效。",
                confirmTitle: "打开系统设置",
                cancelTitle: "稍后再说",
                symbol: "record.circle"
            ), let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
                NSWorkspace.shared.open(url)
            }
            return
        }
        changeWatchMode(watch.enabled ? .off : .withSubtitles)
    }

    @objc func toggleSubtitles() {
        if !watch.enabled { toggleWatch(); return }
        changeWatchMode(watch.subtitles ? .pictureInPicture : .withSubtitles)
    }

    private func changeWatchMode(_ mode: ChromeWatch.Mode) {
        applyWatchMode(mode)
        do { try store?.set(Data(mode.rawValue.utf8), for: "watch.mode") }
        catch { reportStoreError(error) }
    }

    func applyWatchMode(_ mode: ChromeWatch.Mode) {
        let stoppingSubtitles = watch.subtitles && mode != .withSubtitles
        watch.mode = mode
        watchItem.state = watch.enabled ? .on : .off
        watchItem.toolTip = nil
        subtitlesItem.state = watch.subtitles ? .on : .off
        subtitlesItem.title = "读取 B 站字幕并自动总结"
        watch.reset(watch.enabled ? watch.windowID : nil)
        watch.nextPoll = .distantPast
        watchQuery.invalidate()
        if stoppingSubtitles && unprompted { cancelRequest() }
        if !watch.enabled { pet.follow(nil, on: .zero) }
        syncChatReminders()
    }

    func bestScreen(for frame: CGRect) -> NSScreen? {
        var best: NSScreen?
        var bestArea: CGFloat = 0
        for screen in NSScreen.screens {
            let hit = screen.frame.intersection(frame)
            if hit.isNull { continue }
            let area = hit.width * hit.height
            if area > bestArea {
                bestArea = area
                best = screen
            }
        }
        return best
    }

    private func activeCompanionCandidate(rows: [WindowInfo]) -> WindowCandidate? {
        guard let companion = library?.companion, companion.enabled else {
            windowPerch.activeCompanionPID = nil
            return nil
        }
        let selfPID = ProcessInfo.processInfo.processIdentifier
        if let front = NSWorkspace.shared.frontmostApplication {
            if front.processIdentifier == selfPID {
                if let pid = windowPerch.activeCompanionPID,
                   let app = NSRunningApplication(processIdentifier: pid),
                   !app.isTerminated,
                   companion.matches(bundleID: app.bundleIdentifier) {
                    return windowPerch.poll(ownerPID: pid, rows: rows)
                }
                windowPerch.activeCompanionPID = nil
                return nil
            } else if front.activationPolicy == .regular {
                if companion.matches(bundleID: front.bundleIdentifier) {
                    windowPerch.activeCompanionPID = front.processIdentifier
                    return windowPerch.poll(ownerPID: front.processIdentifier, rows: rows)
                } else {
                    windowPerch.activeCompanionPID = nil
                    return nil
                }
            }
        }
        if let pid = windowPerch.activeCompanionPID,
           let app = NSRunningApplication(processIdentifier: pid),
           !app.isTerminated,
           companion.matches(bundleID: app.bundleIdentifier) {
            return windowPerch.poll(ownerPID: pid, rows: rows)
        }
        windowPerch.activeCompanionPID = nil
        return nil
    }

    /// Whether a watch cycle has anything to track (PiP, frontmost follow, companion, throw surface or a current perch).
    private var watchWanted: Bool {
        watch.enabled || library?.companion.enabled == true || windowPerch.followFrontmostWindow
            || (windowPerch.anyWindowThrowEnabled && pet.needsThrowSurface) || pet.perch != nil || pet.isCornerDocked
    }

    /// Starts a watch cycle when due. The on-screen window list is snapshotted on `windowList`'s background queue
    /// (once per cycle, shared by PiP, frontmost follow, companion and throw) and applied when it arrives, unless a
    /// newer cycle started or the state was invalidated meanwhile (`watchQuery`). `sharedRows`, a snapshot the
    /// full-screen check has just taken, is applied immediately instead.
    func updateWatch(rows sharedRows: [WindowInfo]? = nil) {
        guard !pet.peeking, Date() >= watch.nextPoll else { return }
        let companionEnabled = library?.companion.enabled == true
        let followingFrontmost = windowPerch.followFrontmostWindow
        watch.nextPoll = Date().addingTimeInterval(watch.enabled || companionEnabled || followingFrontmost || pet.needsThrowSurface || pet.perch != nil || pet.isCornerDocked ? 0.35 : 1.0)
        guard watchWanted else {
            if pet.panel.level != .floating { pet.follow(nil, on: .zero) }
            return
        }
        let token = watchQuery.next()
        if let sharedRows {
            applyWatch(rows: sharedRows)
            return
        }
        windowList.fetch(.onScreen) { [weak self] rows in
            guard let self, watchQuery.isCurrent(token), !pet.peeking, watchWanted else { return }
            applyWatch(rows: rows ?? [])
        }
    }

    private func applyWatch(rows: [WindowInfo]) {
        let followingFrontmost = windowPerch.followFrontmostWindow
        let wantsAnyThrow = windowPerch.anyWindowThrowEnabled && pet.needsThrowSurface
        let match = watch.enabled ? watch.pollFrame(rows: rows) : nil
        if match?.id != watch.windowID {
            if unprompted && watch.cue?.video.isEmpty == false { cancelRequest() }
            watch.reset(match?.id)
        }
        let automatic = watch.enabled && (watch.pageFrame != nil || watch.acceptsNativeFrame)
        if let frame = (watch.enabled ? watch.pageFrame : nil) ?? (automatic || (watch.enabled && pet.needsThrowSurface) ? match?.rect : nil),
           let screen = bestScreen(for: frame) {
            let fallback = watch.cue?.kind == "document" ? NSWindow.Level.popUpMenu : .floating
            pet.follow(frame, on: screen.visibleFrame, windowLevel: match?.layer ?? fallback.rawValue, automatic: automatic, windowID: match?.id, cornerFallback: false)
        } else if followingFrontmost {
            if let candidate = windowPerch.pollFrontmostWindow(rows: rows), let screen = bestScreen(for: candidate.frame) {
                pet.follow(candidate.frame, on: screen.visibleFrame, windowLevel: candidate.layer, automatic: true, windowID: candidate.id, cornerFallback: true)
            } else {
                pet.follow(nil, on: .zero)
            }
        } else if let companionTarget = activeCompanionCandidate(rows: rows), let screen = bestScreen(for: companionTarget.frame) {
            pet.follow(companionTarget.frame, on: screen.visibleFrame, windowLevel: companionTarget.layer, automatic: true, windowID: companionTarget.id, cornerFallback: true)
        } else if wantsAnyThrow {
            let targetID = pet.perch != nil ? pet.perchWindowID : nil
            if let candidate = windowPerch.poll(targetID: targetID, rows: rows), let screen = bestScreen(for: candidate.frame) {
                pet.follow(candidate.frame, on: screen.visibleFrame, windowLevel: candidate.layer, automatic: false, windowID: candidate.id, cornerFallback: false)
            } else {
                pet.follow(nil, on: .zero)
            }
        } else {
            pet.follow(nil, on: .zero)
        }
        guard watch.enabled, !pet.activity.isSleeping, ChromeProcesses.shared.isRunning else { return }
        let summarized = watch.cue?.video != nil && completedVideo == watch.cue?.video
        watch.readPlayer(alreadySummarized: summarized) { [weak self] failed in
            guard let self else { return }
            watchItem.toolTip = failed ? "B 站小窗需要允许来自 Apple 事件的 JavaScript" : nil
            subtitlesItem.title = failed && watch.subtitles ? "字幕读取失败 · 请检查 Chrome 的 Apple 事件权限" : "读取 B 站字幕并自动总结"
            guard watch.subtitles, let cue = watch.cue, cue.ready == true,
                  !paused, !pet.activity.isSleeping, task == nil, key != nil, let store,
                  completedVideo != cue.video, failedVideo != cue.video || Date() >= retryVideoAt else { return }
            do {
                if try store.videoSummary(cue.video) != nil { completedVideo = cue.video; return }
                ask(nil, summaryVideo: cue.video)
            } catch { reportStoreError(error) }
        }
    }
}
