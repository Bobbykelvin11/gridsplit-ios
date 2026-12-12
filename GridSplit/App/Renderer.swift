import CoreImage
import CoreGraphics
import Foundation

/// Everything that turns one cut-out tile into a finished 9:16 picture.
enum Renderer {
    static let ciContext = CIContext(options: [.workingColorSpace: ImageTools.sRGB, .outputColorSpace: ImageTools.sRGB])

    struct Result {
        var image: CGImage
        var usedAI: Bool
    }

    // MARK: Entry point

    /// - Parameters:
    ///   - focus: crop centre in 0...1 tile coordinates; nil means "decide with Smart Crop".
    ///   - subject: Vision result for the tile (used when `focus` is nil).
    static func render(tile: CGImage, style: StyleSettings, override: TileOverride, subject: SubjectInfo?,
                       outWidth: Int, grainSeed: Int, cancelled: () -> Bool = { false }) -> Result? {
        let size = CropMath.outputSize(width: outWidth)
        let outW = size.width, outH = size.height
        guard let ctx = ImageTools.makeContext(width: outW, height: outH) else { return nil }
        ctx.interpolationQuality = .high
        ctx.setFillColor(CGColor(colorSpace: ImageTools.sRGB, components: [0, 0, 0, 1]) ?? CGColor(gray: 0, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))

        let tw = Double(tile.width), th = Double(tile.height)
        var mode = style.mode
        if mode == .auto { mode = autoMode(width: tile.width, height: tile.height) }
        if mode != .smartCrop, CropMath.nearlyFillsFrame(srcWidth: tile.width, srcHeight: tile.height) { mode = .smartCrop }
        var usedAI = false

        switch mode {
        case .smartCrop:
            let zoom = override.zoom
            var fx = override.focusX, fy = override.focusY
            if fx == nil || fy == nil {
                let f = CropMath.smartFocus(tileWidth: tw, tileHeight: th, subject: subject?.subject, face: subject?.face, zoom: zoom)
                fx = fx ?? f.x; fy = fy ?? f.y
            }
            let crop = CropMath.cropRect(tileWidth: tw, tileHeight: th, focusX: fx ?? 0.5, focusY: fy ?? 0.5, zoom: zoom)
            let region = CropMath.integerSuperset(of: crop, imageWidth: tile.width, imageHeight: tile.height, pad: 2)
            guard let sub = ImageTools.crop(tile, to: region) else { return nil }
            let s = Double(outW) / crop.width
            let layers = prepare(sub, scale: s, style: style, cancelled: cancelled)
            usedAI = layers.usedAI
            let dest = Rect(x: (Double(region.x) - crop.x) * s, y: (Double(region.y) - crop.y) * s,
                            width: Double(region.width) * s, height: Double(region.height) * s)
            draw(layers: layers.layers, in: dest, canvasHeight: outH, ctx: ctx)

        case .fitBlur, .fitColor, .auto:
            let fr = CropMath.fitRect(srcWidth: tile.width, srcHeight: tile.height, outWidth: outW, outHeight: outH)
            if mode == .fitBlur {
                drawBlurredBackground(tile: tile, outW: outW, outH: outH, ctx: ctx)
            } else {
                let c = backdropColor(style: style, tile: tile)
                ctx.setFillColor(CGColor(colorSpace: ImageTools.sRGB, components: [c.r / 255, c.g / 255, c.b / 255, 1]) ?? CGColor(gray: 0, alpha: 1))
                ctx.fill(CGRect(x: 0, y: 0, width: outW, height: outH))
            }
            let s = Double(fr.width) / tw
            let layers = prepare(tile, scale: s, style: style, cancelled: cancelled)
            usedAI = layers.usedAI
            let dest = Rect(x: Double(fr.x), y: Double(fr.y), width: Double(fr.width), height: Double(fr.height))
            draw(layers: layers.layers, in: dest, canvasHeight: outH, ctx: ctx)
        }

        guard var image = ctx.makeImage() else { return nil }
        if style.natural, let finished = naturalFinish(image, strength: style.naturalStrength, upscaled: usedAI, seed: grainSeed) { image = finished }
        return Result(image: image, usedAI: usedAI)
    }

    /// Auto framing: a tile within about 15% of 9:16 is cropped to fill the frame (that removes very little); anything else is shown
    /// complete on a blurred backdrop, so no head or body is ever cut off.
    static func autoMode(width: Int, height: Int) -> FrameMode {
        let rel = (Double(width) / Double(height)) / (9.0 / 16.0)
        return (rel >= 0.87 && rel <= 1.15) ? .smartCrop : .fitBlur
    }

    // MARK: Resampling

    struct Layer { var image: CGImage; var alpha: Double }
    struct Prepared { var layers: [Layer]; var usedAI: Bool }

    /// The pixels to draw for a source that will be shown `scale` times its size.
    static func prepare(_ src: CGImage, scale: Double, style: StyleSettings, cancelled: () -> Bool) -> Prepared {
        let upscaling = scale > 1.04
        if !upscaling {
            // Big reductions are done with Lanczos first, so the final resize never aliases.
            if scale < 0.5, let r = lanczos(src, scale: scale * 2) { return Prepared(layers: [Layer(image: r, alpha: 1)], usedAI: false) }
            return Prepared(layers: [Layer(image: src, alpha: 1)], usedAI: false)
        }
        guard style.enhance else {
            let base = lanczos(src, scale: scale) ?? src
            return Prepared(layers: [Layer(image: base, alpha: 1)], usedAI: false)
        }
        var input = src
        if style.cleanArtifacts, let d = denoise(src) { input = d }
        if let ai = Upscaler.shared.upscale(input, cancelled: cancelled) {
            // Default strength is 100%: the model's result is used as is (it keeps the colors, and adds nothing). Below 100% it is
            // mixed with a plain Lanczos enlargement.
            let strength = min(max(style.enhanceStrength, 0), 1)
            if strength >= 0.995 { return Prepared(layers: [Layer(image: ai, alpha: 1)], usedAI: true) }
            let base = lanczos(input, scale: scale) ?? input
            return Prepared(layers: [Layer(image: base, alpha: 1), Layer(image: ai, alpha: strength)], usedAI: true)
        }
        // Fallback (no AI model): a plain Lanczos enlargement. No sharpening, so there are no halos.
        let up = lanczos(input, scale: scale) ?? input
        return Prepared(layers: [Layer(image: up, alpha: 1)], usedAI: false)
    }

    /// Draws layers into a destination rectangle given in top-left coordinates.
    static func draw(layers: [Layer], in r: Rect, canvasHeight: Int, ctx: CGContext) {
        let rect = CGRect(x: r.x, y: Double(canvasHeight) - r.y - r.height, width: r.width, height: r.height)
        for l in layers {
            ctx.saveGState()
            ctx.setAlpha(CGFloat(l.alpha))
            ctx.interpolationQuality = .high
            ctx.draw(l.image, in: rect)
            ctx.restoreGState()
        }
    }

    static func lanczos(_ cg: CGImage, scale: Double) -> CGImage? {
        guard scale > 0, abs(scale - 1) > 0.001 else { return cg }
        let ci = CIImage(cgImage: cg)
        guard let f = CIFilter(name: "CILanczosScaleTransform") else { return nil }
        f.setValue(ci, forKey: kCIInputImageKey)
        f.setValue(scale, forKey: kCIInputScaleKey)
        f.setValue(1.0, forKey: kCIInputAspectRatioKey)
        guard let out = f.outputImage else { return nil }
        let w = max(1, Int((Double(cg.width) * scale).rounded())), h = max(1, Int((Double(cg.height) * scale).rounded()))
        return ciContext.createCGImage(out, from: CGRect(x: 0, y: 0, width: w, height: h), format: .RGBA8, colorSpace: ImageTools.sRGB)
    }

    /// Light noise / JPEG-block reduction. Deliberately weak, so faces never turn waxy.
    static func denoise(_ cg: CGImage) -> CGImage? {
        guard let f = CIFilter(name: "CINoiseReduction") else { return nil }
        f.setValue(CIImage(cgImage: cg), forKey: kCIInputImageKey)
        f.setValue(0.015, forKey: "inputNoiseLevel")
        f.setValue(0.3, forKey: "inputSharpness")
        guard let out = f.outputImage else { return nil }
        return ciContext.createCGImage(out, from: CGRect(x: 0, y: 0, width: cg.width, height: cg.height), format: .RGBA8, colorSpace: ImageTools.sRGB)
    }

    static func sharpen(_ cg: CGImage, sharpness: Double, radius: Double) -> CGImage? {
        guard let f = CIFilter(name: "CISharpenLuminance") else { return nil }
        f.setValue(CIImage(cgImage: cg), forKey: kCIInputImageKey)
        f.setValue(sharpness, forKey: kCIInputSharpnessKey)
        f.setValue(radius, forKey: kCIInputRadiusKey)
        guard let out = f.outputImage else { return nil }
        return ciContext.createCGImage(out, from: CGRect(x: 0, y: 0, width: cg.width, height: cg.height), format: .RGBA8, colorSpace: ImageTools.sRGB)
    }

    // MARK: Backdrops

    static func backdropColor(style: StyleSettings, tile: CGImage) -> RGB {
        switch style.backdrop {
        case .black: return .black
        case .white: return .white
        case .custom: return RGB(style.customR * 255, style.customG * 255, style.customB * 255)
        case .auto: return ImageTools.edgeColor(of: tile)
        }
    }

    /// A soft, darkened, blurred copy of the picture that covers the frame. It is blurred at quarter size with the edges
    /// clamped (no dark rim), then enlarged, which gives a smooth backdrop with no seam where the sharp picture sits on top.
    static func drawBlurredBackground(tile: CGImage, outW: Int, outH: Int, ctx: CGContext) {
        let sw = max(32, outW / 4), sh = max(32, outH / 4)
        guard let small = ImageTools.makeContext(width: sw, height: sh) else { return }
        small.interpolationQuality = .high
        let cover = CropMath.coverRect(srcWidth: tile.width, srcHeight: tile.height, outWidth: sw, outHeight: sh, overshoot: 1.1)
        small.draw(tile, in: CGRect(x: cover.x, y: Double(sh) - cover.y - cover.height, width: cover.width, height: cover.height))
        guard let covered = small.makeImage() else { return }
        let extent = CGRect(x: 0, y: 0, width: sw, height: sh)
        var ci = CIImage(cgImage: covered).clampedToExtent()
        if let blur = CIFilter(name: "CIGaussianBlur") {
            blur.setValue(ci, forKey: kCIInputImageKey)
            blur.setValue(Double(sw) / 22.0, forKey: kCIInputRadiusKey)
            if let o = blur.outputImage { ci = o }
        }
        if let adj = CIFilter(name: "CIColorControls") {
            adj.setValue(ci, forKey: kCIInputImageKey)
            adj.setValue(-0.07, forKey: kCIInputBrightnessKey)
            adj.setValue(1.05, forKey: kCIInputSaturationKey)
            if let o = adj.outputImage { ci = o }
        }
        guard let blurred = ciContext.createCGImage(ci.cropped(to: extent), from: extent, format: .RGBA8, colorSpace: ImageTools.sRGB) else { return }
        ctx.saveGState()
        ctx.interpolationQuality = .high
        ctx.draw(blurred, in: CGRect(x: 0, y: 0, width: outW, height: outH))
        ctx.restoreGState()
    }

    // MARK: Natural finish

    /// Clean, true-to-camera look: very gentle luminance sharpening and a whisper of fine grain. No colour grading, no
    /// beautifying. It changes how the picture looks only; nothing about it is written to the file's metadata.
    static func naturalFinish(_ cg: CGImage, strength: Double, upscaled: Bool, seed: Int) -> CGImage? {
        let s = min(max(strength, 0), 1)
        let extent = CGRect(x: 0, y: 0, width: cg.width, height: cg.height)
        var ci = CIImage(cgImage: cg)

        let sharpness = (0.12 + 0.28 * s) * (upscaled ? 0.6 : 1.0)
        if let f = CIFilter(name: "CISharpenLuminance") {
            f.setValue(ci, forKey: kCIInputImageKey)
            f.setValue(sharpness, forKey: kCIInputSharpnessKey)
            f.setValue(1.0 * Double(cg.width) / 1080.0 + 0.4, forKey: kCIInputRadiusKey)
            if let o = f.outputImage { ci = o }
        }

        if s > 0.02, let gen = CIFilter(name: "CIRandomGenerator")?.outputImage {
            let k = 0.10 + 0.26 * s
            let shifted = gen.transformed(by: CGAffineTransform(translationX: CGFloat((seed &* 131) % 1009), y: CGFloat((seed &* 71) % 997)))
            let third = k / 3
            let mono = shifted.applyingFilter("CIColorMatrix", parameters: [
                "inputRVector": CIVector(x: third, y: third, z: third, w: 0),
                "inputGVector": CIVector(x: third, y: third, z: third, w: 0),
                "inputBVector": CIVector(x: third, y: third, z: third, w: 0),
                "inputAVector": CIVector(x: 0, y: 0, z: 0, w: 0),
                "inputBiasVector": CIVector(x: 0.5 - k / 2, y: 0.5 - k / 2, z: 0.5 - k / 2, w: 1),
            ])
            let soft = mono.clampedToExtent().applyingFilter("CIGaussianBlur", parameters: [kCIInputRadiusKey: 0.45]).cropped(to: extent)
            ci = soft.applyingFilter("CISoftLightBlendMode", parameters: [kCIInputBackgroundImageKey: ci])
        }
        return ciContext.createCGImage(ci.cropped(to: extent), from: extent, format: .RGBA8, colorSpace: ImageTools.sRGB)
    }
}
