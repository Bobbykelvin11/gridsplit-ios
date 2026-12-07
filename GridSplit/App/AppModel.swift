import SwiftUI
import Photos
import UniformTypeIdentifiers

final class CancelFlag {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.lock(); defer { lock.unlock() }; return value }
    func set() { lock.lock(); value = true; lock.unlock() }
}

enum ExportDestination { case photos, zip }

@MainActor
final class AppModel: ObservableObject {
    @Published var collages: [Collage] = []
    @Published var style: StyleSettings = StyleSettings.load() {
        didSet { style.save() }
    }
    @Published var exporting = false
    @Published var progress = 0.0
    @Published var status = ""
    @Published var alert: AlertMessage?
    @Published var shareURL: URL?

    private var cancelFlag: CancelFlag?

    var upscalerName: String {
        Upscaler.shared.isAvailable ? "AI upscaler on (Real-ESRGAN, runs on your iPhone)" : "Standard upscaler (Lanczos + gentle sharpen)"
    }

    var totalPictures: Int { collages.reduce(0) { $0 + ($1.detecting ? 0 : $1.selectedCount) } }

    // MARK: Import

    func importFiles(_ items: [(name: String, data: Data)]) {
        for item in items { addCollage(name: item.name, data: item.data) }
    }

    private func addCollage(name: String, data: Data) {
        let trim = style.defaultTrim
        Task {
            let decoded: (CGImage, UIImage)? = await Task.detached(priority: .userInitiated) { () -> (CGImage, UIImage)? in
                guard let cg = ImageTools.decode(data) else { return nil }
                return (cg, ImageTools.previewImage(from: cg))
            }.value
            guard let (cg, preview) = decoded else {
                alert = AlertMessage(title: "Could not open picture", text: "\(name) is not a picture GridSplit can read.")
                return
            }
            let collage = Collage(name: name, image: cg, preview: preview, trim: trim)
            collages.append(collage)
            await detect(collage)
        }
    }

    func detect(_ collage: Collage) async {
        collage.detecting = true
        let image = collage.image
        let result: (GridDetection, Double, Double)? = await Task.detached(priority: .userInitiated) { () -> (GridDetection, Double, Double)? in
            guard let rgb = ImageTools.rgbImage(from: image) else { return nil }
            let d = GridDetector.detect(rgb)
            return (d, Double(image.width) / Double(rgb.width), Double(image.height) / Double(rgb.height))
        }.value
        if let (d, fx, fy) = result {
            collage.layout = d.layout.scaled(fx: fx, fy: fy, toWidth: image.width, height: image.height)
            collage.method = d.method
            collage.gutterColor = d.gutterColor
        }
        collage.manual = false
        collage.resetEdits()
        collage.detecting = false
    }

    func remove(_ collage: Collage) {
        collages.removeAll { $0.id == collage.id }
    }

    // MARK: Export

    func cancelExport() {
        cancelFlag?.set()
        status = "Stopping…"
    }

    func export(to destination: ExportDestination) {
        guard !exporting, totalPictures > 0 else { return }
        exporting = true
        progress = 0
        status = "Starting…"
        let flag = CancelFlag()
        cancelFlag = flag
        let style = self.style
        let work: [(collage: Collage, tile: TileInfo, collageNumber: Int)] = collages.enumerated().flatMap { (ci, c) -> [(collage: Collage, tile: TileInfo, collageNumber: Int)] in
            c.tiles.filter { !c.excluded.contains($0.index) }.map { (collage: c, tile: $0, collageNumber: ci + 1) }
        }
        let overrides: [UUID: [Int: TileOverride]] = Dictionary(uniqueKeysWithValues: collages.map { ($0.id, $0.overrides) })

        Task {
            defer { exporting = false; cancelFlag = nil }
            do {
                var zip: ZipWriter?
                var zipURL: URL?
                var album: PHAssetCollection?
                if destination == .zip {
                    let f = DateFormatter()
                    f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("GridSplit_\(f.string(from: Date())).zip")
                    zip = try ZipWriter(url: url)
                    zipURL = url
                } else {
                    guard await PhotoSaver.requestAccess() else { throw PhotoSaverError.denied }
                    album = await PhotoSaver.album(named: "GridSplit")
                }

                var pending: [(data: Data, format: ExportFormat)] = []
                var saved = 0
                var usedAI = 0
                for (i, item) in work.enumerated() {
                    if flag.isSet { break }
                    status = "Picture \(i + 1) of \(work.count)"
                    let ov = overrides[item.collage.id]?[item.tile.index] ?? TileOverride()
                    let image = item.collage
                    let tile = item.tile
                    let seed = item.collageNumber * 1000 + tile.index
                    let produced: (Data, ExportFormat, Bool)? = await Task.detached(priority: .userInitiated) { () -> (Data, ExportFormat, Bool)? in
                        autoreleasepool { () -> (Data, ExportFormat, Bool)? in
                            guard let cut = ImageTools.cutTile(from: image, tile: tile) else { return nil }
                            var subject: SubjectInfo?
                            if style.mode == .smartCrop, ov.focusX == nil || ov.focusY == nil { subject = SubjectFinder.find(in: cut) }
                            guard let r = Renderer.render(tile: cut, style: style, override: ov, subject: subject, outWidth: style.outputWidth,
                                                          grainSeed: seed, cancelled: { flag.isSet }),
                                  let enc = ImageTools.encode(r.image, format: style.format, quality: style.quality) else { return nil }
                            return (enc.data, enc.format, r.usedAI)
                        }
                    }.value
                    guard let (data, format, ai) = produced else { continue }
                    if ai { usedAI += 1 }
                    if let zip = zip {
                        try zip.add(name: String(format: "GridSplit_%02d_%02d.%@", item.collageNumber, tile.index + 1, format.fileExtension), data: data)
                    } else {
                        pending.append((data, format))
                        if pending.count >= 6 {
                            try await PhotoSaver.save(pending, to: album)
                            saved += pending.count
                            pending.removeAll()
                        }
                    }
                    progress = Double(i + 1) / Double(work.count)
                }
                if flag.isSet {
                    try? zip?.finish()
                    if let u = zipURL { try? FileManager.default.removeItem(at: u) }
                    alert = AlertMessage(title: "Stopped", text: saved > 0 ? "\(saved) pictures were already saved to Photos." : "Nothing was saved.")
                    return
                }
                if let zip = zip, let url = zipURL {
                    try zip.finish()
                    shareURL = url
                } else {
                    try await PhotoSaver.save(pending, to: album)
                    saved += pending.count
                    let enhanced = usedAI > 0 ? " Upscaled with the on-device AI model." : ""
                    alert = AlertMessage(title: "Saved to Photos", text: "\(saved) pictures are in the GridSplit album.\(enhanced)")
                }
            } catch {
                alert = AlertMessage(title: "Export stopped", text: error.localizedDescription)
            }
        }
    }
}
