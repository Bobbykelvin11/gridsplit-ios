import SwiftUI
import UIKit

enum FrameMode: String, CaseIterable, Identifiable, Codable {
    case auto, smartCrop, fitBlur, fitColor
    var id: String { rawValue }
    var title: String {
        switch self {
        case .auto: return "Auto"
        case .smartCrop: return "Smart Crop"
        case .fitBlur: return "Fit + Blur"
        case .fitColor: return "Fit + Color"
        }
    }
    var shortTitle: String {
        switch self {
        case .auto: return "Auto"
        case .smartCrop: return "Crop"
        case .fitBlur: return "Blur"
        case .fitColor: return "Color"
        }
    }
    var detail: String {
        switch self {
        case .auto: return "Keeps the whole picture. Tiles close to 9:16 fill the frame; tall or wide tiles are shown complete on a soft blurred backdrop, so nobody is cut off."
        case .smartCrop: return "Fills the whole 9:16 frame and keeps the person or subject in view."
        case .fitBlur: return "Shows the whole picture with a soft blurred copy of it behind."
        case .fitColor: return "Shows the whole picture on a solid color."
        }
    }
}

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
    var mode: FrameMode = .auto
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

    private static let key = "gridsplit.style.v2"

    static func load() -> StyleSettings {
        if let d = UserDefaults.standard.data(forKey: key), let s = try? JSONDecoder().decode(StyleSettings.self, from: d) { return s }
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
