import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

enum ActiveSheet: Identifiable {
    case style, custom
    case lines(Collage)
    case tile(Collage, Int)
    case share(URL)

    var id: String {
        switch self {
        case .style: return "style"
        case .custom: return "custom"
        case .lines(let c): return "lines-\(c.id)"
        case .tile(let c, let i): return "tile-\(c.id)-\(i)"
        case .share(let u): return "share-\(u.path)"
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var pickerItems: [PhotosPickerItem] = []
    @State private var showFiles = false
    @State private var sheet: ActiveSheet?

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()
                if model.collages.isEmpty {
                    HomeView(pickerItems: $pickerItems, showFiles: $showFiles)
                } else {
                    ResultsView(pickerItems: $pickerItems, showFiles: $showFiles, sheet: $sheet)
                }
                if model.importing { LoadingOverlay(title: model.importText) }
                if model.exporting { ExportOverlay() }
            }
            .overlay(alignment: .top) {
                if let b = model.banner {
                    BannerView(banner: b) { model.banner = nil }
                        .padding(.horizontal, 12)
                        .padding(.top, 6)
                        .transition(.move(edge: .top).combined(with: .opacity))
                }
            }
            .animation(.easeInOut(duration: 0.2), value: model.banner?.id)
            .navigationTitle("GridSplit")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if model.collages.isEmpty {
                    ToolbarItem(placement: .navigationBarTrailing) {
                        Button { sheet = .style } label: { Image(systemName: "slider.horizontal.3") }
                            .accessibilityLabel("Style")
                    }
                }
            }
        }
        // The file importer lives on its own invisible view so it never fights with the sheets below it.
        .background(
            Color.clear.fileImporter(isPresented: $showFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
                Task { await model.importFiles(result) }
            }
        )
        .sheet(item: $sheet, onDismiss: { model.refresh() }) { item in
            switch item {
            case .style:
                StyleView().environmentObject(model)
            case .custom:
                CustomGridView().environmentObject(model)
            case .lines(let c):
                NavigationStack {
                    EditorView(collage: c)
                        .toolbar { ToolbarItem(placement: .confirmationAction) { DoneButton() } }
                }
                .environmentObject(model)
            case .tile(let c, let i):
                TileEditorView(collage: c, index: i).environmentObject(model)
            case .share(let url):
                ShareSheet(items: [url])
            }
        }
        .onChange(of: pickerItems) { items in
            guard !items.isEmpty else { return }
            let chosen = items
            pickerItems = []
            Task { await model.importPhotos(chosen) }
        }
        .onChange(of: model.shareURL) { url in
            if let url = url { sheet = .share(url); model.shareURL = nil }
        }
        .alert(item: $model.alert) { a in Alert(title: Text(a.title), message: Text(a.text), dismissButton: .default(Text("OK"))) }
    }
}

private struct DoneButton: View {
    @Environment(\.dismiss) private var dismiss
    var body: some View { Button("Done") { dismiss() } }
}

// MARK: - Home

private struct BigButtonLabel: View {
    let title: String
    let icon: String
    var filled = true
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 24, weight: .semibold))
            Text(title).font(.system(size: 19, weight: .semibold))
        }
        .frame(maxWidth: .infinity, minHeight: 64)
        .foregroundColor(filled ? .white : .accentColor)
        .background(
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(filled ? Color.accentColor : Color(.secondarySystemGroupedBackground))
        )
    }
}

struct HomeView: View {
    @Binding var pickerItems: [PhotosPickerItem]
    @Binding var showFiles: Bool

    var body: some View {
        VStack(spacing: 22) {
            Spacer()
            Image(systemName: "square.grid.3x3.fill")
                .font(.system(size: 64))
                .foregroundColor(.accentColor)
            Text("Split a collage into clean pictures")
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            Text("Pick a collage. GridSplit finds the grid, separates every picture, cleans and enlarges each one to HD 9:16, and shows them all here.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 8)
            Text("Tall or wide pictures are filled out to a full 9:16 frame with AI Expand, never cropped.")
                .font(.footnote)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
            Spacer().frame(height: 6)
            PhotosPicker(selection: $pickerItems, maxSelectionCount: 20, matching: .images) {
                BigButtonLabel(title: "Pick Collage from Photos", icon: "photo.on.rectangle.angled")
            }
            Button { showFiles = true } label: {
                BigButtonLabel(title: "Pick from Files", icon: "folder", filled: false)
            }
            Spacer()
            Text("Splitting and enhancing run on your iPhone. AI Expand sends only the tiles that need new sides to a free AI.")
                .font(.footnote)
                .foregroundColor(.secondary)
        }
        .padding(.horizontal, 22)
        .padding(.bottom, 12)
    }
}

// MARK: - Results

struct ResultsView: View {
    @EnvironmentObject var model: AppModel
    @Binding var pickerItems: [PhotosPickerItem]
    @Binding var showFiles: Bool
    @Binding var sheet: ActiveSheet?
    @State private var confirmNew = false

    private let presets: [(String, GridChoice)] = [
        ("Auto", .auto),
        ("3×6", .fixed(rows: 3, columns: 6)),
        ("3×3", .fixed(rows: 3, columns: 3)),
        ("2×3", .fixed(rows: 2, columns: 3)),
        ("2×2", .fixed(rows: 2, columns: 2)),
    ]

    private var customSelected: Bool {
        if case .fixed = model.gridChoice { return !presets.contains { $0.1 == model.gridChoice } }
        return false
    }

    var body: some View {
        VStack(spacing: 0) {
            controls
            if model.working { workStrip }
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 22) {
                    ForEach(model.collages) { c in
                        CollageSection(collage: c, sheet: $sheet)
                    }
                }
                .padding(14)
            }
            bottomBar
        }
        .toolbar {
            ToolbarItem(placement: .navigationBarLeading) {
                Button("New") { confirmNew = true }
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                PhotosPicker(selection: $pickerItems, maxSelectionCount: 20, matching: .images) { Image(systemName: "plus") }
                    .accessibilityLabel("Add collage from Photos")
                Button { showFiles = true } label: { Image(systemName: "folder") }
                    .accessibilityLabel("Add collage from Files")
                Button { sheet = .style } label: { Image(systemName: "slider.horizontal.3") }
                    .accessibilityLabel("Style")
            }
        }
        .confirmationDialog("Start over with a new collage?", isPresented: $confirmNew, titleVisibility: .visible) {
            Button("Start over", role: .destructive) { model.startOver() }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var controls: some View {
        VStack(spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    Text("Grid").font(.caption.weight(.semibold)).foregroundColor(.secondary)
                    ForEach(presets, id: \.0) { p in
                        chip(p.0, selected: model.gridChoice == p.1) { Task { await model.apply(p.1) } }
                    }
                    chip(customSelected ? customLabel : "Custom…", selected: customSelected) { sheet = .custom }
                }
                .padding(.horizontal, 14)
            }
            HStack(spacing: 10) {
                Picker("Quality", selection: $model.style.qualityMode) {
                    ForEach(QualityMode.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                if model.style.qualityMode == .cleanHD {
                    Menu {
                        Picker("Frame", selection: $model.style.mode) {
                            ForEach(FrameMode.choices) { Text($0.title).tag($0) }
                        }
                    } label: {
                        Label(model.style.mode.shortTitle, systemImage: "rectangle.portrait")
                            .font(.subheadline.weight(.semibold))
                    }
                }
            }
            .padding(.horizontal, 14)
            Text("Grid sizes are rows × columns.")
                .font(.caption2).foregroundColor(.secondary)
        }
        .padding(.vertical, 8)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var customLabel: String {
        if case .fixed(let r, let c) = model.gridChoice { return "\(r)×\(c)" }
        return "Custom…"
    }

    private func chip(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(.semibold))
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .foregroundColor(selected ? .white : .accentColor)
                .background(Capsule().fill(selected ? Color.accentColor : Color.accentColor.opacity(0.12)))
        }
        .buttonStyle(.plain)
        .disabled(model.importing)
    }

    private var workStrip: some View {
        VStack(spacing: 4) {
            ProgressView(value: Double(min(model.workDone, max(model.workTotal, 1))), total: Double(max(model.workTotal, 1)))
            Text(model.expandStatusText.isEmpty ? "Making your pictures… \(model.workDone) of \(model.workTotal)" : model.expandStatusText)
                .font(.caption).foregroundColor(.secondary)
        }
        .padding(.horizontal, 14).padding(.vertical, 6)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private var bottomBar: some View {
        let ready = model.readyItems.count
        let total = model.totalPictures
        let busy = model.working || model.importing
        let awaiting = model.tilesAwaitingExpand().count
        let expandFirst = awaiting > 0
        return VStack(spacing: 8) {
            Button {
                if expandFirst { model.expandAndSaveAll() } else { model.export(to: .photos) }
            } label: {
                Text(busy ? (model.expandStatusText.isEmpty ? "Making pictures… \(model.workDone)/\(model.workTotal)" : "Expanding to 9:16… \(model.workDone)/\(model.workTotal)")
                     : (expandFirst ? "Expand & Save All (\(total)) to Photos" : "Save All (\(ready)) to Photos"))
                    .font(.system(size: 19, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 54)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(busy || (ready == 0 && !expandFirst) || model.exporting)
            HStack {
                Button { model.export(to: .zip) } label: { Label("Save as Zip to Files", systemImage: "doc.zipper") }
                    .disabled(busy || ready == 0 || model.exporting)
                Spacer()
                Text(total == ready ? "\(total) pictures" : "\(ready) of \(total) ready")
                    .font(.footnote).foregroundColor(.secondary)
            }
            .font(.subheadline)
        }
        .padding(.horizontal, 16).padding(.top, 10).padding(.bottom, 8)
        .background(Color(.secondarySystemGroupedBackground).ignoresSafeArea(edges: .bottom))
    }
}

private struct CollageSection: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var collage: Collage
    @Binding var sheet: ActiveSheet?
    private let columns = [GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8), GridItem(.flexible(), spacing: 8)]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(collage.name).font(.headline)
                    Text(collage.summary).font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Button { sheet = .lines(collage) } label: { Label("Edit lines", systemImage: "line.3.horizontal.decrease") }
                    .font(.subheadline)
                    .disabled(collage.detecting)
                if model.collages.count > 1 {
                    Button(role: .destructive) { model.remove(collage) } label: { Image(systemName: "xmark.circle.fill") }
                        .foregroundColor(.secondary)
                }
            }
            if collage.detecting {
                HStack(spacing: 8) { ProgressView(); Text("Finding the grid…").font(.subheadline).foregroundColor(.secondary) }
                    .padding(.vertical, 20)
            } else {
                Text(collage.detectionNote).font(.caption).foregroundColor(.secondary)
                LazyVGrid(columns: columns, spacing: 8) {
                    ForEach(collage.tiles, id: \.index) { tile in
                        TileCell(collage: collage, tile: tile, sheet: $sheet)
                    }
                }
            }
        }
    }
}

private struct TileCell: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var collage: Collage
    let tile: TileInfo
    @Binding var sheet: ActiveSheet?

    var body: some View {
        let skipped = collage.excluded.contains(tile.index)
        let current = model.key(for: collage, tile: tile)
        let out = collage.outputs[tile.index]
        let failure = collage.failures[tile.index]
        let failed = failure?.key == current
        let waiting = !skipped && !failed && out?.key != current
        let ex = model.needsAI(collage, tile) ? model.expandState(collage, index: tile.index) : nil
        ZStack {
            RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color(.tertiarySystemFill))
            if let o = out {
                Image(uiImage: o.thumb).resizable().scaledToFit()
                    .opacity(skipped ? 0.3 : 1)
            }
            if case .running? = ex, !skipped {
                VStack(spacing: 6) {
                    ProgressView()
                    Text("Expanding to 9:16…").font(.caption2.weight(.semibold)).multilineTextAlignment(.center)
                }
                .padding(6)
                .background(RoundedRectangle(cornerRadius: 8).fill(.ultraThinMaterial))
            } else if waiting { ProgressView() }
            if failed {
                VStack(spacing: 4) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundColor(.orange)
                    Text("Could not make this one").font(.caption2).multilineTextAlignment(.center)
                }
                .padding(6)
            }
            if skipped && out == nil { Text("Skipped").font(.caption).foregroundColor(.secondary) }
        }
        .aspectRatio(9.0 / 16.0, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(alignment: .topTrailing) {
            Button { model.toggle(collage, tile.index) } label: {
                Image(systemName: skipped ? "circle" : "checkmark.circle.fill")
                    .font(.system(size: 24))
                    .foregroundColor(skipped ? .white : .accentColor)
                    .background(Circle().fill(Color.black.opacity(0.25)))
                    .padding(6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(skipped ? "Include picture" : "Skip picture")
        }
        .overlay(alignment: .bottom) {
            if !skipped, model.needsAI(collage, tile) {
                if case .failed? = ex {
                    Button { model.expandTile(collage, index: tile.index) } label: {
                        Label("AI failed · Retry", systemImage: "arrow.clockwise")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(Capsule().fill(Color.orange))
                            .foregroundColor(.white)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 22)
                } else if case .pending? = out?.fill, ex == nil {
                    Button { model.expandTile(collage, index: tile.index) } label: {
                        Label("Expand", systemImage: "wand.and.stars")
                            .font(.system(size: 10, weight: .semibold))
                            .padding(.horizontal, 7).padding(.vertical, 4)
                            .background(Capsule().fill(Color.accentColor))
                            .foregroundColor(.white)
                    }
                    .buttonStyle(.plain)
                    .padding(.bottom, 22)
                }
            }
        }
        .overlay(alignment: .bottomTrailing) {
            if !skipped, case .ai? = out?.fill {
                Image(systemName: "wand.and.stars")
                    .font(.system(size: 9, weight: .bold))
                    .padding(4)
                    .background(Circle().fill(Color.accentColor))
                    .foregroundColor(.white)
                    .padding(5)
                    .accessibilityLabel("AI expanded")
            }
        }
        .overlay(alignment: .bottomLeading) {
            if let o = out, !skipped {
                Text("\(o.width)×\(o.height)")
                    .font(.system(size: 9, weight: .medium))
                    .padding(.horizontal, 5).padding(.vertical, 2)
                    .background(Capsule().fill(Color.black.opacity(0.5)))
                    .foregroundColor(.white)
                    .padding(5)
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { sheet = .tile(collage, tile.index) }
    }
}

// MARK: - Overlays

struct LoadingOverlay: View {
    let title: String
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView().controlSize(.large)
                Text(title.isEmpty ? "Working…" : title).font(.headline)
            }
            .padding(26)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.regularMaterial))
        }
    }
}

struct ExportOverlay: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        ZStack {
            Color.black.opacity(0.35).ignoresSafeArea()
            VStack(spacing: 14) {
                ProgressView(value: model.progress).frame(width: 220)
                Text(model.status).font(.subheadline)
            }
            .padding(26)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(.regularMaterial))
        }
    }
}

struct BannerView: View {
    let banner: Banner
    let dismiss: () -> Void
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: banner.isError ? "exclamationmark.octagon.fill" : "info.circle.fill")
            Text(banner.text).font(.subheadline).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            Button(action: dismiss) { Image(systemName: "xmark") }
        }
        .foregroundColor(.white)
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(banner.isError ? Color.red : Color.blue))
        .shadow(radius: 6, y: 2)
    }
}

// MARK: - Custom grid

struct CustomGridView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var rows = 3
    @State private var columns = 6

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Stepper(value: $rows, in: 1...20) { HStack { Text("Rows"); Spacer(); Text("\(rows)").foregroundColor(.secondary) } }
                    Stepper(value: $columns, in: 1...20) { HStack { Text("Columns"); Spacer(); Text("\(columns)").foregroundColor(.secondary) } }
                } footer: {
                    Text("The collage is divided into exactly this many pictures. Thin white or black lines between them are removed.")
                }
            }
            .navigationTitle("Custom grid")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Split") {
                        dismiss()
                        Task { await model.apply(.fixed(rows: rows, columns: columns)) }
                    }
                }
            }
        }
        .onAppear {
            if let c = model.collages.first { rows = c.layout.rows; columns = c.layout.columns }
        }
        .presentationDetents([.medium])
    }
}
