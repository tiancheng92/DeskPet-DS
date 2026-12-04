import Foundation
import Testing
@testable import DeskPetCore

@Suite("Playback Lookahead")
struct PlaybackLookaheadTests {
    private let looping = PlaybackLookahead(sampleCount: 601, loop: true)
    private let oneShot = PlaybackLookahead(sampleCount: 601, loop: false)

    @Test func strideFollowsLowRatePlayback() {
        // 60 fps clip on a 12 Hz (sleep) display link advances 5 samples per tick, 15 at 4 Hz.
        #expect(looping.stride(previous: 100, current: 105, estimate: 1) == 5)
        #expect(looping.stride(previous: 100, current: 115, estimate: 5) == 15)
        // Loop wrap still counts forward.
        #expect(looping.stride(previous: 598, current: 2, estimate: 1) == 5)
        // Repeated samples, backward jumps (walk stride loop), seeks and the first request keep the estimate.
        #expect(looping.stride(previous: 100, current: 100, estimate: 5) == 5)
        #expect(oneShot.stride(previous: 185, current: 135, estimate: 2) == 2)
        #expect(oneShot.stride(previous: 0, current: 300, estimate: 1) == 1)
        #expect(oneShot.stride(previous: nil, current: 40, estimate: 3) == 3)
        #expect(oneShot.stride(previous: nil, current: 40, estimate: 0) == 1)
    }

    @Test func targetsAreStrideSpacedAndRespectClipEnds() {
        #expect(looping.targets(after: 100, stride: 1) == [101, 102, 103, 104])
        #expect(looping.targets(after: 100, stride: 5) == [105, 110, 115, 120])
        #expect(looping.targets(after: 590, stride: 5) == [595, 600, 4, 9]) // 601 samples: 0...600
        #expect(oneShot.targets(after: 590, stride: 5) == [595, 600])
        #expect(oneShot.targets(after: -1, stride: 1) == [0, 1, 2, 3])
        #expect(oneShot.targets(after: 600, stride: 1).isEmpty)
        // Strides are clamped to the tracked range.
        #expect(looping.targets(after: 0, stride: 500) == [60, 120, 180, 240])
    }

    @Test func lowRateTicksHitThePrefetchedWindow() {
        // Simulate the main-thread loop: every tick requests `index`, takes the nearest buffered sample and
        // replans after it. With a 5-sample stride every request after the first is served from the buffer.
        var buffer = Set<Int>()
        var estimate = 1
        var previous: Int?
        var misses = 0
        for tick in 0..<240 { // crosses the 601-sample loop wrap
            let index = (tick * 5) % 601
            estimate = looping.stride(previous: previous, current: index, estimate: estimate)
            previous = index
            if let hit = looping.nearest(to: index, in: buffer, tolerance: PlaybackLookahead.tolerance(stride: estimate)) {
                buffer.remove(hit)
            } else {
                misses += 1
            }
            buffer = buffer.filter { looping.isAhead($0, of: index, stride: estimate) }
            buffer.formUnion(looping.targets(after: index, stride: estimate)) // background decoder keeps up
        }
        #expect(misses == 1) // only the cold first request
    }

    @Test func nearestPrefersExactThenEarlierWithinTolerance() {
        #expect(looping.nearest(to: 10, in: [9, 10, 11], tolerance: 1) == 10)
        #expect(looping.nearest(to: 10, in: [9, 11], tolerance: 1) == 9)
        #expect(looping.nearest(to: 10, in: [11, 13], tolerance: 1) == 11)
        #expect(looping.nearest(to: 10, in: [12], tolerance: 1) == nil)
        #expect(looping.nearest(to: 0, in: [600], tolerance: 1) == 600)
        #expect(oneShot.nearest(to: 0, in: [600], tolerance: 1) == nil)
        #expect(oneShot.nearest(to: 7, in: [7], tolerance: 0) == 7)
        #expect(oneShot.nearest(to: 7, in: [8], tolerance: 0) == nil)
        #expect(PlaybackLookahead.tolerance(stride: 1) == 1)
        #expect(PlaybackLookahead.tolerance(stride: 5) == 2)
        #expect(PlaybackLookahead.tolerance(stride: 15) == 7)
    }

    @Test func windowRetentionAndSequentialReader() {
        #expect(looping.isAhead(105, of: 100, stride: 5))
        #expect(looping.isAhead(122, of: 100, stride: 5))
        #expect(!looping.isAhead(123, of: 100, stride: 5))
        #expect(!looping.isAhead(100, of: 100, stride: 5))
        #expect(!looping.isAhead(95, of: 100, stride: 5))
        #expect(looping.isAhead(3, of: 598, stride: 5))
        #expect(!oneShot.isAhead(3, of: 598, stride: 5))

        // The reader decodes forward through small gaps and only reopens for backward jumps and long seeks.
        #expect(PlaybackLookahead.needsReopen(lastDecoded: nil, target: 0))
        #expect(!PlaybackLookahead.needsReopen(lastDecoded: 100, target: 115))
        #expect(!PlaybackLookahead.needsReopen(lastDecoded: 100, target: 100 + PlaybackLookahead.maxForwardGap))
        #expect(PlaybackLookahead.needsReopen(lastDecoded: 100, target: 101 + PlaybackLookahead.maxForwardGap))
        #expect(PlaybackLookahead.needsReopen(lastDecoded: 100, target: 100))
        #expect(PlaybackLookahead.needsReopen(lastDecoded: 600, target: 3))
    }
}

@Suite("Playback stride debounce")
struct PlaybackStrideDebounceTests {
    @Test func singleLateTickDoesNotChangeStride() {
        // Steady 1-sample playback with an occasional 2-sample step (a late display-link tick).
        var stride = 1, previousRaw: Int? = nil
        for raw in [1, 1, 2, 1, 1, 1, 2, 1, 2, 1] {
            stride = PlaybackLookahead.settledStride(raw: raw, previousRaw: previousRaw, current: stride)
            previousRaw = raw
            #expect(stride == 1)
        }
    }

    @Test func sustainedStrideIsAdoptedAndShrinkingIsImmediate() {
        // Sleep at 12 Hz advances 5 samples per tick: adopted on the second agreeing step.
        #expect(PlaybackLookahead.settledStride(raw: 5, previousRaw: 1, current: 1) == 1)
        #expect(PlaybackLookahead.settledStride(raw: 5, previousRaw: 5, current: 1) == 5)
        // Back to 60 Hz: one 1-sample step is enough.
        #expect(PlaybackLookahead.settledStride(raw: 1, previousRaw: 5, current: 5) == 1)
        #expect(PlaybackLookahead.settledStride(raw: 3, previousRaw: 5, current: 5) == 3)
    }
}

@Suite("Low-rate loop cache and video placement")
struct LowRateAndPlacementTests {
    @Test func lowRateGridIsStableAcrossLoopPasses() {
        let rules = PlaybackLookahead(sampleCount: 601, loop: true)
        // Sleep at 12 Hz on a 60 fps loop advances 5 samples per tick; gcd(5, 601) = 1, so unquantized passes differ.
        var visited = Set<Int>()
        var sample = 0
        for _ in 0..<(121 * 6) { visited.insert(rules.quantized(sample, quantum: 5)); sample += 5 }
        #expect(visited.count == rules.gridCount(quantum: 5))
        #expect(rules.gridCount(quantum: 5) == 121)
        #expect(visited.allSatisfy { $0 % 5 == 0 && $0 < 601 })
        #expect(rules.quantized(604, quantum: 5) == 0)   // wraps first
        #expect(rules.quantized(7, quantum: 1) == 7)
        #expect(PlaybackLookahead.lowRateMinimumStride == 3)
    }

    @Test func placementMapsCroppedVideoIntoSourceFrame() {
        let cropped = VideoPlacement(originX: 190, originY: 40, sourceWidth: 640, sourceHeight: 360)
        let placed = cropped.place(CropBox(x: 10, y: 5, w: 100, h: 200), bufferWidth: 252, bufferHeight: 296)
        #expect(placed.crop.x == 200 && placed.crop.y == 45 && placed.crop.w == 100 && placed.crop.h == 200)
        #expect(placed.fullWidth == 640 && placed.fullHeight == 360)
        // Full-frame movies (no catalog crop fields) keep their own size: identical to the previous behaviour.
        let full = VideoPlacement.identity.place(CropBox(x: 3, y: 4, w: 5, h: 6), bufferWidth: 640, bufferHeight: 360)
        #expect(full.crop.x == 3 && full.crop.y == 4 && full.fullWidth == 640 && full.fullHeight == 360)
    }

    @Test func catalogCropFieldsAreOptional() throws {
        let legacy = try JSONDecoder().decode(MovieInfo.self, from: Data(#"{"id":"idle","name":"a","group":"g","frames":601,"width":320,"height":180,"top":20,"fps":60}"#.utf8))
        #expect(legacy.placement == .identity)
        let cropped = try JSONDecoder().decode(MovieInfo.self, from: Data(#"{"id":"idle","name":"a","group":"g","frames":601,"width":320,"height":180,"top":20,"fps":60,"cropX":190,"cropY":40,"sourceWidth":640,"sourceHeight":360}"#.utf8))
        #expect(cropped.placement == VideoPlacement(originX: 190, originY: 40, sourceWidth: 640, sourceHeight: 360))
    }
}
