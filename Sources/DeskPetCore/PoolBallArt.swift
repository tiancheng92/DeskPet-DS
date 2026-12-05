import AppKit
import CoreGraphics

/// Software-rendered pool balls: every pixel is a point on the sphere, turned into the ball's own frame by its
/// orientation, so numbers and stripes roll with the ball and disappear round the back. Lit with a key light from the
/// top-left plus a specular highlight. A ball is ~40×40 pixels, so 16 of them cost well under a millisecond.
@MainActor
final class PoolBallArt {
    static let shared = PoolBallArt()

    /// sRGB base colours: 1 yellow, 2 blue, 3 red, 4 purple, 5 orange, 6 green, 7 maroon, 8 black (9–15 repeat as stripes).
    static let colors: [Int: (Double, Double, Double)] = [
        1: (0.98, 0.78, 0.16), 2: (0.13, 0.32, 0.78), 3: (0.86, 0.17, 0.15), 4: (0.42, 0.21, 0.62),
        5: (0.97, 0.47, 0.12), 6: (0.10, 0.55, 0.30), 7: (0.55, 0.14, 0.13), 8: (0.07, 0.07, 0.08)
    ]

    static func baseColor(_ number: Int) -> (Double, Double, Double) {
        number == 0 ? (0.97, 0.96, 0.92) : (colors[number > 8 ? number - 8 : number] ?? (0.5, 0.5, 0.5))
    }

    private struct Cached {
        let orientation: Quat
        let pixels: Int
        let image: CGImage
    }

    /// Keyed by number and size, so the tray's small balls don't evict the table's.
    private var cache: [Int: Cached] = [:]
    private var digitMasks: [Int: [UInt8]] = [:]
    private static let maskSize = 40
    private static let light: Vec3 = {
        let l = Vec3(x: -0.42, y: -0.55, z: 0.72)
        let n = l.length
        return Vec3(x: l.x / n, y: l.y / n, z: l.z / n)
    }()

    /// The ball's image at `pixels` radius (device pixels). Reused while the ball hasn't turned.
    func image(number: Int, orientation: Quat, pixels: Int) -> CGImage? {
        let key = number * 10_000 + pixels
        if let hit = cache[key], hit.orientation == orientation { return hit.image }
        guard let image = render(number: number, orientation: orientation, radius: pixels) else { return nil }
        if cache.count > 96 { cache.removeAll(keepingCapacity: true) }
        cache[key] = Cached(orientation: orientation, pixels: pixels, image: image)
        return image
    }

    private func render(number: Int, orientation: Quat, radius rp: Int) -> CGImage? {
        let size = rp * 2 + 2
        let center = Double(size) / 2
        var data = [UInt8](repeating: 0, count: size * size * 4)
        let base = Self.baseColor(number)
        let stripe = number > 8
        let mask = number > 0 ? digitMask(number) : nil
        let m = Double(Self.maskSize)
        let l = Self.light
        let radius = Double(rp)
        for py in 0..<size {
            for px in 0..<size {
                let x = (Double(px) + 0.5 - center) / radius
                let y = (Double(py) + 0.5 - center) / radius
                let d2 = x * x + y * y
                let edge = (1 - d2.squareRoot()) * radius + 0.5
                guard edge > 0 else { continue }
                let alpha = min(1, edge)
                let z = max(0, 1 - d2).squareRoot()
                let local = orientation.toLocal(Vec3(x: x, y: y, z: z))

                var color = base
                if number == 0 {
                    // Spin dots on the cue ball show it turning.
                    if max(abs(local.x), abs(local.y), abs(local.z)) > 0.968 { color = (0.82, 0.15, 0.17) }
                } else {
                    if stripe && abs(local.z) > 0.55 { color = (0.97, 0.96, 0.92) }
                    // Number circles at both ends of the local x axis.
                    if abs(local.x) > 0.89 {
                        color = (0.97, 0.96, 0.92)
                        if let mask {
                            let s = local.x > 0 ? 1.0 : -1.0
                            // With `showingNumber`, local −z points right on screen and local y points down.
                            let u = (-local.z * s / 0.42 + 1) / 2, v = (local.y / 0.42 + 1) / 2
                            let mx = Int(u * m), my = Int(v * m)
                            if mx >= 0, my >= 0, mx < Self.maskSize, my < Self.maskSize {
                                let ink = Double(mask[my * Self.maskSize + mx]) / 255
                                color = (color.0 * (1 - ink) + 0.08 * ink, color.1 * (1 - ink) + 0.08 * ink, color.2 * (1 - ink) + 0.1 * ink)
                            }
                        }
                    }
                }
                let ndl = x * l.x + y * l.y + z * l.z
                let diffuse = 0.32 + 0.72 * max(0, ndl)
                let reflectZ = 2 * ndl * z - l.z
                let specular = pow(max(0, reflectZ), 46) * 0.9 + pow(max(0, reflectZ), 8) * 0.08
                let rim = 0.82 + 0.18 * z
                let r = min(1, color.0 * diffuse * rim + specular)
                let g = min(1, color.1 * diffuse * rim + specular)
                let b = min(1, color.2 * diffuse * rim + specular)
                let i = (py * size + px) * 4
                // Premultiplied RGBA.
                data[i] = UInt8(r * alpha * 255)
                data[i + 1] = UInt8(g * alpha * 255)
                data[i + 2] = UInt8(b * alpha * 255)
                data[i + 3] = UInt8(alpha * 255)
            }
        }
        guard let provider = CGDataProvider(data: Data(data) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                       space: CGColorSpace(name: CGColorSpace.sRGB)!,
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }

    /// The ball's number as an 8-bit coverage mask (row 0 at the top).
    private func digitMask(_ number: Int) -> [UInt8] {
        if let mask = digitMasks[number] { return mask }
        let n = Self.maskSize
        var pixels = [UInt8](repeating: 0, count: n * n)
        pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return }
            ctx.translateBy(x: 0, y: CGFloat(n))
            ctx.scaleBy(x: 1, y: -1)
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: true)
            let text = "\(number)" as NSString
            let font = NSFont.systemFont(ofSize: number > 9 ? 25 : 30, weight: .heavy)
            let attrs: [NSAttributedString.Key: Any] = [.font: font, .foregroundColor: NSColor.white]
            let size = text.size(withAttributes: attrs)
            text.draw(at: CGPoint(x: (CGFloat(n) - size.width) / 2, y: (CGFloat(n) - size.height) / 2), withAttributes: attrs)
            NSGraphicsContext.restoreGraphicsState()
        }
        digitMasks[number] = pixels
        return pixels
    }
}

extension Quat {
    init(axis: Vec3, angle: Double) {
        let l = axis.length
        let s = sin(angle / 2) / (l > 0 ? l : 1)
        self.init(w: cos(angle / 2), x: axis.x * s, y: axis.y * s, z: axis.z * s)
    }

    /// A resting orientation that shows the ball's number to the viewer, turned by `twist` about the vertical.
    static func showingNumber(twist: Double) -> Quat {
        // Local +x (the number) → world +z (toward the viewer), then a twist about +z.
        (Quat(axis: Vec3(x: 0, y: 0, z: 1), angle: twist) * Quat(axis: Vec3(x: 0, y: 1, z: 0), angle: -.pi / 2)).normalized
    }
}
