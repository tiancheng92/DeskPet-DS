import AppKit
import CoreVideo
import Metal
import QuartzCore
import Testing
@testable import DeskPetCore

/// Renders `PetFrameView`'s layer tree offscreen with CARenderer and checks that each quadrant of a test image lands
/// where the former Metal vertex math put it, for flips, squash, rotation and fades.
@MainActor
@Suite("Pet frame view (Core Animation)")
struct PetFrameViewTests {
    // Test image: 64x32, quadrants (top-left red, top-right green, bottom-left blue, bottom-right white), opaque.
    static func makeImage() -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attrs: [String: Any] = [kCVPixelBufferIOSurfacePropertiesKey as String: [String: Any](),
                                    kCVPixelBufferMetalCompatibilityKey as String: true]
        CVPixelBufferCreate(nil, 64, 32, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &buffer)
        let pb = buffer!
        CVPixelBufferLockBaseAddress(pb, [])
        let base = CVPixelBufferGetBaseAddress(pb)!.assumingMemoryBound(to: UInt8.self), rb = CVPixelBufferGetBytesPerRow(pb)
        for y in 0..<32 { for x in 0..<64 {
            let p = base + y * rb + x * 4
            let (b, g, r): (UInt8, UInt8, UInt8) = switch (x < 32, y < 16) {
            case (true, true): (0, 0, 255)      // red, top-left (row 0 = top)
            case (false, true): (0, 255, 0)     // green, top-right
            case (true, false): (255, 0, 0)     // blue, bottom-left
            case (false, false): (255, 255, 255) // white, bottom-right
            }
            p[0] = b; p[1] = g; p[2] = r; p[3] = 255
        } }
        CVPixelBufferUnlockBaseAddress(pb, [])
        return pb
    }

    /// Where the former Metal path mapped a point (u, v) of the image (u right, v down, 0...1) in panel coordinates.
    static func expectedPoint(_ t: PetFrameView.Transform, u: CGFloat, v: CGFloat) -> CGPoint {
        let pw = t.panelSize.width, ph = t.panelSize.height, cw = t.canvasSize.width, ch = t.canvasSize.height
        let x0 = (t.canvasRect.minX - cw / 2) * pw / cw, x1 = (t.canvasRect.maxX - cw / 2) * pw / cw
        let y0 = (t.canvasRect.minY - ch / 2) * ph / ch, y1 = (t.canvasRect.maxY - ch / 2) * ph / ch
        let lx = (x0 + (x1 - x0) * u) * t.xScale, ly = (y1 - (y1 - y0) * v) * t.yScale
        let c = cos(t.rotation), s = sin(t.rotation)
        return CGPoint(x: lx * c - ly * s + t.position.x, y: lx * s + ly * c + t.position.y)
    }

    /// Renders the view's layer into a w x h BGRA texture; returns pixels with row 0 = top.
    static func render(_ view: PetFrameView, width w: Int, height h: Int) throws -> [UInt8] {
        let device = try #require(MTLCreateSystemDefaultDevice())
        let td = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: .bgra8Unorm, width: w, height: h, mipmapped: false)
        td.usage = [.renderTarget, .shaderRead]
        td.storageMode = .shared
        let texture = try #require(device.makeTexture(descriptor: td))
        let renderer = CARenderer(mtlTexture: texture, options: nil)
        let layer = try #require(view.layer)
        layer.frame = CGRect(x: 0, y: 0, width: w, height: h)
        renderer.layer = layer
        renderer.bounds = layer.bounds
        CATransaction.flush()
        renderer.beginFrame(atTime: CACurrentMediaTime(), timeStamp: nil)
        renderer.addUpdate(renderer.bounds)
        renderer.render()
        renderer.endFrame()
        Thread.sleep(forTimeInterval: 0.25)
        var out = [UInt8](repeating: 0, count: w * h * 4)
        texture.getBytes(&out, bytesPerRow: w * 4, from: MTLRegionMake2D(0, 0, w, h), mipmapLevel: 0)
        // CARenderer's texture origin is bottom-left; flip rows so row 0 is the top of the panel.
        var flipped = [UInt8](repeating: 0, count: out.count)
        for y in 0..<h { flipped.replaceSubrange((y * w * 4)..<((y + 1) * w * 4), with: out[((h - 1 - y) * w * 4)..<((h - y) * w * 4)]) }
        return flipped
    }

    static func pixel(_ px: [UInt8], width w: Int, height h: Int, at p: CGPoint) -> (b: Int, g: Int, r: Int, a: Int) {
        let x = min(w - 1, max(0, Int(p.x))), y = min(h - 1, max(0, h - 1 - Int(p.y))) // panel y-up -> row
        let o = (y * w + x) * 4
        return (Int(px[o]), Int(px[o + 1]), Int(px[o + 2]), Int(px[o + 3]))
    }

    @Test func placementMatchesFormerMetalMath() throws {
        let image = Self.makeImage()
        let w = 200, h = 120
        let base = PetFrameView.Transform(panelSize: CGSize(width: w, height: h), canvasRect: CGRect(x: 120, y: 60, width: 160, height: 80),
                                          canvasSize: CGSize(width: 384, height: 224), position: CGPoint(x: 100, y: 60),
                                          xScale: 1, yScale: 1, rotation: 0)
        var flipped = base; flipped.xScale = -1
        var squashed = base; squashed.yScale = 0.7
        var rotated = base; rotated.rotation = 0.35
        var moved = base; moved.position = CGPoint(x: 112, y: 54)
        for t in [base, flipped, squashed, rotated, moved] {
            let view = PetFrameView(frame: NSRect(x: 0, y: 0, width: w, height: h))
            #expect(view.draw(pixelBuffer: image, transform: t))
            let px = try Self.render(view, width: w, height: h)
            let quadrants: [(u: CGFloat, v: CGFloat, rgb: (Int, Int, Int))] = [
                (0.25, 0.25, (255, 0, 0)), (0.75, 0.25, (0, 255, 0)), (0.25, 0.75, (0, 0, 255)), (0.75, 0.75, (255, 255, 255))
            ]
            for q in quadrants {
                let p = Self.pixel(px, width: w, height: h, at: Self.expectedPoint(t, u: q.u, v: q.v))
                #expect(p.a > 240, "transform \(t): quadrant (\(q.u), \(q.v)) not opaque at expected point")
                #expect(abs(p.r - q.rgb.0) < 24 && abs(p.g - q.rgb.1) < 24 && abs(p.b - q.rgb.2) < 24,
                        "transform \(t): quadrant (\(q.u), \(q.v)) colour \(p)")
            }
            // Outside the image stays transparent.
            #expect(Self.pixel(px, width: w, height: h, at: CGPoint(x: 2, y: 2)).a == 0)
        }
    }

    @Test func fadeAndGlowAndCrossfade() throws {
        let image = Self.makeImage()
        let w = 200, h = 120
        var t = PetFrameView.Transform(panelSize: CGSize(width: w, height: h), canvasRect: CGRect(x: 120, y: 60, width: 160, height: 80),
                                       canvasSize: CGSize(width: 384, height: 224), position: CGPoint(x: 100, y: 60),
                                       xScale: 1, yScale: 1, rotation: 0)
        t.alpha = 0.5
        let view = PetFrameView(frame: NSRect(x: 0, y: 0, width: w, height: h))
        view.draw(pixelBuffer: image, transform: t)
        var px = try Self.render(view, width: w, height: h)
        let blue = Self.pixel(px, width: w, height: h, at: Self.expectedPoint(t, u: 0.25, v: 0.75))
        #expect(abs(blue.a - 128) < 12 && abs(blue.b - 128) < 16, "half fade: \(blue)")

        // Hydro glow tints toward pale cyan (0.54, 0.90, 1.0) by the glow amount.
        t.alpha = 1
        t.hydroGlow = 1
        view.draw(pixelBuffer: image, transform: t)
        px = try Self.render(view, width: w, height: h)
        let tinted = Self.pixel(px, width: w, height: h, at: Self.expectedPoint(t, u: 0.25, v: 0.25)) // red quadrant
        #expect(tinted.a > 240 && abs(tinted.r - 138) < 20 && abs(tinted.g - 230) < 20 && tinted.b > 230, "full glow: \(tinted)")

        // Crossfade: the incoming frame is fully opaque; the outgoing one only shows where the incoming one is absent.
        t.hydroGlow = 0
        var from = t
        from.position = CGPoint(x: 40, y: 60)
        view.draw(pixelBuffer: image, transform: t, blendFrom: (image, from, 0.5))
        px = try Self.render(view, width: w, height: h)
        let incoming = Self.pixel(px, width: w, height: h, at: Self.expectedPoint(t, u: 0.75, v: 0.25))
        #expect(incoming.a > 240 && incoming.g > 230, "incoming must be opaque: \(incoming)")
        let outgoingOnly = Self.pixel(px, width: w, height: h, at: Self.expectedPoint(from, u: 0.1, v: 0.25))
        #expect(abs(outgoingOnly.a - 128) < 14, "outgoing-only area fades with the weight: \(outgoingOnly)")
    }
}
