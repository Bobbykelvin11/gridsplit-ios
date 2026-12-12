import SwiftUI

/// Renders the live 9:16 preview of one tile off the main thread.
@MainActor
final class TilePreview: ObservableObject {
    @Published var image: UIImage?
    @Published var loading = true
    private var cut: CGImage?
    private(set) var subject: SubjectInfo?
    private var task: Task<Void, Never>?

    var tileSize: (Double, Double)? {
        guard let c = cut else { return nil }
        return (Double(c.width), Double(c.height))
    }

    func load(collage: Collage, index: Int, style: StyleSettings, override: TileOverride, expansion: Renderer.Expansion?) {
        guard let tile = collage.tiles.first(where: { $0.index == index }) else { return }
        task?.cancel()
        task = Task {
            let result: (CGImage?, SubjectInfo?) = await Task.detached(priority: .userInitiated) { () -> (CGImage?, SubjectInfo?) in
                guard let cg = ImageTools.cutTile(from: collage, tile: tile) else { return (nil, nil) }
                return (cg, SubjectFinder.find(in: cg))
            }.value
            cut = result.0
            subject = result.1
            loading = false
            await render(style: style, override: override, expansion: expansion, delay: 0)
        }
    }

    func refresh(style: StyleSettings, override: TileOverride, expansion: Renderer.Expansion?) {
        task?.cancel()
        task = Task { await render(style: style, override: override, expansion: expansion, delay: 80_000_000) }
    }

    private func render(style: StyleSettings, override: TileOverride, expansion: Renderer.Expansion?, delay: UInt64) async {
        guard let cut = cut else { return }
        if delay > 0 { try? await Task.sleep(nanoseconds: delay) }
        if Task.isCancelled { return }
        let subject = self.subject
        let img: UIImage? = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let r = Renderer.render(tile: cut, style: style, override: override, subject: subject, outWidth: 540, grainSeed: 7,
                                          expansion: expansion) else { return nil }
            return UIImage(cgImage: r.image)
        }.value
        if Task.isCancelled { return }
        if let img = img { image = img }
    }
}

struct TileEditorView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var collage: Collage
    let index: Int
    @Environment(\.dismiss) private var dismiss
    @StateObject private var preview = TilePreview()
    @State private var dragStart: (Double, Double)?

    private var override: TileOverride { collage.overrides[index] ?? TileOverride() }

    private var resolved: FrameMode? {
        guard let s = preview.tileSize else { return nil }
        return Renderer.resolvedMode(model.style, width: Int(s.0), height: Int(s.1))
    }

    private var smartCrop: Bool {
        if model.style.mode == .smartCrop { return true }
        return resolved == .smartCrop
    }

    private var aiExpanding: Bool { model.style.qualityMode == .cleanHD && resolved == .aiExpand }

    private var expansion: Renderer.Expansion? { model.expansion(collage, index: index) }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    previewView
                    VStack(spacing: 0) {
                        if smartCrop {
                            VStack(alignment: .leading, spacing: 6) {
                                HStack { Text("Zoom"); Spacer(); Text(String(format: "%.1fx", override.zoom)).foregroundColor(.secondary) }
                                Slider(value: Binding(get: { override.zoom }, set: { setZoom($0) }), in: 1...3)
                            }
                            .padding(14)
                            Divider().padding(.leading, 14)
                            Button(role: .destructive) { reset() } label: {
                                Text("Reset crop to automatic").frame(maxWidth: .infinity)
                            }
                            .padding(14)
                            .disabled(collage.overrides[index] == nil)
                        } else if aiExpanding {
                            expandPanel
                        } else {
                            Text("This picture is shown complete. Choose \"AI Expand\" as the frame to fill the empty sides with matching background, or \"Crop\" to crop it yourself.")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .padding(14)
                        }
                    }
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
                    if smartCrop {
                        Text("Drag the picture to move the crop. Pinch is not needed: use Zoom.")
                            .font(.footnote)
                            .foregroundColor(.secondary)
                    }
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("Tile \(index + 1)")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .onAppear { preview.load(collage: collage, index: index, style: model.style, override: override, expansion: expansion) }
        .onChange(of: model.style) { newStyle in preview.refresh(style: newStyle, override: override, expansion: expansion) }
        .onChange(of: model.expandState(collage, index: index)) { _ in preview.refresh(style: model.style, override: override, expansion: expansion) }
    }

    /// AI Expand controls: progress, result, Regenerate, or the error with Retry.
    @ViewBuilder private var expandPanel: some View {
        let state = model.expandState(collage, index: index)
        VStack(alignment: .leading, spacing: 10) {
            switch state {
            case .running(let text)?:
                HStack(spacing: 10) {
                    ProgressView()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Expanding to 9:16…").font(.subheadline.weight(.semibold))
                        Text(text).font(.caption).foregroundColor(.secondary)
                    }
                }
            case .failed(let message)?:
                Label("AI Expand didn't finish", systemImage: "exclamationmark.triangle.fill")
                    .font(.subheadline.weight(.semibold))
                    .foregroundColor(.orange)
                Text(message).font(.footnote).foregroundColor(.secondary)
                Text("For now the sides use a soft fill made from the picture's own edges.").font(.caption).foregroundColor(.secondary)
                Button { model.expandTile(collage, index: index) } label: {
                    Label("Retry AI Expand", systemImage: "arrow.clockwise").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
            case .done(let provider, let seconds)?:
                Label("Expanded to a full 9:16 picture", systemImage: "wand.and.stars")
                    .font(.subheadline.weight(.semibold))
                Text("New sides made by \(provider) in \(Int(seconds.rounded())) s. Your original picture is untouched in the middle.")
                    .font(.footnote).foregroundColor(.secondary)
                Button { model.regenerate(collage, index: index) } label: {
                    Label("Regenerate sides", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            case nil:
                if model.isExpanded(collage, index: index) {
                    Label("Expanded to a full 9:16 picture", systemImage: "wand.and.stars").font(.subheadline.weight(.semibold))
                    Button { model.regenerate(collage, index: index) } label: {
                        Label("Regenerate sides", systemImage: "arrow.triangle.2.circlepath").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                } else {
                    Text("This picture is narrower or wider than 9:16. AI Expand paints matching background on the empty sides; your original stays exactly as it is.")
                        .font(.footnote).foregroundColor(.secondary)
                    Button { model.expandTile(collage, index: index) } label: {
                        Label("Expand to 9:16", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding(14)
    }

    private var previewView: some View {
        let ph: CGFloat = min(500, UIScreen.main.bounds.height * 0.56)
        let pw = ph * 9 / 16
        return ZStack {
            RoundedRectangle(cornerRadius: 10).fill(Color.black)
            if let img = preview.image {
                Image(uiImage: img)
                    .resizable()
                    .scaledToFit()
            }
            if preview.loading { ProgressView() }
            if case .running? = model.expandState(collage, index: index) {
                VStack(spacing: 8) {
                    ProgressView().tint(.white)
                    Text("Expanding to 9:16…").font(.subheadline.weight(.semibold)).foregroundColor(.white)
                }
                .padding(14)
                .background(RoundedRectangle(cornerRadius: 12).fill(Color.black.opacity(0.55)))
            }
        }
        .frame(width: pw, height: ph)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .shadow(color: .black.opacity(0.3), radius: 10, y: 4)
        .gesture(
            DragGesture()
                .onChanged { v in
                    guard smartCrop, let size = preview.tileSize else { return }
                    if dragStart == nil { dragStart = currentFocus(size: size) }
                    guard let start = dragStart else { return }
                    let crop = CropMath.cropSize(tileWidth: size.0, tileHeight: size.1, zoom: override.zoom)
                    var ov = override
                    ov.focusX = min(max(start.0 - Double(v.translation.width) * (crop.width / Double(pw)) / size.0, 0), 1)
                    ov.focusY = min(max(start.1 - Double(v.translation.height) * (crop.height / Double(ph)) / size.1, 0), 1)
                    apply(ov)
                }
                .onEnded { _ in dragStart = nil }
        )
    }

    /// Where the crop is centred right now (the override, or what Smart Crop would pick).
    private func currentFocus(size: (Double, Double)) -> (Double, Double) {
        if let x = override.focusX, let y = override.focusY { return (x, y) }
        let f = CropMath.smartFocus(tileWidth: size.0, tileHeight: size.1, subject: preview.subject?.subject, face: preview.subject?.face, zoom: override.zoom)
        let r = CropMath.cropRect(tileWidth: size.0, tileHeight: size.1, focusX: f.x, focusY: f.y, zoom: override.zoom)
        return ((r.midX) / size.0, (r.midY) / size.1)
    }

    private func setZoom(_ z: Double) {
        var ov = override
        if ov.focusX == nil, let size = preview.tileSize {
            let f = currentFocus(size: size)
            ov.focusX = f.0; ov.focusY = f.1
        }
        ov.zoom = z
        apply(ov)
    }

    private func apply(_ ov: TileOverride) {
        collage.overrides[index] = ov
        preview.refresh(style: model.style, override: ov, expansion: expansion)
    }

    private func reset() {
        collage.overrides[index] = nil
        preview.refresh(style: model.style, override: TileOverride(), expansion: expansion)
    }
}
