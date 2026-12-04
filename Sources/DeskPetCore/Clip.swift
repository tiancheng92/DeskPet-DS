import AppKit
import AVFoundation
import os
import SpriteKit

private struct RawFrameBuffer: @unchecked Sendable {
    let ptr: UnsafeMutableRawPointer
}

/// Lock-protected pool of 16-byte-aligned BGRA frame buffers keyed by byteCount
/// so 60 fps streaming performs zero heap allocations / `bzero` churn in steady state.
private final class RGBABufferPool: @unchecked Sendable {
    static let shared = RGBABufferPool()
    private let lock = OSAllocatedUnfairLock(initialState: State())

    private struct State: Sendable {
        var buckets: [Int: [RawFrameBuffer]] = [:]
        var totalCount = 0
    }

    func acquire(byteCount: Int) -> UnsafeMutableRawPointer {
        if let reused = lock.withLock({ state -> RawFrameBuffer? in
            guard var list = state.buckets[byteCount], let buf = list.popLast() else { return nil }
            state.totalCount -= 1
            if list.isEmpty { state.buckets.removeValue(forKey: byteCount) }
            else { state.buckets[byteCount] = list }
            return buf
        }) {
            return reused.ptr
        }
        return UnsafeMutableRawPointer.allocate(byteCount: byteCount, alignment: 16)
    }

    func release(_ ptr: UnsafeMutableRawPointer, byteCount: Int) {
        let buf = RawFrameBuffer(ptr: ptr)
        let (evicted, shouldDeallocate): ([RawFrameBuffer], Bool) = lock.withLock { state in
            var evicted: [RawFrameBuffer] = []
            if state.totalCount >= 8 {
                if let mismatchKey = state.buckets.keys.first(where: { $0 != byteCount }),
                   let list = state.buckets.removeValue(forKey: mismatchKey) {
                    state.totalCount -= list.count
                    evicted = list
                }
            }
            if state.totalCount < 8 {
                state.buckets[byteCount, default: []].append(buf)
                state.totalCount += 1
                return (evicted, false)
            }
            return (evicted, true)
        }
        for old in evicted { old.ptr.deallocate() }
        if shouldDeallocate { ptr.deallocate() }
    }

    func purge() {
        let all: [RawFrameBuffer] = lock.withLock { state in
            let flat = state.buckets.values.flatMap { $0 }
            state.buckets.removeAll(keepingCapacity: false)
            state.totalCount = 0
            return flat
        }
        for buf in all { buf.ptr.deallocate() }
    }
}

/// Double-buffered ping-pong `SKMutableTexture` ring (up to 2 recent crop sizes × 2 slots)
/// so CPU `memcpy` never stalls on a texture still being sampled by Metal on the GPU,
/// and dynamic animations oscillating across a 32px crop boundary never reallocate Metal textures.
@MainActor
final class StreamTextureRing {
    private struct Pair {
        let size: CGSize
        let textures: [SKMutableTexture]
        var nextIndex: Int = 0
    }

    private var pairs: [Pair] = []
    private let maxDistinctSizes = 2

    func acquire(size: CGSize) -> SKMutableTexture {
        if let idx = pairs.firstIndex(where: { $0.size == size }) {
            let slot = pairs[idx].nextIndex
            pairs[idx].nextIndex = (slot + 1) & 1
            let tex = pairs[idx].textures[slot]
            if idx != pairs.count - 1 {
                let entry = pairs.remove(at: idx)
                pairs.append(entry)
            }
            return tex
        }
        let makeTex = { () -> SKMutableTexture in
            let t = SKMutableTexture(size: size)
            t.filteringMode = .linear
            t.usesMipmaps = false
            return t
        }
        let pair = Pair(size: size, textures: [makeTex(), makeTex()], nextIndex: 1)
        pairs.append(pair)
        if pairs.count > maxDistinctSizes {
            pairs.removeFirst()
        }
        return pair.textures[0]
    }

    func reset() {
        pairs.removeAll(keepingCapacity: false)
    }
}

/// Owns a pooled, 16-byte-aligned, top-down premultiplied 32BGRA cropped frame buffer.
/// Automatically returns its memory to `RGBABufferPool` on deinit.
private final class DecodedFrame: @unchecked Sendable {
    let sample: Int
    let fullWidth: Int
    let fullHeight: Int
    let cropX: Int
    let cropY: Int
    let cropWidth: Int
    let cropHeight: Int
    let byteCount: Int
    let baseAddress: UnsafeMutableRawPointer

    init(
        sample: Int,
        fullWidth: Int,
        fullHeight: Int,
        cropX: Int,
        cropY: Int,
        cropWidth: Int,
        cropHeight: Int,
        baseAddress: UnsafeMutableRawPointer,
        byteCount: Int
    ) {
        self.sample = sample
        self.fullWidth = fullWidth
        self.fullHeight = fullHeight
        self.cropX = cropX
        self.cropY = cropY
        self.cropWidth = cropWidth
        self.cropHeight = cropHeight
        self.baseAddress = baseAddress
        self.byteCount = byteCount
    }

    deinit {
        RGBABufferPool.shared.release(baseAddress, byteCount: byteCount)
    }

    func makeDataCopy() -> Data {
        Data(bytes: baseAddress, count: byteCount)
    }

    func canvasRect(within frameInCanvas: CGRect) -> CGRect {
        cropCanvasRect(CropBox(x: cropX, y: cropY, w: cropWidth, h: cropHeight), fullWidth: fullWidth, fullHeight: fullHeight,
                       within: frameInCanvas)
    }
}

@inline(__always)
private func cleanBGRAPixel(_ v: UInt32) -> UInt32 {
    let a = v &>> 24
    if a <= 15 { return 0 }
    if a >= 253 { return v | 0xFF00_0000 }
    let b = v & 0xFF
    let g = (v &>> 8) & 0xFF
    let r = (v &>> 16) & 0xFF
    let cb = b > a ? a : b
    let cg = g > a ? a : g
    let cr = r > a ? a : r
    return cb | (cg &<< 8) | (cr &<< 16) | (a &<< 24)
}

/// Finds the tight non-empty bounding box (alpha > 15) of a top-down 32BGRA frame using 2-row strided
/// 4x64-bit (8-pixel) coarse scans plus exact edge refinement, pads by 4px for 2-texel shader safety,
/// and rounds to 16px origin / 32px dimensions for stable texture reuse.
func computeTightCrop(srcBase: UnsafeRawPointer, srcRowBytes: Int, width: Int, height: Int) -> (x: Int, y: Int, w: Int, h: Int) {
    var minX = width
    var maxX = -1
    var minY = height
    var maxY = -1
    let pairs = width &>> 1
    let maskHighNibble: UInt64 = 0xF000_0000_F000_0000

    @inline(__always)
    func scanRow(_ y: Int) -> Bool {
        let rowPtr = srcBase.advanced(by: y &* srcRowBytes)
        let row64 = rowPtr.assumingMemoryBound(to: UInt64.self)
        var rowHit = false
        var xPair = 0
        while xPair &+ 3 < pairs {
            if ((row64[xPair] | row64[xPair &+ 1] | row64[xPair &+ 2] | row64[xPair &+ 3]) & maskHighNibble) != 0 {
                rowHit = true
                break
            }
            xPair &+= 4
        }
        if !rowHit {
            while xPair < pairs {
                if (row64[xPair] & maskHighNibble) != 0 {
                    rowHit = true
                    break
                }
                xPair &+= 1
            }
            if !rowHit && (width & 1) != 0 {
                let row32 = rowPtr.assumingMemoryBound(to: UInt32.self)
                if (row32[width &- 1] &>> 24) > 15 { rowHit = true }
            }
        }
        guard rowHit else { return false }
        if y < minY { minY = y }
        if y > maxY { maxY = y }

        let row32 = rowPtr.assumingMemoryBound(to: UInt32.self)
        var lx = 0
        while lx < minX && (row32[lx] &>> 24) <= 15 { lx &+= 1 }
        if lx < minX { minX = lx }

        var rx = width &- 1
        while rx > maxX && (row32[rx] &>> 24) <= 15 { rx &-= 1 }
        if rx > maxX { maxX = rx }
        return true
    }

    var y = 0
    while y < height {
        _ = scanRow(y)
        y &+= 2
    }
    if maxX < minX && height > 1 {
        // Fallback for 1px-tall shapes sitting exclusively on odd rows.
        y = 1
        while y < height {
            _ = scanRow(y)
            y &+= 2
        }
    } else if maxX >= minX {
        if minY > 0 { _ = scanRow(minY - 1) }
        if maxY + 1 < height { _ = scanRow(maxY + 1) }
    }

    guard maxX >= minX, maxY >= minY else {
        return (0, 0, min(32, width), min(32, height))
    }

    let pad = 4
    let rawX0 = max(0, minX - pad)
    let rawY0 = max(0, minY - pad)
    let rawX1 = min(width, maxX + 1 + pad)
    let rawY1 = min(height, maxY + 1 + pad)

    // Align origin down to 16px and round size up to 32px multiples so small motion keeps stable texture dimensions.
    var cx = rawX0 & ~15
    var cy = rawY0 & ~15
    let cw = min(width, ((rawX1 - cx + 31) & ~31))
    let ch = min(height, ((rawY1 - cy + 31) & ~31))
    if cx + cw > width { cx = max(0, width - cw) }
    if cy + ch > height { cy = max(0, height - ch) }
    return (cx, cy, max(4, cw), max(4, ch))
}

/// Forward linear single-pass 64-bit clean of a cropped top-down 32BGRA region into tightly packed 32BGRA.
/// Performs ZERO BGRA->RGBA swap and ZERO Y-flip (both are free in the GPU fragment shader), processing 4 pixels per fast-path step.
func cleanBGRACrop(
    srcBase: UnsafeRawPointer,
    srcRowBytes: Int,
    dstBase: UnsafeMutableRawPointer,
    cropX: Int,
    cropY: Int,
    cropWidth: Int,
    cropHeight: Int
) {
    let dstRowBytes = cropWidth &* 4
    let pairs = cropWidth &>> 1
    let maskHighNibble: UInt64 = 0xF000_0000_F000_0000
    let maskOpaquePair: UInt64 = 0xFE00_0000_FE00_0000
    let fullOpaquePair: UInt64 = 0xFF00_0000_FF00_0000

    for row in 0..<cropHeight {
        let srcPtr = srcBase.advanced(by: (cropY &+ row) &* srcRowBytes &+ (cropX &* 4))
        let dstPtr = dstBase.advanced(by: row &* dstRowBytes)
        let src64 = srcPtr.assumingMemoryBound(to: UInt64.self)
        let dst64 = dstPtr.assumingMemoryBound(to: UInt64.self)
        let src32 = srcPtr.assumingMemoryBound(to: UInt32.self)
        let dst32 = dstPtr.assumingMemoryBound(to: UInt32.self)

        var p = 0
        while p &+ 1 < pairs {
            let v0 = src64[p]
            let v1 = src64[p &+ 1]
            if ((v0 | v1) & maskHighNibble) == 0 {
                // Fast path: 4 transparent pixels (A <= 15) cleared in 2 stores.
                dst64[p] = 0
                dst64[p &+ 1] = 0
            } else if ((v0 & v1) & maskOpaquePair) == maskOpaquePair {
                // Fast path: 4 opaque pixels (A >= 254) copied with A=255 and zero channel swizzle.
                dst64[p] = v0 | fullOpaquePair
                dst64[p &+ 1] = v1 | fullOpaquePair
            } else {
                let x0 = p &<< 1
                for k in 0..<4 {
                    dst32[x0 &+ k] = cleanBGRAPixel(src32[x0 &+ k])
                }
            }
            p &+= 2
        }

        var x = p &<< 1
        while x < cropWidth {
            dst32[x] = cleanBGRAPixel(src32[x])
            x &+= 1
        }
    }
}

/// Pure row-by-row NEON `memcpy` of a cropped 32BGRA region for GPU-rendered streaming frames
/// where the Metal fragment shader (`edgeDefringeSource`) performs alpha floor + RGB clamping at zero CPU cost.
private func copyBGRACropFast(
    srcBase: UnsafeRawPointer,
    srcRowBytes: Int,
    dstBase: UnsafeMutableRawPointer,
    cropX: Int,
    cropY: Int,
    cropWidth: Int,
    cropHeight: Int
) {
    let dstRowBytes = cropWidth &* 4
    let xOffset = cropX &* 4
    for row in 0..<cropHeight {
        memcpy(
            dstBase.advanced(by: row &* dstRowBytes),
            srcBase.advanced(by: (cropY &+ row) &* srcRowBytes &+ xOffset),
            dstRowBytes
        )
    }
}

struct CropBox: Sendable {
    let x: Int
    let y: Int
    let w: Int
    let h: Int
}

private final class CropCache: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: [Int: CropBox]())

    func box(for sample: Int) -> CropBox? {
        lock.withLock { $0[sample] }
    }

    func store(_ box: CropBox, for sample: Int) {
        lock.withLock { $0[sample] = box }
    }

    func clear() {
        lock.withLock { $0.removeAll(keepingCapacity: false) }
    }
}

private final class PixelBufferBox: @unchecked Sendable {
    let buffer: CVPixelBuffer
    init(_ buffer: CVPixelBuffer) { self.buffer = buffer }
}

/// Position of a (possibly cropped) movie inside the full source frame the catalog geometry refers to.
struct VideoPlacement: Equatable, Sendable {
    var originX = 0
    var originY = 0
    var sourceWidth: Int?
    var sourceHeight: Int?

    static let identity = VideoPlacement()

    /// Maps a crop expressed in decoded-buffer pixels to the full source frame.
    func place(_ crop: CropBox, bufferWidth: Int, bufferHeight: Int) -> (crop: CropBox, fullWidth: Int, fullHeight: Int) {
        (CropBox(x: crop.x + originX, y: crop.y + originY, w: crop.w, h: crop.h),
         sourceWidth ?? bufferWidth + originX, sourceHeight ?? bufferHeight + originY)
    }
}

/// Canvas-space rectangle covered by a crop of a `fullWidth`x`fullHeight` movie frame drawn into `frameInCanvas`.
private func cropCanvasRect(_ crop: CropBox, fullWidth: Int, fullHeight: Int, within frameInCanvas: CGRect) -> CGRect {
    let sx = frameInCanvas.width / CGFloat(max(1, fullWidth))
    let sy = frameInCanvas.height / CGFloat(max(1, fullHeight))
    let minX = frameInCanvas.minX + CGFloat(crop.x) * sx
    let width = CGFloat(crop.w) * sx
    let maxY = frameInCanvas.maxY - CGFloat(crop.y) * sy
    let height = CGFloat(crop.h) * sy
    return CGRect(x: minX, y: maxY - height, width: width, height: height)
}

/// A Metal-compatible 32BGRA pixel buffer holding `crop` of a `fullWidth`x`fullHeight` movie frame.
/// Streamed frames use the whole frame; warm-cache frames are tight alpha crops (~1/4 of the bytes).
private final class MetalFrameBuffer: @unchecked Sendable {
    let buffer: CVPixelBuffer
    let crop: CropBox
    let fullWidth: Int
    let fullHeight: Int
    let byteCount: Int

    init(buffer: CVPixelBuffer, crop: CropBox, fullWidth: Int, fullHeight: Int) {
        self.buffer = buffer
        self.crop = crop
        self.fullWidth = fullWidth
        self.fullHeight = fullHeight
        byteCount = CVPixelBufferGetBytesPerRow(buffer) * CVPixelBufferGetHeight(buffer)
    }

    convenience init(fullFrame buffer: CVPixelBuffer, placement: VideoPlacement = .identity) {
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let placed = placement.place(CropBox(x: 0, y: 0, w: w, h: h), bufferWidth: w, bufferHeight: h)
        self.init(buffer: buffer, crop: placed.crop, fullWidth: placed.fullWidth, fullHeight: placed.fullHeight)
    }

    /// Copies the tight alpha crop of a decoded frame into a new IOSurface-backed buffer
    /// so the warm cache does not pin full 640x360 decoder surfaces.
    static func croppedCopy(of source: CVPixelBuffer, sample: Int, cropCache: CropCache,
                            placement: VideoPlacement = .identity) -> MetalFrameBuffer? {
        guard CVPixelBufferLockBaseAddress(source, .readOnly) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(source, .readOnly) }
        guard let srcBase = CVPixelBufferGetBaseAddress(source) else { return nil }
        let width = CVPixelBufferGetWidth(source)
        let height = CVPixelBufferGetHeight(source)
        let srcRowBytes = CVPixelBufferGetBytesPerRow(source)
        let crop: CropBox
        if let cached = cropCache.box(for: sample), cached.x + cached.w <= width, cached.y + cached.h <= height {
            crop = cached
        } else {
            let computed = computeTightCrop(srcBase: srcBase, srcRowBytes: srcRowBytes, width: width, height: height)
            crop = CropBox(x: computed.x, y: computed.y, w: computed.w, h: computed.h)
            cropCache.store(crop, for: sample)
        }
        let attributes: [String: Any] = [
            kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
            kCVPixelBufferMetalCompatibilityKey as String: true
        ]
        var created: CVPixelBuffer?
        guard CVPixelBufferCreate(kCFAllocatorDefault, crop.w, crop.h, kCVPixelFormatType_32BGRA,
                                  attributes as CFDictionary, &created) == kCVReturnSuccess,
              let copy = created,
              CVPixelBufferLockBaseAddress(copy, []) == kCVReturnSuccess else { return nil }
        defer { CVPixelBufferUnlockBaseAddress(copy, []) }
        guard let dstBase = CVPixelBufferGetBaseAddress(copy) else { return nil }
        let dstRowBytes = CVPixelBufferGetBytesPerRow(copy)
        let rowBytes = crop.w * 4
        for row in 0..<crop.h {
            memcpy(dstBase.advanced(by: row * dstRowBytes),
                   srcBase.advanced(by: (crop.y + row) * srcRowBytes + crop.x * 4),
                   rowBytes)
        }
        let placed = placement.place(crop, bufferWidth: width, bufferHeight: height)
        return MetalFrameBuffer(buffer: copy, crop: placed.crop, fullWidth: placed.fullWidth, fullHeight: placed.fullHeight)
    }
}

/// Lock-protected cancellation flag shared with a background warm pass.
private final class CancelFlag: @unchecked Sendable {
    private let lock = OSAllocatedUnfairLock(initialState: false)
    var isCancelled: Bool { lock.withLock { $0 } }
    func cancel() { lock.withLock { $0 = true } }
}

/// A frame ready for `PetFrameView`: the pixel buffer plus the canvas rectangle it covers.
struct MetalFrame {
    let buffer: CVPixelBuffer
    let canvasRect: CGRect
}

/// Converts a 32BGRA CVPixelBuffer into a tightly cropped, pooled, top-down 32BGRA buffer.
/// Reuses cached per-sample crop bounds (`CropCache`) so looping clips skip pixel scanning completely after pass 1.
private func pixelBufferToFrame(_ buffer: CVPixelBuffer, sample: Int, cleanCPU: Bool = false, cropCache: CropCache? = nil,
                                placement: VideoPlacement = .identity) -> DecodedFrame? {
    CVPixelBufferLockBaseAddress(buffer, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
    guard let srcBase = CVPixelBufferGetBaseAddress(buffer) else { return nil }
    let width = CVPixelBufferGetWidth(buffer)
    let height = CVPixelBufferGetHeight(buffer)
    let srcRowBytes = CVPixelBufferGetBytesPerRow(buffer)
    let crop: CropBox
    if let cached = cropCache?.box(for: sample), cached.x + cached.w <= width, cached.y + cached.h <= height {
        crop = cached
    } else {
        let computed = computeTightCrop(srcBase: srcBase, srcRowBytes: srcRowBytes, width: width, height: height)
        crop = CropBox(x: computed.x, y: computed.y, w: computed.w, h: computed.h)
        cropCache?.store(crop, for: sample)
    }
    let byteCount = crop.w * crop.h * 4
    let dstBase = RGBABufferPool.shared.acquire(byteCount: byteCount)
    if cleanCPU {
        cleanBGRACrop(
            srcBase: srcBase,
            srcRowBytes: srcRowBytes,
            dstBase: dstBase,
            cropX: crop.x,
            cropY: crop.y,
            cropWidth: crop.w,
            cropHeight: crop.h
        )
    } else {
        copyBGRACropFast(
            srcBase: srcBase,
            srcRowBytes: srcRowBytes,
            dstBase: dstBase,
            cropX: crop.x,
            cropY: crop.y,
            cropWidth: crop.w,
            cropHeight: crop.h
        )
    }
    let placed = placement.place(crop, bufferWidth: width, bufferHeight: height)
    return DecodedFrame(
        sample: sample,
        fullWidth: placed.fullWidth,
        fullHeight: placed.fullHeight,
        cropX: placed.crop.x,
        cropY: placed.crop.y,
        cropWidth: crop.w,
        cropHeight: crop.h,
        baseAddress: dstBase,
        byteCount: byteCount
    )
}

/// Background sequential clip decoder with a stride-aware 4-frame lookahead (see `PlaybackLookahead`).
///
/// The reader only ever moves forward: it decodes through gaps of up to `PlaybackLookahead.maxForwardGap`
/// samples and reopens (keyframe seek) only for backward jumps, loop wraps and long seeks. Low display-link
/// rates (12 Hz sleep / 4 Hz system rest at 60 fps → 5 / 15 samples per tick) therefore hit the buffer
/// instead of tearing the reader down every tick.
private final class AsyncLookaheadDecoder<Frame: AnyObject & Sendable>: @unchecked Sendable {
    private let url: URL
    private let fps: Int
    private let rules: PlaybackLookahead
    private let outputSettings: [String: Any]
    private let convert: @Sendable (CVPixelBuffer, Int) -> Frame?
    private let queue: DispatchQueue
    private let lock = OSAllocatedUnfairLock(initialState: State())

    private struct State: Sendable {
        var buffer: [Int: Frame] = [:]
        var scheduled = false
        var anchor = -1
        var stride = 1
        var generation = 0
    }

    // Accessed strictly on `queue`.
    private var asset: AVMovie?
    private var track: AVAssetTrack?
    private var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var lastSample: Int?

    init(
        url: URL,
        sampleCount: Int,
        fps: Int,
        loop: Bool,
        label: String,
        outputSettings: [String: Any],
        convert: @escaping @Sendable (CVPixelBuffer, Int) -> Frame?
    ) {
        self.url = url
        self.fps = fps
        self.rules = PlaybackLookahead(sampleCount: sampleCount, loop: loop)
        self.outputSettings = outputSettings
        self.convert = convert
        // Utility QoS lets the scheduler keep steady background decoding on efficiency cores.
        self.queue = DispatchQueue(label: label, qos: .utility)
    }

    deinit {
        let reader = self.reader
        reader?.cancelReading()
    }

    /// Removes and returns the buffered frame closest to `sample` (within `tolerance` samples).
    func take(near sample: Int, tolerance: Int) -> Frame? {
        lock.withLock { state in
            guard let match = rules.nearest(to: sample, in: state.buffer.keys, tolerance: tolerance) else { return nil }
            return state.buffer.removeValue(forKey: match)
        }
    }

    /// Plans the lookahead for playback continuing after `anchor` at `stride` samples per tick and
    /// wakes the decoder queue when any target is missing. Cheap when the window is already full.
    func prefetch(after anchor: Int, stride: Int) {
        let targets = rules.targets(after: anchor, stride: stride)
        guard !targets.isEmpty else { return }
        let shouldDispatch = lock.withLock { state -> Bool in
            state.anchor = anchor
            state.stride = stride
            if state.buffer.keys.contains(where: { !rules.isAhead($0, of: anchor, stride: stride) })
                || state.buffer.count > 2 * PlaybackLookahead.count {
                let ahead = state.buffer.filter { rules.isAhead($0.key, of: anchor, stride: stride) }
                if ahead.count <= 2 * PlaybackLookahead.count {
                    state.buffer = ahead
                } else {
                    let keep = Set(targets)
                    state.buffer = ahead.filter { keep.contains($0.key) }
                }
            }
            if state.scheduled || targets.allSatisfy({ state.buffer[$0] != nil }) { return false }
            state.scheduled = true
            return true
        }
        guard shouldDispatch else { return }
        queue.async { [weak self] in self?.fillLookahead() }
    }

    func stop() {
        let gen = lock.withLock { state -> Int in
            state.generation += 1
            state.buffer.removeAll()
            state.scheduled = false
            state.anchor = -1
            state.stride = 1
            return state.generation
        }
        queue.async { [weak self] in
            guard let self else { return }
            if self.lock.withLock({ $0.generation }) == gen {
                self.closeReader()
            }
        }
    }

    private func closeReader() {
        reader?.cancelReading()
        reader = nil
        output = nil
        lastSample = nil
    }

    private func ensureTrack() -> (AVMovie, AVAssetTrack)? {
        if let asset, let track { return (asset, track) }
        let loaded = AVMovie(url: url, options: nil)
        guard let first = loaded.tracks.first(where: { $0.mediaType == .video }) else { return nil }
        asset = loaded
        track = first
        return (loaded, first)
    }

    /// Decodes `index`. Samples the sequential reader passes on the way that are still inside the lookahead window
    /// are kept too (`wanted` / `stash`), so a stride change never forces a backward reopen for frames just decoded.
    private func decodeOnQueue(_ index: Int, wanted: ((Int) -> Bool)? = nil, stash: ((Int, Frame) -> Void)? = nil) -> Frame? {
        if output == nil || PlaybackLookahead.needsReopen(lastDecoded: lastSample, target: index) {
            closeReader()
            guard let (loaded, videoTrack) = ensureTrack(),
                  let next = try? AVAssetReader(asset: loaded) else { return nil }
            let stream = AVAssetReaderTrackOutput(track: videoTrack, outputSettings: outputSettings)
            guard next.canAdd(stream) else { return nil }
            next.add(stream)
            next.timeRange = CMTimeRange(start: CMTime(value: Int64(index), timescale: Int32(fps)), duration: .positiveInfinity)
            guard next.startReading() else { return nil }
            reader = next
            output = stream
            lastSample = index - 1
        }
        while let sampleBuffer = output?.copyNextSampleBuffer() {
            let decoded = Int((sampleBuffer.presentationTimeStamp.seconds * Double(fps)).rounded())
            lastSample = decoded
            guard decoded >= index else {
                if let wanted, let stash, wanted(decoded), let pb = sampleBuffer.imageBuffer, let frame = convert(pb, decoded) {
                    stash(decoded, frame)
                }
                continue
            }
            guard let pb = sampleBuffer.imageBuffer else { return nil }
            return convert(pb, index)
        }
        closeReader()
        return nil
    }

    private func fillLookahead() {
        while true {
            let job = lock.withLock { state -> (index: Int, generation: Int)? in
                let targets = rules.targets(after: state.anchor, stride: state.stride)
                guard let next = targets.first(where: { state.buffer[$0] == nil }) else {
                    state.scheduled = false
                    return nil
                }
                return (next, state.generation)
            }
            guard let job else { return }
            let frame = decodeOnQueue(job.index, wanted: { [rules] sample in
                self.lock.withLock { state in
                    state.generation == job.generation && state.buffer[sample] == nil
                        && state.buffer.count < 2 * PlaybackLookahead.count
                        && rules.isAhead(sample, of: state.anchor, stride: state.stride)
                }
            }, stash: { [rules] sample, decoded in
                self.lock.withLock { state in
                    if state.generation == job.generation, rules.isAhead(sample, of: state.anchor, stride: state.stride) {
                        state.buffer[sample] = decoded
                    }
                }
            })
            let proceed = lock.withLock { state -> Bool in
                // A newer generation owns `scheduled` (and may already have its own fill queued).
                guard state.generation == job.generation else { return false }
                guard let frame else {
                    // Give up until the next `prefetch` instead of spinning on an undecodable sample.
                    state.scheduled = false
                    return false
                }
                if rules.isAhead(job.index, of: state.anchor, stride: state.stride) {
                    state.buffer[job.index] = frame
                }
                return true
            }
            guard proceed else { return }
        }
    }
}

private final class CachedTextureFrame {
    let texture: SKTexture
    let canvasRect: CGRect
    init(texture: SKTexture, canvasRect: CGRect) {
        self.texture = texture
        self.canvasRect = canvasRect
    }
}

@MainActor
final class Clip {
    // Walking and perching use the original 120 pose indices; movies play on their own catalog clock
    // (`clipFPS`, 60 fps for every bundled clip). `movieFPS` is only the fallback for idle-rate defaults.
    nonisolated static let count = 120, fps = 12.0, movieFPS = 24
    nonisolated static let canvas = CGSize(width: 384, height: 224)
    nonisolated static let footMargin: CGFloat = 39
    nonisolated static let maskWidth = 96, maskHeight = 56
    /// Upper bound for one clip's warm Metal cache. The cropped walk stride (51 frames) measures ~15 MB and
    /// the cropped perch breathing range (91 frames) ~19 MB; anything past the budget streams instead.
    nonisolated static let metalCacheByteBudget = 40 * 1024 * 1024
    /// Last-resort synchronous decode when the background decoder delivered nothing for this long.
    nonisolated static let streamWatchdog: TimeInterval = 1.0

    private static let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
    private nonisolated static let warmQueue = DispatchQueue(label: "lab.deskpet.clip.warm", qos: .utility)

    private let url: URL
    private let info: MovieInfo
    /// Where the (possibly union-cropped) movie sits inside the catalog's full source frame.
    private let placement: VideoPlacement
    private let loopsForward: Bool
    private let cachedRange: ClosedRange<Int>?
    /// First sample played after leaving `cachedRange` (walk: the stopping poses; wake: rising off the perch).
    private let cachedRangeExit: Int?
    private let lookahead: PlaybackLookahead
    /// Opened lazily: only synchronous (self-test / SpriteKit / watchdog) decodes need the asset on the main thread.
    private var loadedTrack: (movie: AVMovie, track: AVAssetTrack)?
    private nonisolated(unsafe) var reader: AVAssetReader?
    private var output: AVAssetReaderTrackOutput?
    private var lastSample = -1
    private var lastFrameData: DecodedFrame?
    private var spriteStride = 1
    private var lastSpriteRequest: Int?
    private var lastSpriteRawStride: Int?
    private var lastMetalSample = -1
    private var lastMetalBuffer: MetalFrameBuffer?
    private var lastMetalRequest: Int?
    private var metalStride = 1
    /// Low-rate loop cache (see `PlaybackLookahead.lowRateMinimumStride`): grid sample -> cropped frame.
    private var lowRateQuantum: Int?
    private var lowRateCache: [Int: MetalFrameBuffer] = [:]
    private var lowRateBytes = 0
    private var lowRateStreamStopped = false
    nonisolated static let lowRateCacheByteBudget = 48 * 1024 * 1024
    private var lastMetalRawStride: Int?
    private var metalMissSince: TimeInterval?
    private var metalExitPrimed = false
    private var metalCache: [Int: MetalFrameBuffer] = [:]
    private var metalCacheBytes = 0
    /// First frames of an interaction clip (click / grab / landing), decoded ahead as cropped copies so the reaction
    /// starts on the very next display-link tick instead of waiting 18–98 ms for the movie to open and decode.
    private var headCache: [Int: MetalFrameBuffer] = [:]
    private var headWarm: CancelFlag?
    private var headCount = 0
    private var headStreamPrimed = false
    var hasHead: Bool { !headCache.isEmpty }
    private var metalWarm: CancelFlag?
    /// Set when a warm pass produced nothing (unreadable range) so playback does not retry it every tick.
    private var metalWarmFailed = false
    private nonisolated(unsafe) var metalReader: AVAssetReader?
    private var metalOutput: AVAssetReaderTrackOutput?
    private var metalReaderLastSample = -1
    private var silhouettes: [Int: CGRect] = [:]
    private var masks: [Int: [UInt8]] = [:]
    private let textures: NSCache<NSNumber, CachedTextureFrame>?
    private var cachedSamples = Set<Int>()
    private var prewarmTask: Task<Void, Never>?
    private var prewarmGeneration = 0
    private let cropCache = CropCache()
    private let prefetcher: AsyncLookaheadDecoder<DecodedFrame>
    private let metalPrefetcher: AsyncLookaheadDecoder<PixelBufferBox>
    let frameInCanvas: CGRect
    var sampleCount: Int { info.frames }
    var clipFPS: Int { info.effectiveFPS }

    /// Cheap: no asset I/O happens here. Decoders open the movie on their own queues when first used.
    init(_ action: Activity) throws {
        guard let info = action.info, let url = Bundle.main.url(forResource: info.name, withExtension: "mov", subdirectory: "Movies") else {
            throw ExtensionError("找不到动作素材：" + action.title)
        }
        self.url = url
        self.info = info
        self.placement = info.placement
        let loops = action == .idle || action == .sleep || action == .think
        self.loopsForward = loops
        lookahead = PlaybackLookahead(sampleCount: info.frames, loop: loops)
        frameInCanvas = CGRect(x: (Int(Self.canvas.width) - info.width) / 2, y: Int(Self.canvas.height) - info.top - info.height,
                               width: info.width, height: info.height)
        let effectiveFPS = info.effectiveFPS
        let cropCache = self.cropCache
        let placement = info.placement
        prefetcher = AsyncLookaheadDecoder(
            url: url, sampleCount: info.frames, fps: effectiveFPS, loop: loops, label: "lab.deskpet.clip.decode",
            outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA],
            convert: { pb, sample in pixelBufferToFrame(pb, sample: sample, cropCache: cropCache, placement: placement) }
        )
        metalPrefetcher = AsyncLookaheadDecoder(
            url: url, sampleCount: info.frames, fps: effectiveFPS, loop: loops, label: "lab.deskpet.clip.metaldecode",
            outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true
            ],
            convert: { pb, _ in PixelBufferBox(pb) }
        )

        // Only the poses that are actually looped get a warm cache (evicted after 30 s idle):
        // - walk running stride: `WalkPlayback.stridePoses` 27..<37 (fractional poses reach up to 37)
        // - wake perched breathing: `PerchedBreathing` poses 36...54
        func poseSample(_ pose: Int) -> Int {
            min(info.frames - 1, max(0, Int(Double(pose) * Double(info.frames) / Double(Self.count))))
        }
        if action == .walk {
            // Cropped textures for these 51 frames measure ~15 MB at 60 fps.
            let cache = NSCache<NSNumber, CachedTextureFrame>()
            cache.totalCostLimit = (effectiveFPS > 30 ? 24 : 12) * 1024 * 1024
            textures = cache
            let lo = poseSample(WalkPlayback.stridePoses.lowerBound)
            cachedRange = lo...max(lo, poseSample(WalkPlayback.stridePoses.upperBound))
            cachedRangeExit = poseSample(53)
        } else if action == .wake {
            // Cropped textures for these 91 frames measure ~19 MB at 60 fps.
            let cache = NSCache<NSNumber, CachedTextureFrame>()
            cache.totalCostLimit = (effectiveFPS > 30 ? 32 : 16) * 1024 * 1024
            textures = cache
            let lo = poseSample(36)
            let hi = max(lo, poseSample(54))
            cachedRange = lo...hi
            cachedRangeExit = hi + 1 < info.frames ? hi + 1 : nil
        } else {
            textures = nil
            cachedRange = nil
            cachedRangeExit = nil
        }
    }

    deinit {
        reader?.cancelReading()
        metalReader?.cancelReading()
        prefetcher.stop()
        metalPrefetcher.stop()
        prewarmTask?.cancel()
        metalWarm?.cancel()
    }

    private func movieTrack() -> (movie: AVMovie, track: AVAssetTrack)? {
        if let loadedTrack { return loadedTrack }
        let movie = AVMovie(url: url, options: nil)
        guard let track = movie.tracks.first(where: { $0.mediaType == .video }) else { return nil }
        loadedTrack = (movie, track)
        return loadedTrack
    }

    func prefetchStart() {
        prefetcher.prefetch(after: -1, stride: 1)
    }

    func prefetchMetalStart() {
        metalPrefetcher.prefetch(after: -1, stride: 1)
    }

    func stopStreaming() {
        clearLowRateCache()
        headStreamPrimed = false
        releaseDecoder()
        releaseMetalDecoder()
        prefetcher.stop()
        metalPrefetcher.stop()
        lastFrameData = nil
        lastMetalBuffer = nil
        lastMetalSample = -1
        lastMetalRequest = nil
        lastSpriteRequest = nil
        metalStride = 1
        spriteStride = 1
        lastMetalRawStride = nil
        lastSpriteRawStride = nil
        metalMissSince = nil
        metalExitPrimed = false
    }

    private func releaseMetalDecoder() {
        metalReader?.cancelReading()
        metalReader = nil
        metalOutput = nil
        metalReaderLastSample = -1
    }

    /// Decodes `cachedRange` (walk stride loop / wake perch breathing) in one sequential pass on a background
    /// queue, keeping tight alpha crops so looping and backward (pendulum) playback never re-seeks the HEVC
    /// stream. Until it lands, playback streams from the lookahead decoder. Call as soon as a walk/perch is planned.
    /// Decodes the first `count` frames in the background (utility QoS) and keeps them until memory pressure.
    func warmHead(frames count: Int) {
        guard headCache.isEmpty, headWarm == nil, count > 0, info.frames > 0 else { return }
        let flag = CancelFlag()
        headWarm = flag
        let range = 0...(min(count, info.frames) - 1)
        headCount = range.count
        let url = self.url, fps = clipFPS, cropCache = self.cropCache, placement = self.placement
        Self.warmQueue.async { [weak self] in
            let frames = Self.decodeCroppedRange(url: url, fps: fps, range: range, byteBudget: 8 * 1024 * 1024,
                                                 cropCache: cropCache, placement: placement, cancelled: flag)
            Task { @MainActor [weak self] in
                guard let self, self.headWarm === flag else { return }
                self.headWarm = nil
                if !flag.isCancelled { self.headCache = frames }
            }
        }
    }

    /// Starts the stream right after the head cache, so playback continues seamlessly once the head runs out.
    func primeAfterHead() {
        headStreamPrimed = true
        metalPrefetcher.prefetch(after: headCount - 1, stride: 1)
    }

    func warmMetalCache() {
        guard let cachedRange, metalCache.isEmpty, metalWarm == nil, !metalWarmFailed else { return }
        let flag = CancelFlag()
        metalWarm = flag
        let url = self.url, fps = clipFPS, cropCache = self.cropCache, placement = self.placement
        let budget = Self.metalCacheByteBudget
        Self.warmQueue.async { [weak self] in
            let frames = Self.decodeCroppedRange(url: url, fps: fps, range: cachedRange, byteBudget: budget,
                                                 cropCache: cropCache, placement: placement, cancelled: flag)
            Task { @MainActor [weak self] in
                guard let self, self.metalWarm === flag else { return }
                self.metalWarm = nil
                guard !flag.isCancelled else { return }
                guard !frames.isEmpty else {
                    self.metalWarmFailed = true
                    return
                }
                self.metalCache = frames
                self.metalCacheBytes = frames.values.reduce(0) { $0 + $1.byteCount }
            }
        }
    }

    private nonisolated static func decodeCroppedRange(
        url: URL, fps: Int, range: ClosedRange<Int>, byteBudget: Int, cropCache: CropCache, placement: VideoPlacement,
        cancelled: CancelFlag
    ) -> [Int: MetalFrameBuffer] {
        let movie = AVMovie(url: url, options: nil)
        guard let track = movie.tracks.first(where: { $0.mediaType == .video }),
              let reader = try? AVAssetReader(asset: movie) else { return [:] }
        let stream = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferMetalCompatibilityKey as String: true
        ])
        guard reader.canAdd(stream) else { return [:] }
        reader.add(stream)
        reader.timeRange = CMTimeRange(
            start: CMTime(value: Int64(range.lowerBound), timescale: Int32(fps)),
            duration: CMTime(value: Int64(range.count + 2), timescale: Int32(fps))
        )
        guard reader.startReading() else { return [:] }
        defer { reader.cancelReading() }
        var frames: [Int: MetalFrameBuffer] = [:]
        var bytes = 0
        while !cancelled.isCancelled, let sb = stream.copyNextSampleBuffer() {
            let idx = Int((sb.presentationTimeStamp.seconds * Double(fps)).rounded())
            if idx > range.upperBound { break }
            guard range.contains(idx), frames[idx] == nil, let pb = sb.imageBuffer,
                  let cropped = MetalFrameBuffer.croppedCopy(of: pb, sample: idx, cropCache: cropCache, placement: placement) else { continue }
            guard bytes + cropped.byteCount <= byteBudget else { break }
            bytes += cropped.byteCount
            frames[idx] = cropped
        }
        return cancelled.isCancelled ? [:] : frames
    }

    private func showMetal(_ frame: MetalFrameBuffer, for index: Int) -> MetalFrame {
        lastMetalSample = index
        lastMetalBuffer = frame
        metalMissSince = nil
        return MetalFrame(buffer: frame.buffer, canvasRect: cropCanvasRect(frame.crop, fullWidth: frame.fullWidth,
                                                                            fullHeight: frame.fullHeight, within: frameInCanvas))
    }

    /// The frame most recently returned by `metalFrame(sample:)`, for redrawing it under a new transform.
    var lastMetalFrame: MetalFrame? {
        guard let lastMetalBuffer else { return nil }
        return MetalFrame(buffer: lastMetalBuffer.buffer, canvasRect: cropCanvasRect(
            lastMetalBuffer.crop, fullWidth: lastMetalBuffer.fullWidth, fullHeight: lastMetalBuffer.fullHeight, within: frameInCanvas))
    }

    /// Zero-copy Metal frame fetch that never decodes on the main thread in steady state.
    ///
    /// Returns `nil` when the background decoder has not produced a frame near `index` yet; callers keep
    /// the previous frame on screen (and hold the clip clock while a new clip's first frame is pending).
    /// Only if the decoder delivers nothing for `streamWatchdog` seconds does it fall back to a synchronous decode.
    func metalFrame(sample requested: Int) -> MetalFrame? {
        if lastMetalSample == requested, lastMetalBuffer != nil, let frame = lastMetalFrame { return frame }
        let rawMetalStride = lookahead.stride(previous: lastMetalRequest, current: requested, estimate: metalStride)
        metalStride = PlaybackLookahead.settledStride(raw: rawMetalStride, previousRaw: lastMetalRawStride, current: metalStride)
        lastMetalRawStride = rawMetalStride
        lastMetalRequest = requested
        var index = requested
        if loopsForward, let quantum = updateLowRateMode() {
            index = lookahead.quantized(requested, quantum: quantum)
            if lastMetalSample == index, lastMetalBuffer != nil, let frame = lastMetalFrame { return frame }
            if let cached = lowRateCache[index] { return showMetal(cached, for: index) }
        }
        if let head = headCache[index] {
            if !headStreamPrimed { primeAfterHead() }
            return showMetal(head, for: index)
        }
        if let cached = metalCache[index] {
            if !metalExitPrimed, let exit = cachedRangeExit {
                // Have the stream ready where playback leaves the loop (walk stopping poses / rising off the perch).
                metalExitPrimed = true
                metalPrefetcher.prefetch(after: exit - 1, stride: metalStride)
            }
            return showMetal(cached, for: index)
        }
        if let cachedRange, cachedRange.contains(index) { warmMetalCache() }
        if let box = metalPrefetcher.take(near: index, tolerance: PlaybackLookahead.tolerance(stride: metalStride)) {
            metalExitPrimed = false
            rememberLowRateFrame(box.buffer, at: index)
            if !lowRateStreamStopped { metalPrefetcher.prefetch(after: index, stride: metalStride) }
            return showMetal(MetalFrameBuffer(fullFrame: box.buffer, placement: placement), for: index)
        }
        // Retarget the lookahead so `index` itself is decoded next, then keep the last frame on screen.
        metalPrefetcher.prefetch(after: index - metalStride, stride: metalStride)
        let now = ProcessInfo.processInfo.systemUptime
        guard let since = metalMissSince else {
            metalMissSince = now
            return nil
        }
        guard now - since >= Self.streamWatchdog else { return nil }
        guard let pb = decodeMetalSynchronously(index) else { return nil }
        rememberLowRateFrame(pb, at: index)
        return showMetal(MetalFrameBuffer(fullFrame: pb, placement: placement), for: index)
    }

    /// Enters low-rate mode once the settled stride reaches `lowRateMinimumStride` (keeping the first quantum
    /// while jitter moves the stride by a sample or two) and leaves it — freeing the cache — when playback speeds up.
    private func updateLowRateMode() -> Int? {
        if metalStride >= PlaybackLookahead.lowRateMinimumStride {
            if lowRateQuantum == nil { lowRateQuantum = metalStride }
        } else if lowRateQuantum != nil {
            clearLowRateCache()
        }
        return lowRateQuantum
    }

    /// Keeps a cropped copy of a low-rate grid frame; once the whole loop is cached the decoder is stopped.
    private func rememberLowRateFrame(_ buffer: CVPixelBuffer, at index: Int) {
        guard let quantum = lowRateQuantum, lowRateCache[index] == nil,
              let copy = MetalFrameBuffer.croppedCopy(of: buffer, sample: index, cropCache: cropCache, placement: placement),
              lowRateBytes + copy.byteCount <= Self.lowRateCacheByteBudget else { return }
        lowRateCache[index] = copy
        lowRateBytes += copy.byteCount
        if !lowRateStreamStopped, lowRateCache.count >= lookahead.gridCount(quantum: quantum) {
            lowRateStreamStopped = true
            metalPrefetcher.stop()
            releaseMetalDecoder()
        }
    }

    /// Frees the low-rate loop cache (memory pressure); it refills on the next low-rate pass.
    func purgeLowRateCache() { clearLowRateCache() }

    private func clearLowRateCache() {
        lowRateQuantum = nil
        lowRateCache.removeAll(keepingCapacity: false)
        lowRateBytes = 0
        lowRateStreamStopped = false
    }

    private func decodeMetalSynchronously(_ index: Int) -> CVPixelBuffer? {
        if metalOutput == nil || index <= metalReaderLastSample || index > metalReaderLastSample + 6 {
            releaseMetalDecoder()
            guard let (movie, track) = movieTrack(), let next = try? AVAssetReader(asset: movie) else { return nil }
            let stream = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferMetalCompatibilityKey as String: true
            ])
            guard next.canAdd(stream) else { return nil }
            next.add(stream)
            next.timeRange = CMTimeRange(start: CMTime(value: Int64(index), timescale: Int32(clipFPS)), duration: .positiveInfinity)
            guard next.startReading() else { return nil }
            metalReader = next
            metalOutput = stream
            metalReaderLastSample = index - 1
        }
        while let sb = metalOutput?.copyNextSampleBuffer() {
            metalReaderLastSample = Int((sb.presentationTimeStamp.seconds * Double(clipFPS)).rounded())
            guard metalReaderLastSample >= index else { continue }
            return sb.imageBuffer
        }
        releaseMetalDecoder()
        return nil
    }

    /// Releases cached stride/perch `SKTexture`s, Metal pixel buffer ranges, and hit-test masks when idle on desktop.
    /// - Parameter keepingLoop: keep the warm loop frames (walk stride / perch breathing). They are what makes the loop
    /// wrap free: without them every wrap reopens the reader at a keyframe (18–98 ms, a visible hitch two strides into
    /// a run). Pass `false` only under memory pressure.
    func evictCache(keepingLoop: Bool = false) {
        clearLowRateCache()
        prewarmTask?.cancel()
        prewarmTask = nil
        textures?.removeAllObjects()
        cachedSamples.removeAll(keepingCapacity: false)
        masks.removeAll(keepingCapacity: false)
        guard !keepingLoop else { return }
        headWarm?.cancel()
        headWarm = nil
        headCache.removeAll(keepingCapacity: false)
        metalWarm?.cancel()
        metalWarm = nil
        metalWarmFailed = false
        metalCache.removeAll(keepingCapacity: false)
        metalCacheBytes = 0
        silhouettes.removeAll(keepingCapacity: false)
    }

    func evictMasks() {
        masks.removeAll(keepingCapacity: false)
        silhouettes.removeAll(keepingCapacity: false)
    }

    private func releaseDecoder() {
        reader?.cancelReading()
        reader = nil
        output = nil
        lastSample = -1
    }

    func sample(forPose frame: Int, fraction: Double = 0) -> Int {
        min(sampleCount - 1, max(0, Int((Double(frame) + fraction) * Double(sampleCount) / Double(Self.count))))
    }

    nonisolated static func purgeSharedMemoryPool() {
        RGBABufferPool.shared.purge()
    }

    private func decodeFrame(_ index: Int, cleanCPU: Bool = false) -> DecodedFrame? {
        if !cleanCPU, let lastFrameData, lastFrameData.sample == index { return lastFrameData }
        if !cleanCPU, let prefetched = prefetcher.take(near: index, tolerance: 0) {
            lastFrameData = prefetched
            return prefetched
        }
        if output == nil || index <= lastSample || index > lastSample + 6 {
            reader?.cancelReading()
            guard let (movie, track) = movieTrack(), let next = try? AVAssetReader(asset: movie) else { return nil }
            let stream = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            guard next.canAdd(stream) else { return nil }
            next.add(stream)
            next.timeRange = CMTimeRange(start: CMTime(value: Int64(index), timescale: Int32(clipFPS)), duration: .positiveInfinity)
            guard next.startReading() else { return nil }
            reader = next
            output = stream
            lastSample = index - 1
            lastFrameData = nil
        }
        while let sampleBuffer = output?.copyNextSampleBuffer() {
            lastSample = Int((sampleBuffer.presentationTimeStamp.seconds * Double(clipFPS)).rounded())
            guard lastSample >= index else { continue }
            guard let buffer = sampleBuffer.imageBuffer,
                  let decoded = pixelBufferToFrame(buffer, sample: index, cleanCPU: cleanCPU, cropCache: cropCache,
                                                   placement: placement) else { return nil }
            lastFrameData = decoded
            return decoded
        }
        releaseDecoder()
        lastFrameData = nil
        return nil
    }

    /// Tracks the SpriteKit playback stride so the CPU lookahead prefetches the samples that will be requested.
    private func noteSpriteRequest(_ sample: Int) {
        let rawSpriteStride = lookahead.stride(previous: lastSpriteRequest, current: sample, estimate: spriteStride)
        spriteStride = PlaybackLookahead.settledStride(raw: rawSpriteStride, previousRaw: lastSpriteRawStride, current: spriteStride)
        lastSpriteRawStride = rawSpriteStride
        lastSpriteRequest = sample
    }

    private func makeCGImage(from decoded: DecodedFrame) -> CGImage? {
        // Native 32BGRA top-down premultipliedFirst | byteOrder32Little — zero byte swap needed.
        let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
        guard let provider = CGDataProvider(data: decoded.makeDataCopy() as CFData) else { return nil }
        return CGImage(
            width: decoded.cropWidth,
            height: decoded.cropHeight,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: decoded.cropWidth * 4,
            space: Self.rgbColorSpace,
            bitmapInfo: bitmapInfo,
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    func image(at frame: Int) -> CGImage? {
        guard let decoded = decodeFrame(sample(forPose: frame), cleanCPU: true),
              let cg = makeCGImage(from: decoded) else { return nil }
        let size = CGSize(width: 768, height: 448)
        guard let ctx = CGContext(data: nil, width: Int(size.width), height: Int(size.height), bitsPerComponent: 8, bytesPerRow: 0,
                                  space: Self.rgbColorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue) else { return nil }
        ctx.scaleBy(x: size.width / Self.canvas.width, y: size.height / Self.canvas.height)
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: decoded.canvasRect(within: frameInCanvas))
        return ctx.makeImage()
    }

    func texture(sample: Int) -> SKTexture? {
        let key = NSNumber(value: sample)
        if let entry = textures?.object(forKey: key) { return entry.texture }
        noteSpriteRequest(sample)
        guard let decoded = decodeFrame(sample) else { return nil }
        let texture = SKTexture(data: decoded.makeDataCopy(), size: CGSize(width: decoded.cropWidth, height: decoded.cropHeight), flipped: false)
        texture.filteringMode = .linear
        texture.usesMipmaps = false
        if let textures, let cachedRange, cachedRange.contains(sample) {
            textures.setObject(CachedTextureFrame(texture: texture, canvasRect: decoded.canvasRect(within: frameInCanvas)), forKey: key, cost: decoded.byteCount)
            cachedSamples.insert(sample)
            if cachedSamples.count >= cachedRange.count {
                releaseDecoder()
            }
        } else {
            prefetcher.prefetch(after: sample, stride: spriteStride)
        }
        return texture
    }

    /// Streams tightly cropped top-down 32BGRA frames into a double-buffered ping-pong `SKMutableTexture` ring,
    /// returning both the texture and its exact sub-rectangle inside `Clip.canvas` for zero-stall 1:1 native sharpness.
    func render(sample: Int, into ring: StreamTextureRing) -> (texture: SKTexture, canvasRect: CGRect)? {
        let key = NSNumber(value: sample)
        if let cached = textures?.object(forKey: key) {
            return (cached.texture, cached.canvasRect)
        }
        noteSpriteRequest(sample)
        guard let decoded = decodeFrame(sample) else { return nil }
        let rect = decoded.canvasRect(within: frameInCanvas)
        if let textures, let cachedRange, cachedRange.contains(sample) {
            let texture = SKTexture(data: decoded.makeDataCopy(), size: CGSize(width: decoded.cropWidth, height: decoded.cropHeight), flipped: false)
            texture.filteringMode = .linear
            texture.usesMipmaps = false
            textures.setObject(CachedTextureFrame(texture: texture, canvasRect: rect), forKey: key, cost: decoded.byteCount)
            cachedSamples.insert(sample)
            if cachedSamples.count >= cachedRange.count {
                releaseDecoder()
            }
            return (texture, rect)
        }

        let targetSize = CGSize(width: decoded.cropWidth, height: decoded.cropHeight)
        let mutable = ring.acquire(size: targetSize)
        mutable.modifyPixelData { dstPtr, length in
            guard let dstPtr, length >= decoded.byteCount else { return }
            memcpy(dstPtr, decoded.baseAddress, decoded.byteCount)
        }
        prefetcher.prefetch(after: sample, stride: spriteStride)
        return (mutable, rect)
    }

    /// Pre-decodes the compact hot working set off the main thread when walking/perching starts.
    func prewarm(samples range: ClosedRange<Int>) {
        guard let textures, prewarmTask == nil else { return }
        let clampedLow = max(0, min(sampleCount - 1, range.lowerBound))
        let clampedHigh = max(clampedLow, min(sampleCount - 1, range.upperBound))
        let missing = (clampedLow...clampedHigh).filter { textures.object(forKey: NSNumber(value: $0)) == nil }
        guard !missing.isEmpty else { return }
        let first = missing.first!, last = missing.last!
        let targetSet = Set(missing)
        let fps = clipFPS
        let movieURL = url
        let baseFrameInCanvas = frameInCanvas
        let placement = self.placement
        prewarmGeneration &+= 1
        let generation = prewarmGeneration
        prewarmTask = Task.detached(priority: .utility) { [weak self] in
            defer {
                // Only clear our own handle: a newer prewarm may have replaced it after `evictCache()`.
                Task { @MainActor [weak self] in
                    if let self, self.prewarmGeneration == generation { self.prewarmTask = nil }
                }
            }
            let asset = AVURLAsset(url: movieURL)
            guard let track = try? await asset.loadTracks(withMediaType: .video).first,
                  let reader = try? AVAssetReader(asset: asset) else { return }
            let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
            ])
            guard reader.canAdd(output) else { return }
            reader.add(output)
            reader.timeRange = CMTimeRange(
                start: CMTime(value: Int64(first), timescale: Int32(fps)),
                duration: CMTime(value: Int64(last - first + 2), timescale: Int32(fps))
            )
            guard reader.startReading() else { return }
            var decoded: [(sample: Int, width: Int, height: Int, rect: CGRect, data: Data)] = []
            decoded.reserveCapacity(targetSet.count)
            while !Task.isCancelled, let buffer = output.copyNextSampleBuffer() {
                let idx = Int((buffer.presentationTimeStamp.seconds * Double(fps)).rounded())
                if idx > last { break }
                guard targetSet.contains(idx), let imgBuf = buffer.imageBuffer,
                      let frame = pixelBufferToFrame(imgBuf, sample: idx, placement: placement) else { continue }
                decoded.append((frame.sample, frame.cropWidth, frame.cropHeight, frame.canvasRect(within: baseFrameInCanvas), frame.makeDataCopy()))
            }
            reader.cancelReading()
            guard !Task.isCancelled else { return }
            let results = decoded
            await MainActor.run { [weak self] in
                guard let self, let cache = self.textures, self.prewarmGeneration == generation,
                      self.prewarmTask?.isCancelled != true else { return }
                for frame in results {
                    let key = NSNumber(value: frame.sample)
                    if cache.object(forKey: key) == nil {
                        let tex = SKTexture(data: frame.data, size: CGSize(width: frame.width, height: frame.height), flipped: false)
                        tex.filteringMode = .linear
                        tex.usesMipmaps = false
                        cache.setObject(CachedTextureFrame(texture: tex, canvasRect: frame.rect), forKey: key, cost: frame.data.count)
                        self.cachedSamples.insert(frame.sample)
                    }
                }
                if let range = self.cachedRange, self.cachedSamples.count >= range.count {
                    self.releaseDecoder()
                }
            }
        }
    }

    /// Builds the 96x56 hit-test alpha mask from a top-down 32BGRA buffer holding `crop` of a
    /// `fullWidth`x`fullHeight` movie frame (CPU-decoded crops, streamed Metal frames and cropped warm-cache frames).
    private func buildMask(base: UnsafeRawPointer, rowBytes: Int, fullWidth srcW: Int, fullHeight srcH: Int, crop: CropBox, bucket: Int) {
        guard srcW > 0, srcH > 0, crop.w > 0, crop.h > 0, rowBytes >= crop.w * 4 else { return }
        let mw = Self.maskWidth, mh = Self.maskHeight
        let canvasW = Double(Self.canvas.width), canvasH = Double(Self.canvas.height)
        let frameLeft = Double(Int(Self.canvas.width) - info.width) / 2.0
        let frameTop = Double(info.top)
        let frameW = Double(info.width)
        let frameH = Double(info.height)
        let scaleX = Double(srcW) / frameW
        let scaleY = Double(srcH) / frameH
        var mask = [UInt8](repeating: 0, count: mw * mh)
        let src = base.assumingMemoryBound(to: UInt8.self)
        mask.withUnsafeMutableBufferPointer { dst in
            var outIdx = 0
            for my in 0..<mh {
                let cy = (Double(my) + 0.5) * canvasH / Double(mh)
                let fy = cy - frameTop
                if fy < 0 || fy >= frameH {
                    outIdx += mw
                    continue
                }
                let sy = min(srcH - 1, max(0, Int(fy * scaleY)))
                let cyRel = sy - crop.y
                if cyRel < 0 || cyRel >= crop.h {
                    outIdx += mw
                    continue
                }
                let rowOffset = cyRel * rowBytes
                for mx in 0..<mw {
                    let cx = (Double(mx) + 0.5) * canvasW / Double(mw)
                    let fx = cx - frameLeft
                    if fx >= 0 && fx < frameW {
                        let sx = min(srcW - 1, max(0, Int(fx * scaleX)))
                        let cxRel = sx - crop.x
                        if cxRel >= 0 && cxRel < crop.w {
                            dst[outIdx] = src[rowOffset + cxRel * 4 + 3]
                        }
                    }
                    outIdx += 1
                }
            }
        }
        masks[bucket] = mask
    }

    private func buildMask(_ decoded: DecodedFrame, bucket: Int) {
        buildMask(base: decoded.baseAddress, rowBytes: decoded.cropWidth * 4, fullWidth: decoded.fullWidth, fullHeight: decoded.fullHeight,
                  crop: CropBox(x: decoded.cropX, y: decoded.cropY, w: decoded.cropWidth, h: decoded.cropHeight), bucket: bucket)
    }

    /// Reads the mask straight from an already-decoded Metal buffer without a second CPU `AVAssetReader`.
    private func buildMask(_ frame: MetalFrameBuffer, bucket: Int) {
        let buffer = frame.buffer
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { return }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              CVPixelBufferGetWidth(buffer) >= frame.crop.w, CVPixelBufferGetHeight(buffer) >= frame.crop.h else { return }
        buildMask(base: base, rowBytes: CVPixelBufferGetBytesPerRow(buffer), fullWidth: frame.fullWidth, fullHeight: frame.fullHeight,
                  crop: frame.crop, bucket: bucket)
    }

    private func mask(for sample: Int) -> [UInt8]? {
        let bucket = clipFPS >= 48 ? (sample / 2) : sample
        if let cached = masks[bucket] { return cached }
        if let frame = (lastMetalSample == sample ? lastMetalBuffer : nil) ?? metalCache[sample] {
            buildMask(frame, bucket: bucket)
        } else if let raw = decodeFrame(sample) {
            buildMask(raw, bucket: bucket)
        }
        return masks[bucket]
    }

    // Normalized, bottom-left coordinates, using the same alpha threshold as hit testing.
    func silhouette(sample: Int) -> CGRect? {
        let bucket = clipFPS >= 48 ? (sample / 2) : sample
        if let rect = silhouettes[bucket] { return rect }
        guard let mask = mask(for: sample) else { return nil }
        let w = Self.maskWidth, h = Self.maskHeight
        var left = w, right = -1, top = h, bottom = -1
        for i in mask.indices where mask[i] > 30 {
            let x = i % w, y = i / w
            if x < left { left = x }
            if x > right { right = x }
            if y < top { top = y }
            if y > bottom { bottom = y }
        }
        guard right >= left else { return nil }
        let rect = CGRect(x: CGFloat(left) / CGFloat(w), y: CGFloat(h - 1 - bottom) / CGFloat(h),
                          width: CGFloat(right - left + 1) / CGFloat(w), height: CGFloat(bottom - top + 1) / CGFloat(h))
        silhouettes[bucket] = rect
        return rect
    }

    func contains(_ point: CGPoint, in size: CGSize, frame: Int, flipped: Bool) -> Bool {
        contains(point, in: size, sample: sample(forPose: frame), flipped: flipped)
    }

    func contains(_ point: CGPoint, in size: CGSize, sample: Int, flipped: Bool) -> Bool {
        guard CGRect(origin: .zero, size: size).contains(point) else { return false }
        guard let mask = mask(for: sample) else { return false }
        let px = min(Self.maskWidth - 1, Int(point.x / size.width * CGFloat(Self.maskWidth)))
        let py = min(Self.maskHeight - 1, Int(point.y / size.height * CGFloat(Self.maskHeight)))
        return mask[(Self.maskHeight - 1 - py) * Self.maskWidth + (flipped ? Self.maskWidth - 1 - px : px)] > 30
    }
}
