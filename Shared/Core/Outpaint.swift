import Foundation

/// A small JSON value, used to build Gradio requests and read Gradio answers (no Foundation-only types, so it is tested on Linux).
public indirect enum JSONValue: Equatable, Codable {
    case null
    case bool(Bool)
    case number(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null }
        else if let b = try? c.decode(Bool.self) { self = .bool(b) }
        else if let n = try? c.decode(Double.self) { self = .number(n) }
        else if let s = try? c.decode(String.self) { self = .string(s) }
        else if let a = try? c.decode([JSONValue].self) { self = .array(a) }
        else if let o = try? c.decode([String: JSONValue].self) { self = .object(o) }
        else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON") }
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .null: try c.encodeNil()
        case .bool(let b): try c.encode(b)
        case .number(let n):
            if n.rounded() == n, abs(n) < 1e15 { try c.encode(Int64(n)) } else { try c.encode(n) }
        case .string(let s): try c.encode(s)
        case .array(let a): try c.encode(a)
        case .object(let o): try c.encode(o)
        }
    }

    public static func parse(_ text: String) -> JSONValue? {
        guard let d = text.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(JSONValue.self, from: d)
    }

    public func encodedString() -> String {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys]
        guard let d = try? e.encode(self), let s = String(data: d, encoding: .utf8) else { return "null" }
        return s
    }

    public subscript(key: String) -> JSONValue? {
        if case .object(let o) = self { return o[key] }
        return nil
    }

    public subscript(index: Int) -> JSONValue? {
        if case .array(let a) = self, index >= 0, index < a.count { return a[index] }
        return nil
    }

    public var stringValue: String? { if case .string(let s) = self { return s }; return nil }
    public var arrayValue: [JSONValue]? { if case .array(let a) = self { return a }; return nil }
    public var objectValue: [String: JSONValue]? { if case .object(let o) = self { return o }; return nil }
}

/// One server-sent event from GET /gradio_api/call/<fn>/<event_id>.
public struct SSEEvent: Equatable {
    public var event: String
    public var data: String
    public init(event: String, data: String) { self.event = event; self.data = data }
}

public enum GradioOutcome: Equatable {
    case complete(JSONValue)
    case error(String)
}

/// Reads the Gradio 4/5/6 "call" stream: lines of "event: X" and "data: Y" (blank lines between events are optional, because
/// line readers often drop them). Events: generating, heartbeat, complete, error.
public struct GradioSSEParser {
    private var event: String = "message"
    private var dataLines: [String] = []
    public private(set) var events: [SSEEvent] = []
    public private(set) var outcome: GradioOutcome?

    public init() {}

    /// Feeds one line (without the newline). Returns the outcome once the stream says complete or error.
    @discardableResult
    public mutating func feed(line raw: String) -> GradioOutcome? {
        let line = raw.hasSuffix("\r") ? String(raw.dropLast()) : raw
        if line.isEmpty { flush(); return outcome }
        if line.hasPrefix(":") { return outcome }   // comment / keep-alive
        if line.hasPrefix("event:") {
            flush()
            event = line.dropFirst(6).trimmingCharacters(in: .whitespaces)
        } else if line.hasPrefix("data:") {
            var v = String(line.dropFirst(5))
            if v.hasPrefix(" ") { v.removeFirst() }
            dataLines.append(v)
            // Gradio puts each event's data on one line; finish the terminal events right away.
            if event == "complete" || event == "error" { flush() }
        }
        return outcome
    }

    public mutating func finish() -> GradioOutcome? { flush(); return outcome }

    private mutating func flush() {
        guard !dataLines.isEmpty else { return }
        let data = dataLines.joined(separator: "\n")
        dataLines = []
        events.append(SSEEvent(event: event, data: data))
        guard outcome == nil else { return }
        switch event {
        case "complete":
            outcome = .complete(JSONValue.parse(data) ?? .string(data))
        case "error":
            outcome = .error(GradioSSEParser.errorMessage(from: data))
        default:
            break
        }
    }

    /// Gradio sends error data as null, a bare string, or {"error": "...", "title": "..."}.
    public static func errorMessage(from data: String) -> String {
        let t = data.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty || t == "null" { return "The AI Space stopped with an error (it may be busy or restarting)." }
        if let j = JSONValue.parse(t) {
            if let s = j.stringValue { return s }
            if let s = j["error"]?.stringValue { return s }
            if let s = j["message"]?.stringValue { return s }
        }
        return t
    }

    /// Whole-text helper (tests, and servers that close the stream at once).
    public static func parse(_ text: String) -> (events: [SSEEvent], outcome: GradioOutcome?) {
        var p = GradioSSEParser()
        for l in text.components(separatedBy: "\n") { p.feed(line: l) }
        _ = p.finish()
        return (p.events, p.outcome)
    }
}

/// The request shape each supported outpaint Space understands.
public enum OutpaintAPIStyle: String, Codable, CaseIterable {
    /// multimodalart/flux-fill-outpaint (FLUX.1 Fill): fn "inpaint", answer [image, mask preview].
    case fluxFill
    /// fffiloni/diffusers-image-outpaint (SDXL + ControlNet Union): fn "infer", answer [(input preview, image)].
    case diffusersOutpaint
    /// hugging-apps/qwen-image-21-outpaint (Qwen-Image 2.1 outpaint LoRA): fn "outpaint", answer [(canvas, image), prompt, seed].
    case qwenOutpaint

    public var function: String {
        switch self {
        case .fluxFill: return "inpaint"
        case .diffusersOutpaint: return "infer"
        case .qwenOutpaint: return "outpaint"
        }
    }

    /// Recognises a Space from its /gradio_api/info named endpoints (for a custom or duplicated Space).
    public static func detect(endpoints: [String]) -> OutpaintAPIStyle? {
        let names = Set(endpoints.map { $0.hasPrefix("/") ? String($0.dropFirst()) : $0 })
        if names.contains("outpaint") { return .qwenOutpaint }
        if names.contains("inpaint") { return .fluxFill }
        if names.contains("infer") { return .diffusersOutpaint }
        return nil
    }

    /// Gradio FileData for an uploaded file path.
    public static func fileData(path: String, name: String = "tile.jpg", mime: String = "image/jpeg") -> JSONValue {
        .object(["path": .string(path), "orig_name": .string(name), "mime_type": .string(mime),
                 "meta": .object(["_type": .string("gradio.FileData")])])
    }

    /// The "data" array for POST /gradio_api/call/<fn>.
    public func payload(file: JSONValue, plan: ExpandPlan, tileWidth: Int, tileHeight: Int, prompt: String = "", seed: Int = 0) -> [JSONValue] {
        switch self {
        case .fluxFill, .diffusersOutpaint:
            // Only the generated sides may be re-painted (6% overlap there, for a seamless join); the other sides stay as sent.
            let steps: Double = self == .fluxFill ? 24 : 8
            return [file, .number(Double(plan.canvasWidth)), .number(Double(plan.canvasHeight)), .number(6), .number(steps),
                    .string("Full"), .number(50), .string(prompt), .string("Middle"),
                    .bool(plan.overlapLeft), .bool(plan.overlapRight), .bool(plan.overlapTop), .bool(plan.overlapBottom)]
        case .qwenOutpaint:
            let f = ExpandMath.sideFractions(tileWidth: tileWidth, tileHeight: tileHeight)
            let layout = String(format: "{\"l\": %.4f, \"t\": %.4f, \"r\": %.4f, \"b\": %.4f}", f.l, f.t, f.r, f.b)
            return [file, .string(layout), .string(prompt), .string("v2"), .number(1024), .number(20), .bool(true),
                    .number(Double(seed)), .bool(true)]
        }
    }

    /// Where the tile sits in this Space's answer, as fractions of the answer.
    public func placedFraction(plan: ExpandPlan, tileWidth: Int, tileHeight: Int) -> Rect {
        switch self {
        case .fluxFill, .diffusersOutpaint: return plan.placedFraction
        case .qwenOutpaint:
            let f = ExpandMath.sideFractions(tileWidth: tileWidth, tileHeight: tileHeight)
            return ExpandMath.placedFraction(l: f.l, t: f.t, r: f.r, b: f.b)
        }
    }

    /// The finished picture's URL (or server path) in a "complete" answer.
    public func outputFile(from data: JSONValue) -> (url: String?, path: String?)? {
        guard let first = data[0] else { return nil }
        let file: JSONValue?
        switch self {
        case .fluxFill: file = first
        case .diffusersOutpaint, .qwenOutpaint:
            // An image slider: (before, after). The answer is the last one.
            if let a = first.arrayValue { file = a.last(where: { $0 != .null }) } else { file = first }
        }
        guard let f = file else { return nil }
        if let s = f.stringValue { return (s.hasPrefix("http") ? s : nil, s.hasPrefix("http") ? nil : s) }
        let url = f["url"]?.stringValue, path = f["path"]?.stringValue
        if url == nil && path == nil { return nil }
        return (url, path)
    }
}

/// One free Gradio Space that can expand pictures.
public struct OutpaintProvider: Equatable, Codable {
    public var id: String
    public var name: String
    /// e.g. https://multimodalart-flux-fill-outpaint.hf.space
    public var baseURL: String
    /// "/gradio_api" for Gradio 5/6, "" for Gradio 4.
    public var apiPrefix: String
    public var style: OutpaintAPIStyle
    public var builtIn: Bool

    public init(id: String, name: String, baseURL: String, apiPrefix: String = "/gradio_api", style: OutpaintAPIStyle, builtIn: Bool) {
        self.id = id; self.name = name; self.baseURL = baseURL; self.apiPrefix = apiPrefix; self.style = style; self.builtIn = builtIn
    }

    public var apiBase: String { baseURL + apiPrefix }
    public var uploadURL: String { apiBase + "/upload" }
    public var callURL: String { apiBase + "/call/" + style.function }
    public func streamURL(eventID: String) -> String { callURL + "/" + eventID }
    /// Absolute URL for a file the Space returned as a server path.
    public func fileURL(path: String) -> String { path.hasPrefix("http") ? path : apiBase + "/file=" + path }
}

public enum OutpaintCatalog {
    /// Verified live on 11 Dec 2026 (see NOTES). All are free ZeroGPU Spaces that answer without an API key.
    public static let flux = OutpaintProvider(id: "multimodalart/flux-fill-outpaint", name: "FLUX.1 Fill Outpaint",
                                              baseURL: "https://multimodalart-flux-fill-outpaint.hf.space", style: .fluxFill, builtIn: true)
    public static let diffusers = OutpaintProvider(id: "fffiloni/diffusers-image-outpaint", name: "Diffusers Image Outpaint (SDXL)",
                                                   baseURL: "https://fffiloni-diffusers-image-outpaint.hf.space", style: .diffusersOutpaint, builtIn: true)
    public static let qwen = OutpaintProvider(id: "hugging-apps/qwen-image-21-outpaint", name: "Qwen-Image 2.1 Outpaint",
                                              baseURL: "https://hugging-apps-qwen-image-21-outpaint.hf.space", style: .qwenOutpaint, builtIn: true)

    /// Turns what a user pastes (a Space page URL, an hf.space URL, or "owner/name") into the Space's base URL.
    public static func normalizeSpaceURL(_ input: String) -> String? {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        while s.hasSuffix("/") { s.removeLast() }
        func host(_ owner: String, _ name: String) -> String {
            let sub = (owner + "-" + name).lowercased().replacingOccurrences(of: "_", with: "-").replacingOccurrences(of: ".", with: "-")
            return "https://" + sub + ".hf.space"
        }
        for prefix in ["https://huggingface.co/spaces/", "http://huggingface.co/spaces/", "huggingface.co/spaces/", "https://hf.co/spaces/"] {
            if s.lowercased().hasPrefix(prefix) {
                let parts = s.dropFirst(prefix.count).split(separator: "/").map(String.init)
                guard parts.count >= 2 else { return nil }
                return host(parts[0], parts[1])
            }
        }
        if s.lowercased().hasPrefix("https://") || s.lowercased().hasPrefix("http://") {
            guard let u = URL(string: s), let h = u.host, let scheme = u.scheme else { return nil }
            var base = scheme + "://" + h
            if let p = u.port { base += ":\(p)" }
            return base
        }
        let parts = s.split(separator: "/").map(String.init)
        if parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty, !s.contains(" ") { return host(parts[0], parts[1]) }
        return nil
    }
}

/// Picks which Space to try next.
public enum ProviderChain {
    /// The order to try: Space #1, Space #2, then the user's own Space (if set), then the remaining built-in Spaces. Spaces that
    /// recently said "quota exceeded" or "busy" are moved to the end (soonest-free first) rather than dropped, because the free
    /// quota refills continuously.
    public static func order(builtIns: [OutpaintProvider], custom: OutpaintProvider?, cooldownUntil: [String: Double], now: Double) -> [OutpaintProvider] {
        var base: [OutpaintProvider] = []
        for (i, p) in builtIns.enumerated() {
            base.append(p)
            if i == 1, let c = custom { base.append(c) }
        }
        if builtIns.count < 2, let c = custom { base.append(c) }
        var seen = Set<String>()
        base = base.filter { seen.insert($0.id).inserted }
        let ready = base.filter { (cooldownUntil[$0.id] ?? 0) <= now }
        let cooling = base.filter { (cooldownUntil[$0.id] ?? 0) > now }.sorted { (cooldownUntil[$0.id] ?? 0) < (cooldownUntil[$1.id] ?? 0) }
        return ready + cooling
    }

    /// True when a Space's error means "out of free quota / too busy right now" (try the next Space, and rest this one a while).
    public static func isQuotaOrBusy(_ message: String) -> Bool {
        let m = message.lowercased()
        return ["quota", "zerogpu", "runs limit", "exceeded", "too many requests", "429", "queue is full", "busy", "no gpu",
                "gpu task aborted", "rate limit"].contains { m.contains($0) }
    }

    /// Seconds to rest a Space after a quota / busy answer.
    public static let cooldownSeconds: Double = 15 * 60
}
