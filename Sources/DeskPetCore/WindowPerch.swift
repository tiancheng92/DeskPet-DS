import AppKit
import CoreGraphics

struct WindowCandidate: Equatable, Sendable {
    let id: CGWindowID
    let frame: CGRect
    let layer: Int
    let ownerName: String
    let ownerPID: pid_t
}

/// Sendable copy of one `CGWindowListCopyWindowInfo` row. `bounds` stay in WindowServer (top-left origin) coordinates.
/// Missing ids/pids become `kCGNullWindowID` / -1, which every consumer rejects.
struct WindowInfo: Equatable, Sendable {
    var id: CGWindowID = kCGNullWindowID
    var pid: pid_t = -1
    var layer: Int
    var bounds: CGRect
    var alpha: Double = 1
    var ownerName = ""
    var name: String?
    var isOnscreen = false

    func appKitFrame(desktopTop: CGFloat) -> CGRect {
        CGRect(x: bounds.minX, y: desktopTop - bounds.maxY, width: bounds.width, height: bounds.height)
    }
}

extension WindowInfo {
    /// Rows without a layer or bounds are dropped: no consumer can use them.
    init?(row: NSDictionary) {
        guard let layer = (row[kCGWindowLayer] as? NSNumber)?.intValue,
              let rawBounds = row[kCGWindowBounds] as? NSDictionary,
              let bounds = CGRect(dictionaryRepresentation: rawBounds as CFDictionary) else { return nil }
        self.init(
            id: (row[kCGWindowNumber] as? NSNumber)?.uint32Value ?? kCGNullWindowID,
            pid: (row[kCGWindowOwnerPID] as? NSNumber)?.int32Value ?? -1,
            layer: layer,
            bounds: bounds,
            alpha: (row[kCGWindowAlpha] as? NSNumber)?.doubleValue ?? 1,
            ownerName: row[kCGWindowOwnerName] as? String ?? "",
            name: row[kCGWindowName] as? String,
            isOnscreen: (row[kCGWindowIsOnscreen] as? NSNumber)?.boolValue == true
        )
    }

    static func list(from array: NSArray) -> [WindowInfo] {
        var result: [WindowInfo] = []
        result.reserveCapacity(array.count)
        for case let row as NSDictionary in array {
            if let info = WindowInfo(row: row) { result.append(info) }
        }
        return result
    }

    static func list(from rows: [[String: Any]]) -> [WindowInfo] {
        list(from: rows as NSArray)
    }
}

enum WindowQuery: Equatable, Sendable {
    /// Every on-screen window except desktop elements, front to back.
    case onScreen
    /// One window by id (an O(1) WindowServer lookup); empty once it is gone.
    case window(CGWindowID)
}

/// Monotonic token for asynchronous window-list results: a result is applied only while its token is still current,
/// so a reply can never land over a newer query or over a state change that invalidated it.
struct QueryGeneration: Sendable {
    private(set) var current: UInt64 = 0

    mutating func next() -> UInt64 {
        current &+= 1
        return current
    }

    mutating func invalidate() { current &+= 1 }

    func isCurrent(_ token: UInt64) -> Bool { token == current }
}

/// Runs WindowServer window-list queries on one serial background queue and hands Sendable snapshots back to the
/// main actor. The serial queue plus FIFO main-queue delivery keep replies in issue order. In synchronous mode
/// (the in-process self-test) replies are delivered before `fetch` returns.
final class WindowListService: Sendable {
    typealias Provider = @Sendable (WindowQuery) -> [WindowInfo]?

    let synchronous: Bool
    private let provider: Provider
    private let queue = DispatchQueue(label: "lab.deskpet.window-list", qos: .userInteractive)

    init(synchronous: Bool = false, provider: @escaping Provider = WindowListService.copy) {
        self.synchronous = synchronous
        self.provider = provider
    }

    /// Synchronous WindowServer snapshot; callable from any thread.
    static func copy(_ query: WindowQuery) -> [WindowInfo]? {
        let list: NSArray?
        switch query {
        case .onScreen:
            list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as NSArray?
        case .window(let id):
            guard id != kCGNullWindowID else { return nil }
            list = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as NSArray?
        }
        return list.map(WindowInfo.list(from:))
    }

    @MainActor
    func fetch(_ query: WindowQuery, deliver: @escaping @MainActor @Sendable ([WindowInfo]?) -> Void) {
        if synchronous {
            deliver(provider(query))
            return
        }
        queue.async { [provider] in
            let result = provider(query)
            DispatchQueue.main.async {
                MainActor.assumeIsolated { deliver(result) }
            }
        }
    }
}

enum PerchPlacement: Equatable, Sendable {
    /// Window has enough headroom above its top edge for the pet to sit on top.
    case topEdge
    /// Window is maximized or too close to the top of the screen; stay at bottom-right.
    case bottomRightCorner(CGPoint)
}

@MainActor
final class WindowPerch {
    var followFrontmostWindow = false
    var lastFollowedWindowID: CGWindowID?
    var activeCompanionPID: pid_t?
    var anyWindowThrowEnabled = false

    nonisolated static func placement(for window: CGRect, on screen: CGRect, petSize: CGSize) -> PerchPlacement {
        let foot = Clip.footMargin * petSize.height / Clip.canvas.height
        // macOS clamps floating panels within screen.visibleFrame (`maxY <= screen.maxY`),
        // so the pet can only perch cleanly on top of `window.maxY` without being pushed down
        // over the window's title/tab/editor area when the full panel above its feet fits below `screen.maxY`.
        let neededHeadroom = max(60, petSize.height - foot - 8)
        if screen.maxY - window.maxY >= neededHeadroom {
            return .topEdge
        }
        let raw = CGPoint(
            x: min(window.maxX, screen.maxX) - petSize.width - 12,
            y: max(window.minY, screen.minY) + 12
        )
        return .bottomRightCorner(bounded(raw, size: petSize, area: screen))
    }

    nonisolated static func findWindow(
        id targetID: CGWindowID? = nil,
        ownerPID: pid_t? = nil,
        in rows: [WindowInfo],
        excludingPID: pid_t,
        desktopTop: CGFloat
    ) -> WindowCandidate? {
        for row in rows {
            guard row.pid > 0, row.pid != excludingPID, row.layer == 0, row.id != kCGNullWindowID,
                  row.bounds.width >= 180, row.bounds.height >= 120 else { continue }
            if let targetID, row.id != targetID { continue }
            if let ownerPID, row.pid != ownerPID { continue }
            guard row.alpha > 0.1 else { continue }
            let owner = row.ownerName
            if owner == "Window Server" || owner == "Dock" || owner == "Control Center" { continue }
            return WindowCandidate(id: row.id, frame: row.appKitFrame(desktopTop: desktopTop), layer: row.layer, ownerName: owner, ownerPID: row.pid)
        }
        return nil
    }

    /// Picks the tracked window out of a `.window(id)` snapshot; `anyLayer` also accepts floating windows (Chrome PiP).
    nonisolated static func singleWindow(id: CGWindowID, anyLayer: Bool, in rows: [WindowInfo], excludingPID: pid_t, desktopTop: CGFloat) -> WindowCandidate? {
        if !anyLayer {
            return findWindow(id: id, ownerPID: nil, in: rows, excludingPID: excludingPID, desktopTop: desktopTop)
        }
        guard let row = rows.first, row.pid > 0, row.pid != excludingPID, row.layer >= 0,
              row.bounds.width >= 120, row.bounds.height >= 90, row.alpha > 0.1 else { return nil }
        return WindowCandidate(id: id, frame: row.appKitFrame(desktopTop: desktopTop), layer: row.layer, ownerName: row.ownerName, ownerPID: row.pid)
    }

    func poll(targetID: CGWindowID? = nil, ownerPID: pid_t? = nil, rows cachedRows: [WindowInfo]? = nil) -> WindowCandidate? {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let rows = cachedRows ?? WindowListService.copy(.onScreen) else {
            return nil
        }
        return Self.findWindow(id: targetID, ownerPID: ownerPID, in: rows, excludingPID: ProcessInfo.processInfo.processIdentifier, desktopTop: top)
    }

    /// Without `rows` this snapshots the window list synchronously (only the user-initiated `startFollowingFrontmost`).
    func pollFrontmostWindow(rows cachedRows: [WindowInfo]? = nil) -> WindowCandidate? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let rows = cachedRows ?? WindowListService.copy(.onScreen)
        let candidate: WindowCandidate?
        if let front = NSWorkspace.shared.frontmostApplication {
            if front.processIdentifier == selfPID {
                candidate = lastFollowedWindowID.flatMap { poll(targetID: $0, rows: rows) } ?? poll(targetID: nil, rows: rows)
            } else if front.activationPolicy == .regular {
                candidate = poll(ownerPID: front.processIdentifier, rows: rows) ?? poll(targetID: nil, rows: rows)
            } else {
                candidate = poll(targetID: nil, rows: rows)
            }
        } else {
            candidate = poll(targetID: nil, rows: rows)
        }
        if let candidate {
            lastFollowedWindowID = candidate.id
        }
        return candidate
    }

    func startFollowingFrontmost() -> WindowCandidate? {
        followFrontmostWindow = true
        return pollFrontmostWindow()
    }

    func stopFollowingFrontmost() {
        followFrontmostWindow = false
        lastFollowedWindowID = nil
    }
}
