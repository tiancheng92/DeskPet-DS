import AppKit

struct PetDisplay: Equatable, Sendable {
    let id: UInt32
    let frame: CGRect
    let usable: CGRect

    @MainActor
    static var connected: [Self] {
        NSScreen.screens.compactMap { screen in
            guard let number = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else { return nil }
            return Self(id: number.uint32Value, frame: screen.frame, usable: screen.visibleFrame)
        }
    }

    func origins(for size: CGSize) -> CGRect {
        CGRect(origin: usable.origin, size: CGSize(width: max(0, usable.width - size.width), height: max(0, usable.height - size.height)))
    }
}

private extension CGRect {
    func nearest(_ p: CGPoint) -> CGPoint {
        CGPoint(x: min(max(p.x, minX), maxX), y: min(max(p.y, minY), maxY))
    }
}

private func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

struct PetDesktop: Sendable {
    let displays: [PetDisplay]

    func display(at p: CGPoint) -> PetDisplay? {
        displays.min { distance($0.usable.nearest(p), p) < distance($1.usable.nearest(p), p) }
    }

    // Use the physical seam for adjacency and the usable overlap for the crossing.
    private func bridge(_ a: PetDisplay, _ b: PetDisplay, _ size: CGSize) -> CGRect? {
        let x = a.origins(for: size), y = b.origins(for: size)
        if abs(a.frame.maxX - b.frame.minX) < 1 || abs(b.frame.maxX - a.frame.minX) < 1 {
            let low = max(x.minY, y.minY), high = min(x.maxY, y.maxY)
            if high >= low {
                return CGRect(x: min(x.maxX, y.maxX), y: low, width: max(x.minX, y.minX) - min(x.maxX, y.maxX), height: high - low)
            }
        }
        if abs(a.frame.maxY - b.frame.minY) < 1 || abs(b.frame.maxY - a.frame.minY) < 1 {
            let low = max(x.minX, y.minX), high = min(x.maxX, y.maxX)
            if high >= low {
                return CGRect(x: low, y: min(x.maxY, y.maxY), width: high - low, height: max(x.minY, y.minY) - min(x.maxY, y.maxY))
            }
        }
        return nil
    }

    func movementBounds(size: CGSize) -> [CGRect] {
        var regions = displays.map { $0.origins(for: size) }
        for (i, a) in displays.enumerated() {
            for b in displays.dropFirst(i + 1) {
                if let seam = bridge(a, b, size) { regions.append(seam) }
            }
        }
        return regions
    }

    // Only the crossing points are needed. The final approach belongs to the walk or climb animation.
    func crossings(from: CGPoint, to: CGPoint, size: CGSize) -> [CGPoint]? {
        let middle = CGPoint(x: size.width / 2, y: size.height / 2)
        guard let first = display(at: CGPoint(x: from.x + middle.x, y: from.y + middle.y)),
              let last = display(at: CGPoint(x: to.x + middle.x, y: to.y + middle.y)) else { return nil }
        if first.id == last.id { return [] }
        var queue = [(first, [CGPoint]())], visited: Set<UInt32> = [first.id]
        while !queue.isEmpty {
            let (here, path) = queue.removeFirst()
            for next in displays where !visited.contains(next.id) {
                guard let seam = bridge(here, next, size) else { continue }
                visited.insert(next.id)
                let gate = seam.nearest(to)
                let route = path + [here.origins(for: size).nearest(gate), next.origins(for: size).nearest(gate)]
                if next.id == last.id { return route }
                queue.append((next, route))
            }
        }
        return nil
    }

    static func constrain(_ point: CGPoint, to bounds: [CGRect]) -> CGPoint {
        bounds.map { $0.nearest(point) }.min { distance($0, point) < distance($1, point) } ?? point
    }
}

// Pick the character's center in the lower third on nine out of ten daily walks.
func dailyWalkY(in area: CGRect, height: CGFloat, roll: Int = .random(in: 0..<10), unit: CGFloat = .random(in: 0...1)) -> CGFloat {
    let highest = max(area.minY, area.maxY - height)
    let boundary = min(highest, max(area.minY, area.minY + area.height / 3 - height / 2))
    let range = roll < 9 ? area.minY...boundary : boundary...highest
    return range.lowerBound + unit * (range.upperBound - range.lowerBound)
}

/// A window of the frontmost app that exactly covers one display.
struct FullScreenWindow: Equatable, Sendable {
    let screen: CGRect
    let windowID: CGWindowID
    /// WindowServer (top-left origin) bounds, compared against cheap single-window probes.
    let bounds: CGRect
}

// WindowServer uses top-left screen coordinates; AppKit uses bottom-left.
func fullScreenDisplay(rows: [[String: Any]], pid: pid_t, screens: [CGRect]) -> CGRect? {
    matchFullScreenWindow(in: WindowInfo.list(from: rows), pid: pid, screens: screens)?.screen
}

func matchFullScreenWindow(in list: [WindowInfo], pid: pid_t, screens: [CGRect]) -> FullScreenWindow? {
    guard let top = screens.first?.maxY else { return nil }
    for row in list {
        guard row.pid == pid, row.layer >= 0, row.layer < NSWindow.Level.mainMenu.rawValue, row.bounds.width > 1 else { continue }
        let frame = row.appKitFrame(desktopTop: top)
        if let screen = screens.first(where: { abs($0.minX - frame.minX) <= 1 && abs($0.minY - frame.minY) <= 1 &&
            abs($0.maxX - frame.maxX) <= 1 && abs($0.maxY - frame.maxY) <= 1 }) {
            return FullScreenWindow(screen: screen, windowID: row.id, bounds: row.bounds)
        }
    }
    return nil
}

/// WindowServer bounds of the window in a `.window(id)` snapshot, or nil once it is gone or hidden.
func onScreenWindowBounds(in rows: [WindowInfo]?) -> CGRect? {
    guard let row = rows?.first, row.isOnscreen else { return nil }
    return row.bounds
}

/// Detects 5 consecutive clicks on empty desktop space to summon an idle pet to the clicked spot.
struct DesktopSummonTracker: Sendable {
    static let requiredClicks = 5
    static let maxInterval: TimeInterval = 0.75
    static let maxClusterRadius: CGFloat = 56
    static let cooldown: TimeInterval = 1.5

    private var count = 0
    private var anchor = CGPoint.zero
    private var lastClickAt: TimeInterval = -.infinity
    private var cooldownUntil: TimeInterval = -.infinity

    mutating func reset() {
        count = 0
        lastClickAt = -.infinity
    }

    /// Counts the click first and only runs the (window-list backed) `isEmptyDesktop` check once the gesture completes.
    /// A rejected final click clears the streak without starting the cooldown.
    mutating func recordDesktopClick(at point: CGPoint, now: TimeInterval, confirm isEmptyDesktop: () -> Bool) -> CGPoint? {
        guard let target = recordDesktopClick(at: point, now: now) else { return nil }
        if isEmptyDesktop() { return target }
        cooldownUntil = -.infinity
        return nil
    }

    mutating func recordDesktopClick(at point: CGPoint, now: TimeInterval) -> CGPoint? {
        if now < cooldownUntil {
            count = 0
            return nil
        }
        if count == 0 || now - lastClickAt > Self.maxInterval || hypot(point.x - anchor.x, point.y - anchor.y) > Self.maxClusterRadius {
            count = 1
            anchor = point
            lastClickAt = now
            return nil
        }
        count += 1
        lastClickAt = now
        if count >= Self.requiredClicks {
            count = 0
            cooldownUntil = now + Self.cooldown
            return point
        }
        return nil
    }

    /// Returns `true` when `point` (AppKit bottom-left coordinates) lands on empty desktop space:
    /// inside `visibleFrame` (not Dock/MenuBar) and not covered by any normal app window, floating panel, or desktop widget.
    /// Ignores full-screen transparent system/security overlays (e.g. `layer > 3`).
    static func isEmptyDesktop(
        at point: CGPoint,
        screenFrame: CGRect,
        visibleFrame: CGRect,
        rows: [WindowInfo],
        desktopTop: CGFloat
    ) -> Bool {
        guard visibleFrame.contains(point) else { return false }
        let cgPoint = CGPoint(x: point.x, y: desktopTop - point.y)
        let screenArea = max(1, screenFrame.width * screenFrame.height)
        for row in rows {
            let layer = row.layer, rect = row.bounds
            guard rect.width >= 20, rect.height >= 20, row.alpha > 0.05 else { continue }
            let owner = row.ownerName
            if owner == "Window Server" || owner == "Dock" || owner == "Wallpaper" { continue }

            // Desktop widgets belong to Notification Center below layer 0.
            let isDesktopWidget = layer < 0 && (owner == "Notification Center" || owner == "通知中心")
            // Normal app windows (layer == 0, including Finder folders) & floating panels (layer 1...3, e.g. PiP / DeskPet).
            let isNormalOrFloating = (0...3).contains(layer)
            guard isNormalOrFloating || isDesktopWidget else { continue }

            // Skip full-screen non-interactive floating overlays (e.g. screen-wide watermarks).
            if layer > 0 && (rect.width * rect.height) / screenArea >= 0.98 { continue }

            if rect.contains(cgPoint) {
                return false
            }
        }
        return true
    }
}
