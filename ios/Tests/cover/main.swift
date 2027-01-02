import CoreGraphics
import Foundation
import Metal

// The living cover's outline (ios/Shared/CoverPulse.swift) and the Mac lock screen's shader, without
// the app. Run by .github/workflows/ios.yml.

var failures = 0
func check(_ ok: Bool, _ what: String) {
    print(ok ? "ok      \(what)" : "FAILED  \(what)")
    if !ok { failures += 1 }
}

let pulse = CoverPulse(bands: 48)
var t = 100.0
func run(_ seconds: Double, loud: Double, playing: Bool = true, hears: Bool = true, each: () -> Void = {}) {
    let end = t + seconds
    while t < end {
        t += 1.0 / 60
        let since = (t * 2).truncatingRemainder(dividingBy: 1) / 2
        let level = loud * (0.55 + 0.45 * exp(-since * 8))
        pulse.step(t, heard: hears ? (0..<48).map { level * (0.85 * exp(-Double($0) / 14) + 0.2) } : nil, playing: playing)
        each()
    }
}
func box(_ opening: CoverOpening? = nil) -> CGRect {
    pulse.outline(0, center: .zero, side: 100, room: .init(), scale: opening?.scale ?? 1, waves: opening?.waves ?? 1).boundingBoxOfPath
}

run(1, loud: 0, playing: false)
check(pulse.resting && abs(box().width - 100) < 1, "paused: the whole cover, at rest (\(box().width))")
var widest = 0.0
var most = 0.0
var last = box().width
run(6, loud: 1) {
    widest = max(widest, box().width)
    most = max(most, abs(box().width - last))
    last = box().width
}
check(widest > 125 && widest < 200, "the sound pushes it out of its frame (\(widest))")
check(most < 9, "smoothly: no jump from one frame to the next (\(most))")
run(1, loud: 0.004)
check(box().width < 76, "a silence pulls it in, smaller than the cover (\(box().width))")
run(0.6, loud: 1)
check(box().width > 100, "it springs back with the sound (\(box().width))")
run(25, loud: 0.15)
check(pulse.open > 0.9, "a quiet song isn't a silence (\(pulse.open))")
run(3, loud: 1, hears: false)
check(pulse.open > 0.95 && box().width > 101, "playing where we can't hear: whole, and alive (\(box().width))")
run(0.2, loud: 1)
pulse.step(t + 5, heard: [Double](repeating: 1, count: 48), playing: true)
t += 5
run(1, loud: 1)
check(box().width.isFinite && box().width < 210, "a long stop of the clock doesn't blow it up (\(box().width))")

var opening = CoverOpening()
check(opening.done && opening.scale == 1 && opening.waves < 1.001, "nothing to open at first")
opening.start()
check(opening.scale == 0 && opening.oldScale == 1 && opening.oldWaves == 1, "a new cover starts from nothing, the old one as it was")
for _ in 0..<30 { opening.step(1.0 / 60, mix: nil) }
check(opening.scale > 0.3 && opening.scale < 0.8, "half way after half a second (\(opening.scale))")
for _ in 0..<60 { opening.step(1.0 / 60, mix: nil) }
check(opening.done, "done after a second")
opening.start()
for _ in 0..<600 { opening.step(1.0 / 60, mix: 0.5) }
check(abs(opening.progress - 0.5) < 0.01, "Mix: it follows the blend")

// A cover of thin black and white stripes, the worst case: soft light around it, no streaks.
do {
    let n = 512
    var bytes = [UInt8](repeating: 255, count: n * n * 4)
    for y in 0..<n { for x in 0..<n { for c in 0..<3 { bytes[(y * n + x) * 4 + c] = (x / 16 + y / 16) % 2 == 0 ? 0 : 255 } } }
    let context = CGContext(data: &bytes, width: n, height: n, bitsPerComponent: 8, bytesPerRow: n * 4,
                            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    let started = Date()
    let spread = context?.makeImage().flatMap(CoverSpread.image)
    print("        \(Int(Date().timeIntervalSince(started) * 1000)) ms")
    let px = spread.flatMap { CoverSpread.pixels($0, side: 256) } ?? []
    func contrast(_ row: Int) -> Float { (70..<186).map { abs(px[row * 256 + $0].x - px[row * 256 + $0 + 4].x) }.max() ?? 1 }
    check(px.count == 256 * 256, "the cover is stretched, twice as large")
    if px.count == 256 * 256 {
        check(contrast(128) > 0.5, "the cover itself stays sharp (\(contrast(128)))")
        check(contrast(44) < 0.08, "its stripes have melted a little further out (\(contrast(44)))")
    }
}

if let device = MTLCreateSystemDefaultDevice() {
    do {
        let library = try device.makeLibrary(source: lockStageShaderSource, options: nil)
        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = library.makeFunction(name: "stage_vertex")
        descriptor.fragmentFunction = library.makeFunction(name: "stage_fragment")
        descriptor.colorAttachments[0].pixelFormat = .bgra8Unorm
        _ = try device.makeRenderPipelineState(descriptor: descriptor)
        check(true, "the lock screen's shader compiles")
    } catch {
        check(false, "the lock screen's shader: \(error.localizedDescription.replacingOccurrences(of: "\n", with: " ").prefix(600))")
    }
} else {
    check(false, "no Metal device to compile the lock screen's shader with")
}
exit(failures == 0 ? 0 : 1)
