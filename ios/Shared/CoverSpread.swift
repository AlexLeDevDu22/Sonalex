import CoreGraphics
import Foundation

/// The cover at the center of a picture twice as large, its edges stretched outwards all around: what
/// shows when the cover bursts out of its frame (`CoverPulse`). Same formula on Android.
///
/// Right at the edge the colors are the cover's own; they melt into each other quickly as they go out,
/// along the edge and into the cover, so that a detailed cover gives soft light, not streaks.
enum CoverSpread {
    /// The cover's side in the picture.
    static let side = 128
    /// Blurs prepared for each edge, from none to the one of the far corners.
    private static let levels = 12
    /// The corners' distance, in halves of the cover.
    private static let farthest: Float = 1.42

    static func image(_ cover: CGImage) -> CGImage? { pixels(cover, side: side).flatMap(stretched) }

    /// The cover as `side` × `side` colors, top row first, cropped like on screen.
    static func pixels(_ cover: CGImage, side n: Int) -> [SIMD3<Float>]? {
        var bytes = [UInt8](repeating: 0, count: n * n * 4)
        let ok = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: n, height: n, bitsPerComponent: 8,
                                          bytesPerRow: n * 4, space: CGColorSpaceCreateDeviceRGB(),
                                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            context.interpolationQuality = .high
            let scale = CGFloat(n) / CGFloat(max(min(cover.width, cover.height), 1))
            let w = CGFloat(cover.width) * scale
            let h = CGFloat(cover.height) * scale
            context.draw(cover, in: CGRect(x: (CGFloat(n) - w) / 2, y: (CGFloat(n) - h) / 2, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        return (0..<(n * n)).map { i in
            SIMD3<Float>(Float(bytes[i * 4]), Float(bytes[i * 4 + 1]), Float(bytes[i * 4 + 2])) / 255
        }
    }

    /// An edge, more and more blurred. `at(depth, along)`: its pixels, `depth` going into the cover.
    private static func blurs(_ at: (Int, Int) -> SIMD3<Float>) -> [[SIMD3<Float>]] {
        let n = side
        return (0...levels).map { level in
            let part = Float(level) / Float(levels)
            let sigma: Float = Float(n) * 0.15 * pow(part * part * farthest, 0.7)
            let line = blend(sigma / 2, count: n) { depth in (0..<n).map { at(depth, $0) } }
            guard sigma > 0.01 else { return line }
            let reach = Int((sigma * 3).rounded(.up))
            let weights = (0...reach).map { exp(-Float($0 * $0) / (2 * sigma * sigma)) }
            let total: Float = weights[0] + 2 * weights.dropFirst().reduce(0, +)
            return (0..<n).map { i in
                var sum = line[i] * weights[0]
                for k in 1...reach { sum += (line[max(i - k, 0)] + line[min(i + k, n - 1)]) * weights[k] }
                return sum / total
            }
        }
    }

    /// The rows from the edge inwards, blended.
    private static func blend(_ sigma: Float, count n: Int, row: (Int) -> [SIMD3<Float>]) -> [SIMD3<Float>] {
        var sum = row(0)
        guard sigma > 0.01 else { return sum }
        var total: Float = 1
        for depth in 1...min(max(Int((sigma * 3).rounded(.up)), 1), n - 1) {
            let weight: Float = exp(-Float(depth * depth) / (2 * sigma * sigma))
            let next = row(depth)
            for i in 0..<n { sum[i] += next[i] * weight }
            total += weight
        }
        return sum.map { $0 / total }
    }

    private static func stretched(_ px: [SIMD3<Float>]) -> CGImage? {
        let n = side
        let m = n / 2
        let size = n + 2 * m
        let left = blurs { px[$1 * n + $0] }
        let right = blurs { px[$1 * n + n - 1 - $0] }
        let top = blurs { px[$0 * n + $1] }
        let bottom = blurs { px[(n - 1 - $0) * n + $1] }
        let mean: SIMD3<Float> = px.reduce(SIMD3<Float>(repeating: 0), +) / Float(px.count)
        let glow: SIMD3<Float> = mean / max(mean.max(), 0.02)
        var out = [UInt8](repeating: 255, count: size * size * 4)
        for y in 0..<size {
            for x in 0..<size {
                let sx = min(max(x - m, 0), n - 1)
                let sy = min(max(y - m, 0), n - 1)
                let dx = Float(abs(x - m - sx))
                let dy = Float(abs(y - m - sy))
                var color = px[sy * n + sx]
                if dx + dy > 0 {
                    let far: Float = (dx * dx + dy * dy).squareRoot() / Float(m)
                    let t: Float = min((far / farthest).squareRoot(), 1) * Float(levels)
                    let level = min(Int(t), levels - 1)
                    let f: Float = t - Float(level)
                    let across = x < m ? left : right
                    let along = y < m ? top : bottom
                    let a: SIMD3<Float> = across[level][sy] * (1 - f) + across[level + 1][sy] * f
                    let b: SIMD3<Float> = along[level][sx] * (1 - f) + along[level + 1][sx] * f
                    color = (a * dx + b * dy) / (dx + dy)
                    // A black edge would vanish on the backdrop: it lights up as it goes out.
                    let g: Float = min(far, 1)
                    let ease: Float = g * g * (3 - 2 * g)
                    color += glow * max(0, 0.42 * ease - color.max())
                }
                let i = (y * size + x) * 4
                for c in 0..<3 { out[i + c] = UInt8(min(max(color[c], 0), 1) * 255) }
            }
        }
        guard let provider = CGDataProvider(data: Data(out) as CFData) else { return nil }
        return CGImage(width: size, height: size, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: size * 4,
                       space: CGColorSpaceCreateDeviceRGB(),
                       bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
