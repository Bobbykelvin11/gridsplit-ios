import UIKit
import CoreGraphics
import ImageIO

enum ImageTools {
    static let sRGB: CGColorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Decodes picture data upright (EXIF orientation applied), at most `maxPixel` on the long side.
    static func decode(_ data: Data, maxPixel: Int = 8000) -> CGImage? {
        let opts: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let src = CGImageSourceCreateWithData(data as CFData, opts as CFDictionary) else { return nil }
        var longSide = maxPixel
        if let props = CGImageSourceCopyPropertiesAtIndex(src, 0, nil) as? [CFString: Any],
           let pw = (props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue, let ph = (props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue {
            // Never ask ImageIO for more pixels than the picture has (it would enlarge it).
            longSide = min(maxPixel, max(pw, ph))
        }
        let thumbOpts: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: longSide,
        ]
        return CGImageSourceCreateThumbnailAtIndex(src, 0, thumbOpts as CFDictionary)
    }

    static func makeContext(width: Int, height: Int) -> CGContext? {
        CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0, space: sRGB,
                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
    }

    /// Small copy for the on-screen overlay.
    static func previewImage(from cg: CGImage, maxSide: Int = 1600) -> UIImage {
        let long = max(cg.width, cg.height)
        if long <= maxSide { return UIImage(cgImage: cg) }
        let s = Double(maxSide) / Double(long)
        let w = max(1, Int(Double(cg.width) * s)), h = max(1, Int(Double(cg.height) * s))
        guard let ctx = makeContext(width: w, height: h) else { return UIImage(cgImage: cg) }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        if let out = ctx.makeImage() { return UIImage(cgImage: out) }
        return UIImage(cgImage: cg)
    }

    /// 8-bit RGB copy for the grid detector. Large pictures are scaled down (detection does not need every pixel).
    static func rgbImage(from cg: CGImage, maxSide: Int = 4096) -> RGBImage? {
        let long = max(cg.width, cg.height)
        let s = long > maxSide ? Double(maxSide) / Double(long) : 1
        let w = max(1, Int((Double(cg.width) * s).rounded())), h = max(1, Int((Double(cg.height) * s).rounded()))
        guard let ctx = makeContext(width: w, height: h) else { return nil }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        return rgbImage(from: ctx, width: w, height: h)
    }

    static func rgbImage(from ctx: CGContext, width w: Int, height h: Int) -> RGBImage? {
        guard let base = ctx.data else { return nil }
        let bpr = ctx.bytesPerRow
        let src = base.assumingMemoryBound(to: UInt8.self)
        var bytes = [UInt8](repeating: 0, count: w * h * 3)
        for y in 0..<h {
            var o = y * w * 3
            var i = y * bpr
            for _ in 0..<w {
                bytes[o] = src[i]; bytes[o + 1] = src[i + 1]; bytes[o + 2] = src[i + 2]
                o += 3; i += 4
            }
        }
        return RGBImage(width: w, height: h, bytes: bytes)
    }

    /// Cuts a whole-pixel rectangle out of the image.
    static func crop(_ cg: CGImage, to r: IntRect) -> CGImage? {
        let x = max(0, r.x), y = max(0, r.y)
        let w = min(cg.width - x, r.width), h = min(cg.height - y, r.height)
        guard w > 0, h > 0 else { return nil }
        return cg.cropping(to: CGRect(x: x, y: y, width: w, height: h))
    }

    static func integerRect(_ r: Rect) -> IntRect {
        let x0 = Int(r.x.rounded(.up)), y0 = Int(r.y.rounded(.up))
        let x1 = Int(r.maxX.rounded(.down)), y1 = Int(r.maxY.rounded(.down))
        return IntRect(x: x0, y: y0, width: max(1, x1 - x0), height: max(1, y1 - y0))
    }

    /// Cuts one tile out of a collage at full resolution and shaves off any gutter-coloured line that is still on its edge.
    static func cutTile(from collage: Collage, tile: TileInfo) -> CGImage? {
        cutTile(image: collage.image, gutter: collage.gutterColor, tile: tile)
    }

    static func cutTile(image: CGImage, gutter: RGB?, tile: TileInfo) -> CGImage? {
        var r = integerRect(tile.rect)
        r.width = min(r.width, image.width - r.x)
        r.height = min(r.height, image.height - r.y)
        guard r.width > 8, r.height > 8 else { return nil }
        if let ref = gutter, tile.sides.left || tile.sides.right || tile.sides.top || tile.sides.bottom,
           let region = crop(image, to: r), let rgb = rgbImage(from: region, maxSide: 100_000) {
            let cleaned = EdgeCleaner.clean(rgb, rect: IntRect(x: 0, y: 0, width: rgb.width, height: rgb.height), ref: ref, sides: tile.sides)
            r = IntRect(x: r.x + cleaned.x, y: r.y + cleaned.y, width: cleaned.width, height: cleaned.height)
        }
        return crop(image, to: r)
    }

    /// Average colour of the picture's outer edge (for an automatic solid backdrop).
    static func edgeColor(of cg: CGImage) -> RGB {
        let n = 16
        guard let ctx = makeContext(width: n, height: n) else { return .black }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: n, height: n))
        guard let base = ctx.data else { return .black }
        let p = base.assumingMemoryBound(to: UInt8.self)
        let bpr = ctx.bytesPerRow
        var r = 0.0, g = 0.0, b = 0.0, count = 0.0
        for y in 0..<n {
            for x in 0..<n where x == 0 || y == 0 || x == n - 1 || y == n - 1 {
                let o = y * bpr + x * 4
                r += Double(p[o]); g += Double(p[o + 1]); b += Double(p[o + 2]); count += 1
            }
        }
        return RGB(r / count, g / count, b / count)
    }

    /// Returns the bytes and the format actually used (HEIC falls back to JPEG on a device without a HEIC encoder).
    static func encode(_ cg: CGImage, format: ExportFormat, quality: Double) -> (data: Data, format: ExportFormat)? {
        func run(_ type: String) -> Data? {
            let data = NSMutableData()
            guard let dest = CGImageDestinationCreateWithData(data, type as CFString, 1, nil) else { return nil }
            // Only the compression quality is passed: no EXIF, GPS, camera make or model is ever written.
            let props: [CFString: Any] = [kCGImageDestinationLossyCompressionQuality: quality]
            CGImageDestinationAddImage(dest, cg, props as CFDictionary)
            return CGImageDestinationFinalize(dest) ? (data as Data) : nil
        }
        if format == .png {
            let data = NSMutableData()
            if let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) {
                CGImageDestinationAddImage(dest, cg, nil)
                if CGImageDestinationFinalize(dest) { return (data as Data, .png) }
            }
        }
        if format == .heic {
            let supported = (CGImageDestinationCopyTypeIdentifiers() as? [String]) ?? []
            if supported.contains("public.heic"), let d = run("public.heic") { return (d, .heic) }
        }
        if let d = run("public.jpeg") { return (d, .jpeg) }
        return nil
    }

    /// Small copy for the gallery.
    static func thumbnail(_ cg: CGImage, width: Int) -> UIImage {
        let h = max(1, Int((Double(width) * Double(cg.height) / Double(cg.width)).rounded()))
        guard cg.width > width, let ctx = makeContext(width: width, height: h) else { return UIImage(cgImage: cg) }
        ctx.interpolationQuality = .high
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: width, height: h))
        return ctx.makeImage().map { UIImage(cgImage: $0) } ?? UIImage(cgImage: cg)
    }
}
