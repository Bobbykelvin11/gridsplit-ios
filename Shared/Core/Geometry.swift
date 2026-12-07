import Foundation

/// A rectangle in pixel (or normalised) coordinates. Origin is top-left. Foundation-only so the core tests run anywhere.
public struct Rect: Equatable, Codable {
    public var x: Double
    public var y: Double
    public var width: Double
    public var height: Double

    public init(x: Double, y: Double, width: Double, height: Double) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var maxX: Double { x + width }
    public var maxY: Double { y + height }
    public var midX: Double { x + width / 2 }
    public var midY: Double { y + height / 2 }
}

public struct IntRect: Equatable, Codable {
    public var x: Int
    public var y: Int
    public var width: Int
    public var height: Int

    public init(x: Int, y: Int, width: Int, height: Int) {
        self.x = x; self.y = y; self.width = width; self.height = height
    }

    public var maxX: Int { x + width }
    public var maxY: Int { y + height }
}

public struct RGB: Equatable, Codable {
    public var r: Double
    public var g: Double
    public var b: Double

    public init(_ r: Double, _ g: Double, _ b: Double) { self.r = r; self.g = g; self.b = b }

    public static let white = RGB(255, 255, 255)
    public static let black = RGB(0, 0, 0)

    /// Largest per-channel difference.
    public func distance(to o: RGB) -> Double { max(abs(r - o.r), abs(g - o.g), abs(b - o.b)) }
}

/// Plain 8-bit RGB pixels (no alpha), row-major, top-left origin.
public struct RGBImage {
    public let width: Int
    public let height: Int
    public var bytes: [UInt8]

    public init(width: Int, height: Int, bytes: [UInt8]) {
        precondition(bytes.count == width * height * 3, "RGBImage byte count mismatch")
        self.width = width; self.height = height; self.bytes = bytes
    }

    public init(width: Int, height: Int, fill: RGB = .black) {
        let px = [UInt8(clamping: Int(fill.r.rounded())), UInt8(clamping: Int(fill.g.rounded())), UInt8(clamping: Int(fill.b.rounded()))]
        var b = [UInt8](repeating: 0, count: width * height * 3)
        var i = 0
        while i < b.count { b[i] = px[0]; b[i + 1] = px[1]; b[i + 2] = px[2]; i += 3 }
        self.init(width: width, height: height, bytes: b)
    }

    public func pixel(_ x: Int, _ y: Int) -> RGB {
        let o = (y * width + x) * 3
        return RGB(Double(bytes[o]), Double(bytes[o + 1]), Double(bytes[o + 2]))
    }

    public mutating func setPixel(_ x: Int, _ y: Int, _ c: RGB) {
        guard x >= 0, y >= 0, x < width, y < height else { return }
        let o = (y * width + x) * 3
        bytes[o] = UInt8(clamping: Int(c.r.rounded()))
        bytes[o + 1] = UInt8(clamping: Int(c.g.rounded()))
        bytes[o + 2] = UInt8(clamping: Int(c.b.rounded()))
    }

    public mutating func fill(_ rect: IntRect, with c: RGB) {
        let x0 = max(0, rect.x), y0 = max(0, rect.y)
        let x1 = min(width, rect.maxX), y1 = min(height, rect.maxY)
        guard x0 < x1, y0 < y1 else { return }
        for y in y0..<y1 { for x in x0..<x1 { setPixel(x, y, c) } }
    }

    /// Box-average downscale by an integer factor (used to keep detection fast on very large collages).
    public func downscaled(by factor: Int) -> RGBImage {
        guard factor > 1 else { return self }
        let nw = max(1, width / factor), nh = max(1, height / factor)
        var out = [UInt8](repeating: 0, count: nw * nh * 3)
        bytes.withUnsafeBufferPointer { src in
            for y in 0..<nh {
                for x in 0..<nw {
                    var sr = 0, sg = 0, sb = 0, n = 0
                    for dy in 0..<factor {
                        let yy = y * factor + dy
                        if yy >= height { break }
                        for dx in 0..<factor {
                            let xx = x * factor + dx
                            if xx >= width { break }
                            let o = (yy * width + xx) * 3
                            sr += Int(src[o]); sg += Int(src[o + 1]); sb += Int(src[o + 2]); n += 1
                        }
                    }
                    let o = (y * nw + x) * 3
                    out[o] = UInt8(sr / n); out[o + 1] = UInt8(sg / n); out[o + 2] = UInt8(sb / n)
                }
            }
        }
        return RGBImage(width: nw, height: nh, bytes: out)
    }
}
