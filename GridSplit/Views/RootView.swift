import SwiftUI
import UniformTypeIdentifiers

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @State private var showPhotos = false
    @State private var showFiles = false
    @State private var showStyle = false

    var body: some View {
        NavigationStack {
            ZStack {
                Color(.systemGroupedBackground).ignoresSafeArea()
                if model.collages.isEmpty {
                    EmptyState(showPhotos: { showPhotos = true }, showFiles: { showFiles = true })
                } else {
                    ScrollView {
                        LazyVStack(spacing: 12) {
                            ForEach(model.collages) { c in
                                NavigationLink {
                                    EditorView(collage: c)
                                } label: {
                                    CollageRow(collage: c)
                                }
                                .buttonStyle(.plain)
                                .contextMenu {
                                    Button(role: .destructive) { model.remove(c) } label: { Label("Remove", systemImage: "trash") }
                                }
                            }
                            Text("Tap a collage to check the grid, deselect tiles or adjust a crop.")
                                .font(.footnote)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)
                                .padding(.top, 4)
                        }
                        .padding(16)
                        .padding(.bottom, 90)
                    }
                }
                if model.exporting { ExportOverlay() }
            }
            .navigationTitle("GridSplit")
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showStyle = true } label: { Image(systemName: "slider.horizontal.3") }
                        .accessibilityLabel("Style and quality")
                }
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { showPhotos = true } label: { Label("From Photos", systemImage: "photo.on.rectangle") }
                        Button { showFiles = true } label: { Label("From Files", systemImage: "folder") }
                    } label: { Image(systemName: "plus.circle.fill") }
                    .accessibilityLabel("Add collages")
                }
            }
            .safeAreaInset(edge: .bottom) {
                if !model.collages.isEmpty { ExportBar() }
            }
        }
        .sheet(isPresented: $showPhotos) {
            PhotoPicker { items in model.importFiles(items) }
        }
        .sheet(isPresented: $showStyle) {
            StyleView()
        }
        .sheet(isPresented: Binding(get: { model.shareURL != nil }, set: { if !$0 { model.shareURL = nil } })) {
            if let url = model.shareURL { ShareSheet(items: [url]) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.image], allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            var items: [(name: String, data: Data)] = []
            for url in urls {
                let scoped = url.startAccessingSecurityScopedResource()
                defer { if scoped { url.stopAccessingSecurityScopedResource() } }
                if let d = try? Data(contentsOf: url) { items.append((name: url.deletingPathExtension().lastPathComponent, data: d)) }
            }
            model.importFiles(items)
        }
        .alert(item: $model.alert) { a in
            Alert(title: Text(a.title), message: Text(a.text), dismissButton: .default(Text("OK")))
        }
    }
}

private struct EmptyState: View {
    let showPhotos: () -> Void
    let showFiles: () -> Void

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            ZStack {
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .fill(LinearGradient(colors: [Color.accentColor, Color.accentColor.opacity(0.6)], startPoint: .topLeading, endPoint: .bottomTrailing))
                    .frame(width: 96, height: 96)
                Image(systemName: "square.grid.3x3.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundColor(.white)
            }
            Text("Split a collage into 9:16 pictures")
                .font(.title2.weight(.bold))
                .multilineTextAlignment(.center)
            Text("Pick one or many collages. GridSplit finds the grid, cuts every picture out cleanly, upscales it on your iPhone and saves it to Photos.")
                .font(.subheadline)
                .foregroundColor(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
            VStack(spacing: 10) {
                Button(action: showPhotos) {
                    Label("Choose from Photos", systemImage: "photo.on.rectangle")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.borderedProminent)
                Button(action: showFiles) {
                    Label("Choose from Files", systemImage: "folder")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 14)
                }
                .buttonStyle(.bordered)
            }
            .padding(.horizontal, 32)
            .padding(.top, 6)
            Spacer()
            Spacer()
        }
    }
}

private struct CollageRow: View {
    @ObservedObject var collage: Collage

    var body: some View {
        HStack(spacing: 14) {
            Image(uiImage: collage.preview)
                .resizable()
                .scaledToFill()
                .frame(width: 64, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 4) {
                Text(collage.name)
                    .font(.headline)
                    .lineLimit(1)
                HStack(spacing: 6) {
                    if collage.detecting { ProgressView().scaleEffect(0.7) }
                    Text(collage.summary)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundColor(Color(.tertiaryLabel))
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }
}

private struct ExportBar: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        let size = CropMath.outputSize(width: model.style.outputWidth)
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text("\(model.totalPictures) pictures")
                    .font(.headline)
                Text("9:16 · \(size.width) × \(size.height) · \(model.style.format.title)")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Menu {
                Button { model.export(to: .photos) } label: { Label("Save to Photos", systemImage: "photo") }
                Button { model.export(to: .zip) } label: { Label("Save as Zip to Files", systemImage: "doc.zipper") }
            } label: {
                Text("Export")
                    .font(.headline)
                    .padding(.horizontal, 26)
                    .padding(.vertical, 12)
                    .background(Capsule().fill(model.totalPictures > 0 ? Color.accentColor : Color.gray))
                    .foregroundColor(.white)
            }
            .disabled(model.totalPictures == 0 || model.exporting)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
        .background(.regularMaterial)
    }
}

private struct ExportOverlay: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(spacing: 16) {
                Text("Exporting")
                    .font(.headline)
                ProgressView(value: model.progress)
                    .progressViewStyle(.linear)
                Text(model.status)
                    .font(.subheadline)
                    .foregroundColor(.secondary)
                Button("Stop", role: .cancel) { model.cancelExport() }
                    .buttonStyle(.bordered)
            }
            .padding(24)
            .frame(maxWidth: 320)
            .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Color(.systemBackground)))
            .shadow(radius: 20)
        }
    }
}
