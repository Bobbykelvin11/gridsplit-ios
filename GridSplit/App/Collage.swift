import SwiftUI
import UIKit

/// One imported collage picture with its detected (or manually edited) grid.
final class Collage: ObservableObject, Identifiable {
    let id = UUID()
    let name: String
    let image: CGImage
    let preview: UIImage

    @Published var layout: GridLayout
    @Published var method: DetectionMethod = .none
    @Published var gutterColor: RGB?
    @Published var detecting = true
    @Published var manual = false
    @Published var trim: Double
    @Published var excluded: Set<Int> = []
    @Published var overrides: [Int: TileOverride] = [:]
    @Published var outputs: [Int: TileOutput] = [:]
    @Published var failures: [Int: TileFailure] = [:]
    /// AI Expand "Regenerate" counter per tile (a new number = a new variation).
    @Published var variations: [Int: Int] = [:]

    init(name: String, image: CGImage, preview: UIImage, trim: Double) {
        self.name = name
        self.image = image
        self.preview = preview
        self.trim = trim
        self.layout = GridLayout.uniform(width: image.width, height: image.height, rows: 1, columns: 1)
    }

    var tiles: [TileInfo] { layout.tiles(trim: trim) }
    var selectedCount: Int { max(0, layout.tileCount - excluded.filter { $0 < layout.tileCount }.count) }

    var summary: String {
        if detecting { return "Looking for the grid…" }
        return "\(layout.rows) × \(layout.columns) · \(selectedCount) of \(layout.tileCount) tiles selected"
    }

    var detectionNote: String {
        if manual { return "Grid set by you. Drag the lines to fine-tune." }
        switch method {
        case .gutters: return "Found the gutters between the pictures."
        case .edges: return "No gutters, so the split lines follow the picture edges."
        case .none: return "No grid lines found. Tap a grid size at the top (for example 3 × 6) to split it."
        }
    }

    func resetEdits() {
        excluded = []
        overrides = [:]
        outputs = [:]
        failures = [:]
        variations = [:]
    }

    func setGrid(rows: Int, columns: Int) {
        layout = layout.resized(rows: min(max(rows, 1), 20), columns: min(max(columns, 1), 20))
        method = .none
        manual = true
        resetEdits()
    }

    func toggle(_ index: Int) {
        if excluded.contains(index) { excluded.remove(index) } else { excluded.insert(index) }
    }
}

/// A finished picture, kept ready to save. `key` says which grid, crop and style it was made with.
struct TileOutput {
    var key: String
    var thumb: UIImage
    var data: Data
    var format: ExportFormat
    var usedAI: Bool
    var width: Int
    var height: Int
    var fill: FillKind = .none
}

struct TileFailure {
    var key: String
    var text: String
}
