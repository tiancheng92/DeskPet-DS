import Foundation

/// Pure index arithmetic for the background clip decoders.
///
/// Playback requests samples at `clipFPS / displayLinkFPS` per tick: a 60 fps clip shown by a 12 Hz
/// (sleep) or 4 Hz (system rest) display link advances 5 or 15 samples per tick, and walking advances
/// 1–2 samples per 60 Hz tick. The lookahead therefore prefetches `anchor + k * stride` instead of
/// `anchor + 1 ... anchor + 4`, and lookups accept the nearest prefetched sample within half a stride.
struct PlaybackLookahead: Equatable, Sendable {
    /// Decoded frames kept ahead of the playhead.
    static let count = 4
    /// Largest per-tick advance tracked (one second of a 60 fps clip). Bigger jumps are seeks.
    static let maxStride = 60
    /// A sequential reader decodes through gaps up to this many samples instead of reopening at a keyframe.
    /// The bundled HEVC clips have a keyframe every 120 samples, so a reopen costs ~60 decodes on average.
    static let maxForwardGap = 60

    let sampleCount: Int
    let loop: Bool

    /// Wraps `index` into the clip for looping clips, or returns `nil` when it falls outside a one-shot clip.
    func normalized(_ index: Int) -> Int? {
        guard sampleCount > 0 else { return nil }
        if loop { return ((index % sampleCount) + sampleCount) % sampleCount }
        return (0..<sampleCount).contains(index) ? index : nil
    }

    /// Playback-order distance from `from` to `to` (wrapping forward for looping clips).
    func forwardDistance(from: Int, to: Int) -> Int {
        let delta = to - from
        guard loop, sampleCount > 0, delta < 0 else { return delta }
        return delta + sampleCount
    }

    /// Updated per-tick stride after playback moved from `previous` to `current`.
    /// Pauses (repeated samples), backward jumps and seeks keep the previous estimate.
    func stride(previous: Int?, current: Int, estimate: Int) -> Int {
        let fallback = min(Self.maxStride, max(1, estimate))
        guard let previous else { return fallback }
        let delta = forwardDistance(from: previous, to: current)
        return (1...Self.maxStride).contains(delta) ? delta : fallback
    }

    /// Debounced stride: shrinking takes effect at once, growing only once two consecutive raw strides agree.
    /// A single late display-link tick (one 2-sample step in steady 1-sample playback) must not re-plan the
    /// lookahead around every other sample — the reader would skip the odd samples and then have to reopen at a
    /// keyframe (up to 180 decodes) as soon as playback asks for them.
    static func settledStride(raw: Int, previousRaw: Int?, current: Int) -> Int {
        if raw <= current { return raw }
        return raw == previousRaw ? raw : current
    }

    /// Low display-link rates (sleep at 12 Hz, system rest at 4 Hz) advance a 60 fps loop by `stride` samples per
    /// tick. From this stride on, a looping clip's shown frames are quantized to a fixed grid and cached, so after
    /// one pass the loop plays from memory and the decoder can stop.
    static let lowRateMinimumStride = 3

    /// Sample on the low-rate grid for `index`. With 601 samples and a stride of 5 an unquantized loop would visit a
    /// different set of samples on every pass (gcd(5, 601) = 1) and never become cacheable.
    func quantized(_ index: Int, quantum: Int) -> Int {
        guard quantum > 1, let wrapped = normalized(index) else { return index }
        return (wrapped / quantum) * quantum
    }

    /// Number of distinct grid samples one pass of the loop shows.
    func gridCount(quantum: Int) -> Int { quantum > 1 ? (sampleCount + quantum - 1) / quantum : sampleCount }

    /// How far (in samples) a lookup may drift from the requested sample: half a stride, at least one sample.
    static func tolerance(stride: Int) -> Int { max(1, stride / 2) }

    /// Samples to prefetch after `anchor` (the sample on screen) in playback order.
    func targets(after anchor: Int, stride: Int) -> [Int] {
        let step = min(Self.maxStride, max(1, stride))
        var result: [Int] = []
        result.reserveCapacity(Self.count)
        for k in 1...Self.count {
            guard let index = normalized(anchor + k * step) else { break }
            if !result.contains(index) { result.append(index) }
        }
        return result
    }

    /// Whether a buffered sample is still useful for playback continuing forward from `anchor`.
    func isAhead(_ sample: Int, of anchor: Int, stride: Int) -> Bool {
        let step = min(Self.maxStride, max(1, stride))
        let distance = forwardDistance(from: anchor, to: sample)
        return distance >= 1 && distance <= Self.count * step + Self.tolerance(stride: step)
    }

    /// Closest buffered sample to `index` within `tolerance`; ties prefer the sample at or before `index`.
    func nearest(to index: Int, in candidates: some Sequence<Int>, tolerance: Int) -> Int? {
        var best: (sample: Int, distance: Int, after: Bool)?
        for sample in candidates {
            var distance = abs(sample - index)
            if loop && sampleCount > 0 { distance = min(distance, sampleCount - distance) }
            guard distance <= tolerance else { continue }
            let after = !(0...tolerance).contains(forwardDistance(from: sample, to: index))
            if let current = best, (current.distance, current.after ? 1 : 0) <= (distance, after ? 1 : 0) { continue }
            best = (sample, distance, after)
        }
        return best?.sample
    }

    /// Whether a sequential reader positioned after `lastDecoded` must be reopened (seek) to reach `target`.
    static func needsReopen(lastDecoded: Int?, target: Int) -> Bool {
        guard let lastDecoded else { return true }
        return target <= lastDecoded || target > lastDecoded + maxForwardGap
    }
}
