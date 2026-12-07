import CoreML
import CoreVideo
import CoreGraphics
import Foundation

/// On-device 4x super-resolution with Real-ESRGAN realesr-general-x4v3 (BSD-3-Clause), converted to Core ML at build time.
/// The picture is cut into overlapping 160 px tiles; only the clean centre of each result is kept, so there are no seams.
/// If the model is not in the app bundle (conversion failed in the build), `isAvailable` is false and the app uses Lanczos instead.
final class Upscaler {
    static let shared = Upscaler()

    private let model: MLModel?
    private let tile = 160
    private let pad = 16
    private let scale = 4

    var isAvailable: Bool { model != nil }

    private init() {
        var loaded: MLModel?
        if let url = Bundle.main.url(forResource: "RealESRGAN", withExtension: "mlmodelc") {
            let cfg = MLModelConfiguration()
            cfg.computeUnits = .all
            loaded = try? MLModel(contentsOf: url, configuration: cfg)
        }
        model = loaded
    }

    /// 4x upscale. Returns nil if the model is missing or anything goes wrong (the caller falls back to Lanczos).
    func upscale(_ image: CGImage, cancelled: () -> Bool = { false }) -> CGImage? {
        guard let model = model else { return nil }
        let w = image.width, h = image.height
        guard w >= 4, h >= 4, w * scale * h * scale <= 16_000_000 else { return nil }

        // RGBA copy of the source.
        guard let sctx = ImageTools.makeContext(width: w, height: h) else { return nil }
        sctx.interpolationQuality = .none
        sctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let sbase = sctx.data else { return nil }
        let src = sbase.assumingMemoryBound(to: UInt8.self)
        let sbpr = sctx.bytesPerRow

        let ow = w * scale, oh = h * scale
        var out = [UInt8](repeating: 255, count: ow * oh * 4)

        var inputBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true]
        guard CVPixelBufferCreate(kCFAllocatorDefault, tile, tile, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &inputBuffer) == kCVReturnSuccess,
              let pb = inputBuffer else { return nil }

        let core = tile - 2 * pad
        var y0 = 0
        while y0 < h {
            var x0 = 0
            let ch = min(core, h - y0)
            while x0 < w {
                if cancelled() { return nil }
                let cw = min(core, w - x0)

                CVPixelBufferLockBaseAddress(pb, [])
                if let dst = CVPixelBufferGetBaseAddress(pb) {
                    let dbpr = CVPixelBufferGetBytesPerRow(pb)
                    let d = dst.assumingMemoryBound(to: UInt8.self)
                    for ty in 0..<tile {
                        let sy = min(max(y0 - pad + ty, 0), h - 1)
                        for tx in 0..<tile {
                            let sx = min(max(x0 - pad + tx, 0), w - 1)
                            let si = sy * sbpr + sx * 4
                            let di = ty * dbpr + tx * 4
                            d[di] = src[si + 2]; d[di + 1] = src[si + 1]; d[di + 2] = src[si]; d[di + 3] = 255
                        }
                    }
                }
                CVPixelBufferUnlockBaseAddress(pb, [])

                guard let provider = try? MLDictionaryFeatureProvider(dictionary: ["input": MLFeatureValue(pixelBuffer: pb)]),
                      let result = try? model.prediction(from: provider),
                      let outBuffer = result.featureValue(for: "output")?.imageBufferValue else { return nil }

                CVPixelBufferLockBaseAddress(outBuffer, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(outBuffer, .readOnly) }
                guard let obase = CVPixelBufferGetBaseAddress(outBuffer) else { return nil }
                let obpr = CVPixelBufferGetBytesPerRow(outBuffer)
                let owid = CVPixelBufferGetWidth(outBuffer), ohei = CVPixelBufferGetHeight(outBuffer)
                guard owid >= tile * scale, ohei >= tile * scale else { return nil }
                let format = CVPixelBufferGetPixelFormatType(outBuffer)
                let ro: Int, go: Int, bo: Int
                switch format {
                case kCVPixelFormatType_32BGRA: ro = 2; go = 1; bo = 0
                case kCVPixelFormatType_32ARGB: ro = 1; go = 2; bo = 3
                case kCVPixelFormatType_32RGBA: ro = 0; go = 1; bo = 2
                default: return nil
                }
                let o = obase.assumingMemoryBound(to: UInt8.self)
                for oy in 0..<(ch * scale) {
                    let srow = (pad * scale + oy) * obpr
                    let drow = ((y0 * scale + oy) * ow + x0 * scale) * 4
                    for ox in 0..<(cw * scale) {
                        let si = srow + (pad * scale + ox) * 4
                        let di = drow + ox * 4
                        out[di] = o[si + ro]; out[di + 1] = o[si + go]; out[di + 2] = o[si + bo]; out[di + 3] = 255
                    }
                }
                x0 += core
            }
            y0 += core
        }

        let data = Data(out)
        guard let provider = CGDataProvider(data: data as CFData) else { return nil }
        return CGImage(width: ow, height: oh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: ow * 4,
                       space: ImageTools.sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
