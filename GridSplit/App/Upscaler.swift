import CoreML
import CoreVideo
import CoreGraphics
import Foundation

/// On-device 4x super-resolution with Real-ESRGAN realesr-general-x4v3 (BSD-3-Clause), converted to Core ML at build time.
/// The picture is cut into overlapping 160 px tiles; only the clean centre of each result is kept, so there are no seams.
/// The model's input and output names are read from the model itself (not hard-coded), the first prediction is checked, and if the
/// Neural Engine / GPU path fails the model is reloaded on the CPU. `status` always says what really happened.
final class Upscaler {
    static let shared = Upscaler()

    private var model: MLModel?
    private var inputName = "input", outputName = "output"
    private var tile = 160
    private let pad = 16
    private let scale = 4
    private let lock = NSLock()
    private(set) var status: String = "Not loaded yet"
    private var failedOnce = false

    var isAvailable: Bool { lock.lock(); defer { lock.unlock() }; loadIfNeeded(); return model != nil && !failedOnce }

    private init() {}

    // MARK: Loading

    private func load(_ units: MLComputeUnits) -> MLModel? {
        guard let url = Bundle.main.url(forResource: "RealESRGAN", withExtension: "mlmodelc") else {
            status = "AI model is not inside this build (using standard upscaling)"
            return nil
        }
        let cfg = MLModelConfiguration()
        cfg.computeUnits = units
        do {
            let m = try MLModel(contentsOf: url, configuration: cfg)
            let desc = m.modelDescription
            guard let inp = desc.inputDescriptionsByName.first(where: { $0.value.type == .image }),
                  let out = desc.outputDescriptionsByName.first(where: { $0.value.type == .image }) else {
                status = "AI model has no image input/output"
                return nil
            }
            inputName = inp.key; outputName = out.key
            if let c = inp.value.imageConstraint, c.pixelsWide == c.pixelsHigh, c.pixelsWide >= 64 { tile = c.pixelsWide }
            return m
        } catch {
            status = "AI model could not load: \(error.localizedDescription)"
            return nil
        }
    }

    private func loadIfNeeded() {
        if model == nil, !failedOnce { model = load(.all) }
    }

    /// Runs one real prediction so the Style screen can report whether the AI path works on this phone.
    func selfTest() -> String {
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        guard model != nil else { return status }
        guard let ctx = ImageTools.makeContext(width: 48, height: 48) else { return "AI self-test could not start" }
        ctx.setFillColor(CGColor(red: 0.2, green: 0.5, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 48, height: 48))
        ctx.setFillColor(CGColor(red: 0.9, green: 0.9, blue: 0.8, alpha: 1)); ctx.fill(CGRect(x: 12, y: 12, width: 24, height: 24))
        guard let img = ctx.makeImage() else { return "AI self-test could not start" }
        lock.unlock()
        let ok = upscale(img) != nil
        lock.lock()
        return ok ? "AI upscaler works on this iPhone ✓ (Real-ESRGAN, tested just now)" : status
    }

    // MARK: Upscaling

    /// 4x upscale. Returns nil if the model is missing or anything goes wrong (the caller falls back to Lanczos).
    func upscale(_ image: CGImage, cancelled: () -> Bool = { false }) -> CGImage? {
        guard image.width >= 4, image.height >= 4, image.width * scale * image.height * scale <= 36_000_000 else { return nil }
        lock.lock(); defer { lock.unlock() }
        loadIfNeeded()
        guard model != nil else { return nil }
        if let r = run(image, cancelled: cancelled) { return r }
        if cancelled() { return nil }
        // Retry once on the CPU only (some devices cannot run the model on the Neural Engine / GPU).
        if !failedOnce, let cpu = load(.cpuOnly) {
            model = cpu
            if let r = run(image, cancelled: cancelled) { status = "AI upscaler on (CPU mode)"; return r }
        }
        failedOnce = true
        model = nil
        return nil
    }

    private func run(_ image: CGImage, cancelled: () -> Bool) -> CGImage? {
        guard let model = model else { return nil }
        let w = image.width, h = image.height
        guard w >= 4, h >= 4, w * scale * h * scale <= 36_000_000 else { status = "Picture too large for AI step; used standard upscaling"; return nil }

        guard let sctx = ImageTools.makeContext(width: w, height: h) else { return nil }
        sctx.interpolationQuality = .none
        sctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let sbase = sctx.data else { return nil }
        let src = sbase.assumingMemoryBound(to: UInt8.self)
        let sbpr = sctx.bytesPerRow

        let ow = w * scale, oh = h * scale
        let outBytes = ow * oh * 4
        let out = UnsafeMutablePointer<UInt8>.allocate(capacity: outBytes)
        out.initialize(repeating: 255, count: outBytes)
        var handedOver = false
        defer { if !handedOver { out.deallocate() } }

        var inputBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [kCVPixelBufferCGImageCompatibilityKey: true, kCVPixelBufferCGBitmapContextCompatibilityKey: true]
        guard CVPixelBufferCreate(kCFAllocatorDefault, tile, tile, kCVPixelFormatType_32BGRA, attrs as CFDictionary, &inputBuffer) == kCVReturnSuccess,
              let pb = inputBuffer else { status = "AI step could not allocate memory"; return nil }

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

                let outBuffer: CVPixelBuffer
                do {
                    let provider = try MLDictionaryFeatureProvider(dictionary: [inputName: MLFeatureValue(pixelBuffer: pb)])
                    let result = try model.prediction(from: provider)
                    guard let ob = result.featureValue(for: outputName)?.imageBufferValue else { status = "AI model returned no image"; return nil }
                    outBuffer = ob
                } catch {
                    status = "AI prediction failed: \(error.localizedDescription)"
                    return nil
                }

                CVPixelBufferLockBaseAddress(outBuffer, .readOnly)
                defer { CVPixelBufferUnlockBaseAddress(outBuffer, .readOnly) }
                guard let obase = CVPixelBufferGetBaseAddress(outBuffer) else { return nil }
                let obpr = CVPixelBufferGetBytesPerRow(outBuffer)
                let owid = CVPixelBufferGetWidth(outBuffer), ohei = CVPixelBufferGetHeight(outBuffer)
                guard owid >= tile * scale, ohei >= tile * scale else { status = "AI model output has the wrong size (\(owid)×\(ohei))"; return nil }
                let format = CVPixelBufferGetPixelFormatType(outBuffer)
                let ro: Int, go: Int, bo: Int
                switch format {
                case kCVPixelFormatType_32BGRA: ro = 2; go = 1; bo = 0
                case kCVPixelFormatType_32ARGB: ro = 1; go = 2; bo = 3
                case kCVPixelFormatType_32RGBA: ro = 0; go = 1; bo = 2
                default: status = "AI model output format \(format) is not supported"; return nil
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

        // Hand the buffer to the image without copying it (a copy would double the memory use on the phone).
        guard let provider = CGDataProvider(dataInfo: nil, data: out, size: outBytes, releaseData: { _, data, _ in
            UnsafeMutableRawPointer(mutating: data).deallocate()
        }) else { return nil }
        handedOver = true
        status = "AI upscaler on (Real-ESRGAN, runs on your iPhone)"
        return CGImage(width: ow, height: oh, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: ow * 4,
                       space: ImageTools.sRGB, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.noneSkipLast.rawValue),
                       provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
    }
}
