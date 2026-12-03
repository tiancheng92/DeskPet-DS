import AppKit
import CoreGraphics

struct WindowCandidate: Equatable, Sendable {
    let id: CGWindowID
    let frame: CGRect
    let layer: Int
    let ownerName: String
    let ownerPID: pid_t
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
        in rows: [[String: Any]],
        excludingPID: pid_t,
        desktopTop: CGFloat
    ) -> WindowCandidate? {
        for row in rows {
            guard let pid = row[kCGWindowOwnerPID as String] as? pid_t, pid != excludingPID,
                  let layer = row[kCGWindowLayer as String] as? Int, layer == 0,
                  let id = row[kCGWindowNumber as String] as? CGWindowID,
                  let bounds = row[kCGWindowBounds as String] as? [String: Any],
                  let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
                  rect.width >= 180, rect.height >= 120 else { continue }
            if let targetID, id != targetID { continue }
            if let ownerPID, pid != ownerPID { continue }
            let alpha = row[kCGWindowAlpha as String] as? Double ?? 1
            guard alpha > 0.1 else { continue }
            let owner = row[kCGWindowOwnerName as String] as? String ?? ""
            if owner == "Window Server" || owner == "Dock" || owner == "Control Center" { continue }
            let appKitFrame = CGRect(x: rect.minX, y: desktopTop - rect.maxY, width: rect.width, height: rect.height)
            return WindowCandidate(id: id, frame: appKitFrame, layer: layer, ownerName: owner, ownerPID: pid)
        }
        return nil
    }

    static func copyOnScreenWindows() -> [[String: Any]]? {
        CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]]
    }

    func poll(targetID: CGWindowID? = nil, ownerPID: pid_t? = nil, rows cachedRows: [[String: Any]]? = nil) -> WindowCandidate? {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let rows = cachedRows ?? Self.copyOnScreenWindows() else {
            return nil
        }
        return Self.findWindow(id: targetID, ownerPID: ownerPID, in: rows, excludingPID: ProcessInfo.processInfo.processIdentifier, desktopTop: top)
    }

    /// Lightweight O(1) lookup for a single tracked window (normal or floating PiP) so dragging updates at 60Hz.
    func pollSingleWindow(id: CGWindowID, anyLayer: Bool = false) -> WindowCandidate? {
        guard let top = NSScreen.screens.first?.frame.maxY,
              let rows = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]] else {
            return nil
        }
        if !anyLayer {
            return Self.findWindow(id: id, ownerPID: nil, in: rows, excludingPID: ProcessInfo.processInfo.processIdentifier, desktopTop: top)
        }
        guard let row = rows.first,
              let pid = row[kCGWindowOwnerPID as String] as? pid_t,
              pid != ProcessInfo.processInfo.processIdentifier,
              let layer = row[kCGWindowLayer as String] as? Int, layer >= 0,
              let bounds = row[kCGWindowBounds as String] as? [String: Any],
              let rect = CGRect(dictionaryRepresentation: bounds as CFDictionary),
              rect.width >= 120, rect.height >= 90 else { return nil }
        let alpha = row[kCGWindowAlpha as String] as? Double ?? 1
        guard alpha > 0.1 else { return nil }
        let owner = row[kCGWindowOwnerName as String] as? String ?? ""
        let appKitFrame = CGRect(x: rect.minX, y: top - rect.maxY, width: rect.width, height: rect.height)
        return WindowCandidate(id: id, frame: appKitFrame, layer: layer, ownerName: owner, ownerPID: pid)
    }

    func pollFrontmostWindow(rows cachedRows: [[String: Any]]? = nil) -> WindowCandidate? {
        let selfPID = ProcessInfo.processInfo.processIdentifier
        let rows = cachedRows ?? Self.copyOnScreenWindows()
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
