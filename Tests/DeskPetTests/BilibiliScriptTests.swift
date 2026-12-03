import Foundation
import JavaScriptCore
import Testing
@testable import DeskPetCore

@Suite("B站页内字幕与小窗脚本")
struct BilibiliScriptTests {
    @Test("通过 JavaScriptCore 校验字幕仅在总结时返回、分P切换、无字幕及小窗几何坐标")
    func currentSubtitleBehavior() throws {
        let context = try #require(JSContext())
        var jsException: String?
        context.exceptionHandler = { _, exception in
            jsException = exception?.toString()
        }

        // Lightweight Web API shims for JavaScriptCore (URL, URLSearchParams, AbortSignal) + mock DOM/fetch harness matching Tests/Bilibili.cjs.
        let harness = #"""
        class URLSearchParams {
            constructor(init) {
                this._entries = []
                if (typeof init === 'string') {
                    const s = init.startsWith('?') ? init.slice(1) : init
                    if (s) {
                        for (const part of s.split('&')) {
                            const [k, v = ''] = part.split('=')
                            this._entries.push([decodeURIComponent(k), decodeURIComponent(v)])
                        }
                    }
                } else if (init && typeof init === 'object') {
                    for (const [k, v] of Object.entries(init)) this._entries.push([String(k), String(v)])
                }
            }
            get(key) {
                const found = this._entries.find(([k]) => k === key)
                return found ? found[1] : null
            }
            set(key, value) {
                const idx = this._entries.findIndex(([k]) => k === key)
                if (idx >= 0) this._entries[idx][1] = String(value)
                else this._entries.push([String(key), String(value)])
            }
            toString() {
                return this._entries.map(([k, v]) => encodeURIComponent(k) + '=' + encodeURIComponent(v)).join('&')
            }
        }
        class URL {
            constructor(input, base) {
                let raw = String(input)
                if (raw.startsWith('//') && base) {
                    const m = /^([a-z]+:)/i.exec(String(base))
                    raw = (m ? m[1] : 'https:') + raw
                }
                const m = /^([a-z]+:)\/\/([^\/?#]+)([^?#]*)(\?[^#]*)?(#.*)?$/i.exec(raw)
                if (!m) throw new Error('Invalid URL: ' + raw)
                this.protocol = m[1].toLowerCase()
                this.host = m[2]
                this.hostname = m[2].split(':')[0]
                this.pathname = m[3] || '/'
                this.search = m[4] || ''
                this.hash = m[5] || ''
            }
            get origin() { return this.protocol + '//' + this.host }
            get href() { return this.origin + this.pathname + this.search + this.hash }
            get searchParams() { return new URLSearchParams(this.search) }
            toString() { return this.href }
        }
        const AbortSignal = { timeout: () => ({}) }
        """#
        context.evaluateScript(harness)
        #expect(jsException == nil, "Harness error: \(jsException ?? "")")

        context.evaluateScript(BilibiliScript.pageScript)
        #expect(jsException == nil, "PageScript error: \(jsException ?? "")")

        let testDriver = #"""
        class Video {
            constructor() {
                this.textTracks = []
                this.currentTime = 1
                this.paused = false
            }
            closest() { return null }
            addEventListener() {}
        }
        const video = new Video()
        const location = new URL('https://www.bilibili.com/video/BV1234567890/?p=2')
        const calls = []
        globalThis.errors = []
        function assertEq(a, b, label) {
            if (a !== b) globalThis.errors.push(label + ': expected ' + JSON.stringify(b) + ', got ' + JSON.stringify(a))
        }
        function assertDeep(a, b, label) {
            const sa = JSON.stringify(a), sb = JSON.stringify(b)
            if (sa !== sb) globalThis.errors.push(label + ': expected ' + sb + ', got ' + sa)
        }
        async function fetch(url, options) {
            calls.push(String(url))
            const u = new URL(url)
            let result
            if (u.pathname === '/x/web-interface/view') {
                assertEq(options.credentials, 'include', 'view credentials')
                result = {code:0, data:{aid:9, pages:[{page:1,cid:71},{page:2,cid:72}]}}
            } else if (u.pathname === '/x/player/wbi/v2') {
                const cid = Number(u.searchParams.get('cid'))
                result = {code:0, data:{cid, aid:9, subtitle:{subtitles:cid === 71 ? [] :
                    [{lan:'zh-CN',subtitle_url:'http://aisubtitle.hdslb.com/bfs/subtitle/test'}]}}}
            } else {
                assertEq(u.protocol, 'https:', 'subtitle https upgrade')
                assertEq(options.credentials, 'omit', 'subtitle omit credentials')
                result = {body:[{from:0,to:2,content:'第一句'},{from:3,to:5,content:'第二句'}]}
            }
            return {ok:true, json:async () => result}
        }
        const document = { pictureInPictureElement: video, hidden: false }
        const poll = () => JSON.parse(currentSubtitle('availability'))

        globalThis.done = false
        ;(async () => {
            try {
                const first = poll()
                assertEq(first.ready, false, 'initial ready')
                for (let i = 0; i < 12; i++) await Promise.resolve()
                for (const time of [1, 2, 4, 1]) {
                    video.currentTime = time
                    assertDeep(poll(), {video:first.video, kind:'native', ready:true}, 'seek ' + time)
                }
                assertEq(calls.length, 3, 'calls after p=2')
                const summary = JSON.parse(currentSubtitle('summary'))
                assertEq(summary.transcript, '第一句\n第二句', 'summary transcript')
                assertEq(JSON.parse(currentSubtitle()).ready, true, 'default mode ready')

                location.search = '?p=2&t=9'
                assertEq(poll().video, first.video, 'same part with t=')

                location.search = '?p=1'
                if (poll().video === first.video) globalThis.errors.push('part switch should change video route')
                assertEq(poll().ready, false, 'p=1 initial ready')
                for (let i = 0; i < 12; i++) await Promise.resolve()
                assertEq(poll().ready, false, 'p=1 empty subtitles')
                assertEq(calls.length, 5, 'calls after p=1')

                document.pictureInPictureElement = null
                assertEq(currentSubtitle(), '', 'no pip returns empty')

                const mini = {
                    checkVisibility: () => true,
                    querySelector: () => video,
                    getBoundingClientRect: () => ({left:50, top:100, width:320, height:180, right:370, bottom:280})
                }
                globalThis.screenX = 20
                globalThis.screenY = 40
                globalThis.outerWidth = 800
                globalThis.innerWidth = 800
                globalThis.outerHeight = 600
                globalThis.innerHeight = 520
                document.querySelector = () => mini
                const inline = JSON.parse(currentSubtitle('geometry', true))
                assertDeep(inline.rect, [70, 220, 320, 180], 'mini player rect')

                document.hidden = true
                assertEq(currentSubtitle('geometry', true), '', 'hidden doc suppresses mini')

                globalThis.documentPictureInPicture = {
                    window: {
                        screenX: 100, screenY: 200, outerWidth: 400, outerHeight: 250,
                        document: { querySelector: () => video }
                    }
                }
                assertEq(JSON.parse(currentSubtitle('geometry')).kind, 'document', 'document pip kind')
                assertEq(calls.length, 5, 'geometry does not fetch')
            } catch (e) {
                globalThis.errors.push('exception: ' + String(e))
            } finally {
                globalThis.done = true
            }
        })()
        """#
        context.evaluateScript(testDriver)
        #expect(jsException == nil, "Driver error: \(jsException ?? "")")
        for _ in 0..<50 {
            if context.objectForKeyedSubscript("done")?.toBool() == true { break }
            RunLoop.current.run(until: Date().addingTimeInterval(0.01))
        }
        #expect(context.objectForKeyedSubscript("done")?.toBool() == true)
        let errors = context.objectForKeyedSubscript("errors")?.toArray() as? [String] ?? []
        #expect(errors.isEmpty, "JS assertions failed: \(errors.joined(separator: "; "))")
    }

    @Test("页内助手只注入一次，后续轮询只发送短调用")
    func helperIsInstalledOncePerPage() throws {
        let context = try #require(JSContext())
        var jsException: String?
        context.exceptionHandler = { _, exception in
            jsException = exception?.toString()
        }
        context.evaluateScript(#"""
        class URLSearchParams { constructor(s) { this.s = s } get() { return null } }
        globalThis.location = {origin: 'https://www.bilibili.com', pathname: '/video/BV1xx411c7mD/', search: ''}
        globalThis.document = {pictureInPictureElement: null, hidden: false, querySelector: () => null}
        """#)
        let geometry = BilibiliScript.invocation(mode: "geometry", inline: false)
        #expect(geometry.utf8.count < 300, "per-poll call should not carry the page script")
        #expect(BilibiliScript.invocation(mode: "bogus", inline: true) == BilibiliScript.invocation(mode: "geometry", inline: true))

        // A fresh page answers with the sentinel the AppleScript bridge uses to send the installer.
        #expect(context.evaluateScript(geometry)?.toString() == BilibiliScript.missingHelper)
        #expect(context.evaluateScript(BilibiliScript.installScript)?.toString() == "installed")
        #expect(context.evaluateScript(geometry)?.toString() == "")

        // The installed helper keeps reading live page state on every call.
        context.evaluateScript(#"""
        globalThis.documentPictureInPicture = {window: {closed: false, screenX: 100, screenY: 200, outerWidth: 400, outerHeight: 250,
            document: {querySelector: () => ({})}}}
        """#)
        let cue = try #require(context.evaluateScript(geometry)?.toString())
        let decoded = try JSONDecoder().decode(BiliCue.self, from: Data(cue.utf8))
        #expect(decoded.kind == "document" && decoded.rect == [100, 200, 400, 250] && decoded.video == "/video/BV1xx411c7mD/?1")
        #expect(jsException == nil, "JS error: \(jsException ?? "")")
    }

    @Test("后台无小窗时退避轮询，前台或有小窗时快速轮询")
    func watchPollIntervalBacksOffInBackground() {
        func interval(_ kind: String?, ready: Bool? = nil, summarized: Bool = false, front: Bool = false, pip: Bool = false) -> TimeInterval {
            ChromeWatch.pollInterval(kind: kind, ready: ready, alreadySummarized: summarized, chromeFrontmost: front, hasPiPWindow: pip)
        }
        #expect(interval(nil) == 12)
        #expect(interval("page") == 12)
        #expect(interval(nil, front: true) == 2.8)
        #expect(interval(nil, pip: true) == 2.8)
        #expect(interval("mini") == 1.0)
        #expect(interval("document") == 1.0)
        #expect(interval("native", ready: false) == 1.0)
        #expect(interval("native", ready: true) == 2.5)
        #expect(interval("chrome", summarized: true, pip: true) == 2.5)
        #expect(interval("chrome", front: true) == 1.0)
    }
}
