import Foundation
import CoreGraphics
import Testing
@testable import DeskPetCore

@Suite("Core & Motion")
struct CoreAndMotionTests {
    @Test func pointerMotionPhysicsAndDeterminism() {
        let bounds = CGRect(x: 0, y: 0, width: 360, height: 200)
        var motion = PointerMotion()
        motion.grab(at: CGPoint(x: 80, y: 80), now: 1)
        motion.drag(to: CGPoint(x: 90, y: 90), now: 1.02)
        motion.drag(to: CGPoint(x: 150, y: 110), now: 1.07)
        _ = motion.step(now: 1.08, bounds: [bounds])
        #expect(motion.position.x > 80)
        #expect(motion.position.x < 150)

        motion.release(now: 1.08, width: 140)
        #expect(motion.flying)
        #expect(motion.velocity.dx > 0)

        var at120Hz = motion
        var at60Hz = motion
        for frame in 1...60 {
            _ = at60Hz.step(now: 1.08 + Double(frame) / 60, bounds: [bounds])
            for half in (2 * frame - 1)...(2 * frame) {
                _ = at120Hz.step(now: 1.08 + Double(half) / 120, bounds: [bounds])
            }
            #expect(hypot(at60Hz.position.x - at120Hz.position.x, at60Hz.position.y - at120Hz.position.y) < 0.1)
        }

        var reversed = false
        for step in 1...1000 {
            _ = motion.step(now: 1.08 + Double(step) / 60, bounds: [bounds])
            #expect(motion.position.x >= 0 && motion.position.x <= bounds.maxX && motion.position.y >= 0)
            if motion.velocity.dx < 0 { reversed = true }
        }
        #expect(reversed)
        #expect(!motion.flying)
        #expect(abs(motion.position.y - bounds.minY) < 0.01)

        // Slingshot double-press reverse launch
        motion.grab(at: CGPoint(x: 80, y: 80), now: 30)
        motion.grab(at: CGPoint(x: 80, y: 80), now: 30.15)
        motion.drag(to: CGPoint(x: 140, y: 80), now: 30.18)
        _ = motion.step(now: 30.2, bounds: [bounds])
        motion.release(now: 31, width: 140)
        #expect(motion.flying)
        #expect(motion.velocity.dx < 0)
    }

    @Test func windowEdgeCrossing() {
        let body = CGRect(x: 0, y: 0, width: 20, height: 30)
        let window = CGRect(x: 40, y: 0, width: 80, height: 80)
        #expect(WindowEdge.crossed(by: body, moving: CGPoint(x: 100, y: 0), window: window) == .left)
        #expect(WindowEdge.crossed(by: body.offsetBy(dx: 150, dy: 0), moving: CGPoint(x: -100, y: 0), window: window) == .right)
        #expect(WindowEdge.crossed(by: body.offsetBy(dx: 50, dy: 110), moving: CGPoint(x: 0, y: -100), window: window) == .top)
        #expect(WindowEdge.crossed(by: body.offsetBy(dx: 0, dy: 110), moving: CGPoint(x: 100, y: 0), window: window) == nil)
    }

    @Test func multiDisplayCrossingsAndBounds() {
        let primary = PetDisplay(id: 1, frame: CGRect(x: 0, y: 0, width: 1440, height: 900), usable: CGRect(x: 0, y: 40, width: 1440, height: 830))
        let left = PetDisplay(id: 2, frame: CGRect(x: -1440, y: -300, width: 1440, height: 900), usable: CGRect(x: -1440, y: -260, width: 1440, height: 830))
        let top = PetDisplay(id: 3, frame: CGRect(x: -1872, y: 600, width: 1440, height: 900), usable: CGRect(x: -1872, y: 640, width: 1440, height: 830))
        let layout = PetDesktop(displays: [primary, left, top])
        let size = CGSize(width: 240, height: 140)
        let origin = CGPoint(x: 900, y: 80)
        let target = CGPoint(x: top.usable.midX, y: top.usable.midY)
        let route = layout.crossings(from: origin, to: target, size: size)
        #expect(route?.count == 4)

        let bounds = layout.movementBounds(size: size)
        var previous = origin
        for stop in (route ?? []) + [target] {
            for step in 0...20 {
                let t = Double(step) / 20
                let point = CGPoint(x: previous.x + (stop.x - previous.x) * t, y: previous.y + (stop.y - previous.y) * t)
                let visible = PetDesktop.constrain(point, to: bounds)
                #expect(hypot(visible.x - point.x, visible.y - point.y) < 0.01)
            }
            previous = stop
        }
    }

    @Test func walkAndIdleAnimationMath() {
        // Native-rate playback: a 60 fps idle advances exactly one sample per 60 Hz tick (no repeats, no skips),
        // and the rest length snaps to whole loops so it ends right on the loop seam.
        for seconds in [15, 30, 37, 45, 60, 75] {
            let rest = IdleRest(after: .violin, clipFrames: 601, clipFPS: 60, seconds: seconds)
            #expect(abs(rest.duration - Double(seconds)) <= 601.0 / 60 / 2 + 1e-9)
            let ticks = Int((rest.duration * 60).rounded())
            #expect(ticks % 601 == 0)
            var previous = -1
            for tick in 0..<ticks {
                let frame = rest.frame(at: (Double(tick) + 0.5) / 60)!
                #expect(frame == (previous + 1) % 601)
                previous = frame
            }
            #expect(previous == 600)
            #expect(rest.frame(at: rest.duration) == nil)
        }
        let legacy = IdleRest(after: .violin, clipFrames: 241, seconds: 40)
        #expect(abs(legacy.duration - 4 * 241.0 / 24) < 1e-9)

        let longRun = WalkPlayback(distance: 2000, spriteWidth: Clip.canvas.width)
        for tick in 27..<127 {
            #expect(longRun.sample(at: Double(tick)).frame == 27 + (tick - 27) % 10)
        }

        // Direct travel (used for corner docking and equal/higher window hops) takes shortest path with zero trip poses.
        let direct = WindowTravel(
            from: CGPoint(x: 2000, y: 1200),
            to: CGPoint(x: 1200, y: 800),
            size: CGSize(width: 277, height: 162),
            climbing: false,
            facesRight: false,
            edgeX: 1200,
            edgeBaseY: 800,
            direct: true
        )
        var finished = false
        for step in 0...600 {
            let s = direct.sample(Double(step) / 60)
            #expect(s.pose < 53)
            #expect(s.tilt == 0)
            if s.done {
                #expect(s.point == CGPoint(x: 1200, y: 800))
                finished = true
                break
            }
        }
        #expect(finished)

        // Direct hop between two high windows stays strictly below maxY with smooth per-frame steps (no teleports).
        let hop = WindowTravel(
            from: CGPoint(x: 400, y: 1690),
            to: CGPoint(x: 1200, y: 1690),
            size: CGSize(width: 277, height: 162),
            climbing: true,
            facesRight: true,
            edgeX: 1200,
            edgeBaseY: 1000,
            direct: true,
            allowArc: true,
            maxY: 1698
        )
        var prevHop = hop.from
        for step in 0...600 {
            let s = hop.sample(Double(step) / 60)
            #expect(s.point.y <= 1698.001)
            #expect(hypot(s.point.x - prevHop.x, s.point.y - prevHop.y) < 12)
            prevHop = s.point
            if s.done { break }
        }
    }

    @Test func chromeWatchFrameAndBiliCue() {
        let pip = CGRect(x: 100, y: 200, width: 300, height: 180)
        let row: [String: Any] = [
            kCGWindowOwnerPID as String: Int32(42),
            kCGWindowName as String: "画中画",
            kCGWindowLayer as String: 3,
            kCGWindowNumber as String: UInt32(5),
            kCGWindowBounds as String: pip.dictionaryRepresentation
        ]
        #expect(ChromeWatch.frame(in: [row], pids: [7], desktopTop: 900) == nil)
        #expect(ChromeWatch.frame(in: [row], pids: [42], desktopTop: 900)?.id == 5)

        let cue = BiliCue(video: "/video/BV1xx", kind: "mini", rect: [10, 20, 320, 180], transcript: nil, ready: true, sampled: nil, loading: nil)
        #expect(cue.frame(desktopTop: 900) == CGRect(x: 10, y: 700, width: 320, height: 180))
    }

    @Test func tightCropAndCleanBGRACropRemovesHEVCFloorAndAdditiveGlow() {
        // Verify tight non-empty crop detection & zero-swap BGRA cleaning on a 128x64 canvas with a 20x16 opaque patch at (40, 20)
        var frame = [UInt8](repeating: 0, count: 128 * 64 * 4)
        // Fill background with HEVC A=1 noise and an A=0 RGB-ringing pixel
        for i in 0..<(128 * 64) { frame[i * 4 + 3] = 1 }
        frame[0] = 24; frame[1] = 26; frame[2] = 27; frame[3] = 0
        // Place opaque pixels inside x=40..<60, y=20..<36
        for y in 20..<36 {
            for x in 40..<60 {
                let off = (y * 128 + x) * 4
                frame[off] = 10; frame[off + 1] = 20; frame[off + 2] = 30; frame[off + 3] = 254
            }
        }
        // Place an additive fringe pixel (B=90, G=40, R=120, A=50) and a valid semi-transparent pixel (60, 70, 80, 160)
        let edgeOff = (20 * 128 + 40) * 4
        frame[edgeOff] = 90; frame[edgeOff + 1] = 40; frame[edgeOff + 2] = 120; frame[edgeOff + 3] = 50
        let validOff = (20 * 128 + 41) * 4
        frame[validOff] = 60; frame[validOff + 1] = 70; frame[validOff + 2] = 80; frame[validOff + 3] = 160

        let crop = frame.withUnsafeBytes { s in
            computeTightCrop(srcBase: s.baseAddress!, srcRowBytes: 128 * 4, width: 128, height: 64)
        }
        #expect(crop.x <= 36 && crop.y <= 16)
        #expect(crop.x + crop.w >= 64 && crop.y + crop.h >= 40)
        #expect(crop.w < 128 && crop.h < 64)
        #expect(crop.w % 32 == 0 && crop.h % 32 == 0)

        var cropped = [UInt8](repeating: 77, count: crop.w * crop.h * 4)
        frame.withUnsafeBytes { s in
            cropped.withUnsafeMutableBytes { d in
                cleanBGRACrop(
                    srcBase: s.baseAddress!, srcRowBytes: 128 * 4, dstBase: d.baseAddress!,
                    cropX: crop.x, cropY: crop.y, cropWidth: crop.w, cropHeight: crop.h
                )
            }
        }
        #expect(Array(cropped[0..<4]) == [0, 0, 0, 0])
        let ce = ((20 - crop.y) * crop.w + (40 - crop.x)) * 4
        #expect(Array(cropped[ce..<(ce + 4)]) == [50, 40, 50, 50])
        let cv = ((20 - crop.y) * crop.w + (41 - crop.x)) * 4
        #expect(Array(cropped[cv..<(cv + 4)]) == [60, 70, 80, 160])
        let co = ((25 - crop.y) * crop.w + (45 - crop.x)) * 4
        #expect(Array(cropped[co..<(co + 4)]) == [10, 20, 30, 255])

        // Also exercise odd width tail path (width=5, height=1)
        let tailSrc: [UInt8] = [
            25, 25, 25, 0,   40, 40, 40, 4,   12, 12, 12, 15,  1, 1, 1, 1,   90, 40, 120, 50
        ]
        var tailDst = [UInt8](repeating: 99, count: tailSrc.count)
        tailSrc.withUnsafeBytes { s in
            tailDst.withUnsafeMutableBytes { d in
                cleanBGRACrop(srcBase: s.baseAddress!, srcRowBytes: 20, dstBase: d.baseAddress!, cropX: 0, cropY: 0, cropWidth: 5, cropHeight: 1)
            }
        }
        #expect(Array(tailDst[0..<16]) == Array(repeating: 0, count: 16))
        #expect(Array(tailDst[16..<20]) == [50, 40, 50, 50])
    }

    @Test func longDistanceBlinkTravelCurvesAndReduceMotion() {
        let from = CGPoint(x: 100, y: 80)
        // Screen-aware thresholds: mid-distance runs naturally on wide displays; long cross-screen and cross-display hops blink.
        let midWide = CGPoint(x: 920, y: 120) // ~821pt
        let farWide = CGPoint(x: 1500, y: 120) // ~1401pt
        #expect(!BlinkTravel.shouldBlink(from: from, to: midWide, spriteWidth: 277, screenWidth: 3360, crossesDisplay: false))
        #expect(BlinkTravel.shouldBlink(from: from, to: farWide, spriteWidth: 277, screenWidth: 3360, crossesDisplay: false))
        // Idle random strolls without a definite target must NEVER blink, even across wide displays.
        #expect(!BlinkTravel.shouldBlink(from: from, to: farWide, spriteWidth: 277, screenWidth: 3360, crossesDisplay: false, hasDefiniteTarget: false))
        #expect(!BlinkTravel.shouldBlink(from: from, to: farWide, spriteWidth: 277, screenWidth: 3360, crossesDisplay: true, hasDefiniteTarget: false))
        #expect(BlinkTravel.shouldBlink(from: from, to: CGPoint(x: 740, y: 80), spriteWidth: 277, screenWidth: 3360, crossesDisplay: true))
        // Standard 14" laptop screen (~1512pt): ~886pt threshold
        #expect(!BlinkTravel.shouldBlink(from: from, to: CGPoint(x: 750, y: 80), spriteWidth: 277, screenWidth: 1512, crossesDisplay: false))
        #expect(BlinkTravel.shouldBlink(from: from, to: CGPoint(x: 1080, y: 80), spriteWidth: 277, screenWidth: 1512, crossesDisplay: false))

        let blink = BlinkTravel(from: from, to: farWide, facingRight: true, reduceMotion: false)
        let start = blink.sample(at: 0)
        #expect(start.position == from && !start.teleported && !start.done && abs(start.alpha - 1) < 0.001 && start.hydroGlow == 0)

        // Beat 1: playful crouch before vanish
        let crouch = blink.sample(at: BlinkTravel.anticipationDuration * 0.7)
        #expect(crouch.position == from && !crouch.teleported && crouch.scaleX > 1 && crouch.scaleY < 1 && crouch.hydroGlow > 0)

        // Beat 2: hydro-zip upward stretch & fade
        let vanishMid = blink.sample(at: BlinkTravel.anticipationDuration + (BlinkTravel.vanishDuration - BlinkTravel.anticipationDuration) * 0.75)
        #expect(vanishMid.position == from && !vanishMid.teleported && vanishMid.scaleX < 1 && vanishMid.scaleY > 1 && vanishMid.yOffset > 0 && vanishMid.hydroGlow > 0.4)

        // Beat 3: brief arrival portal lead at destination while invisible
        let portalLead = blink.sample(at: (BlinkTravel.vanishDuration + BlinkTravel.arriveLeadDuration) * 0.5)
        #expect(portalLead.position == farWide && portalLead.teleported && !portalLead.done && portalLead.alpha == 0)

        // Beat 4: materialize & settle
        let emerge = blink.sample(at: BlinkTravel.arriveLeadDuration + 0.08)
        #expect(emerge.position == farWide && emerge.teleported && !emerge.done && emerge.alpha > 0.5)

        let end = blink.sample(at: BlinkTravel.totalDuration)
        #expect(end.position == farWide && end.teleported && end.done && end.scaleX == 1 && end.scaleY == 1 && end.yOffset == 0 && end.alpha == 1 && end.hydroGlow == 0)

        let reduced = BlinkTravel(from: from, to: farWide, facingRight: false, reduceMotion: true)
        let redBefore = reduced.sample(at: BlinkTravel.reducedDuration * 0.25)
        #expect(redBefore.position == from && !redBefore.teleported && redBefore.scaleX == 1 && redBefore.scaleY == 1)
        let redAfter = reduced.sample(at: BlinkTravel.reducedDuration * 0.75)
        #expect(redAfter.position == farWide && redAfter.teleported && redAfter.scaleX == 1 && redAfter.scaleY == 1)
        #expect(reduced.sample(at: BlinkTravel.reducedDuration).done)
    }

    @Test func desktopFiveClickSummonAndEmptyDesktopDetection() {
        var tracker = DesktopSummonTracker()
        let spot = CGPoint(x: 420, y: 310)
        // 4 rapid clicks do not trigger; 5th triggers and returns destination.
        for i in 0..<4 {
            #expect(tracker.recordDesktopClick(at: CGPoint(x: spot.x + CGFloat(i) * 4, y: spot.y), now: 10 + Double(i) * 0.18) == nil)
        }
        let triggered = tracker.recordDesktopClick(at: CGPoint(x: spot.x + 10, y: spot.y + 6), now: 10.72)
        #expect(triggered == CGPoint(x: spot.x + 10, y: spot.y + 6))

        // Immediate extra clicks during cooldown are ignored.
        for i in 0..<5 {
            #expect(tracker.recordDesktopClick(at: spot, now: 10.80 + Double(i) * 0.12) == nil)
        }

        // Timeout (> 0.75s) resets streak to 1.
        for i in 0..<3 {
            #expect(tracker.recordDesktopClick(at: spot, now: 20 + Double(i) * 0.2) == nil)
        }
        #expect(tracker.recordDesktopClick(at: spot, now: 21.3) == nil)
        #expect(tracker.recordDesktopClick(at: spot, now: 21.5) == nil)

        // Scattering far away (> 56pt) resets streak; 4 more clicks at the new spot trigger on the 5th.
        let otherSpot = CGPoint(x: 900, y: 500)
        #expect(tracker.recordDesktopClick(at: otherSpot, now: 21.6) == nil)
        for i in 1..<4 {
            #expect(tracker.recordDesktopClick(at: otherSpot, now: 21.6 + Double(i) * 0.15) == nil)
        }
        #expect(tracker.recordDesktopClick(at: otherSpot, now: 22.2) == otherSpot)

        // Empty desktop hit test: excludes normal app windows, Finder folders, floating PiP, desktop widgets, Dock/MenuBar;
        // ignores corporate full-screen transparent overlays (layer > 3).
        let screen = CGRect(x: 0, y: 0, width: 3360, height: 1890)
        let visible = CGRect(x: 0, y: 0, width: 3360, height: 1860)
        let desktopTop: CGFloat = 1890
        let rows: [[String: Any]] = [
            // Full-screen watermark overlay at layer 7 — must NOT block empty desktop clicks
            [
                kCGWindowLayer as String: 7,
                kCGWindowOwnerName as String: "YunshuAgent",
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: CGRect(x: 0, y: 0, width: 3360, height: 1890).dictionaryRepresentation
            ],
            // Normal Chrome window at CG (0, 960, 1680, 930) -> AppKit y in 0..930, x in 0..1680
            [
                kCGWindowLayer as String: 0,
                kCGWindowOwnerName as String: "Google Chrome",
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: CGRect(x: 0, y: 960, width: 1680, height: 930).dictionaryRepresentation
            ],
            // Finder folder window at CG (1800, 200, 600, 400) -> AppKit y in 1290..1690, x in 1800..2400
            [
                kCGWindowLayer as String: 0,
                kCGWindowOwnerName as String: "访达",
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: CGRect(x: 1800, y: 200, width: 600, height: 400).dictionaryRepresentation
            ],
            // Desktop widget at CG (8, 38, 360, 180) -> AppKit y in 1672..1852, x in 8..368
            [
                kCGWindowLayer as String: -2147483601,
                kCGWindowOwnerName as String: "通知中心",
                kCGWindowAlpha as String: 1.0,
                kCGWindowBounds as String: CGRect(x: 8, y: 38, width: 360, height: 180).dictionaryRepresentation
            ]
        ]
        let snapshot = WindowInfo.list(from: rows)

        // Empty right-bottom desktop spot
        #expect(DesktopSummonTracker.isEmptyDesktop(at: CGPoint(x: 2600, y: 400), screenFrame: screen, visibleFrame: visible, rows: snapshot, desktopTop: desktopTop))
        // Inside Chrome window -> false
        #expect(!DesktopSummonTracker.isEmptyDesktop(at: CGPoint(x: 800, y: 400), screenFrame: screen, visibleFrame: visible, rows: snapshot, desktopTop: desktopTop))
        // Inside Finder folder window -> false
        #expect(!DesktopSummonTracker.isEmptyDesktop(at: CGPoint(x: 2000, y: 1400), screenFrame: screen, visibleFrame: visible, rows: snapshot, desktopTop: desktopTop))
        // Inside Desktop widget -> false
        #expect(!DesktopSummonTracker.isEmptyDesktop(at: CGPoint(x: 100, y: 1750), screenFrame: screen, visibleFrame: visible, rows: snapshot, desktopTop: desktopTop))
        // Inside Menu Bar (outside visibleFrame) -> false
        #expect(!DesktopSummonTracker.isEmptyDesktop(at: CGPoint(x: 2600, y: 1875), screenFrame: screen, visibleFrame: visible, rows: snapshot, desktopTop: desktopTop))
    }

    @Test func autonomyLevelControlsTravelFrequencyAndIdleWindow() {
        var quietTravels = 0
        var standardTravels = 0
        var livelyTravels = 0
        for roll: UInt32 in 0..<1800 {
            if Activity.cube.nextDaily(facingRight: false, roll: roll, autonomy: .quiet).travels { quietTravels += 1 }
            if Activity.cube.nextDaily(facingRight: false, roll: roll, autonomy: .standard).travels { standardTravels += 1 }
            if Activity.cube.nextDaily(facingRight: false, roll: roll, autonomy: .lively).travels { livelyTravels += 1 }
        }
        #expect(quietTravels == 0)
        #expect(standardTravels == 100)
        #expect(livelyTravels == 300)
        #expect(AutonomyLevel.lively.idleSecondsRange.upperBound <= AutonomyLevel.standard.idleSecondsRange.lowerBound)
        #expect(AutonomyLevel.quiet.idleSecondsRange.lowerBound > AutonomyLevel.standard.idleSecondsRange.lowerBound)

        let saved = SavedPetPosition(x: 1234.5, y: 678.25, displayID: 42)
        let data = try! JSONEncoder().encode(saved)
        let decoded = try! JSONDecoder().decode(SavedPetPosition.self, from: data)
        #expect(decoded == saved)
    }
}
