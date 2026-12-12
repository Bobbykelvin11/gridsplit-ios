import SwiftUI
import ImageIO
import Photos
import PhotosUI
import UniformTypeIdentifiers

enum ExportDestination { case photos, zip }

enum GridChoice: Hashable {
    case auto
    case fixed(rows: Int, columns: Int)
}

struct Banner: Identifiable {
    let id = UUID()
    let text: String
    let isError: Bool
}

enum ImportError: LocalizedError {
    case unreadable(String)
    var errorDescription: String? {
        switch self { case .unreadable(let s): return s }
    }
}

@MainActor
final class AppModel: ObservableObject {
    @Published var collages: [Collage] = []
    @Published var style: StyleSettings = StyleSettings.load() {
        didSet { style.save(); refreshSoon() }
    }
    @Published var gridChoice: GridChoice = .auto

    // Import / work state
    @Published var importing = false
    @Published var importText = ""
    @Published var working = false
    @Published var workDone = 0
    @Published var workTotal = 0
    @Published var banner: Banner?

    // Export state
    @Published var exporting = false
    @Published var progress = 0.0
    @Published var status = ""
    @Published var alert: AlertMessage?
    @Published var shareURL: URL?

    // AI Expand state, per tile variation (see expandKey)
    enum ExpandState: Equatable {
        case running(String)
        case failed(String)
        case done(provider: String, seconds: Double)
    }
    struct ExpandedPicture {
        var data: Data
        var placedFraction: Rect
        var provider: String
    }
    @Published var expandStates: [String: ExpandState] = [:]
    @Published var expandStatusText = ""
    private var expandCache: [String: ExpandedPicture] = [:]
    private var expandRequested: Set<String> = []
    private var lastExpandError = ""

    private var pumping = false
    private var refreshTask: Task<Void, Never>?

    var upscalerName: String { Upscaler.shared.status }

    // MARK: Counts

    func key(for collage: Collage, tile: TileInfo) -> String {
        let ov = collage.overrides[tile.index] ?? TileOverride()
        let r = ImageTools.integerRect(tile.rect)
        let g = collage.gutterColor.map { "\(Int($0.r)),\(Int($0.g)),\(Int($0.b))" } ?? "-"
        var k = "\(r.x),\(r.y),\(r.width),\(r.height)|\(ov.focusX ?? -1),\(ov.focusY ?? -1),\(ov.zoom)|\(g)|\(style)"
        if needsAI(collage, tile) { k += "|ex:" + expandToken(collage, tile) }
        return k
    }

    // MARK: AI Expand

    /// True when this tile is framed with AI Expand and is not already (within 5% of) 9:16.
    func needsAI(_ collage: Collage, _ tile: TileInfo) -> Bool {
        guard style.qualityMode == .cleanHD, style.mode == .aiExpand else { return false }
        let r = ImageTools.integerRect(tile.rect)
        return ExpandMath.needsExpand(width: r.width, height: r.height)
    }

    func expandKey(_ collage: Collage, _ tile: TileInfo) -> String {
        let r = ImageTools.integerRect(tile.rect)
        let g = collage.gutterColor.map { "\(Int($0.r)),\(Int($0.g)),\(Int($0.b))" } ?? "-"
        return "\(collage.id)|\(r.x),\(r.y),\(r.width),\(r.height)|\(g)|v\(collage.variations[tile.index] ?? 0)"
    }

    private func wantsExpand(_ ek: String) -> Bool { style.autoExpand || expandRequested.contains(ek) }

    private func expandToken(_ collage: Collage, _ tile: TileInfo) -> String {
        let ek = expandKey(collage, tile)
        if let c = expandCache[ek] { return "ok:" + c.provider }
        if case .failed? = expandStates[ek] { return "fail" }
        return wantsExpand(ek) ? "want" : "pend"
    }

    func expandState(_ collage: Collage, index: Int) -> ExpandState? {
        guard let t = collage.tiles.first(where: { $0.index == index }) else { return nil }
        return expandStates[expandKey(collage, t)]
    }

    func isExpanded(_ collage: Collage, index: Int) -> Bool {
        guard let t = collage.tiles.first(where: { $0.index == index }) else { return false }
        return expandCache[expandKey(collage, t)] != nil
    }

    /// The generated picture for the tile's current variation (for the live preview).
    func expansion(_ collage: Collage, index: Int) -> Renderer.Expansion? {
        guard let t = collage.tiles.first(where: { $0.index == index }), let c = expandCache[expandKey(collage, t)] else { return nil }
        return Renderer.Expansion(image: AppModel.decodeImage(c.data), placedFraction: c.placedFraction)
    }

    nonisolated static func decodeImage(_ data: Data) -> CGImage? {
        guard let src = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(src, 0, nil)
    }

    /// Expand (or retry) one tile now.
    func expandTile(_ collage: Collage, index: Int) {
        guard let t = collage.tiles.first(where: { $0.index == index }) else { return }
        let ek = expandKey(collage, t)
        if case .failed? = expandStates[ek] { expandStates[ek] = nil }
        expandRequested.insert(ek)
        refresh()
    }

    /// Another AI variation of the sides (the original tile stays exactly the same).
    func regenerate(_ collage: Collage, index: Int) {
        guard let t = collage.tiles.first(where: { $0.index == index }) else { return }
        let old = expandKey(collage, t)
        expandCache[old] = nil
        expandStates[old] = nil
        collage.variations[index] = (collage.variations[index] ?? 0) + 1
        expandRequested.insert(expandKey(collage, t))
        objectWillChange.send()
        refresh()
    }

    /// Tiles that still need the AI (not expanded yet, or failed).
    func tilesAwaitingExpand() -> [(Collage, TileInfo)] {
        var out: [(Collage, TileInfo)] = []
        for c in collages where !c.detecting {
            for t in includedTiles(c) where needsAI(c, t) && expandCache[expandKey(c, t)] == nil { out.append((c, t)) }
        }
        return out
    }

    private func runExpand(collage: Collage, tile: TileInfo, ek: String) async {
        let image = collage.image, gutter = collage.gutterColor
        guard let cut = await Task.detached(priority: .userInitiated, operation: { ImageTools.cutTile(image: image, gutter: gutter, tile: tile) }).value else {
            expandStates[ek] = .failed("the tile is too small to cut out")
            return
        }
        expandStates[ek] = .running("Expanding to 9:16…")
        expandStatusText = "Expanding picture \(tile.index + 1) to 9:16…"
        objectWillChange.send()
        do {
            let r = try await AIExpander.shared.expand(tile: cut) { [weak self] text in
                Task { @MainActor in
                    guard let self = self else { return }
                    if case .running? = self.expandStates[ek] { self.expandStates[ek] = .running(text) }
                    self.expandStatusText = "Picture \(tile.index + 1): \(text)"
                }
            }
            expandCache[ek] = ExpandedPicture(data: r.imageData, placedFraction: r.placedFraction, provider: r.provider.name)
            expandStates[ek] = .done(provider: r.provider.name, seconds: r.seconds)
        } catch {
            let msg = (error as? LocalizedError)?.errorDescription ?? error.localizedDescription
            expandStates[ek] = .failed(msg)
            if msg != lastExpandError || banner == nil {
                lastExpandError = msg
                showError("AI Expand: picture \(tile.index + 1) of \(collage.name) — \(msg)")
            }
        }
        expandRequested.remove(ek)
        expandStatusText = ""
        objectWillChange.send()
    }

    /// "Expand & Save All": runs AI Expand on every tile that still needs it, then saves everything to Photos.
    func expandAndSaveAll() {
        let todo = tilesAwaitingExpand()
        guard !todo.isEmpty else { export(to: .photos); return }
        for (c, t) in todo {
            let ek = expandKey(c, t)
            if case .failed? = expandStates[ek] { expandStates[ek] = nil }
            expandRequested.insert(ek)
        }
        refresh()
        Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            while working || pumping { try? await Task.sleep(nanoseconds: 300_000_000) }
            export(to: .photos)
        }
    }

    func includedTiles(_ c: Collage) -> [TileInfo] { c.tiles.filter { !c.excluded.contains($0.index) } }

    /// Pictures that are finished and current.
    var readyItems: [(name: String, output: TileOutput)] {
        var out: [(String, TileOutput)] = []
        for (ci, c) in collages.enumerated() where !c.detecting {
            for t in includedTiles(c) {
                if let o = c.outputs[t.index], o.key == key(for: c, tile: t) {
                    out.append((String(format: "GridSplit_%02d_%02d.%@", ci + 1, t.index + 1, o.format.fileExtension), o))
                }
            }
        }
        return out
    }

    var totalPictures: Int { collages.reduce(0) { $0 + ($1.detecting ? 0 : includedTiles($1).count) } }

    // MARK: Import

    func showError(_ text: String) { banner = Banner(text: text, isError: true) }
    func showInfo(_ text: String) { banner = Banner(text: text, isError: false) }

    /// Photos picker: loads every chosen photo (HEIC, JPEG, PNG, iCloud originals) and separates it right away.
    func importPhotos(_ items: [PhotosPickerItem]) async {
        guard !items.isEmpty else { return }
        importing = true
        banner = nil
        var list: [(String, Data)] = []
        var problems: [String] = []
        for (i, item) in items.enumerated() {
            importText = items.count == 1 ? "Loading your photo…" : "Loading photo \(i + 1) of \(items.count)…"
            do {
                if let data = try await item.loadTransferable(type: Data.self), !data.isEmpty {
                    list.append(("Collage \(collages.count + list.count + 1)", data))
                } else {
                    problems.append("Photo \(i + 1) could not be loaded. If it is stored in iCloud, check your connection and try again.")
                }
            } catch {
                problems.append("Photo \(i + 1) could not be loaded: \(error.localizedDescription)")
            }
        }
        await ingest(list, problems: problems)
    }

    /// Files picker.
    func importFiles(_ result: Result<[URL], Error>) async {
        switch result {
        case .failure(let error):
            showError("Could not open the file: \(error.localizedDescription)")
        case .success(let urls):
            guard !urls.isEmpty else { return }
            importing = true
            banner = nil
            var list: [(String, Data)] = []
            var problems: [String] = []
            for (i, url) in urls.enumerated() {
                importText = urls.count == 1 ? "Opening file…" : "Opening file \(i + 1) of \(urls.count)…"
                let name = url.deletingPathExtension().lastPathComponent
                let read: Result<Data, Error> = await Task.detached(priority: .userInitiated) { Result { try AppModel.readFile(url) } }.value
                switch read {
                case .success(let d): list.append((name.isEmpty ? "Collage \(collages.count + list.count + 1)" : name, d))
                case .failure(let e): problems.append("\(url.lastPathComponent) could not be read: \(e.localizedDescription)")
                }
            }
            await ingest(list, problems: problems)
        }
    }

    nonisolated static func readFile(_ url: URL) throws -> Data {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        var coordinationError: NSError?
        var result: Result<Data, Error> = .failure(ImportError.unreadable("The file could not be read."))
        // Coordinated read: also downloads a file that only lives in iCloud Drive.
        NSFileCoordinator().coordinate(readingItemAt: url, options: [], error: &coordinationError) { readURL in
            result = Result { try Data(contentsOf: readURL) }
        }
        if let e = coordinationError { throw e }
        return try result.get()
    }

    private func ingest(_ list: [(String, Data)], problems: [String]) async {
        var problems = problems
        for (i, item) in list.enumerated() {
            importText = list.count == 1 ? "Finding the grid…" : "Finding the grid in \(i + 1) of \(list.count)…"
            let decoded: (CGImage, UIImage)? = await Task.detached(priority: .userInitiated) { () -> (CGImage, UIImage)? in
                guard let cg = ImageTools.decode(item.1) else { return nil }
                return (cg, ImageTools.previewImage(from: cg))
            }.value
            guard let (cg, preview) = decoded else {
                problems.append("\(item.0) is not a picture GridSplit can read.")
                continue
            }
            let collage = Collage(name: item.0, image: cg, preview: preview, trim: style.defaultTrim)
            collages.append(collage)
            await detect(collage)
            if collage.layout.tileCount == 1 {
                problems.append("No grid lines were found in \(item.0). Tap a grid size at the top (3 × 6, 3 × 3 …) to split it.")
            }
        }
        importing = false
        importText = ""
        if list.isEmpty || !problems.isEmpty {
            let onlyHints = !list.isEmpty && problems.allSatisfy { $0.hasPrefix("No grid lines") }
            banner = Banner(text: problems.isEmpty ? "Nothing was imported." : problems.joined(separator: "\n"), isError: !onlyHints)
        }
        refresh()
    }

    // MARK: Grid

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
        } else {
            showError("Could not analyse \(collage.name).")
        }
        collage.manual = false
        collage.resetEdits()
        collage.detecting = false
        objectWillChange.send()
        refresh()
    }

    func apply(_ choice: GridChoice) async {
        gridChoice = choice
        for c in collages {
            switch choice {
            case .auto:
                await detect(c)
            case .fixed(let rows, let columns):
                c.detecting = true
                let image = c.image
                let result: (GridDetection, Double, Double)? = await Task.detached(priority: .userInitiated) { () -> (GridDetection, Double, Double)? in
                    guard let rgb = ImageTools.rgbImage(from: image) else { return nil }
                    let d = GridDetector.fixedGrid(rgb, rows: rows, columns: columns)
                    return (d, Double(image.width) / Double(rgb.width), Double(image.height) / Double(rgb.height))
                }.value
                if let (d, fx, fy) = result {
                    c.layout = d.layout.scaled(fx: fx, fy: fy, toWidth: image.width, height: image.height)
                    c.method = d.method
                    c.gutterColor = d.gutterColor
                }
                c.manual = true
                c.resetEdits()
                c.detecting = false
                objectWillChange.send()
                refresh()
            }
        }
    }

    func remove(_ collage: Collage) {
        collages.removeAll { $0.id == collage.id }
        refresh()
    }

    func startOver() {
        collages = []
        banner = nil
        gridChoice = .auto
        workTotal = 0; workDone = 0; working = false
        expandCache = [:]; expandStates = [:]; expandRequested = []; expandStatusText = ""
    }

    func toggle(_ collage: Collage, _ index: Int) {
        collage.toggle(index)
        objectWillChange.send()
        refresh()
    }

    // MARK: Making the pictures

    private struct Job {
        var collage: Collage
        var tile: TileInfo
        var key: String
    }

    private func nextJob() -> Job? {
        for c in collages where !c.detecting {
            for t in includedTiles(c) {
                let k = key(for: c, tile: t)
                if c.outputs[t.index]?.key == k || c.failures[t.index]?.key == k { continue }
                return Job(collage: c, tile: t, key: k)
            }
        }
        return nil
    }

    private func pendingCount() -> Int {
        var n = 0
        for c in collages where !c.detecting {
            for t in includedTiles(c) {
                let k = key(for: c, tile: t)
                if c.outputs[t.index]?.key != k && c.failures[t.index]?.key != k { n += 1 }
            }
        }
        return n
    }

    func refreshSoon() {
        refreshTask?.cancel()
        refreshTask = Task {
            try? await Task.sleep(nanoseconds: 500_000_000)
            if !Task.isCancelled { refresh() }
        }
    }

    /// Makes every picture that is missing or out of date (grid, crop or style changed), one after another.
    func refresh() {
        objectWillChange.send()
        guard !pumping else { return }
        pumping = true
        working = true
        Task { await pumpLoop() }
    }

    private func pumpLoop() async {
        let total = totalPictures
        workTotal = total
        while let job = nextJob() {
            workDone = max(0, workTotal - pendingCount())
            // AI Expand first (network); the key then changes and the picture is made on the next turn of the loop.
            if needsAI(job.collage, job.tile) {
                let ek = expandKey(job.collage, job.tile)
                var failed = false
                if case .failed? = expandStates[ek] { failed = true }
                if expandCache[ek] == nil, !failed, wantsExpand(ek) {
                    await runExpand(collage: job.collage, tile: job.tile, ek: ek)
                    continue
                }
            }
            var expansion: Renderer.Expansion?
            var fill: FillKind = .none
            if needsAI(job.collage, job.tile) {
                let ek = expandKey(job.collage, job.tile)
                if let c = expandCache[ek] {
                    expansion = Renderer.Expansion(image: AppModel.decodeImage(c.data), placedFraction: c.placedFraction)
                    fill = .ai(provider: c.provider)
                } else if case .failed(let m)? = expandStates[ek] {
                    expansion = Renderer.Expansion(image: nil, placedFraction: Rect(x: 0, y: 0, width: 1, height: 1))
                    fill = .offline(reason: m)
                } else {
                    fill = .pending
                }
            }
            let style = self.style
            let image = job.collage.image
            let gutter = job.collage.gutterColor
            let ov = job.collage.overrides[job.tile.index] ?? TileOverride()
            let tile = job.tile
            let seed = (collages.firstIndex { $0.id == job.collage.id } ?? 0) * 1000 + tile.index
            let outcome: Result<TileOutput, Error> = await Task.detached(priority: .userInitiated) {
                AppModel.produce(image: image, gutter: gutter, tile: tile, style: style, override: ov, seed: seed, key: job.key,
                                 expansion: expansion, fill: fill)
            }.value
            // The grid, crop or style may have changed while this picture was being made; then it is simply made again.
            guard collages.contains(where: { $0.id == job.collage.id }) else { continue }
            if key(for: job.collage, tile: tile) == job.key {
                switch outcome {
                case .success(let o):
                    job.collage.outputs[tile.index] = o
                    job.collage.failures[tile.index] = nil
                case .failure(let e):
                    job.collage.failures[tile.index] = TileFailure(key: job.key, text: e.localizedDescription)
                    showError("Picture \(tile.index + 1) of \(job.collage.name) could not be made: \(e.localizedDescription)")
                }
            }
            objectWillChange.send()
            if workTotal < totalPictures { workTotal = totalPictures }
        }
        workDone = workTotal
        working = false
        pumping = false
        objectWillChange.send()
        if nextJob() != nil { refresh() }   // something changed right at the end
    }

    nonisolated static func produce(image: CGImage, gutter: RGB?, tile: TileInfo, style: StyleSettings, override ov: TileOverride,
                                    seed: Int, key: String, expansion: Renderer.Expansion? = nil, fill: FillKind = .none) -> Result<TileOutput, Error> {
        autoreleasepool { () -> Result<TileOutput, Error> in
            guard let cut = ImageTools.cutTile(image: image, gutter: gutter, tile: tile) else {
                return .failure(ImportError.unreadable("the tile is too small to cut out"))
            }
            if style.qualityMode == .original {
                // Untouched: the exact pixels of the tile, lossless.
                guard let enc = ImageTools.encode(cut, format: .png, quality: 1) else { return .failure(ImportError.unreadable("could not save the tile")) }
                return .success(TileOutput(key: key, thumb: ImageTools.thumbnail(cut, width: 360), data: enc.data, format: enc.format,
                                           usedAI: false, width: cut.width, height: cut.height))
            }
            var subject: SubjectInfo?
            let resolved = Renderer.resolvedMode(style, width: cut.width, height: cut.height)
            if (resolved == .smartCrop || CropMath.nearlyFillsFrame(srcWidth: cut.width, srcHeight: cut.height)),
               ov.focusX == nil || ov.focusY == nil {
                subject = SubjectFinder.find(in: cut)
            }
            guard let r = Renderer.render(tile: cut, style: style, override: ov, subject: subject, outWidth: style.outputWidth, grainSeed: seed,
                                          expansion: expansion),
                  let enc = ImageTools.encode(r.image, format: style.format, quality: style.quality) else {
                return .failure(ImportError.unreadable("rendering failed"))
            }
            return .success(TileOutput(key: key, thumb: ImageTools.thumbnail(r.image, width: 360), data: enc.data, format: enc.format,
                                       usedAI: r.usedAI, width: r.image.width, height: r.image.height,
                                       fill: resolved == .aiExpand ? fill : .none))
        }
    }

    // MARK: Export

    /// Tells the user plainly when some pictures were not AI-expanded (never a silent fallback).
    private func fillNote(_ items: [(name: String, output: TileOutput)]) -> String {
        var offline = 0, pending = 0
        var reason = ""
        for i in items {
            switch i.output.fill {
            case .offline(let r): offline += 1; if reason.isEmpty { reason = r }
            case .pending: pending += 1
            default: break
            }
        }
        var note = ""
        if offline > 0 {
            note += "\n\n\(offline) of them could not be AI-expanded and have a soft edge fill instead. Reason: \(reason) Open those pictures and tap Retry to try the AI again."
        }
        if pending > 0 {
            note += "\n\n\(pending) of them were not AI-expanded yet (soft edge fill). Use \"Expand & Save All\" to expand them first."
        }
        return note
    }

    func export(to destination: ExportDestination) {
        guard !exporting else { return }
        let items = readyItems
        guard !items.isEmpty else {
            showError("There are no finished pictures to save yet.")
            return
        }
        exporting = true
        progress = 0
        status = "Starting…"
        Task {
            defer { exporting = false }
            do {
                if destination == .zip {
                    let f = DateFormatter()
                    f.dateFormat = "yyyy-MM-dd_HH-mm-ss"
                    let url = FileManager.default.temporaryDirectory.appendingPathComponent("GridSplit_\(f.string(from: Date())).zip")
                    let zip = try ZipWriter(url: url)
                    for (i, item) in items.enumerated() {
                        status = "Adding picture \(i + 1) of \(items.count)"
                        try zip.add(name: item.name, data: item.output.data)
                        progress = Double(i + 1) / Double(items.count)
                        await Task.yield()
                    }
                    try zip.finish()
                    shareURL = url
                } else {
                    guard await PhotoSaver.requestAccess() else { throw PhotoSaverError.denied }
                    let album = await PhotoSaver.album(named: "GridSplit")
                    var saved = 0
                    var batch: [(data: Data, format: ExportFormat)] = []
                    for (i, item) in items.enumerated() {
                        status = "Saving picture \(i + 1) of \(items.count)"
                        batch.append((item.output.data, item.output.format))
                        if batch.count >= 6 || i == items.count - 1 {
                            try await PhotoSaver.save(batch, to: album)
                            saved += batch.count
                            batch.removeAll()
                        }
                        progress = Double(i + 1) / Double(items.count)
                    }
                    alert = AlertMessage(title: "Saved to Photos", text: "\(saved) pictures are in the \"GridSplit\" album in Photos." + fillNote(items))
                }
            } catch {
                showError("Saving stopped: \(error.localizedDescription)")
            }
        }
    }
}
