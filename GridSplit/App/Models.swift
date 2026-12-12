import SwiftUI
import UIKit

// FrameMode (AI Expand, Crop, Blur, Color) lives in Shared/Core/ExpandMath.swift so its defaults are unit tested.

enum BackdropChoice: String, CaseIterable, Identifiable, Codable {
    case auto, black, white, custom
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Auto"
        case .black: return "Black"
        case .white: return "White"
        case .custom: return "Custom"
        }
    }
}

enum ExportFormat: String, CaseIterable, Identifiable, Codable {
    case jpeg, heic, png
    var id: String { rawValue }
    var title: String { self == .jpeg ? "JPEG" : (self == .heic ? "HEIC" : "PNG") }
    var fileExtension: String { self == .jpeg ? "jpg" : (self == .heic ? "heic" : "png") }
    var typeIdentifier: String { self == .jpeg ? "public.jpeg" : (self == .heic ? "public.heic" : "public.png") }
}

enum QualityMode: String, CaseIterable, Identifiable, Codable {
    case cleanHD, original
    var id: String { rawValue }
    var title: String { self == .cleanHD ? "Clean HD" : "Original Pixels" }
    var detail: String {
        self == .cleanHD
            ? "Every picture is 1080 × 1920 (9:16). Small tiles are enlarged with the on-device Real-ESRGAN model, which keeps colors exactly as they are and adds no grain. Tiles that are already wide enough are only resized."
            : "Each tile is cut out exactly as it is. No resizing, no enhancing, no filters, saved as lossless PNG at its own size."
    }
}

struct StyleSettings: Codable, Equatable {
    var mode: FrameMode = FrameMode.defaultMode
    /// AI Expand runs by itself as soon as a collage is split (otherwise only when you tap Expand).
    var autoExpand: Bool = true
    var qualityMode: QualityMode = .cleanHD
    var outputWidth: Int = 1080
    var backdrop: BackdropChoice = .auto
    var customR: Double = 0.1
    var customG: Double = 0.1
    var customB: Double = 0.1
    var enhance: Bool = true
    var enhanceStrength: Double = 1.0
    var cleanArtifacts: Bool = false
    var natural: Bool = false
    var naturalStrength: Double = 0.5
    var format: ExportFormat = .jpeg
    var quality: Double = 0.98
    var defaultTrim: Double = 3

    var customColor: Color {
        get { Color(red: customR, green: customG, blue: customB) }
        set {
            let ui = UIColor(newValue)
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            ui.getRed(&r, green: &g, blue: &b, alpha: &a)
            customR = Double(r); customG = Double(g); customB = Double(b)
        }
    }

    private static let key = "gridsplit.style.v3"
    private static let oldKey = "gridsplit.style.v2"

    init() {}

    // Tolerant decoding: settings saved by an older version (missing new fields) keep everything they had.
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = StyleSettings()
        mode = (try? c.decode(FrameMode.self, forKey: .mode)) ?? d.mode
        autoExpand = (try? c.decode(Bool.self, forKey: .autoExpand)) ?? d.autoExpand
        qualityMode = (try? c.decode(QualityMode.self, forKey: .qualityMode)) ?? d.qualityMode
        outputWidth = (try? c.decode(Int.self, forKey: .outputWidth)) ?? d.outputWidth
        backdrop = (try? c.decode(BackdropChoice.self, forKey: .backdrop)) ?? d.backdrop
        customR = (try? c.decode(Double.self, forKey: .customR)) ?? d.customR
        customG = (try? c.decode(Double.self, forKey: .customG)) ?? d.customG
        customB = (try? c.decode(Double.self, forKey: .customB)) ?? d.customB
        enhance = (try? c.decode(Bool.self, forKey: .enhance)) ?? d.enhance
        enhanceStrength = (try? c.decode(Double.self, forKey: .enhanceStrength)) ?? d.enhanceStrength
        cleanArtifacts = (try? c.decode(Bool.self, forKey: .cleanArtifacts)) ?? d.cleanArtifacts
        natural = (try? c.decode(Bool.self, forKey: .natural)) ?? d.natural
        naturalStrength = (try? c.decode(Double.self, forKey: .naturalStrength)) ?? d.naturalStrength
        format = (try? c.decode(ExportFormat.self, forKey: .format)) ?? d.format
        quality = (try? c.decode(Double.self, forKey: .quality)) ?? d.quality
        defaultTrim = (try? c.decode(Double.self, forKey: .defaultTrim)) ?? d.defaultTrim
    }

    static func load() -> StyleSettings {
        if let d = UserDefaults.standard.data(forKey: key), let s = try? JSONDecoder().decode(StyleSettings.self, from: d) {
            var s = s
            if s.mode == .auto { s.mode = FrameMode.defaultMode }
            return s
        }
        // 1.1 settings: keep them, but the old "Auto" framing becomes the new default, AI Expand.
        if let d = UserDefaults.standard.data(forKey: oldKey), var s = try? JSONDecoder().decode(StyleSettings.self, from: d) {
            s.mode = FrameMode.migrated(fromSaved: s.mode.rawValue)
            s.save()
            return s
        }
        return StyleSettings()
    }

    func save() {
        if let d = try? JSONEncoder().encode(self) { UserDefaults.standard.set(d, forKey: StyleSettings.key) }
    }
}

/// Per-tile crop adjustments (Smart Crop only).
struct TileOverride: Equatable {
    var focusX: Double?
    var focusY: Double?
    var zoom: Double = 1
}

/// How the empty sides of an AI Expand picture were filled.
enum FillKind: Equatable {
    /// No fill needed (cropped, blurred, color, or already 9:16).
    case none
    /// Generated by a free AI Space.
    case ai(provider: String)
    /// AI Expand could not run; a soft edge-stretch fill was used and the reason is shown.
    case offline(reason: String)
    /// AI Expand is on but has not been run for this tile yet (preview only).
    case pending
}

/// Face / subject boxes found by Vision, 0...1 inside the tile, top-left origin.
struct SubjectInfo {
    var subject: Rect?
    var face: Rect?
}

struct AlertMessage: Identifiable {
    let id = UUID()
    let title: String
    let text: String
}
