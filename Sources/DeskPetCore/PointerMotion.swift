import Foundation

// Screen points use AppKit's upward Y axis. Keep subpixel position between window updates.
struct PointerMotion: Sendable {
    private(set) var position = CGPoint.zero
    private(set) var velocity = CGVector.zero
    private(set) var flying = false
    private(set) var landingSpeed: CGFloat = 0
    private var anchor = CGPoint.zero
    private var target: CGPoint?
    private var sling = false
    private var lastPress = -Double.infinity
    private var lastTick = 0.0
    private var samples: [(point: CGPoint, time: TimeInterval)] = []

    mutating func translate(by delta: CGVector) {
        guard active else { return }
        position.x += delta.dx
        position.y += delta.dy
        anchor.x += delta.dx
        anchor.y += delta.dy
        target?.x += delta.dx
        target?.y += delta.dy
    }

    mutating func grab(at origin: CGPoint, now: TimeInterval) {
        position = origin
        anchor = origin
        target = nil
        flying = false
        velocity = .zero
        samples.removeAll(keepingCapacity: true)
        sling = now - lastPress < 0.2
        lastPress = sling ? -.infinity : now
        lastTick = now
    }

    mutating func drag(to point: CGPoint, now: TimeInterval) {
        target = point
        samples.removeAll { now - $0.time > 0.15 }
        samples.append((point, now))
    }

    mutating func release(now: TimeInterval, width: CGFloat) {
        defer { samples.removeAll(keepingCapacity: true) }
        guard target != nil else { return }
        target = nil
        velocity = .zero
        lastTick = now
        if sling {
            let gain = 1200 / (width * 0.6)
            velocity = CGVector(dx: (anchor.x - position.x) * gain, dy: (anchor.y - position.y) * gain)
        } else {
            let recent = samples.filter { now - $0.time <= 0.15 }
            guard let first = recent.first, let last = recent.last else { return }
            let span = last.time - first.time
            guard span >= 0.02 else { return }
            let dx = (last.point.x - first.point.x) / span, dy = (last.point.y - first.point.y) / span
            let average = hypot(dx, dy)
            guard average > 0 else { return }
            var speeds: [(CGFloat, TimeInterval)] = []
            var previous = first
            for sample in recent.dropFirst() where sample.time - previous.time >= 0.008 {
                speeds.append((hypot(sample.point.x - previous.point.x, sample.point.y - previous.point.y) / (sample.time - previous.time), sample.time))
                previous = sample
            }
            let peak = speeds.map { $0.0 }.max() ?? average
            var gain = 1.0
            if let a = speeds.first, let b = speeds.last {
                let acceleration = (b.0 - a.0) / max(0.02, b.1 - a.1)
                gain += 0.6 * min(1, max(0, acceleration / 8000))
            }
            let speed = 3600 * (1 - exp(-(average + peak) * 0.5 * gain / 3600))
            guard speed >= 500 else { return }
            velocity = CGVector(dx: dx / average * speed, dy: dy / average * speed)
        }
        flying = velocity != .zero
    }

    mutating func pushOffWall(outward: CGFloat) {
        velocity.dx = outward * max(500, velocity.dx * outward)
        velocity.dy = max(280, velocity.dy)
        flying = true
    }

    var active: Bool { target != nil || flying }

    mutating func step(now: TimeInterval, bounds: [CGRect]) -> CGFloat {
        landingSpeed = 0
        guard active else { return 0 }
        var remaining = min(0.05, max(0, now - lastTick))
        lastTick = now
        var impact: CGFloat = 0
        while remaining > 0 {
            let dt = min(remaining, 1.0 / 120)
            remaining -= dt
            if let target {
                velocity.dx += ((target.x - position.x) * 200 - velocity.dx * 30) * dt
                velocity.dy += ((target.y - position.y) * 200 - velocity.dy * 30) * dt
            } else {
                velocity.dy -= 1400 * dt
            }
            let x = position.x + velocity.dx * dt, y = position.y + velocity.dy * dt
            position = PetDesktop.constrain(CGPoint(x: x, y: y), to: bounds)
            if x != position.x {
                impact = max(impact, abs(velocity.dx))
                velocity.dx = flying ? -velocity.dx * 0.78 : 0
            }
            if y != position.y {
                if flying && y < position.y { landingSpeed = max(landingSpeed, abs(velocity.dy)) }
                impact = max(impact, abs(velocity.dy))
                velocity.dy = flying ? -velocity.dy * 0.78 : 0
                if flying && y < position.y && velocity.dy < 40 {
                    velocity.dy = 0
                    velocity.dx *= exp(-2.5 * dt)
                    if abs(velocity.dx) < 15 { flying = false; velocity = .zero; break }
                }
            }
        }
        return flying ? impact : 0
    }
}

enum WindowEdge: Equatable, Sendable {
    case left, right, top

    static func crossed(by body: CGRect, moving delta: CGPoint, window: CGRect) -> Self? {
        var earliest = Double.infinity
        var edge: Self?
        func check(_ candidate: Self, _ time: CGFloat, _ contact: CGFloat, within range: ClosedRange<CGFloat>) {
            if (0...1).contains(time), time < earliest, range.contains(contact) { earliest = time; edge = candidate }
        }
        if delta.x != 0 {
            let left = delta.x > 0
            let t = ((left ? window.minX : window.maxX) - (left ? body.maxX : body.minX)) / delta.x
            check(left ? .left : .right, t, body.midY + t * delta.y, within: window.minY...window.maxY)
        }
        if delta.y < 0 {
            let t = (window.maxY - body.minY) / delta.y
            check(.top, t, body.midX + t * delta.x, within: window.minX...window.maxX)
        }
        return edge
    }
}
