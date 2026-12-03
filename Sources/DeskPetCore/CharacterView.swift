import AppKit
import SpriteKit

@MainActor
final class CharacterView: SKView {
    var clicked: (() -> Void)?
    var doubleClicked: (() -> Void)?
    var grabbed: ((TimeInterval) -> Void)?
    var dragged: ((CGPoint, TimeInterval) -> Void)?
    var released: ((TimeInterval) -> Void)?
    var stroked: (() -> Bool)?
    private var touchPoint: CGPoint?
    private var strokeDistance: CGFloat = 0

    private func petUnderPointer() {
        if stroked?() == true { NSHapticFeedbackManager.defaultPerformer.perform(.generic, performanceTime: .now) }
    }

    override func scrollWheel(with event: NSEvent) {
        guard !pressed, event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty,
              !event.phase.intersection([.began, .changed]).isEmpty,
              event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 else { super.scrollWheel(with: event); return }
        petUnderPointer()
    }

    override func touchesMoved(with event: NSEvent) {
        let touches = event.touches(matching: .touching, in: self)
        guard touches.count == 2, !pressed else { resetStroke(); return }
        let middle = touches.reduce(CGPoint.zero) {
            CGPoint(x: $0.x + $1.normalizedPosition.x / 2, y: $0.y + $1.normalizedPosition.y / 2)
        }
        if let previous = touchPoint {
            strokeDistance += hypot(middle.x - previous.x, middle.y - previous.y)
            if strokeDistance >= 0.06 {
                strokeDistance = 0
                petUnderPointer()
            }
        }
        touchPoint = middle
    }

    override func touchesEnded(with event: NSEvent) { resetStroke() }
    override func touchesCancelled(with event: NSEvent) { resetStroke() }
    private func resetStroke() { touchPoint = nil; strokeDistance = 0 }

    var onMenu: ((NSEvent) -> Void)?
    var onFileDragHover: ((Bool) -> Void)?
    var onFileDrop: ((NSPasteboard) -> Bool)?
    private var start: CGPoint?
    private var offset = CGPoint.zero
    private(set) var moving = false
    var pressed: Bool { start != nil }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        guard sender.draggingPasteboard.availableType(from: MessageInput.attachmentTypes) != nil else { return [] }
        onFileDragHover?(true)
        return .copy
    }

    override func draggingExited(_ sender: NSDraggingInfo?) {
        onFileDragHover?(false)
    }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        onFileDragHover?(false)
        return onFileDrop?(sender.draggingPasteboard) == true
    }

    func cancelPress() {
        start = nil
        moving = false
    }

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    override func mouseDown(with event: NSEvent) {
        start = window?.convertPoint(toScreen: event.locationInWindow)
        offset = event.locationInWindow
        grabbed?(event.timestamp)
        moving = false
    }

    override func mouseDragged(with event: NSEvent) {
        guard let start else { return }
        guard let point = window?.convertPoint(toScreen: event.locationInWindow) else { return }
        if moving || hypot(point.x - start.x, point.y - start.y) >= 5 {
            moving = true
            dragged?(CGPoint(x: point.x - offset.x, y: point.y - offset.y), event.timestamp)
        }
    }

    override func mouseUp(with event: NSEvent) {
        guard pressed else { return }
        let wasDragged = moving
        cancelPress()
        if wasDragged { released?(event.timestamp) }
        else if event.clickCount == 2 { doubleClicked?() }
        else { clicked?() }
    }

    override func rightMouseDown(with event: NSEvent) { onMenu?(event) }
}
