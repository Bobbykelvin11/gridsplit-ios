import Foundation

/// All the 9:16 geometry: crops, fits and output sizes. Pure maths, no image types.
public enum CropMath {
    /// Width / height of the output.
    public static let aspect = 9.0 / 16.0

    public static let outputWidths = [720, 1080, 1440, 2160]

    /// Output size for a width; the height is exactly width * 16 / 9 (all listed widths divide by 9).
    public static func outputSize(width: Int) -> (width: Int, height: Int) {
        let w = max(9, (width / 9) * 9)
        return (w, w / 9 * 16)
    }

    /// Largest 9:16 crop that fits in the tile, then divided by `zoom` (1...4).
    public static func cropSize(tileWidth: Double, tileHeight: Double, zoom: Double = 1) -> (width: Double, height: Double) {
        let z = min(max(zoom, 1), 4)
        var w = tileWidth, h = tileWidth / aspect
        if h > tileHeight { h = tileHeight; w = tileHeight * aspect }
        return (w / z, h / z)
    }

    /// 9:16 crop rectangle (tile pixels, fractional) centred on a focus point given in 0...1 tile coordinates and kept inside the tile.
    public static func cropRect(tileWidth: Double, tileHeight: Double, focusX: Double, focusY: Double, zoom: Double = 1) -> Rect {
        let size = cropSize(tileWidth: tileWidth, tileHeight: tileHeight, zoom: zoom)
        let cx = min(max(focusX, 0), 1) * tileWidth, cy = min(max(focusY, 0), 1) * tileHeight
        let x = min(max(cx - size.width / 2, 0), tileWidth - size.width)
        let y = min(max(cy - size.height / 2, 0), tileHeight - size.height)
        return Rect(x: x, y: y, width: size.width, height: size.height)
    }

    /// Where to centre the crop. `subject` and `face` are 0...1 rectangles inside the tile (top-left origin).
    /// A face keeps itself in the upper third with some headroom; any other subject is centred.
    public static func smartFocus(tileWidth: Double, tileHeight: Double, subject: Rect?, face: Rect?, zoom: Double = 1) -> (x: Double, y: Double) {
        let size = cropSize(tileWidth: tileWidth, tileHeight: tileHeight, zoom: zoom)
        let cropH = size.height / tileHeight
        if let f = face {
            return (f.midX, min(max(f.midY + 0.17 * cropH, 0), 1))
        }
        if let s = subject {
            if s.height > cropH { return (s.midX, min(max(s.y + cropH * 0.42, 0), 1)) }
            return (s.midX, s.midY)
        }
        return (0.5, 0.5)
    }

    /// The whole source scaled to fit inside the canvas, centred, pixel-aligned. At most half a pixel of rounding in either side.
    public static func fitRect(srcWidth: Int, srcHeight: Int, outWidth: Int, outHeight: Int) -> IntRect {
        let s = min(Double(outWidth) / Double(srcWidth), Double(outHeight) / Double(srcHeight))
        var fw = Double(srcWidth) * s, fh = Double(srcHeight) * s
        if abs(fw - Double(outWidth)) < 0.5 { fw = Double(outWidth) }
        if abs(fh - Double(outHeight)) < 0.5 { fh = Double(outHeight) }
        let w = max(1, Int(fw.rounded())), h = max(1, Int(fh.rounded()))
        return IntRect(x: (outWidth - w) / 2, y: (outHeight - h) / 2, width: w, height: h)
    }

    /// True when the picture is already within 2% of 9:16. Fitting it would leave a hair-thin strip at the sides, so such tiles are
    /// cropped to fill instead (the crop removes under 2% of the picture).
    public static func nearlyFillsFrame(srcWidth: Int, srcHeight: Int) -> Bool {
        guard srcWidth > 0, srcHeight > 0 else { return false }
        return abs(Double(srcWidth) / Double(srcHeight) / aspect - 1) <= 0.02
    }

    /// The source scaled up just enough to cover the canvas (plus a 2% overshoot so no edge ever shows), centred.
    public static func coverRect(srcWidth: Int, srcHeight: Int, outWidth: Int, outHeight: Int, overshoot: Double = 1.02) -> Rect {
        let s = max(Double(outWidth) / Double(srcWidth), Double(outHeight) / Double(srcHeight)) * overshoot
        let w = Double(srcWidth) * s, h = Double(srcHeight) * s
        return Rect(x: (Double(outWidth) - w) / 2, y: (Double(outHeight) - h) / 2, width: w, height: h)
    }

    /// Smallest whole-pixel rectangle that contains `rect` (plus `pad` pixels), clamped to the image.
    public static func integerSuperset(of rect: Rect, imageWidth: Int, imageHeight: Int, pad: Int = 1) -> IntRect {
        let x0 = max(0, Int(rect.x.rounded(.down)) - pad), y0 = max(0, Int(rect.y.rounded(.down)) - pad)
        let x1 = min(imageWidth, Int(rect.maxX.rounded(.up)) + pad), y1 = min(imageHeight, Int(rect.maxY.rounded(.up)) + pad)
        return IntRect(x: x0, y: y0, width: max(1, x1 - x0), height: max(1, y1 - y0))
    }

    /// Whether a crop of `cropWidth` source pixels should be enlarged by the AI model for an output `outWidth` wide.
    /// Every enlargement (more than 4%) goes through the model, so small tiles come out genuinely crisp; a tile that is already wide
    /// enough is only resized.
    public static func wantsUpscale(cropWidth: Double, outWidth: Int) -> Bool {
        cropWidth > 0 && Double(outWidth) / cropWidth > 1.04
    }
}
