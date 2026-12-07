import Foundation
@testable import GridSplitCore

/// Deterministic pseudo-random numbers so the synthetic collages are identical on every run.
struct LCG {
    var state: UInt64
    init(_ seed: UInt64) { state = seed &* 6364136223846793005 &+ 1442695040888963407 }
    mutating func next() -> Double {
        state = state &* 6364136223846793005 &+ 1442695040888963407
        return Double((state >> 33) & 0xFFFFFF) / Double(0x1000000)
    }
}

struct SynthCollage {
    var image: RGBImage
    /// Ground-truth tile rectangles, row-major.
    var truth: [IntRect]
    var rows: Int
    var cols: Int
}

enum Synth {
    static let palette: [RGB] = [
        RGB(200, 70, 60), RGB(60, 150, 200), RGB(90, 170, 90), RGB(220, 160, 50), RGB(140, 80, 190),
        RGB(50, 120, 120), RGB(210, 110, 150), RGB(110, 110, 60), RGB(70, 80, 150), RGB(170, 120, 90),
        RGB(60, 60, 60), RGB(130, 190, 170),
    ]

    /// A photo-like tile: vertical gradient, a few blobs and sensor-style noise. Colours stay away from pure white/black.
    static func tile(width: Int, height: Int, index: Int, noise: Double) -> RGBImage {
        var img = RGBImage(width: width, height: height)
        var rng = LCG(UInt64(index) + 17)
        let a = palette[index % palette.count], b = palette[(index * 5 + 3) % palette.count]
        for y in 0..<height {
            let t = Double(y) / Double(max(1, height - 1))
            for x in 0..<width {
                let n = (rng.next() - 0.5) * 2 * noise
                img.setPixel(x, y, RGB(a.r * (1 - t) + b.r * t + n, a.g * (1 - t) + b.g * t + n, a.b * (1 - t) + b.b * t + n))
            }
        }
        for _ in 0..<5 {
            let c = palette[Int(rng.next() * Double(palette.count)) % palette.count]
            let x0 = Int(rng.next() * Double(width) * 0.7), y0 = Int(rng.next() * Double(height) * 0.7)
            let w = Int(rng.next() * Double(width) * 0.4) + 6, h = Int(rng.next() * Double(height) * 0.3) + 6
            img.fill(IntRect(x: x0, y: y0, width: w, height: h), with: c)
        }
        return img
    }

    static func softened(_ img: RGBImage) -> RGBImage {
        // 3-tap blur both ways: imitates JPEG softness around thin gutters.
        let w = img.width, h = img.height
        var tmp = img.bytes
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 {
                    let l = Double(img.bytes[(y * w + max(0, x - 1)) * 3 + c]), m = Double(img.bytes[(y * w + x) * 3 + c]), r = Double(img.bytes[(y * w + min(w - 1, x + 1)) * 3 + c])
                    tmp[(y * w + x) * 3 + c] = UInt8(max(0, min(255, (l + 2 * m + r) / 4)))
                }
            }
        }
        var out = tmp
        for y in 0..<h {
            for x in 0..<w {
                for c in 0..<3 {
                    let u = Double(tmp[(max(0, y - 1) * w + x) * 3 + c]), m = Double(tmp[(y * w + x) * 3 + c]), d = Double(tmp[(min(h - 1, y + 1) * w + x) * 3 + c])
                    out[(y * w + x) * 3 + c] = UInt8(max(0, min(255, (u + 2 * m + d) / 4)))
                }
            }
        }
        return RGBImage(width: w, height: h, bytes: out)
    }

    static func collage(rows: Int, cols: Int, tileWidth: Int = 128, tileHeight: Int = 227, gutter: Int = 4,
                        gutterColor: RGB = .white, margin: Int = 0, noise: Double = 3, soften: Bool = false) -> SynthCollage {
        let w = cols * tileWidth + (cols - 1) * gutter + 2 * margin
        let h = rows * tileHeight + (rows - 1) * gutter + 2 * margin
        var img = RGBImage(width: w, height: h, fill: gutterColor)
        var truth: [IntRect] = []
        for r in 0..<rows {
            for c in 0..<cols {
                let t = tile(width: tileWidth, height: tileHeight, index: r * cols + c, noise: noise)
                let x0 = margin + c * (tileWidth + gutter), y0 = margin + r * (tileHeight + gutter)
                for y in 0..<tileHeight {
                    for x in 0..<tileWidth { img.setPixel(x0 + x, y0 + y, t.pixel(x, y)) }
                }
                truth.append(IntRect(x: x0, y: y0, width: tileWidth, height: tileHeight))
            }
        }
        if soften { img = softened(img) }
        return SynthCollage(image: img, truth: truth, rows: rows, cols: cols)
    }
}
