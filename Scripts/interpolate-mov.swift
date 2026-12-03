#!/usr/bin/env swift
import AppKit
import AVFoundation
import CoreMedia
import CoreVideo
import Foundation
import VideoToolbox

// Pure native Swift offline 24fps -> 60fps (or 48fps) transparent HEVC-with-Alpha interpolator
// using macOS 15.4+ VideoToolbox VTFrameProcessor (separate bleed-dilated RGB + Alpha planes)
// paired with offline Software HEVC-with-Alpha VBR encoding (B-frames, non-realtime RDO, fast-start moov)
// for visually-lossless quality at ~55-70% smaller file size while keeping 100% Apple Silicon HW decode.

guard #available(macOS 15.4, *) else {
    fputs("Error: requires macOS 15.4+ for VTFrameRateConversionConfiguration.\n", stderr)
    exit(1)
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
}

func parseArgs() -> Options {
    let args = CommandLine.arguments
    guard args.count >= 3 else {
        fputs("Usage: interpolate-mov <input.mov> <output.mov> [--fps 60|48] [--quality 0.88] [--alpha-quality 0.90] [--kf 180] [--hw] [--preview out.png]\n", stderr)
        exit(2)
    }
    var fps = 60
    var quality: Float = 0.88
    var alphaQuality: Float = 0.90
    var kf = 180
    var useHW = false
    var preview: String?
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
        previewPNG: preview
    )
}

func makePixelBuffer(width: Int, height: Int, templateAttributes: [String: Any]?) -> CVPixelBuffer {
    var attrs: [String: Any] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferWidthKey as String: width,
        kCVPixelBufferHeightKey as String: height,
        kCVPixelBufferIOSurfacePropertiesKey as String: [:],
        kCVPixelBufferMetalCompatibilityKey as String: true
    ]
    if let templateAttributes {
        for (k, v) in templateAttributes where k != (kCVPixelBufferPixelFormatTypeKey as String) {
            attrs[k] = v
        }
    }
    var pb: CVPixelBuffer?
    let status = CVPixelBufferCreate(kCFAllocatorDefault, width, height, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &pb)
    guard status == kCVReturnSuccess, let pb else {
        fputs("Failed to allocate CVPixelBuffer (\(status))\n", stderr)
        exit(1)
    }
    return pb
}

struct RawFrame {
    let width: Int
    let height: Int
    let bgra: [UInt8] // tightly packed premultiplied 32BGRA
}

/// Reads all frames from a source MOV into tightly packed 32BGRA arrays.
func readAllFrames(url: URL) throws -> (frames: [RawFrame], nominalFPS: Float) {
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
    }
    reader.cancelReading()
    return (frames, nominalFPS)
}

/// Separates a premultiplied 32BGRA frame into:
/// 1) Opaque straight-RGB buffer with 10px edge-bleed dilation into transparent pixels (zero white/black halo).
/// 2) Opaque grayscale Alpha buffer (B=G=R=A, A=255).
func splitIntoRGBAndAlpha(frame: RawFrame, rgbBuf: CVPixelBuffer, alphaBuf: CVPixelBuffer) {
    let w = frame.width, h = frame.height
    let n = w * h
    var straight = [UInt8](repeating: 0, count: n * 4)
    var valid = [UInt8](repeating: 0, count: n)
    var alphaPlane = [UInt8](repeating: 0, count: n)

    for i in 0..<n {
        let off = i * 4
        let rawA = frame.bgra[off + 3]
        let a: UInt8 = rawA <= 15 ? 0 : (rawA >= 253 ? 255 : rawA)
        alphaPlane[i] = a
        if a >= 180 {
            let af = Float(a)
            straight[off] = UInt8(min(255, max(0, Int((Float(frame.bgra[off]) * 255.0 / af).rounded()))))
            straight[off + 1] = UInt8(min(255, max(0, Int((Float(frame.bgra[off + 1]) * 255.0 / af).rounded()))))
            straight[off + 2] = UInt8(min(255, max(0, Int((Float(frame.bgra[off + 2]) * 255.0 / af).rounded()))))
            straight[off + 3] = 255
            valid[i] = 1
        }
    }

    var nextStraight = straight
    var nextValid = valid
    for _ in 0..<10 {
        var changed = false
        for y in 0..<h {
            let row = y * w
            for x in 0..<w {
                let idx = row + x
                if valid[idx] != 0 { continue }
                var sumB = 0, sumG = 0, sumR = 0, count = 0
                if x > 0 && valid[idx - 1] != 0 {
                    let o = (idx - 1) * 4; sumB += Int(straight[o]); sumG += Int(straight[o + 1]); sumR += Int(straight[o + 2]); count += 1
                }
                if x + 1 < w && valid[idx + 1] != 0 {
                    let o = (idx + 1) * 4; sumB += Int(straight[o]); sumG += Int(straight[o + 1]); sumR += Int(straight[o + 2]); count += 1
                }
                if y > 0 && valid[idx - w] != 0 {
                    let o = (idx - w) * 4; sumB += Int(straight[o]); sumG += Int(straight[o + 1]); sumR += Int(straight[o + 2]); count += 1
                }
                if y + 1 < h && valid[idx + w] != 0 {
                    let o = (idx + w) * 4; sumB += Int(straight[o]); sumG += Int(straight[o + 1]); sumR += Int(straight[o + 2]); count += 1
                }
                if count > 0 {
                    let o = idx * 4
                    nextStraight[o] = UInt8(sumB / count)
                    nextStraight[o + 1] = UInt8(sumG / count)
                    nextStraight[o + 2] = UInt8(sumR / count)
                    nextStraight[o + 3] = 255
                    nextValid[idx] = 1
                    changed = true
                }
            }
        }
        straight = nextStraight
        valid = nextValid
        if !changed { break }
    }

    for i in 0..<n where valid[i] == 0 {
        let o = i * 4
        straight[o] = 128; straight[o + 1] = 110; straight[o + 2] = 96; straight[o + 3] = 255
    }

    CVPixelBufferLockBaseAddress(rgbBuf, [])
    let rgbBPR = CVPixelBufferGetBytesPerRow(rgbBuf)
    let rgbBase = CVPixelBufferGetBaseAddress(rgbBuf)!
    straight.withUnsafeBytes { src in
        let sb = src.baseAddress!
        for y in 0..<h {
            memcpy(rgbBase.advanced(by: y * rgbBPR), sb.advanced(by: y * w * 4), w * 4)
        }
    }
    CVPixelBufferUnlockBaseAddress(rgbBuf, [])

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

/// Recombines interpolated straight-RGB and grayscale-Alpha CVPixelBuffers into a clean premultiplied 32BGRA buffer.
func combineRGBAndAlpha(rgbBuf: CVPixelBuffer, alphaBuf: CVPixelBuffer, outBuf: CVPixelBuffer) {
    CVPixelBufferLockBaseAddress(rgbBuf, .readOnly)
    CVPixelBufferLockBaseAddress(alphaBuf, .readOnly)
    CVPixelBufferLockBaseAddress(outBuf, [])
    defer {
        CVPixelBufferUnlockBaseAddress(outBuf, [])
        CVPixelBufferUnlockBaseAddress(alphaBuf, .readOnly)
        CVPixelBufferUnlockBaseAddress(rgbBuf, .readOnly)
    }
    let w = CVPixelBufferGetWidth(outBuf)
    let h = CVPixelBufferGetHeight(outBuf)
    let rgbBPR = CVPixelBufferGetBytesPerRow(rgbBuf)
    let aBPR = CVPixelBufferGetBytesPerRow(alphaBuf)
    let outBPR = CVPixelBufferGetBytesPerRow(outBuf)
    let rgbBase = CVPixelBufferGetBaseAddress(rgbBuf)!.assumingMemoryBound(to: UInt8.self)
    let aBase = CVPixelBufferGetBaseAddress(alphaBuf)!.assumingMemoryBound(to: UInt8.self)
    let outBase = CVPixelBufferGetBaseAddress(outBuf)!.assumingMemoryBound(to: UInt8.self)

    for y in 0..<h {
        let rRow = rgbBase.advanced(by: y * rgbBPR)
        let aRow = aBase.advanced(by: y * aBPR)
        let oRow = outBase.advanced(by: y * outBPR)
        for x in 0..<w {
            let o = x * 4
            let rawA = (Int(aRow[o]) + Int(aRow[o + 1]) + Int(aRow[o + 2])) / 3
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
    ctx.setFillColor(CGColor(srgbRed: 0.10, green: 0.14, blue: 0.20, alpha: 1))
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

func runSyncProcess(processor: VTFrameProcessor, params: VTFrameRateConversionParameters) throws {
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

    let (sourceFrames, nominalFPS) = try readAllFrames(url: inURL)
    guard sourceFrames.count >= 2 else {
        throw NSError(domain: "Interpolate", code: 3, userInfo: [NSLocalizedDescriptionKey: "Need at least 2 frames"])
    }
    let w = sourceFrames[0].width, h = sourceFrames[0].height
    if abs(nominalFPS - 24.0) > 1.0 {
        fputs("Warning: \(inURL.lastPathComponent) nominalFPS=\(nominalFPS) (expected ~24fps)\n", stderr)
    }

    guard let rgbCfg = VTFrameRateConversionConfiguration(
        frameWidth: w, frameHeight: h, usePrecomputedFlow: false,
        qualityPrioritization: .quality, revision: .revision1
    ),
    let alphaCfg = VTFrameRateConversionConfiguration(
        frameWidth: w, frameHeight: h, usePrecomputedFlow: false,
        qualityPrioritization: .quality, revision: .revision1
    ) else {
        throw NSError(domain: "Interpolate", code: 4, userInfo: [NSLocalizedDescriptionKey: "VTFrameRateConversionConfiguration init failed"])
    }

    let rgbProc = VTFrameProcessor()
    let alphaProc = VTFrameProcessor()
    try rgbProc.startSession(configuration: rgbCfg)
    try alphaProc.startSession(configuration: alphaCfg)
    defer {
        rgbProc.endSession()
        alphaProc.endSession()
    }

    let tmpDir = FileManager.default.temporaryDirectory.appendingPathComponent("interpolate-\(ProcessInfo.processInfo.processIdentifier)-\(UUID().uuidString)", isDirectory: true)
    try FileManager.default.createDirectory(at: tmpDir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: tmpDir) }
    let tmpURL = tmpDir.appendingPathComponent(outURL.lastPathComponent)
    let movieWriter = try HEVCAlphaMovieWriter(
        outputURL: tmpURL,
        width: w,
        height: h,
        fps: opts.targetFPS,
        quality: opts.quality,
        alphaQuality: opts.alphaQuality,
        kf: opts.keyFrameInterval,
        useHW: opts.useHardwareEncoder
    )

    let srcAttrs = rgbCfg.sourcePixelBufferAttributes
    let dstAttrs = rgbCfg.destinationPixelBufferAttributes

    var currRGB = makePixelBuffer(width: w, height: h, templateAttributes: srcAttrs)
    var nextRGB = makePixelBuffer(width: w, height: h, templateAttributes: srcAttrs)
    var currAlpha = makePixelBuffer(width: w, height: h, templateAttributes: srcAttrs)
    var nextAlpha = makePixelBuffer(width: w, height: h, templateAttributes: srcAttrs)
    let dstRGB0 = makePixelBuffer(width: w, height: h, templateAttributes: dstAttrs)
    let dstRGB1 = makePixelBuffer(width: w, height: h, templateAttributes: dstAttrs)
    let dstAlpha0 = makePixelBuffer(width: w, height: h, templateAttributes: dstAttrs)
    let dstAlpha1 = makePixelBuffer(width: w, height: h, templateAttributes: dstAttrs)

    splitIntoRGBAndAlpha(frame: sourceFrames[0], rgbBuf: currRGB, alphaBuf: currAlpha)

    var outIndex: Int64 = 0
    var previewCaptures: [(label: String, image: CGImage)] = []
    let previewSourceIdx = min(sourceFrames.count - 2, 64)

    func emitFrame(_ pb: CVPixelBuffer) throws {
        let pts = CMTime(value: outIndex, timescale: Int32(opts.targetFPS))
        try movieWriter.encode(pb, pts: pts)
        outIndex += 1
    }

    for i in 0..<(sourceFrames.count - 1) {
        splitIntoRGBAndAlpha(frame: sourceFrames[i + 1], rgbBuf: nextRGB, alphaBuf: nextAlpha)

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
            writeOriginalClean(frame: sourceFrames[i], outBuf: outPB)
            if opts.previewPNG != nil && i == previewSourceIdx, let cg = makeCGImage(from: outPB) {
                previewCaptures.append(("orig_\(i)", cg))
            }
            try emitFrame(outPB)
        }

        let srcPTS = CMTime(value: Int64(i), timescale: 24)
        let nextPTS = CMTime(value: Int64(i + 1), timescale: 24)
        let rgbDstFrames = phases.enumerated().map { idx, p in
            VTFrameProcessorFrame(buffer: idx == 0 ? dstRGB0 : dstRGB1, presentationTimeStamp: CMTime(value: Int64(i * 10 + Int((p * 10).rounded())), timescale: 240))!
        }
        let alphaDstFrames = phases.enumerated().map { idx, p in
            VTFrameProcessorFrame(buffer: idx == 0 ? dstAlpha0 : dstAlpha1, presentationTimeStamp: CMTime(value: Int64(i * 10 + Int((p * 10).rounded())), timescale: 240))!
        }

        let rgbParams = VTFrameRateConversionParameters(
            sourceFrame: VTFrameProcessorFrame(buffer: currRGB, presentationTimeStamp: srcPTS)!,
            nextFrame: VTFrameProcessorFrame(buffer: nextRGB, presentationTimeStamp: nextPTS)!,
            opticalFlow: nil,
            interpolationPhase: phases,
            submissionMode: .sequential,
            destinationFrames: rgbDstFrames
        )!
        let alphaParams = VTFrameRateConversionParameters(
            sourceFrame: VTFrameProcessorFrame(buffer: currAlpha, presentationTimeStamp: srcPTS)!,
            nextFrame: VTFrameProcessorFrame(buffer: nextAlpha, presentationTimeStamp: nextPTS)!,
            opticalFlow: nil,
            interpolationPhase: phases,
            submissionMode: .sequential,
            destinationFrames: alphaDstFrames
        )!

        try runSyncProcess(processor: rgbProc, params: rgbParams)
        try runSyncProcess(processor: alphaProc, params: alphaParams)

        for idx in 0..<phases.count {
            let outPB = makePixelBuffer(width: w, height: h, templateAttributes: nil)
            combineRGBAndAlpha(
                rgbBuf: idx == 0 ? dstRGB0 : dstRGB1,
                alphaBuf: idx == 0 ? dstAlpha0 : dstAlpha1,
                outBuf: outPB
            )
            if opts.previewPNG != nil && i == previewSourceIdx, let cg = makeCGImage(from: outPB) {
                previewCaptures.append(("interp_\(phases[idx])", cg))
            }
            try emitFrame(outPB)
        }

        if opts.previewPNG != nil && i == previewSourceIdx {
            let nextPreviewPB = makePixelBuffer(width: w, height: h, templateAttributes: nil)
            writeOriginalClean(frame: sourceFrames[i + 1], outBuf: nextPreviewPB)
            if let cg = makeCGImage(from: nextPreviewPB) {
                previewCaptures.append(("orig_\(i + 1)", cg))
            }
        }

        swap(&currRGB, &nextRGB)
        swap(&currAlpha, &nextAlpha)
    }

    let finalPB = makePixelBuffer(width: w, height: h, templateAttributes: nil)
    writeOriginalClean(frame: sourceFrames.last!, outBuf: finalPB)
    try emitFrame(finalPB)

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
    print(String(format: "RESULT|%@|%d|%lld|%d|%d|%.2f",
                 inURL.deletingPathExtension().lastPathComponent,
                 sourceFrames.count, encodedFrames, srcSize, outSize, elapsed))
}

try main()
