import AppKit
import Testing
@testable import DeskPetCore

@Suite("Window list snapshots")
struct WindowListTests {
    @Test func rowsConvertToSendableSnapshots() {
        let bounds = CGRect(x: 10, y: 20, width: 300, height: 200)
        let rows: [[String: Any]] = [
            [
                kCGWindowNumber as String: CGWindowID(7),
                kCGWindowOwnerPID as String: pid_t(42),
                kCGWindowLayer as String: 3,
                kCGWindowBounds as String: bounds.dictionaryRepresentation,
                kCGWindowAlpha as String: 0.5,
                kCGWindowOwnerName as String: "Google Chrome",
                kCGWindowName as String: "画中画",
                kCGWindowIsOnscreen as String: true
            ],
            // Only layer and bounds are required; the rest falls back to values every consumer rejects or ignores.
            [kCGWindowLayer as String: 0, kCGWindowBounds as String: bounds.dictionaryRepresentation],
            // No bounds or no layer: dropped.
            [kCGWindowLayer as String: 0, kCGWindowNumber as String: CGWindowID(9)],
            [kCGWindowBounds as String: bounds.dictionaryRepresentation]
        ]
        let infos = WindowInfo.list(from: rows)
        #expect(infos == [
            WindowInfo(id: 7, pid: 42, layer: 3, bounds: bounds, alpha: 0.5, ownerName: "Google Chrome", name: "画中画", isOnscreen: true),
            WindowInfo(layer: 0, bounds: bounds)
        ])
        #expect(infos[1].id == kCGNullWindowID && infos[1].pid == -1 && infos[1].alpha == 1 && infos[1].name == nil && !infos[1].isOnscreen)
        #expect(infos[0].appKitFrame(desktopTop: 900) == CGRect(x: 10, y: 680, width: 300, height: 200))

        // Bridged NSNumber values (what WindowServer returns) convert the same way.
        let bridged: NSArray = [[
            kCGWindowNumber: NSNumber(value: 7), kCGWindowOwnerPID: NSNumber(value: 42), kCGWindowLayer: NSNumber(value: 3),
            kCGWindowBounds: bounds.dictionaryRepresentation, kCGWindowAlpha: NSNumber(value: 0.5),
            kCGWindowOwnerName: "Google Chrome", kCGWindowName: "画中画", kCGWindowIsOnscreen: NSNumber(value: true)
        ] as NSDictionary]
        #expect(WindowInfo.list(from: bridged) == [infos[0]])
    }

    @Test func snapshotConsumersMatchTheirFilters() {
        let screen = CGRect(x: 0, y: 0, width: 1440, height: 900)
        let pip = WindowInfo(id: 5, pid: 42, layer: 3, bounds: CGRect(x: 100, y: 100, width: 320, height: 180), name: "Picture in Picture", isOnscreen: true)
        #expect(ChromeWatch.frame(in: [pip], pids: [42], desktopTop: 900)?.id == 5)
        #expect(ChromeWatch.frame(in: [pip], pids: [7], desktopTop: 900) == nil)
        var untitled = pip
        untitled.name = nil
        #expect(ChromeWatch.frame(in: [untitled], pids: [42], desktopTop: 900) == nil)

        // The perch probe only accepts floating windows when tracking a PiP window, and never DeskPet's own.
        #expect(WindowPerch.singleWindow(id: 5, anyLayer: false, in: [pip], excludingPID: 1, desktopTop: 900) == nil)
        let tracked = WindowPerch.singleWindow(id: 5, anyLayer: true, in: [pip], excludingPID: 1, desktopTop: 900)
        #expect(tracked?.frame == CGRect(x: 100, y: 620, width: 320, height: 180) && tracked?.layer == 3)
        #expect(WindowPerch.singleWindow(id: 5, anyLayer: true, in: [pip], excludingPID: 42, desktopTop: 900) == nil)
        let normal = WindowInfo(id: 8, pid: 50, layer: 0, bounds: CGRect(x: 0, y: 0, width: 800, height: 600), ownerName: "Xcode")
        #expect(WindowPerch.singleWindow(id: 8, anyLayer: false, in: [normal], excludingPID: 1, desktopTop: 900)?.ownerPID == 50)

        let full = WindowInfo(id: 11, pid: 50, layer: 0, bounds: screen, isOnscreen: true)
        #expect(matchFullScreenWindow(in: [normal, full], pid: 50, screens: [screen]) == FullScreenWindow(screen: screen, windowID: 11, bounds: screen))
        #expect(matchFullScreenWindow(in: [full], pid: 51, screens: [screen]) == nil)
        #expect(onScreenWindowBounds(in: [full]) == screen)
        var hidden = full
        hidden.isOnscreen = false
        #expect(onScreenWindowBounds(in: [hidden]) == nil && onScreenWindowBounds(in: []) == nil && onScreenWindowBounds(in: nil) == nil)
    }

    @Test func generationTokensRejectSupersededReplies() {
        var generation = QueryGeneration()
        let first = generation.next()
        #expect(generation.isCurrent(first))
        let second = generation.next()
        #expect(!generation.isCurrent(first) && generation.isCurrent(second))
        generation.invalidate()
        #expect(!generation.isCurrent(second))
        let snapshot = generation.current
        #expect(generation.isCurrent(snapshot))
    }

    @MainActor private final class Recorder {
        var generation = QueryGeneration()
        var issuing = true
        var replies: [CGWindowID] = []
        var applied: [CGWindowID] = []
        var threads: [String] = []
        var done: CheckedContinuation<Void, Never>?
    }

    @MainActor @Test func synchronousServiceDeliversBeforeReturning() {
        let service = WindowListService(synchronous: true) { query in
            [WindowInfo(id: query == .onScreen ? 1 : 2, layer: 0, bounds: .zero)]
        }
        let recorder = Recorder()
        service.fetch(.onScreen) { recorder.replies += $0?.map(\.id) ?? [] }
        service.fetch(.window(9)) { recorder.replies += $0?.map(\.id) ?? [] }
        #expect(recorder.replies == [1, 2])
    }

    @MainActor @Test func asynchronousServiceQueriesOffMainAndKeepsIssueOrder() async {
        let service = WindowListService { query in
            guard case .window(let id) = query else { return nil }
            return [WindowInfo(id: id, layer: 0, bounds: .zero, name: Thread.isMainThread ? "main" : "background")]
        }
        let recorder = Recorder()
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            recorder.done = done
            for id in CGWindowID(1)...5 {
                let token = recorder.generation.next()
                service.fetch(.window(id)) { rows in
                    #expect(Thread.isMainThread && !recorder.issuing)
                    recorder.threads.append(rows?.first?.name ?? "")
                    recorder.replies.append(id)
                    // Only the newest query's reply may be applied.
                    if recorder.generation.isCurrent(token) { recorder.applied.append(id) }
                    if recorder.replies.count == 5 { recorder.done?.resume() }
                }
            }
            recorder.issuing = false
        }
        #expect(recorder.replies == [1, 2, 3, 4, 5])
        #expect(recorder.applied == [5])
        #expect(recorder.threads == Array(repeating: "background", count: 5))
    }
}
