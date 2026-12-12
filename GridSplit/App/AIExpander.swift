import CoreGraphics
import Foundation
import ImageIO
import Security

/// AI Expand: sends one tile to a free Hugging Face Gradio Space, which paints new background on the empty sides of a 9:16 canvas.
/// Only the generated sides are used later: the app puts the exact original tile back on top (see Renderer.renderExpanded).
///
/// Protocol (Gradio 4/5/6, verified live 11 Dec 2026):
///   POST {space}/gradio_api/upload (multipart "files")       -> ["/tmp/gradio/.../tile.jpg"]
///   POST {space}/gradio_api/call/{fn}  {"data": [...]}        -> {"event_id": "..."}
///   GET  {space}/gradio_api/call/{fn}/{event_id}  (SSE)       -> event: complete / data: [{"url": ".../file=...webp", ...}]
///   GET  the returned file URL                                -> the expanded picture
/// Fallback: Space #1 -> Space #2 -> your own Space (Style settings) -> Space #3. Spaces that answer "quota exceeded" rest 15 minutes.
/// A free Hugging Face token (optional, kept in the Keychain) is sent to the Spaces, which gives your own free daily GPU quota.
final class AIExpander {
    static let shared = AIExpander()

    struct Result {
        var imageData: Data
        var image: CGImage
        var provider: OutpaintProvider
        var placedFraction: Rect
        var seconds: Double
    }

    enum ExpandError: LocalizedError {
        case offline
        case allBusy(String)
        case failed(String)
        var errorDescription: String? {
            switch self {
            case .offline:
                return "You're offline, so AI Expand can't run. Connect to the internet and tap Retry."
            case .allBusy(let detail):
                return "The free AI Spaces are busy or your free daily AI quota is used up (\(detail)). It refills over the day: tap Retry in a few minutes, or add a free Hugging Face token in Style → AI Expand for more."
            case .failed(let detail):
                return "AI Expand didn't work this time: \(detail). Tap Retry."
            }
        }
    }

    private let lock = NSLock()
    private var cooldown: [String: Double] = [:]
    private var lastStatus = "Ready. Free AI Spaces: FLUX.1 Fill → SDXL Outpaint → Qwen-Image Outpaint."
    private var detectedCustom: OutpaintProvider?

    private let session: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 240
        c.httpAdditionalHeaders = ["User-Agent": "GridSplit/1.2 (iOS)"]
        return URLSession(configuration: c)
    }()

    private func withLock<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }
    var status: String { withLock { lastStatus } }
    private func setStatus(_ s: String) { withLock { lastStatus = s } }

    // MARK: Settings

    static let customURLKey = "gridsplit.aiexpand.customSpace"

    var customSpaceURL: String {
        get { UserDefaults.standard.string(forKey: AIExpander.customURLKey) ?? "" }
        set {
            UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: AIExpander.customURLKey)
            withLock { detectedCustom = nil }
        }
    }

    var hasToken: Bool { !(Keychain.read() ?? "").isEmpty }
    func setToken(_ token: String) {
        let t = token.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { Keychain.delete() } else { Keychain.save(t) }
    }

    var builtIns: [OutpaintProvider] { [OutpaintCatalog.flux, OutpaintCatalog.diffusers, OutpaintCatalog.qwen] }

    // MARK: Expand

    /// Expands one tile to 9:16. Tries each Space in turn; throws a clear, user-facing error if none can do it.
    func expand(tile: CGImage, onProgress: @escaping (String) -> Void = { _ in }) async throws -> Result {
        let plan = ExpandMath.plan(tileWidth: tile.width, tileHeight: tile.height)
        guard plan.direction != .none else { throw ExpandError.failed("this picture is already 9:16") }
        guard let jpeg = encodeForUpload(tile, plan: plan) else { throw ExpandError.failed("the picture could not be prepared") }
        let token = Keychain.read()
        let custom = await customProvider(token: token)
        let now = Date().timeIntervalSince1970
        let cooling = withLock { cooldown }
        let order = ProviderChain.order(builtIns: builtIns, custom: custom, cooldownUntil: cooling, now: now)
        var problems: [String] = []
        var sawQuota = false
        for p in order {
            onProgress("Expanding to 9:16 with \(p.name)…")
            // One retry per Space for flaky answers (a Space with several replicas can lose an upload between them).
            for attempt in 0..<2 {
                let t0 = Date()
                do {
                    let (data, image) = try await run(provider: p, jpeg: jpeg, plan: plan, tileWidth: tile.width, tileHeight: tile.height, token: token)
                    let secs = Date().timeIntervalSince(t0)
                    setStatus("Working ✓ — last picture made by \(p.name) in \(Int(secs.rounded())) s")
                    return Result(imageData: data, image: image, provider: p,
                                  placedFraction: p.style.placedFraction(plan: plan, tileWidth: tile.width, tileHeight: tile.height), seconds: secs)
                } catch let e as URLError where [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(e.code) {
                    setStatus("Offline — connect to the internet to use AI Expand")
                    throw ExpandError.offline
                } catch {
                    let msg: String
                    if case ExpandError.failed(let d) = error { msg = d } else { msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription }
                    if ProviderChain.isQuotaOrBusy(msg) {
                        sawQuota = true
                        withLock { cooldown[p.id] = Date().timeIntervalSince1970 + ProviderChain.cooldownSeconds }
                        problems.append("\(p.name): quota/busy")
                        break
                    }
                    if attempt == 1 { problems.append("\(p.name): \(msg)") }
                }
            }
        }
        let detail = problems.joined(separator: "; ")
        setStatus("Not working right now — \(detail)")
        if sawQuota && problems.allSatisfy({ $0.hasSuffix("quota/busy") }) { throw ExpandError.allBusy("every Space said its free quota is used up") }
        throw sawQuota ? ExpandError.allBusy(detail) : ExpandError.failed(detail.isEmpty ? "no AI Space answered" : detail)
    }

    /// The whole Gradio round trip with one Space.
    private func run(provider p: OutpaintProvider, jpeg: Data, plan: ExpandPlan, tileWidth: Int, tileHeight: Int, token: String?) async throws -> (Data, CGImage) {
        // 1. Upload.
        let boundary = "GridSplit-\(UUID().uuidString)"
        var up = request(p.uploadURL, token: token)
        up.httpMethod = "POST"
        up.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        var body = Data()
        body.append("--\(boundary)\r\nContent-Disposition: form-data; name=\"files\"; filename=\"tile.jpg\"\r\nContent-Type: image/jpeg\r\n\r\n".data(using: .utf8)!)
        body.append(jpeg)
        body.append("\r\n--\(boundary)--\r\n".data(using: .utf8)!)
        let (upData, upResp) = try await session.upload(for: up, from: body)
        try check(upResp, upData, step: "upload")
        guard let paths = JSONValue.parse(String(decoding: upData, as: UTF8.self))?.arrayValue, let path = paths.first?.stringValue else {
            throw ExpandError.failed("the Space did not accept the picture")
        }

        // 2. Start the job.
        let payload = p.style.payload(file: OutpaintAPIStyle.fileData(path: path), plan: plan, tileWidth: tileWidth, tileHeight: tileHeight,
                                      seed: Int.random(in: 0..<2_000_000_000))
        var call = request(p.callURL, token: token)
        call.httpMethod = "POST"
        call.setValue("application/json", forHTTPHeaderField: "Content-Type")
        call.httpBody = JSONValue.object(["data": .array(payload)]).encodedString().data(using: .utf8)
        let (callData, callResp) = try await session.data(for: call)
        try check(callResp, callData, step: "start")
        guard let eventID = JSONValue.parse(String(decoding: callData, as: UTF8.self))?["event_id"]?.stringValue else {
            throw ExpandError.failed("the Space did not start the job")
        }

        // 3. Wait for the result (server-sent events).
        var stream = request(p.streamURL(eventID: eventID), token: token)
        stream.timeoutInterval = 240
        stream.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        let (bytes, streamResp) = try await session.bytes(for: stream)
        try check(streamResp, nil, step: "result")
        var parser = GradioSSEParser()
        var outcome: GradioOutcome?
        for try await line in bytes.lines {
            if let o = parser.feed(line: line) { outcome = o; break }
        }
        if outcome == nil { outcome = parser.finish() }
        guard let result = outcome else { throw ExpandError.failed("the Space closed the connection without a picture") }
        let data: JSONValue
        switch result {
        case .error(let m): throw ExpandError.failed(m)
        case .complete(let d): data = d
        }
        guard let file = p.style.outputFile(from: data), let urlString = file.url ?? file.path.map(p.fileURL) else {
            throw ExpandError.failed("the Space answered without a picture")
        }

        // 4. Download the picture (WebP / PNG / JPEG; ImageIO reads all of them).
        let (imgData, imgResp) = try await session.data(for: request(urlString, token: token))
        try check(imgResp, imgData, step: "download")
        guard let src = CGImageSourceCreateWithData(imgData as CFData, nil), let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else {
            throw ExpandError.failed("the picture from the Space could not be read")
        }
        guard cg.width >= 64, cg.height >= 64 else { throw ExpandError.failed("the Space returned an empty picture") }
        return (imgData, cg)
    }

    private func request(_ url: String, token: String?) -> URLRequest {
        var r = URLRequest(url: URL(string: url) ?? URL(string: "https://huggingface.co")!)
        if let t = token, !t.isEmpty { r.setValue("Bearer \(t)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private func check(_ resp: URLResponse, _ data: Data?, step: String) throws {
        guard let h = resp as? HTTPURLResponse else { return }
        guard (200..<300).contains(h.statusCode) else {
            let text = data.map { String(decoding: $0.prefix(300), as: UTF8.self) } ?? ""
            if h.statusCode == 429 { throw ExpandError.failed("429 too many requests") }
            if h.statusCode == 401 || h.statusCode == 403 { throw ExpandError.failed("the Space refused access (\(h.statusCode)); check your Hugging Face token") }
            throw ExpandError.failed("\(step) failed with HTTP \(h.statusCode) \(text)")
        }
    }

    /// The Space resizes the picture to fit 720 x 1280 anyway, so only that much is sent (a smaller, faster upload).
    private func encodeForUpload(_ tile: CGImage, plan: ExpandPlan) -> Data? {
        let s = min(1.0, Double(plan.placed.height) / Double(tile.height), Double(plan.placed.width) / Double(tile.width))
        var img = tile
        if s < 0.98, let r = Renderer.lanczos(tile, scale: s) { img = r }
        return ImageTools.encode(img, format: .jpeg, quality: 0.93)?.data
    }

    // MARK: Custom Space

    /// The user's own (or duplicated) Space: its API style is read from /gradio_api/info.
    private func customProvider(token: String?) async -> OutpaintProvider? {
        guard let base = OutpaintCatalog.normalizeSpaceURL(customSpaceURL) else { return nil }
        let cached = withLock { detectedCustom }
        if let c = cached, c.baseURL == base { return c }
        for prefix in ["/gradio_api", ""] {
            guard let (d, r) = try? await session.data(for: request(base + prefix + "/info", token: token)),
                  (r as? HTTPURLResponse)?.statusCode == 200,
                  let named = JSONValue.parse(String(decoding: d, as: UTF8.self))?["named_endpoints"]?.objectValue,
                  let style = OutpaintAPIStyle.detect(endpoints: Array(named.keys)) else { continue }
            let p = OutpaintProvider(id: "custom:" + base, name: "Your Space", baseURL: base, apiPrefix: prefix, style: style, builtIn: false)
            withLock { detectedCustom = p }
            return p
        }
        return nil
    }

    // MARK: Self test

    /// Runs one real AI Expand on a small built-in test picture (narrow, so the sides must be generated).
    func selfTest() async -> String {
        guard let ctx = ImageTools.makeContext(width: 240, height: 750) else { return "Test could not start" }
        for y in 0..<750 {
            let t = CGFloat(y) / 750
            ctx.setFillColor(CGColor(red: 0.45 + 0.4 * t, green: 0.62 - 0.2 * t, blue: 0.85, alpha: 1))
            ctx.fill(CGRect(x: 0, y: 749 - y, width: 240, height: 1))
        }
        ctx.setFillColor(CGColor(red: 0.35, green: 0.55, blue: 0.27, alpha: 1)); ctx.fill(CGRect(x: 0, y: 0, width: 240, height: 220))
        ctx.setFillColor(CGColor(red: 0.8, green: 0.15, blue: 0.22, alpha: 1)); ctx.fill(CGRect(x: 80, y: 220, width: 80, height: 330))
        guard let img = ctx.makeImage() else { return "Test could not start" }
        do {
            let r = try await expand(tile: img)
            return "AI Expand works ✓ \(r.provider.name) made a \(r.image.width)×\(r.image.height) picture in \(Int(r.seconds.rounded())) s (tested just now)."
        } catch {
            return (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
        }
    }
}

/// The optional Hugging Face token, kept in the iOS Keychain (this device only).
enum Keychain {
    private static let service = "com.bobbymedia.gridsplit.hf-token"
    private static let account = "huggingface"

    static func save(_ value: String) {
        delete()
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecValueData as String: Data(value.utf8),
                                kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        SecItemAdd(q as CFDictionary, nil)
    }

    static func read() -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: account, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func delete() {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: account]
        SecItemDelete(q as CFDictionary)
    }
}
