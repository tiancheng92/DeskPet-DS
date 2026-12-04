#!/usr/bin/env swift
import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

// Pure native Swift offline 24fps -> 60fps (or 48fps) transparent HEVC-with-Alpha interpolator
// using macOS 15.4+ VideoToolbox VTOpticalFlowConfiguration + VTFrameRateConversionConfiguration
// (shared optical flow computed from textured premultiplied RGB, applied in lockstep to both
// BFS-dilated straight-RGB and Alpha planes, with envelope/area safety fallback)
// paired with offline Software HEVC-with-Alpha VBR encoding (B-frames, non-realtime RDO, fast-start moov).

guard #available(macOS 15.4, *) else {
    fputs("Error: requires macOS 15.4+ for VTFrameRateConversionConfiguration.\n", stderr)
    exit(1)
}

struct CanvasRectSpec {
    let width: Double
    let height: Double
    let top: Double
}

struct Options {
    let inputPath: String
    let outputPath: String
    let targetFPS: Int
    let quality: Float
    let alphaQuality: Float
    let keyFrameInterval: Int
    let useHardwareEncoder: Bool
    let previewPNG: String?
    let tailTargetPath: String?
    let tailFrames: Int
    let tailFlipX: Bool
    let srcRect: CanvasRectSpec?
    let tailRect: CanvasRectSpec?
    /// Encode the full frame instead of the union crop. Hardware HEVC decode cost barely depends on the frame size,
    /// while a smaller frame at the same quality grows files ~60%; the shipped clips therefore stay full-frame.
    let noCrop: Bool
}

func parseRectSpec(_ s: String) -> CanvasRectSpec? {
    let parts = s.split(separator: ",").compactMap { Double($0) }
    guard parts.count == 3, parts[0] > 0, parts[1] > 0 else { return nil }
    return CanvasRectSpec(width: parts[0], height: parts[1], top: parts[2])
}

func parseArgs() -> Options {
    let args = CommandLine.arguments
    guard args.count >= 3 else {
        fputs("Usage: interpolate-mov <input.mov> <output.mov> [--fps 60|48] [--quality 0.88] [--alpha-quality 0.90] [--kf 180] [--hw] [--preview out.png] [--tail-target idle.mov] [--tail-frames 12|auto] [--tail-flip-x] [--src-rect w,h,top] [--tail-rect w,h,top] [--no-crop]\n", stderr)
        exit(2)
    }
    var fps = 60
    var quality: Float = 0.88
    var alphaQuality: Float = 0.90
    var kf = 180
    var useHW = false
    var preview: String?
    var tailTarget: String?
    var tailFrames = 0
    var tailFlipX = false
    var srcRect: CanvasRectSpec?
    var tailRect: CanvasRectSpec?
    var noCrop = false
    var i = 3
    while i < args.count {
        switch args[i] {
        case "--fps" where i + 1 < args.count:
            if let v = Int(args[i + 1]), v == 48 || v == 60 { fps = v }
            i += 2
        case "--quality" where i + 1 < args.count:
            if let v = Float(args[i + 1]) { quality = max(0.1, min(1.0, v)) }
            i += 2
        case "--alpha-quality" where i + 1 < args.count:
            if let v = Float(args[i + 1]) { alphaQuality = max(0.1, min(1.0, v)) }
            i += 2
        case "--kf" where i + 1 < args.count:
            if let v = Int(args[i + 1]), v >= 24 { kf = v }
            i += 2
        case "--hw":
            useHW = true
            i += 1
        case "--preview" where i + 1 < args.count:
            preview = args[i + 1]
            i += 2
        case "--tail-target" where i + 1 < args.count:
            tailTarget = args[i + 1]
            i += 2
        case "--tail-frames" where i + 1 < args.count:
            if args[i + 1] == "auto" { tailFrames = -1 } // length from the pose gap, see `adaptiveTailFrames`
            else if let v = Int(args[i + 1]), v >= 0 { tailFrames = v }
            i += 2
        case "--tail-flip-x":
            tailFlipX = true
            i += 1
        case "--src-rect" where i + 1 < args.count:
            srcRect = parseRectSpec(args[i + 1])
            i += 2
        case "--no-crop":
            noCrop = true
            i += 1
        case "--tail-rect" where i + 1 < args.count:
            tailRect = parseRectSpec(args[i + 1])
            i += 2
        default:
            i += 1
        }
    }
    return Options(
        inputPath: args[1],
        outputPath: args[2],
        targetFPS: fps,
        quality: quality,
        alphaQuality: alphaQuality,
        keyFrameInterval: kf,
        useHardwareEncoder: useHW,
        previewPNG: preview,
        tailTargetPath: tailTarget,
        tailFrames: tailFrames,
        tailFlipX: tailFlipX,
        srcRect: srcRect,
        tailRect: tailRect,
        noCrop: noCrop
    )
}

func makePixelBuffer(width: Int, height: Int, pixelFormat: OSType = kCVPixelFormatType_32BGRA, templateAttributes: [String: Any]?) -> CVPixelBuffer {
    var attrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: pixelFormat,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        kCVPixelBufferMetalCompatibilityKey as String: true
    ]
    var finalFmt = pixelFormat
    if let templateAttributes {
        for (k, v) in templateAttributes {
            if k == (kCVPixelBufferPixelFormatTypeKey as String) {
                if pixelFormat == 0 {
                    if let num = v as? NSNumber {
                        finalFmt = num.uint32Value
                        attrs[k] = v
                    } else if let arr = v as? [NSNumber], let first = arr.first {
                        finalFmt = first.uint32Value
                        attrs[k] = first
                    }
                }
            } else {
                attrs[k] = v
            }
        }
    }
    let w = (attrs[kCVPixelBufferWidthKey as String] as? Int) ?? width
    let h = (attrs[kCVPixelBufferHeightKey as String] as? Int) ?? height
    var pb: CVPixelBuffer?
    let status = CVPixelBufferCreate(kCFAllocatorDefault, w, h, finalFmt, attrs as CFDictionary, &pb)
    guard status == kCVReturnSuccess, let pb else {
        fputs("Failed to allocate CVPixelBuffer (fmt=\(finalFmt) \(w)x\(h) status=\(status))\n", stderr)
        exit(1)
    }
    return pb
}

struct RawFrame {
    let width: Int
    let height: Int
    let bgra: [UInt8] // tightly packed premultiplied 32BGRA
}

/// Reads all frames (or just the first frame if `firstOnly == true`) from a source MOV into tightly packed 32BGRA arrays.
func readFrames(url: URL, firstOnly: Bool = false) throws -> (frames: [RawFrame], nominalFPS: Float) {
    let asset = AVURLAsset(url: url)
    guard let track = asset.tracks(withMediaType: .video).first else {
        throw NSError(domain: "Interpolate", code: 1, userInfo: [NSLocalizedDescriptionKey: "No video track"])
    }
    let nominalFPS = track.nominalFrameRate
    let reader = try AVAssetReader(asset: asset)
    let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA
    ])
    reader.add(output)
    guard reader.startReading() else {
        throw reader.error ?? NSError(domain: "Interpolate", code: 2, userInfo: [NSLocalizedDescriptionKey: "startReading failed"])
    }
    var frames: [RawFrame] = []
    while let sb = output.copyNextSampleBuffer(), let pb = sb.imageBuffer {
        CVPixelBufferLockBaseAddress(pb, .readOnly)
        let w = CVPixelBufferGetWidth(pb)
        let h = CVPixelBufferGetHeight(pb)
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let base = CVPixelBufferGetBaseAddress(pb)!
        var packed = [UInt8](repeating: 0, count: w * h * 4)
        packed.withUnsafeMutableBytes { dst in
            let dstBase = dst.baseAddress!
            for y in 0..<h {
                memcpy(dstBase.advanced(by: y * w * 4), base.advanced(by: y * bpr), w * 4)
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, .readOnly)
        frames.append(RawFrame(width: w, height: h, bgra: packed))
        if firstOnly { break }
    }
    reader.cancelReading()
    return (frames, nominalFPS)
}

/// Maps `target` frame (drawn at `targetRect` in the 384x224 canvas) into the pixel coordinate system
/// of a clip drawn at `srcRect` in the same 384x224 canvas (with optional horizontal flip).
func alignFrameToClipSpace(
    target: RawFrame,
    targetRect: CanvasRectSpec?,
    srcRect: CanvasRectSpec?,
    dstWidth: Int,
    dstHeight: Int,
    flipX: Bool
) -> RawFrame {
    let canvasW = 384.0
    let tRect = targetRect ?? CanvasRectSpec(width: 320, height: 180, top: 20)
    let sRect = srcRect ?? tRect
    if !flipX && target.width == dstWidth && target.height == dstHeight &&
        abs(tRect.width - sRect.width) < 0.01 && abs(tRect.height - sRect.height) < 0.01 && abs(tRect.top - sRect.top) < 0.01 {
        return target
    }
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    let srcData = Data(target.bgra)
    guard let provider = CGDataProvider(data: srcData as CFData),
          let cg = CGImage(
              width: target.width, height: target.height, bitsPerComponent: 8, bitsPerPixel: 32,
              bytesPerRow: target.width * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo,
              provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
          ) else {
        return target
    }
    var out = [UInt8](repeating: 0, count: dstWidth * dstHeight * 4)
    out.withUnsafeMutableBytes { raw in
        guard let ctx = CGContext(
            data: raw.baseAddress,
            width: dstWidth, height: dstHeight,
            bitsPerComponent: 8, bytesPerRow: dstWidth * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: bitmapInfo.rawValue
        ) else { return }
        ctx.clear(CGRect(x: 0, y: 0, width: dstWidth, height: dstHeight))
        ctx.interpolationQuality = .high
        // Canvas top-down coordinates:
        // src frame covers x in [srcLeft, srcLeft + sRect.width], yTop in [sRect.top, sRect.top + sRect.height]
        let srcLeft = (canvasW - sRect.width) * 0.5
        let tgtLeft = (canvasW - tRect.width) * 0.5
        let pxPerCanvasX = Double(dstWidth) / sRect.width
        let pxPerCanvasY = Double(dstHeight) / sRect.height
        let drawX = (tgtLeft - srcLeft) * pxPerCanvasX
        let drawTop = (tRect.top - sRect.top) * pxPerCanvasY
        let drawW = tRect.width * pxPerCanvasX
        let drawH = tRect.height * pxPerCanvasY
        // CGContext has origin at bottom-left, so convert top-down drawTop to bottom-left y.
        let drawY = Double(dstHeight) - drawTop - drawH
        if flipX {
            ctx.translateBy(x: CGFloat(dstWidth), y: 0)
            ctx.scaleBy(x: -1, y: 1)
            let flippedX = Double(dstWidth) - drawX - drawW
            ctx.draw(cg, in: CGRect(x: flippedX, y: drawY, width: drawW, height: drawH))
        } else {
            ctx.draw(cg, in: CGRect(x: drawX, y: drawY, width: drawW, height: drawH))
        }
    }
    return RawFrame(width: dstWidth, height: dstHeight, bgra: out)
}

/// Separates a premultiplied 32BGRA frame into:
/// 1) `rgbBuf`: Opaque straight-RGB buffer where:
///    - opaque interior (`a >= 180`) keeps its exact unpremultiplied color and bleeds 2px into immediate silhouette fringe;
///    - ALL detached semi-transparent effects (`15 < a < 180`, e.g. hearts/sparks/steam) preserve their REAL RGB color;
///    - ALL remaining transparent pixels are filled via fast O(W*H) BFS nearest-color flood-fill (ZERO gray background fill).
/// 2) `alphaBuf`: Opaque grayscale Alpha buffer (B=G=R=A, A=255).
/// 3) `flowBuf`: Clean premultiplied-over-black RGB buffer (rich internal texture + clean silhouette, zero background Voronoi edges)
///    used as input to `VTOpticalFlowConfiguration` so RGB and Alpha share one pixel-locked optical flow field.
func splitIntoPlanes(frame: RawFrame, rgbBuf: CVPixelBuffer, alphaBuf: CVPixelBuffer, flowBuf: CVPixelBuffer) {
    let w = frame.width, h = frame.height
    let n = w * h
    var straight = [UInt8](repeating: 0, count: n * 4)
    var valid = [UInt8](repeating: 0, count: n) // 0 = empty, 2 = opaque core / 2px fringe, 1 = semi-transparent effect, 3 = BFS filled
    var alphaPlane = [UInt8](repeating: 0, count: n)
    var flowPremul = [UInt8](repeating: 0, count: n * 4)

    var coreFrontier: [Int] = []
    coreFrontier.reserveCapacity(n / 4)

    for i in 0..<n {
        let off = i * 4
        let rawA = frame.bgra[off + 3]
        let a: UInt8 = rawA <= 15 ? 0 : (rawA >= 253 ? 255 : rawA)
        alphaPlane[i] = a
        if a == 0 {
            flowPremul[off + 3] = 255
        } else {
            let ai = Int(a)
            let b = min(ai, Int(frame.bgra[off]))
            let g = min(ai, Int(frame.bgra[off + 1]))
            let r = min(ai, Int(frame.bgra[off + 2]))
            flowPremul[off] = UInt8(b)
            flowPremul[off + 1] = UInt8(g)
            flowPremul[off + 2] = UInt8(r)
            flowPremul[off + 3] = 255
            if a >= 180 {
                let af = Float(a)
                straight[off] = UInt8(min(255, max(0, Int((Float(b) * 255.0 / af).rounded()))))
                straight[off + 1] = UInt8(min(255, max(0, Int((Float(g) * 255.0 / af).rounded()))))
                straight[off + 2] = UInt8(min(255, max(0, Int((Float(r) * 255.0 / af).rounded()))))
                straight[off + 3] = 255
                valid[i] = 2
                coreFrontier.append(i)
            }
        }
    }

    // 2px dilation of opaque core (`valid == 2`) so silhouette AA edges get clean opaque bleed color.
    var frontier = coreFrontier
    for _ in 0..<2 {
        var nextFrontier: [Int] = []
        nextFrontier.reserveCapacity(frontier.count)
        for idx in frontier {
            let x = idx % w
            let y = idx / w
            let srcOff = idx * 4
            let sb = straight[srcOff], sg = straight[srcOff + 1], sr = straight[srcOff + 2]
            @inline(__always) func push(_ nIdx: Int) {
                if valid[nIdx] == 0 {
                    valid[nIdx] = 2
                    let o = nIdx * 4
                    straight[o] = sb; straight[o + 1] = sg; straight[o + 2] = sr; straight[o + 3] = 255
                    nextFrontier.append(nIdx)
                }
            }
            if x > 0 { push(idx - 1) }
            if x + 1 < w { push(idx + 1) }
            if y > 0 { push(idx - w) }
            if y + 1 < h { push(idx + w) }
        }
        frontier = nextFrontier
        if frontier.isEmpty { break }
    }

    // Preserve REAL unpremultiplied RGB for all remaining semi-transparent effects (15 < a < 180).
    var bfsQueue: [Int] = []
    bfsQueue.reserveCapacity(n)
    for i in 0..<n {
        if valid[i] == 0 && alphaPlane[i] > 15 {
            let off = i * 4
            let a = Float(alphaPlane[i])
            let b = min(Int(alphaPlane[i]), Int(frame.bgra[off]))
            let g = min(Int(alphaPlane[i]), Int(frame.bgra[off + 1]))
            let r = min(Int(alphaPlane[i]), Int(frame.bgra[off + 2]))
            straight[off] = UInt8(min(255, max(0, Int((Float(b) * 255.0 / a).rounded()))))
            straight[off + 1] = UInt8(min(255, max(0, Int((Float(g) * 255.0 / a).rounded()))))
            straight[off + 2] = UInt8(min(255, max(0, Int((Float(r) * 255.0 / a).rounded()))))
            straight[off + 3] = 255
            valid[i] = 1
        }
        if valid[i] != 0 {
            // Only boundary pixels need to seed the BFS.
            let x = i % w, y = i / w
            let hasEmptyNeighbor = (x > 0 && valid[i - 1] == 0) ||
                                   (x + 1 < w && valid[i + 1] == 0) ||
                                   (y > 0 && valid[i - w] == 0) ||
                                   (y + 1 < h && valid[i + w] == 0)
            if hasEmptyNeighbor {
                bfsQueue.append(i)
            }
        }
    }

    // O(W*H) BFS nearest-color flood-fill across all remaining transparent pixels (zero gray fill).
    var head = 0
    while head < bfsQueue.count {
        let idx = bfsQueue[head]
        head += 1
        let x = idx % w
        let y = idx / w
        let srcOff = idx * 4
        let sb = straight[srcOff], sg = straight[srcOff + 1], sr = straight[srcOff + 2]
        @inline(__always) func spread(_ nIdx: Int) {
            if valid[nIdx] == 0 {
                valid[nIdx] = 3
                let o = nIdx * 4
                straight[o] = sb; straight[o + 1] = sg; straight[o + 2] = sr; straight[o + 3] = 255
                bfsQueue.append(nIdx)
            }
        }
        if x > 0 { spread(idx - 1) }
        if x + 1 < w { spread(idx + 1) }
        if y > 0 { spread(idx - w) }
        if y + 1 < h { spread(idx + w) }
    }
    // Completely empty frame fallback
    if bfsQueue.isEmpty {
        for i in 0..<n where valid[i] == 0 {
            let o = i * 4
            straight[o] = 0; straight[o + 1] = 0; straight[o + 2] = 0; straight[o + 3] = 255
        }
    }

    func copyPacked(_ src: [UInt8], into buf: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buf, [])
        defer { CVPixelBufferUnlockBaseAddress(buf, []) }
        let bpr = CVPixelBufferGetBytesPerRow(buf)
        let dst = CVPixelBufferGetBaseAddress(buf)!
        src.withUnsafeBytes { raw in
            let sb = raw.baseAddress!
            for y in 0..<h {
                memcpy(dst.advanced(by: y * bpr), sb.advanced(by: y * w * 4), w * 4)
            }
        }
    }

    copyPacked(straight, into: rgbBuf)
    copyPacked(flowPremul, into: flowBuf)

    CVPixelBufferLockBaseAddress(alphaBuf, [])
    let aBPR = CVPixelBufferGetBytesPerRow(alphaBuf)
    let aBase = CVPixelBufferGetBaseAddress(alphaBuf)!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<h {
        let rowPtr = aBase.advanced(by: y * aBPR)
        let rowIdx = y * w
        for x in 0..<w {
            let a = alphaPlane[rowIdx + x]
            let o = x * 4
            rowPtr[o] = a; rowPtr[o + 1] = a; rowPtr[o + 2] = a; rowPtr[o + 3] = 255
        }
    }
    CVPixelBufferUnlockBaseAddress(alphaBuf, [])
}

/// Counts pixels that differ meaningfully between two raw frames.
func countChangedPixels(_ a: RawFrame, _ b: RawFrame) -> Int {
    let n = a.width * a.height
    var changed = 0
    for i in 0..<n {
        let o = i * 4
        let aa = Int(a.bgra[o + 3]), ba = Int(b.bgra[o + 3])
        if abs(aa - ba) > 12 {
            changed += 1
        } else if aa > 15 && ba > 15 {
            if abs(Int(a.bgra[o]) - Int(b.bgra[o])) > 14 ||
               abs(Int(a.bgra[o + 1]) - Int(b.bgra[o + 1])) > 14 ||
               abs(Int(a.bgra[o + 2]) - Int(b.bgra[o + 2])) > 14 {
                changed += 1
            }
        }
    }
    return changed
}

/// Builds a dilated boolean envelope (separable horizontal + vertical 1D sweep, O(W*H)) of pixels
/// where either `curr` or `next` has `alpha > 15`, padded by `radius` pixels.
func buildDilatedUnionMask(curr: RawFrame, next: RawFrame, radius: Int) -> (mask: [UInt8], maxArea: Int) {
    let w = curr.width, h = curr.height
    let n = w * h
    var union = [UInt8](repeating: 0, count: n)
    var currArea = 0, nextArea = 0
    for i in 0..<n {
        let ca = curr.bgra[i * 4 + 3] > 15
        let na = next.bgra[i * 4 + 3] > 15
        if ca { currArea += 1 }
        if na { nextArea += 1 }
        if ca || na { union[i] = 1 }
    }
    // Horizontal dilation via running window sum
    var horiz = [UInt8](repeating: 0, count: n)
    for y in 0..<h {
        let row = y * w
        var count = 0
        let initEnd = min(w - 1, radius)
        for x in 0...initEnd { count += Int(union[row + x]) }
        for x in 0..<w {
            if count > 0 { horiz[row + x] = 1 }
            let outX = x - radius
            if outX >= 0 { count -= Int(union[row + outX]) }
            let inX = x + radius + 1
            if inX < w { count += Int(union[row + inX]) }
        }
    }
    // Vertical dilation via running window sum
    var out = [UInt8](repeating: 0, count: n)
    for x in 0..<w {
        var count = 0
        let initEnd = min(h - 1, radius)
        for y in 0...initEnd { count += Int(horiz[y * w + x]) }
        for y in 0..<h {
            if count > 0 { out[y * w + x] = 1 }
            let outY = y - radius
            if outY >= 0 { count -= Int(horiz[outY * w + x]) }
            let inY = y + radius + 1
            if inY < h { count += Int(horiz[inY * w + x]) }
        }
    }
    return (out, max(currArea, nextArea))
}

/// Writes a clean premultiplied linear blend `(1 - phase) * curr + phase * next` into `outBuf`.
func writeLinearBlend(curr: RawFrame, next: RawFrame, phase: Float, outBuf: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(outBuf, [])
    defer { CVPixelBufferUnlockBaseAddress(outBuf, []) }
    let w = curr.width, h = curr.height
    let outBPR = CVPixelBufferGetBytesPerRow(outBuf)
    let outBase = CVPixelBufferGetBaseAddress(outBuf)!.assumingMemoryBound(to: UInt8.self)
    let t = max(0, min(1, phase))
    let inv = 1.0 - t
    for y in 0..<h {
        let oRow = outBase.advanced(by: y * outBPR)
        let rowOff = y * w * 4
        for x in 0..<w {
            let s = rowOff + x * 4
            let d = x * 4
            let ca = Float(curr.bgra[s + 3] <= 15 ? 0 : (curr.bgra[s + 3] >= 253 ? 255 : curr.bgra[s + 3]))
            let na = Float(next.bgra[s + 3] <= 15 ? 0 : (next.bgra[s + 3] >= 253 ? 255 : next.bgra[s + 3]))
            let a = Int((inv * ca + t * na).rounded())
            if a <= 15 {
                oRow[d] = 0; oRow[d + 1] = 0; oRow[d + 2] = 0; oRow[d + 3] = 0
            } else {
                let cb = ca > 0 ? min(ca, Float(curr.bgra[s])) : 0
                let cg = ca > 0 ? min(ca, Float(curr.bgra[s + 1])) : 0
                let cr = ca > 0 ? min(ca, Float(curr.bgra[s + 2])) : 0
                let nb = na > 0 ? min(na, Float(next.bgra[s])) : 0
                let ng = na > 0 ? min(na, Float(next.bgra[s + 1])) : 0
                let nr = na > 0 ? min(na, Float(next.bgra[s + 2])) : 0
                let outA = a >= 253 ? 255 : a
                let b = Int((inv * cb + t * nb).rounded())
                let g = Int((inv * cg + t * ng).rounded())
                let r = Int((inv * cr + t * nr).rounded())
                oRow[d] = UInt8(min(outA, max(0, b)))
                oRow[d + 1] = UInt8(min(outA, max(0, g)))
                oRow[d + 2] = UInt8(min(outA, max(0, r)))
                oRow[d + 3] = UInt8(outA)
            }
        }
    }
}

/// Thick translucent pixels in an in-between where BOTH reference drawings are non-translucent: the signature of
/// two poses blended together (a grey double image of a fast limb). Correct motion interpolation keeps such pixels
/// solid or clear; antialiased contours are only 1–2 px wide, so a pixel counts only when its whole 3x3
/// neighbourhood is translucent too. Calibrated on the shipped clips: clean in-betweens score ≤ 24, ghosted
/// running frames 300–560.
func blendGhostCount(alpha: [UInt8], width w: Int, height h: Int, curr: RawFrame, next: RawFrame) -> Int {
    @inline(__always) func mid(_ v: UInt8) -> Bool { v > 40 && v < 215 }
    @inline(__always) func soft(_ v: UInt8) -> Bool { v > 15 && v < 230 }
    guard w > 2, h > 2 else { return 0 }
    var ghost = 0
    for y in 1..<(h - 1) {
        for x in 1..<(w - 1) {
            let i = y * w + x
            guard mid(alpha[i]), !soft(curr.bgra[i * 4 + 3]), !soft(next.bgra[i * 4 + 3]) else { continue }
            if mid(alpha[i - 1]) && mid(alpha[i + 1]) && mid(alpha[i - w]) && mid(alpha[i + w])
                && mid(alpha[i - w - 1]) && mid(alpha[i - w + 1]) && mid(alpha[i + w - 1]) && mid(alpha[i + w + 1]) {
                ghost += 1
            }
        }
    }
    return ghost
}

/// In-betweens with more blend-ghost pixels than this are rejected and replaced by the nearest drawing.
let maxBlendGhostPixels = 60

/// Fallback for a rejected in-between: hold the nearest original drawing (crisp, never a translucent double image).
func writeNearestOriginal(curr: RawFrame, next: RawFrame, phase: Float, outBuf: CVPixelBuffer) {
    writeOriginalClean(frame: phase < 0.5 ? curr : next, outBuf: outBuf)
}

/// Alpha plane of `writeLinearBlend(curr:next:phase:)`, for validating a dissolve before emitting it.
func linearBlendAlpha(curr: RawFrame, next: RawFrame, phase: Float) -> [UInt8] {
    let n = curr.width * curr.height
    let t = max(0, min(1, phase)), inv = 1 - t
    var out = [UInt8](repeating: 0, count: n)
    for i in 0..<n {
        let ca = Float(curr.bgra[i * 4 + 3] <= 15 ? 0 : (curr.bgra[i * 4 + 3] >= 253 ? 255 : curr.bgra[i * 4 + 3]))
        let na = Float(next.bgra[i * 4 + 3] <= 15 ? 0 : (next.bgra[i * 4 + 3] >= 253 ? 255 : next.bgra[i * 4 + 3]))
        let a = Int((inv * ca + t * na).rounded())
        out[i] = UInt8(a <= 15 ? 0 : min(255, a))
    }
    return out
}

/// Where the character stands (source pixels): alpha-weighted centre, feet centre and lowest opaque row.
func frameStance(_ f: RawFrame) -> (centerX: Double, feetX: Double, feetY: Double)? {
    let w = f.width, h = f.height
    var sx = 0.0, n = 0.0, bottom = -1
    for y in 0..<h { for x in 0..<w where f.bgra[(y * w + x) * 4 + 3] >= 128 { sx += Double(x); n += 1; bottom = y } }
    guard n > 0 else { return nil }
    var fx = 0.0, fn = 0.0
    for y in max(0, bottom - 24)...bottom { for x in 0..<w where f.bgra[(y * w + x) * 4 + 3] >= 128 { fx += Double(x); fn += 1 } }
    return (sx / n, fn > 0 ? fx / fn : sx / n, Double(bottom))
}

/// Tail length for `--tail-frames auto`: 10 frames when the clip already ends near idle's first pose, up to 30
/// (0.5 s at 60 fps) for big gaps, so large pose changes are not crammed into a sixth of a second.
func adaptiveTailFrames(from final: RawFrame, to target: RawFrame) -> Int {
    guard let a = frameStance(final), let b = frameStance(target) else { return 10 }
    let gap = max(abs(a.centerX - b.centerX), abs(a.feetX - b.feetX), abs(a.feetY - b.feetY))
    return min(30, max(10, 10 + Int((gap * 0.4).rounded())))
}

/// Pixels that actually change between the two reference drawings (max premultiplied channel delta > `threshold`),
/// dilated by `radius` px so in-betweens of moving parts keep a margin of VideoToolbox output around them.
func buildMotionMask(curr: RawFrame, next: RawFrame, threshold: Int = 8, radius: Int = 4) -> [UInt8] {
    let w = curr.width, h = curr.height
    var moving = [UInt8](repeating: 0, count: w * h)
    for i in 0..<(w * h) {
        let o = i * 4
        var d = 0
        for c in 0..<4 { d = max(d, abs(Int(curr.bgra[o + c]) - Int(next.bgra[o + c]))) }
        if d > threshold { moving[i] = 1 }
    }
    guard radius > 0 else { return moving }
    var horiz = [UInt8](repeating: 0, count: w * h)
    for y in 0..<h {
        var last = -Int.max / 2
        for x in 0..<w { if moving[y * w + x] != 0 { last = x }; if x - last <= radius { horiz[y * w + x] = 1 } }
        last = Int.max / 2
        for x in stride(from: w - 1, through: 0, by: -1) { if moving[y * w + x] != 0 { last = x }; if last - x <= radius { horiz[y * w + x] = 1 } }
    }
    var out = [UInt8](repeating: 0, count: w * h)
    for x in 0..<w {
        var last = -Int.max / 2
        for y in 0..<h { if horiz[y * w + x] != 0 { last = y }; if y - last <= radius { out[y * w + x] = 1 } }
        last = Int.max / 2
        for y in stride(from: h - 1, through: 0, by: -1) { if horiz[y * w + x] != 0 { last = y }; if last - y <= radius { out[y * w + x] = 1 } }
    }
    return out
}

/// VideoToolbox frame-rate conversion does not reproduce static content exactly: between two practically identical
/// drawings it can tint or whiten whole areas (measured: skin up to ±9 levels, frames up to +7 blue), which flickers
/// as a face-colour change. Outside the motion mask the in-between is replaced by the exact blend of the two drawings;
/// inside it the interpolator's colour bias (measured on those static, opaque pixels) is subtracted.
func protectStaticPixels(_ outBuf: CVPixelBuffer, curr: RawFrame, next: RawFrame, phase: Float, motion: [UInt8]) {
    CVPixelBufferLockBaseAddress(outBuf, [])
    defer { CVPixelBufferUnlockBaseAddress(outBuf, []) }
    let w = curr.width, h = curr.height
    let bpr = CVPixelBufferGetBytesPerRow(outBuf)
    let base = CVPixelBufferGetBaseAddress(outBuf)!.assumingMemoryBound(to: UInt8.self)
    let t = max(0, min(1, phase)), inv = 1 - t
    @inline(__always) func blended(_ o: Int, _ c: Int) -> Int { Int((inv * Float(curr.bgra[o + c]) + t * Float(next.bgra[o + c])).rounded()) }
    // 1) colour bias of the interpolator on static opaque pixels
    var bias = [0.0, 0.0, 0.0], n = 0.0
    for y in 0..<h {
        let row = base + y * bpr
        for x in 0..<w where motion[y * w + x] == 0 {
            let o = (y * w + x) * 4, d = x * 4
            guard curr.bgra[o + 3] >= 250, row[d + 3] >= 250 else { continue }
            for c in 0..<3 { bias[c] += Double(Int(row[d + c]) - blended(o, c)) }
            n += 1
        }
    }
    let correction = n > 200 ? bias.map { Int(($0 / n).rounded()) } : [0, 0, 0]
    // 2) static pixels: exact blend of the drawings; moving pixels: bias-corrected interpolation, kept premultiplied
    for y in 0..<h {
        let row = base + y * bpr
        for x in 0..<w {
            let o = (y * w + x) * 4, d = x * 4
            if motion[y * w + x] == 0 {
                let a = blended(o, 3)
                row[d + 3] = UInt8(max(0, min(255, a)))
                for c in 0..<3 { row[d + c] = UInt8(max(0, min(Int(row[d + 3]), blended(o, c)))) }
            } else if correction != [0, 0, 0] {
                let a = Int(row[d + 3])
                guard a > 0 else { continue }
                for c in 0..<3 { row[d + c] = UInt8(max(0, min(a, Int(row[d + c]) - correction[c] * a / 255))) }
            }
        }
    }
}

/// Recombines interpolated straight-RGB and grayscale-Alpha CVPixelBuffers into a clean premultiplied 32BGRA buffer.
/// Returns `false` (and holds the nearest original) if the interpolated alpha leaves the motion envelope or blends two poses.
@discardableResult
func combineRGBAndAlphaSafe(
    rgbBuf: CVPixelBuffer,
    alphaBuf: CVPixelBuffer,
    curr: RawFrame,
    next: RawFrame,
    phase: Float,
    unionMask: [UInt8],
    maxRefArea: Int,
    outBuf: CVPixelBuffer
) -> Bool {
    CVPixelBufferLockBaseAddress(rgbBuf, .readOnly)
    CVPixelBufferLockBaseAddress(alphaBuf, .readOnly)
    defer {
        CVPixelBufferUnlockBaseAddress(alphaBuf, .readOnly)
        CVPixelBufferUnlockBaseAddress(rgbBuf, .readOnly)
    }
    let w = CVPixelBufferGetWidth(outBuf)
    let h = CVPixelBufferGetHeight(outBuf)
    let rgbBPR = CVPixelBufferGetBytesPerRow(rgbBuf)
    let aBPR = CVPixelBufferGetBytesPerRow(alphaBuf)
    let rgbBase = CVPixelBufferGetBaseAddress(rgbBuf)!.assumingMemoryBound(to: UInt8.self)
    let aBase = CVPixelBufferGetBaseAddress(alphaBuf)!.assumingMemoryBound(to: UInt8.self)

    // Safety check: detect any optical-flow explosion outside the dilated union envelope.
    var outOfEnvelope = 0
    var interpArea = 0
    var interpAlpha = [UInt8](repeating: 0, count: w * h)
    for y in 0..<h {
        let aRow = aBase.advanced(by: y * aBPR)
        let mRow = y * w
        for x in 0..<w {
            let o = x * 4
            var rawA = (Int(aRow[o]) + Int(aRow[o + 1]) + Int(aRow[o + 2])) / 3
            if unionMask[mRow + x] == 0 && rawA < 48 { rawA = 0 }
            interpAlpha[mRow + x] = UInt8(rawA <= 15 ? 0 : min(255, rawA))
            if rawA > 20 {
                interpArea += 1
                if unionMask[mRow + x] == 0 {
                    outOfEnvelope += 1
                }
            }
        }
    }
    if outOfEnvelope > 150 || interpArea > Int(Double(maxRefArea) * 1.25) + 600
        || blendGhostCount(alpha: interpAlpha, width: w, height: h, curr: curr, next: next) > maxBlendGhostPixels {
        // Optical flow failed (explosion, or VideoToolbox fell back to blending two poses): hold the nearest drawing.
        writeNearestOriginal(curr: curr, next: next, phase: phase, outBuf: outBuf)
        return false
    }

    CVPixelBufferLockBaseAddress(outBuf, [])
    defer { CVPixelBufferUnlockBaseAddress(outBuf, []) }
    let outBPR = CVPixelBufferGetBytesPerRow(outBuf)
    let outBase = CVPixelBufferGetBaseAddress(outBuf)!.assumingMemoryBound(to: UInt8.self)

    for y in 0..<h {
        let rRow = rgbBase.advanced(by: y * rgbBPR)
        let aRow = aBase.advanced(by: y * aBPR)
        let oRow = outBase.advanced(by: y * outBPR)
        let mRow = y * w
        for x in 0..<w {
            let o = x * 4
            var rawA = (Int(aRow[o]) + Int(aRow[o + 1]) + Int(aRow[o + 2])) / 3
            if unionMask[mRow + x] == 0 && rawA < 48 {
                rawA = 0
            }
            if rawA <= 15 {
                oRow[o] = 0; oRow[o + 1] = 0; oRow[o + 2] = 0; oRow[o + 3] = 0
            } else if rawA >= 253 {
                oRow[o] = rRow[o]; oRow[o + 1] = rRow[o + 1]; oRow[o + 2] = rRow[o + 2]; oRow[o + 3] = 255
            } else {
                let b = (Int(rRow[o]) * rawA + 127) / 255
                let g = (Int(rRow[o + 1]) * rawA + 127) / 255
                let r = (Int(rRow[o + 2]) * rawA + 127) / 255
                oRow[o] = UInt8(min(rawA, b))
                oRow[o + 1] = UInt8(min(rawA, g))
                oRow[o + 2] = UInt8(min(rawA, r))
                oRow[o + 3] = UInt8(rawA)
            }
        }
    }
    return true
}

/// Copies a clean premultiplied original frame directly into an output CVPixelBuffer.
func writeOriginalClean(frame: RawFrame, outBuf: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(outBuf, [])
    defer { CVPixelBufferUnlockBaseAddress(outBuf, []) }
    let w = frame.width, h = frame.height
    let outBPR = CVPixelBufferGetBytesPerRow(outBuf)
    let outBase = CVPixelBufferGetBaseAddress(outBuf)!.assumingMemoryBound(to: UInt8.self)
    for y in 0..<h {
        let oRow = outBase.advanced(by: y * outBPR)
        let srcOff = y * w * 4
        for x in 0..<w {
            let s = srcOff + x * 4
            let d = x * 4
            let a = Int(frame.bgra[s + 3])
            if a <= 15 {
                oRow[d] = 0; oRow[d + 1] = 0; oRow[d + 2] = 0; oRow[d + 3] = 0
            } else if a >= 253 {
                oRow[d] = frame.bgra[s]; oRow[d + 1] = frame.bgra[s + 1]; oRow[d + 2] = frame.bgra[s + 2]; oRow[d + 3] = 255
            } else {
                oRow[d] = UInt8(min(a, Int(frame.bgra[s])))
                oRow[d + 1] = UInt8(min(a, Int(frame.bgra[s + 1])))
                oRow[d + 2] = UInt8(min(a, Int(frame.bgra[s + 2])))
                oRow[d + 3] = UInt8(a)
            }
        }
    }
}

/// CPU port of `pet_fragment` in Sources/DeskPetCore/MetalPetRenderer.swift (glow = 0, fade = 1), applied to every
/// emitted frame so the app can show decoded IOSurfaces without a shader. `src` is premultiplied 32BGRA (`srcBPR`
/// bytes per row); the result is tightly packed, valid premultiplied 32BGRA (rgb <= a). Neighbours are the exact
/// adjacent texels with clamp-to-edge, as the shader samples at integer texel offsets. Byte thresholds are the
/// shader's half constants evaluated on unorm8 texels: 0.99h -> 253, 0.96h -> 245, 0.06h -> <= 15, 0.90h -> 230,
/// 0.095h -> 25.
func defringe(src: UnsafePointer<UInt8>, srcBPR: Int, width w: Int, height h: Int) -> [UInt8] {
    var out = [UInt8](repeating: 0, count: w * h * 4)
    // (dx, dy, weight): ring 1 cardinal, ring 1 diagonal, ring 2 cardinal.
    let taps: [(Int, Int, Float)] = [
        (1, 0, 0.6667), (-1, 0, 0.6667), (0, 1, 0.6667), (0, -1, 0.6667),
        (1, 1, 0.4), (-1, 1, 0.4), (1, -1, 0.4), (-1, -1, 0.4),
        (2, 0, 0.2222), (-2, 0, 0.2222), (0, 2, 0.2222), (0, -2, 0.2222)
    ]
    @inline(__always) func smoothstep(_ e0: Float, _ e1: Float, _ x: Float) -> Float {
        let t = max(0, min(1, (x - e0) / (e1 - e0)))
        return t * t * (3 - 2 * t)
    }
    out.withUnsafeMutableBufferPointer { dstBuf in
        let dst = dstBuf.baseAddress!
        for y in 0..<h {
            let row = src + y * srcBPR
            for x in 0..<w {
                let p = row + x * 4
                let d = dst + (y * w + x) * 4
                let a8 = Int(p[3])
                if a8 >= 253 { // a >= 0.99: opaque, rgb as decoded
                    d[0] = p[0]; d[1] = p[1]; d[2] = p[2]; d[3] = 255
                    continue
                }
                if a8 >= 245 { // a >= 0.96: clamp rgb to alpha
                    d[0] = UInt8(min(a8, Int(p[0]))); d[1] = UInt8(min(a8, Int(p[1]))); d[2] = UInt8(min(a8, Int(p[2]))); d[3] = UInt8(a8)
                    continue
                }
                if a8 <= 15 { continue } // a <= 0.06: cleared

                var sumB: Float = 0, sumG: Float = 0, sumR: Float = 0, sumW: Float = 0
                for (dx, dy, wt) in taps {
                    let nx = min(w - 1, max(0, x + dx)), ny = min(h - 1, max(0, y + dy))
                    let n = src + ny * srcBPR + nx * 4
                    let na = Int(n[3])
                    guard na >= 230 else { continue } // n.a >= 0.90
                    let s = wt / Float(na) // (n.rgb / n.a) * weight, in unit space
                    sumB += Float(n[0]) * s; sumG += Float(n[1]) * s; sumR += Float(n[2]) * s
                    sumW += wt
                }
                let a = Float(a8) / 255
                let cleanA = max(0, min(1, (a - 0.04) / 0.94))
                let inv = 1 / (max(a, 0.01) * 255)
                let oB = min(1, Float(p[0]) * inv), oG = min(1, Float(p[1]) * inv), oR = min(1, Float(p[2]) * inv)
                var fB: Float, fG: Float, fR: Float
                if sumW > 0 {
                    let trust = 1 - smoothstep(0.15, 0.85, cleanA)
                    fB = (oB + (sumB / sumW - oB) * trust) * cleanA
                    fG = (oG + (sumG / sumW - oG) * trust) * cleanA
                    fR = (oR + (sumR / sumW - oR) * trust) * cleanA
                } else if a8 >= 25 { // a > 0.095: keep own colour
                    fB = oB * cleanA; fG = oG * cleanA; fR = oR * cleanA
                } else {
                    continue
                }
                let outA = Int((cleanA * 255).rounded())
                guard outA > 0 else { continue }
                @inline(__always) func q(_ v: Float) -> UInt8 { UInt8(min(outA, max(0, Int((v * 255).rounded())))) }
                d[0] = q(fB); d[1] = q(fG); d[2] = q(fR); d[3] = UInt8(outA)
            }
        }
    }
    return out
}

/// Even-sized bounding box (x, y, w, h) of `bounds` padded by `pad`, clamped to a `fullW` x `fullH` frame.
func paddedEvenCrop(minX: Int, minY: Int, maxX: Int, maxY: Int, pad: Int, fullW: Int, fullH: Int) -> (x: Int, y: Int, w: Int, h: Int) {
    guard maxX >= minX, maxY >= minY else { return (0, 0, fullW, fullH) } // nothing visible: keep the full frame
    func axis(_ lo: Int, _ hi: Int, _ full: Int) -> (Int, Int) {
        var a = max(0, lo - pad), b = min(full, hi + 1 + pad) // [a, b)
        if (b - a) % 2 != 0 {
            if b < full { b += 1 } else if a > 0 { a -= 1 }
        }
        return (a, b - a)
    }
    let (x, cw) = axis(minX, maxX, fullW)
    let (y, ch) = axis(minY, maxY, fullH)
    return (x, y, cw, ch)
}

func makeCGImage(from pb: CVPixelBuffer) -> CGImage? {
    CVPixelBufferLockBaseAddress(pb, .readOnly)
    defer { CVPixelBufferUnlockBaseAddress(pb, .readOnly) }
    let w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb)
    guard let base = CVPixelBufferGetBaseAddress(pb) else { return nil }
    let data = Data(bytes: base, count: bpr * h)
    guard let provider = CGDataProvider(data: data as CFData) else { return nil }
    let bitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)
    return CGImage(
        width: w, height: h, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: bpr,
        space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: bitmapInfo, provider: provider,
        decode: nil, shouldInterpolate: false, intent: .defaultIntent
    )
}

func savePreviewStrip(frames: [(label: String, image: CGImage)], to path: String) {
    guard let first = frames.first else { return }
    let cropRect = CGRect(x: 160, y: 20, width: min(320, first.image.width - 160), height: min(320, first.image.height - 20))
    let tileW = Int(cropRect.width)
    let tileH = Int(cropRect.height)
    let pad = 10
    let totalW = frames.count * tileW + (frames.count + 1) * pad
    let totalH = tileH + 40
    guard let ctx = CGContext(
        data: nil, width: totalW, height: totalH, bitsPerComponent: 8, bytesPerRow: 0,
        space: CGColorSpaceCreateDeviceRGB(),
        bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
    ) else { return }
    ctx.setFillColor(CGColor(srgbRed: 1.0, green: 1.0, blue: 1.0, alpha: 1))
    ctx.fill(CGRect(x: 0, y: 0, width: totalW, height: totalH))
    for (i, entry) in frames.enumerated() {
        let x = pad + i * (tileW + pad)
        if let cropped = entry.image.cropping(to: cropRect) {
            ctx.draw(cropped, in: CGRect(x: x, y: 10, width: tileW, height: tileH))
        }
    }
    if let finalImg = ctx.makeImage() {
        let rep = NSBitmapImageRep(cgImage: finalImg)
        if let png = rep.representation(using: .png, properties: [:]) {
            try? png.write(to: URL(fileURLWithPath: path))
        }
    }
}

func runSyncProcess(processor: VTFrameProcessor, params: any VTFrameProcessorParameters) throws {
    let sem = DispatchSemaphore(value: 0)
    var outErr: Error?
    processor.process(parameters: params) { _, err in
        outErr = err
        sem.signal()
    }
    sem.wait()
    if let outErr { throw outErr }
}

final class HEVCAlphaMovieWriter {
    private let writer: AVAssetWriter
    private let input: AVAssetWriterInput
    private let session: VTCompressionSession
    private let appendQueue = DispatchQueue(label: "interpolate.writer.append")
    private let frameDuration: CMTime
    private var encodedCount: Int64 = 0
    private var encodeError: OSStatus = noErr
    private var appendFailed = false

    init(outputURL: URL, width: Int, height: Int, fps: Int, quality: Float, alphaQuality: Float, kf: Int, useHW: Bool) throws {
        if FileManager.default.fileExists(atPath: outputURL.path) {
            try FileManager.default.removeItem(at: outputURL)
        }
        writer = try AVAssetWriter(outputURL: outputURL, fileType: .mov)
        writer.shouldOptimizeForNetworkUse = true
        input = AVAssetWriterInput(mediaType: .video, outputSettings: nil)
        input.expectsMediaDataInRealTime = false
        writer.add(input)
        guard writer.startWriting() else {
            throw writer.error ?? NSError(domain: "Interpolate", code: 5, userInfo: [NSLocalizedDescriptionKey: "startWriting failed"])
        }
        writer.startSession(atSourceTime: .zero)

        let encoderSpec: [String: Any] = [
            kVTVideoEncoderSpecification_EnableHardwareAcceleratedVideoEncoder as String: useHW,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder as String: false
        ]
        var vtSession: VTCompressionSession?
        let st = VTCompressionSessionCreate(
            allocator: kCFAllocatorDefault,
            width: Int32(width),
            height: Int32(height),
            codecType: kCMVideoCodecType_HEVCWithAlpha,
            encoderSpecification: encoderSpec as CFDictionary,
            imageBufferAttributes: nil,
            compressedDataAllocator: nil,
            outputCallback: nil,
            refcon: nil,
            compressionSessionOut: &vtSession
        )
        guard st == noErr, let vtSession else {
            throw NSError(domain: "Interpolate", code: Int(st), userInfo: [NSLocalizedDescriptionKey: "VTCompressionSessionCreate failed (\(st))"])
        }
        session = vtSession
        frameDuration = CMTime(value: 1, timescale: Int32(fps))

        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_RealTime, value: kCFBooleanFalse)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_Quality, value: NSNumber(value: quality))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_TargetQualityForAlpha, value: NSNumber(value: alphaQuality))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AlphaChannelMode, value: kVTAlphaChannelMode_PremultipliedAlpha)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_MaxKeyFrameInterval, value: NSNumber(value: kf))
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_AllowFrameReordering, value: kCFBooleanTrue)
        VTSessionSetProperty(session, key: kVTCompressionPropertyKey_ExpectedFrameRate, value: NSNumber(value: fps))
        VTCompressionSessionPrepareToEncodeFrames(session)
    }

    func encode(_ pb: CVPixelBuffer, pts: CMTime) throws {
        var flags: VTEncodeInfoFlags = []
        let st = VTCompressionSessionEncodeFrame(
            session,
            imageBuffer: pb,
            presentationTimeStamp: pts,
            duration: frameDuration,
            frameProperties: nil,
            infoFlagsOut: &flags
        ) { [self] status, _, sb in
            if status != noErr {
                appendQueue.sync { if encodeError == noErr { encodeError = status } }
                return
            }
            guard let sb else { return }
            appendQueue.sync {
                while !input.isReadyForMoreMediaData {
                    usleep(200)
                }
                if input.append(sb) {
                    encodedCount += 1
                } else {
                    appendFailed = true
                }
            }
        }
        if st != noErr {
            throw NSError(domain: "Interpolate", code: Int(st), userInfo: [NSLocalizedDescriptionKey: "EncodeFrame failed (\(st))"])
        }
    }

    func finish() throws -> Int64 {
        let st = VTCompressionSessionCompleteFrames(session, untilPresentationTimeStamp: .invalid)
        VTCompressionSessionInvalidate(session)
        if st != noErr {
            throw NSError(domain: "Interpolate", code: Int(st), userInfo: [NSLocalizedDescriptionKey: "CompleteFrames failed (\(st))"])
        }
        var errStatus: OSStatus = noErr
        var failed = false
        var count: Int64 = 0
        appendQueue.sync {
            errStatus = encodeError
            failed = appendFailed
            count = encodedCount
        }
        if errStatus != noErr {
            throw NSError(domain: "Interpolate", code: Int(errStatus), userInfo: [NSLocalizedDescriptionKey: "Async encode error (\(errStatus))"])
        }
        if failed {
            throw writer.error ?? NSError(domain: "Interpolate", code: 7, userInfo: [NSLocalizedDescriptionKey: "AVAssetWriterInput.append returned false"])
        }
        input.markAsFinished()
        let sem = DispatchSemaphore(value: 0)
        writer.finishWriting { sem.signal() }
        sem.wait()
        if writer.status != .completed {
            throw writer.error ?? NSError(domain: "Interpolate", code: 6, userInfo: [NSLocalizedDescriptionKey: "finishWriting failed"])
        }
        return count
    }
}

func main() throws {
    let opts = parseArgs()
    let inURL = URL(fileURLWithPath: opts.inputPath)
    let outURL = URL(fileURLWithPath: opts.outputPath)
    let startWall = Date()
    let srcSize = (try? FileManager.default.attributesOfItem(atPath: inURL.path)[.size] as? Int) ?? 0

    let (sourceFrames, nominalFPS) = try readFrames(url: inURL)
    guard sourceFrames.count >= 2 else {
        throw NSError(domain: "Interpolate", code: 3, userInfo: [NSLocalizedDescriptionKey: "Need at least 2 frames"])
    }
    let w = sourceFrames[0].width, h = sourceFrames[0].height
    if abs(nominalFPS - 24.0) > 1.0 {
        fputs("Warning: \(inURL.lastPathComponent) nominalFPS=\(nominalFPS) (expected ~24fps)\n", stderr)
    }

    guard let flowCfg = VTOpticalFlowConfiguration(
        frameWidth: w, frameHeight: h,
        qualityPrioritization: .quality, revision: .revision1
    ),
    let rgbCfg = VTFrameRateConversionConfiguration(
        frameWidth: w, frameHeight: h, usePrecomputedFlow: true,
        qualityPrioritization: .quality, revision: .revision1
    ),
    let alphaCfg = VTFrameRateConversionConfiguration(
        frameWidth: w, frameHeight: h, usePrecomputedFlow: true,
        qualityPrioritization: .quality, revision: .revision1
    ) else {
        throw NSError(domain: "Interpolate", code: 4, userInfo: [NSLocalizedDescriptionKey: "VTFrameProcessor configuration init failed"])
    }

    let flowProc = VTFrameProcessor()
    let rgbProc = VTFrameProcessor()
    let alphaProc = VTFrameProcessor()
    try flowProc.startSession(configuration: flowCfg)
    try rgbProc.startSession(configuration: rgbCfg)
    try alphaProc.startSession(configuration: alphaCfg)
    defer {
        flowProc.endSession()
        rgbProc.endSession()
        alphaProc.endSession()
    }

    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("interpolate-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    let tmpURL = tmpDir.appendingPathComponent(outURL.lastPathComponent)

    let srcAttrs = rgbCfg.sourcePixelBufferAttributes
    let dstAttrs = rgbCfg.destinationPixelBufferAttributes
    let flowSrcAttrs = flowCfg.sourcePixelBufferAttributes
    let flowDstAttrs = flowCfg.destinationPixelBufferAttributes

    var currRGB = makePixelBuffer(width: w, height: h, templateAttributes: srcAttrs)
    var nextRGB = makePixelBuffer(width: w, height: h, templateAttributes: srcAttrs)
    var currAlpha = makePixelBuffer(width: w, height: h, templateAttributes: srcAttrs)
    var nextAlpha = makePixelBuffer(width: w, height: h, templateAttributes: srcAttrs)
    var currFlowIn = makePixelBuffer(width: w, height: h, templateAttributes: flowSrcAttrs)
    var nextFlowIn = makePixelBuffer(width: w, height: h, templateAttributes: flowSrcAttrs)
    let fwdFlowBuf = makePixelBuffer(width: w, height: h, pixelFormat: 0, templateAttributes: flowDstAttrs)
    let bwdFlowBuf = makePixelBuffer(width: w, height: h, pixelFormat: 0, templateAttributes: flowDstAttrs)
    guard let opticalFlow = VTFrameProcessorOpticalFlow(forwardFlow: fwdFlowBuf, backwardFlow: bwdFlowBuf) else {
        throw NSError(domain: "Interpolate", code: 9, userInfo: [NSLocalizedDescriptionKey: "VTFrameProcessorOpticalFlow init failed"])
    }

    let dstRGB0 = makePixelBuffer(width: w, height: h, templateAttributes: dstAttrs)
    let dstRGB1 = makePixelBuffer(width: w, height: h, templateAttributes: dstAttrs)
    let dstAlpha0 = makePixelBuffer(width: w, height: h, templateAttributes: dstAttrs)
    let dstAlpha1 = makePixelBuffer(width: w, height: h, templateAttributes: dstAttrs)

    splitIntoPlanes(frame: sourceFrames[0], rgbBuf: currRGB, alphaBuf: currAlpha, flowBuf: currFlowIn)

    var outIndex: Int64 = 0
    var fallbackCount = 0
    var staticBypassCount = 0
    var previewCaptures: [(label: String, image: CGImage)] = []
    let previewSourceIdx = min(sourceFrames.count - 2, 178) // near f445 where old script exploded on 写代码

    // Pass 1 keeps every emitted frame (defringed, full size) and the union of their visible pixels (alpha >= 16);
    // pass 2 below encodes them cropped to that union.
    var emitted: [[UInt8]] = []
    var unionMinX = Int.max, unionMinY = Int.max, unionMaxX = -1, unionMaxY = -1

    /// Defringes `pb` in place (so previews show what ships) and queues it for encoding.
    func emitFrame(_ pb: CVPixelBuffer) throws {
        CVPixelBufferLockBaseAddress(pb, [])
        defer { CVPixelBufferUnlockBaseAddress(pb, []) }
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self)
        let clean = defringe(src: UnsafePointer(base), srcBPR: bpr, width: w, height: h)
        clean.withUnsafeBufferPointer { px in
            for y in 0..<h {
                memcpy(base + y * bpr, px.baseAddress! + y * w * 4, w * 4)
                var rowMin = Int.max, rowMax = -1
                for x in 0..<w where px[(y * w + x) * 4 + 3] >= 16 {
                    if rowMin == Int.max { rowMin = x }
                    rowMax = x
                }
                if rowMax >= 0 {
                    unionMinX = min(unionMinX, rowMin); unionMaxX = max(unionMaxX, rowMax)
                    unionMinY = min(unionMinY, y); unionMaxY = max(unionMaxY, y)
                }
            }
        }
        emitted.append(clean)
        outIndex += 1
    }

    for i in 0..<(sourceFrames.count - 1) {
        let currFrame = sourceFrames[i]
        let nextFrame = sourceFrames[i + 1]
        splitIntoPlanes(frame: nextFrame, rgbBuf: nextRGB, alphaBuf: nextAlpha, flowBuf: nextFlowIn)

        let phases: [Float]
        let emitSourceBefore: Bool
        if opts.targetFPS == 48 {
            emitSourceBefore = true
            phases = [0.5]
        } else {
            if i % 2 == 0 {
                emitSourceBefore = true
                phases = [0.4, 0.8]
            } else {
                emitSourceBefore = false
                phases = [0.2, 0.6]
            }
        }

        if emitSourceBefore {
            let outPB = makePixelBuffer(width: w, height: h, templateAttributes: nil)
            writeOriginalClean(frame: currFrame, outBuf: outPB)
            try emitFrame(outPB)
            if opts.previewPNG != nil && i == previewSourceIdx, let cg = makeCGImage(from: outPB) {
                previewCaptures.append(("orig_\(i)", cg))
            }
        }

        if countChangedPixels(currFrame, nextFrame) < 20 {
            staticBypassCount += phases.count
            for p in phases {
                let outPB = makePixelBuffer(width: w, height: h, templateAttributes: nil)
                writeLinearBlend(curr: currFrame, next: nextFrame, phase: p, outBuf: outPB)
                try emitFrame(outPB)
                if opts.previewPNG != nil && i == previewSourceIdx, let cg = makeCGImage(from: outPB) {
                    previewCaptures.append(("static_\(p)", cg))
                }
            }
        } else {
            let srcPTS = CMTime(value: Int64(i), timescale: 24)
            let nextPTS = CMTime(value: Int64(i + 1), timescale: 24)

            // 1) Compute ONE optical flow field from textured premultiplied RGB (`submissionMode: .random` prevents drift).
            let flowParams = VTOpticalFlowParameters(
                sourceFrame: VTFrameProcessorFrame(buffer: currFlowIn, presentationTimeStamp: srcPTS)!,
                nextFrame: VTFrameProcessorFrame(buffer: nextFlowIn, presentationTimeStamp: nextPTS)!,
                submissionMode: .random,
                destinationOpticalFlow: opticalFlow
            )!
            try runSyncProcess(processor: flowProc, params: flowParams)

            // 2) Warp both BFS-dilated straight-RGB and grayscale Alpha with the EXACT SAME optical flow.
            let rgbDstFrames = phases.enumerated().map { idx, p in
                VTFrameProcessorFrame(buffer: idx == 0 ? dstRGB0 : dstRGB1, presentationTimeStamp: CMTime(value: Int64(i * 10 + Int((p * 10).rounded())), timescale: 240))!
            }
            let alphaDstFrames = phases.enumerated().map { idx, p in
                VTFrameProcessorFrame(buffer: idx == 0 ? dstAlpha0 : dstAlpha1, presentationTimeStamp: CMTime(value: Int64(i * 10 + Int((p * 10).rounded())), timescale: 240))!
            }

            let rgbParams = VTFrameRateConversionParameters(
                sourceFrame: VTFrameProcessorFrame(buffer: currRGB, presentationTimeStamp: srcPTS)!,
                nextFrame: VTFrameProcessorFrame(buffer: nextRGB, presentationTimeStamp: nextPTS)!,
                opticalFlow: opticalFlow,
                interpolationPhase: phases,
                submissionMode: .random,
                destinationFrames: rgbDstFrames
            )!
            let alphaParams = VTFrameRateConversionParameters(
                sourceFrame: VTFrameProcessorFrame(buffer: currAlpha, presentationTimeStamp: srcPTS)!,
                nextFrame: VTFrameProcessorFrame(buffer: nextAlpha, presentationTimeStamp: nextPTS)!,
                opticalFlow: opticalFlow,
                interpolationPhase: phases,
                submissionMode: .random,
                destinationFrames: alphaDstFrames
            )!

            try runSyncProcess(processor: rgbProc, params: rgbParams)
            try runSyncProcess(processor: alphaProc, params: alphaParams)

            let (unionMask, maxRefArea) = buildDilatedUnionMask(curr: currFrame, next: nextFrame, radius: 24)
            let motionMask = buildMotionMask(curr: currFrame, next: nextFrame)
            for idx in 0..<phases.count {
                let outPB = makePixelBuffer(width: w, height: h, templateAttributes: nil)
                let ok = combineRGBAndAlphaSafe(
                    rgbBuf: idx == 0 ? dstRGB0 : dstRGB1,
                    alphaBuf: idx == 0 ? dstAlpha0 : dstAlpha1,
                    curr: currFrame,
                    next: nextFrame,
                    phase: phases[idx],
                    unionMask: unionMask,
                    maxRefArea: maxRefArea,
                    outBuf: outPB
                )
                if !ok { fallbackCount += 1 }
                else { protectStaticPixels(outPB, curr: currFrame, next: nextFrame, phase: phases[idx], motion: motionMask) }
                try emitFrame(outPB)
                if opts.previewPNG != nil && i == previewSourceIdx, let cg = makeCGImage(from: outPB) {
                    previewCaptures.append(("interp_\(phases[idx])", cg))
                }
            }
        }

        if opts.previewPNG != nil && i == previewSourceIdx {
            let nextPreviewPB = makePixelBuffer(width: w, height: h, templateAttributes: nil)
            writeOriginalClean(frame: nextFrame, outBuf: nextPreviewPB)
            if let cg = makeCGImage(from: nextPreviewPB) {
                previewCaptures.append(("orig_\(i + 1)", cg))
            }
        }

        swap(&currRGB, &nextRGB)
        swap(&currAlpha, &nextAlpha)
        swap(&currFlowIn, &nextFlowIn)
    }

    // Emit the clip's own final original frame.
    let finalFrame = sourceFrames.last!
    let finalPB = makePixelBuffer(width: w, height: h, templateAttributes: nil)
    writeOriginalClean(frame: finalFrame, outBuf: finalPB)
    try emitFrame(finalPB)

    // Optional return-to-idle tail from `finalFrame` to canvas-aligned `tailTarget[0]`. Each in-between is an
    // optical-flow morph (shared flow for RGB and alpha); if that fails validation a plain dissolve is tried, and if
    // the dissolve would show a double image too (poses far apart) the nearest endpoint is held instead.
    var tailFallbacks = 0, tailLength = 0
    if let tailPath = opts.tailTargetPath, opts.tailFrames != 0 {
        let (targetFrames, _) = try readFrames(url: URL(fileURLWithPath: tailPath), firstOnly: true)
        if let rawTarget = targetFrames.first {
            let alignedTarget = alignFrameToClipSpace(
                target: rawTarget,
                targetRect: opts.tailRect,
                srcRect: opts.srcRect,
                dstWidth: w,
                dstHeight: h,
                flipX: opts.tailFlipX
            )
            // Only emit transition tail when the ending differs noticeably from idle[0].
            if countChangedPixels(finalFrame, alignedTarget) >= 20 {
                let nTail = opts.tailFrames > 0 ? opts.tailFrames : adaptiveTailFrames(from: finalFrame, to: alignedTarget)
                tailLength = nTail
                splitIntoPlanes(frame: finalFrame, rgbBuf: currRGB, alphaBuf: currAlpha, flowBuf: currFlowIn)
                splitIntoPlanes(frame: alignedTarget, rgbBuf: nextRGB, alphaBuf: nextAlpha, flowBuf: nextFlowIn)
                let srcPTS = CMTime(value: 0, timescale: 24), nextPTS = CMTime(value: 1, timescale: 24)
                let flowParams = VTOpticalFlowParameters(
                    sourceFrame: VTFrameProcessorFrame(buffer: currFlowIn, presentationTimeStamp: srcPTS)!,
                    nextFrame: VTFrameProcessorFrame(buffer: nextFlowIn, presentationTimeStamp: nextPTS)!,
                    submissionMode: .random,
                    destinationOpticalFlow: opticalFlow
                )!
                try runSyncProcess(processor: flowProc, params: flowParams)
                let (unionMask, maxRefArea) = buildDilatedUnionMask(curr: finalFrame, next: alignedTarget, radius: 24)
                let tailMotionMask = buildMotionMask(curr: finalFrame, next: alignedTarget)
                for step in 1..<nTail {
                    let u = Float(step) / Float(nTail)
                    let eased = u * u * u * (u * (u * 6 - 15) + 10) // smootherstep: gentle start and landing
                    let dstPTS = CMTime(value: Int64((eased * 240).rounded()), timescale: 240)
                    let rgbParams = VTFrameRateConversionParameters(
                        sourceFrame: VTFrameProcessorFrame(buffer: currRGB, presentationTimeStamp: srcPTS)!,
                        nextFrame: VTFrameProcessorFrame(buffer: nextRGB, presentationTimeStamp: nextPTS)!,
                        opticalFlow: opticalFlow,
                        interpolationPhase: [eased],
                        submissionMode: .random,
                        destinationFrames: [VTFrameProcessorFrame(buffer: dstRGB0, presentationTimeStamp: dstPTS)!]
                    )!
                    let alphaParams = VTFrameRateConversionParameters(
                        sourceFrame: VTFrameProcessorFrame(buffer: currAlpha, presentationTimeStamp: srcPTS)!,
                        nextFrame: VTFrameProcessorFrame(buffer: nextAlpha, presentationTimeStamp: nextPTS)!,
                        opticalFlow: opticalFlow,
                        interpolationPhase: [eased],
                        submissionMode: .random,
                        destinationFrames: [VTFrameProcessorFrame(buffer: dstAlpha0, presentationTimeStamp: dstPTS)!]
                    )!
                    try runSyncProcess(processor: rgbProc, params: rgbParams)
                    try runSyncProcess(processor: alphaProc, params: alphaParams)
                    let outPB = makePixelBuffer(width: w, height: h, templateAttributes: nil)
                    let morphed = combineRGBAndAlphaSafe(
                        rgbBuf: dstRGB0, alphaBuf: dstAlpha0, curr: finalFrame, next: alignedTarget,
                        phase: eased, unionMask: unionMask, maxRefArea: maxRefArea, outBuf: outPB
                    )
                    if morphed {
                        protectStaticPixels(outPB, curr: finalFrame, next: alignedTarget, phase: eased, motion: tailMotionMask)
                    } else {
                        tailFallbacks += 1
                        let dissolve = linearBlendAlpha(curr: finalFrame, next: alignedTarget, phase: eased)
                        if blendGhostCount(alpha: dissolve, width: w, height: h, curr: finalFrame, next: alignedTarget) <= maxBlendGhostPixels {
                            writeLinearBlend(curr: finalFrame, next: alignedTarget, phase: eased, outBuf: outPB)
                        } // else: combineRGBAndAlphaSafe already held the nearest endpoint
                    }
                    try emitFrame(outPB)
                }
                let endPB = makePixelBuffer(width: w, height: h, templateAttributes: nil)
                writeOriginalClean(frame: alignedTarget, outBuf: endPB)
                try emitFrame(endPB)
            }
        }
    }

    // Pass 2: encode only the union bounding box of everything emitted (clip and tail), padded by 2 px and even-sized.
    let crop = opts.noCrop ? (x: 0, y: 0, w: w, h: h)
        : paddedEvenCrop(minX: unionMinX, minY: unionMinY, maxX: unionMaxX, maxY: unionMaxY, pad: 2, fullW: w, fullH: h)
    let movieWriter = try HEVCAlphaMovieWriter(
        outputURL: tmpURL,
        width: crop.w,
        height: crop.h,
        fps: opts.targetFPS,
        quality: opts.quality,
        alphaQuality: opts.alphaQuality,
        kf: opts.keyFrameInterval,
        useHW: opts.useHardwareEncoder
    )
    for index in emitted.indices {
        let pb = makePixelBuffer(width: crop.w, height: crop.h, templateAttributes: nil)
        CVPixelBufferLockBaseAddress(pb, [])
        let bpr = CVPixelBufferGetBytesPerRow(pb)
        let base = CVPixelBufferGetBaseAddress(pb)!
        memset(base, 0, bpr * crop.h)
        emitted[index].withUnsafeBytes { px in
            for y in 0..<crop.h {
                memcpy(base + y * bpr, px.baseAddress! + ((crop.y + y) * w + crop.x) * 4, crop.w * 4)
            }
        }
        CVPixelBufferUnlockBaseAddress(pb, [])
        try movieWriter.encode(pb, pts: CMTime(value: Int64(index), timescale: Int32(opts.targetFPS)))
        emitted[index] = []
    }
    let encodedFrames = try movieWriter.finish()
    guard encodedFrames == outIndex else {
        try? FileManager.default.removeItem(at: tmpURL)
        throw NSError(domain: "Interpolate", code: 8, userInfo: [NSLocalizedDescriptionKey: "Frame count mismatch: expected \(outIndex), encoded \(encodedFrames)"])
    }

    if FileManager.default.fileExists(atPath: outURL.path) {
        try FileManager.default.removeItem(at: outURL)
    }
    try FileManager.default.moveItem(at: tmpURL, to: outURL)

    if let previewPath = opts.previewPNG, !previewCaptures.isEmpty {
        savePreviewStrip(frames: previewCaptures, to: previewPath)
    }

    let elapsed = Date().timeIntervalSince(startWall)
    let outSize = (try? FileManager.default.attributesOfItem(atPath: outURL.path)[.size] as? Int) ?? 0
    print(String(format: "RESULT|%@|%d|%lld|%d|%d|%.2f|fb=%d|st=%d|tail=%d|tailfb=%d|src=%d,%d|crop=%d,%d,%d,%d",
                 inURL.deletingPathExtension().lastPathComponent,
                 sourceFrames.count, encodedFrames, srcSize, outSize, elapsed, fallbackCount, staticBypassCount,
                 tailLength, tailFallbacks, w, h, crop.x, crop.y, crop.w, crop.h))
}

try main()
