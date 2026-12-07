import SwiftUI

private struct IndexItem: Identifiable { let id: Int }

struct EditorView: View {
    @EnvironmentObject var model: AppModel
    @ObservedObject var collage: Collage

    enum Mode: String, CaseIterable, Identifiable {
        case select = "Tiles", lines = "Lines", adjust = "Adjust"
        var id: String { rawValue }
        var hint: String {
            switch self {
            case .select: return "Tap a tile to include or skip it."
            case .lines: return "Drag the lines to move them."
            case .adjust: return "Tap a tile to change its crop."
            }
        }
    }

    @State private var mode: Mode = .select
    @State private var adjusting: IndexItem?

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                GridPreview(collage: collage, mode: mode) { index in
                    switch mode {
                    case .select: collage.toggle(index)
                    case .adjust: adjusting = IndexItem(id: index)
                    case .lines: break
                    }
                }
                Picker("Mode", selection: $mode) {
                    ForEach(Mode.allCases) { Text($0.rawValue).tag($0) }
                }
                .pickerStyle(.segmented)
                Text(collage.detecting ? "Looking for the grid…" : "\(mode.hint) \(collage.detectionNote)")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)
                controls
            }
            .padding(16)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(collage.name)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $adjusting) { item in
            TileEditorView(collage: collage, index: item.id)
                .environmentObject(model)
        }
    }

    private var controls: some View {
        VStack(spacing: 0) {
            Stepper(value: Binding(get: { collage.layout.rows }, set: { collage.setGrid(rows: $0, columns: collage.layout.columns) }), in: 1...20) {
                HStack { Text("Rows"); Spacer(); Text("\(collage.layout.rows)").foregroundColor(.secondary) }
            }
            .padding(14)
            Divider().padding(.leading, 14)
            Stepper(value: Binding(get: { collage.layout.columns }, set: { collage.setGrid(rows: collage.layout.rows, columns: $0) }), in: 1...20) {
                HStack { Text("Columns"); Spacer(); Text("\(collage.layout.columns)").foregroundColor(.secondary) }
            }
            .padding(14)
            Divider().padding(.leading, 14)
            VStack(alignment: .leading, spacing: 4) {
                Stepper(value: $collage.trim, in: 0...24, step: 1) {
                    HStack { Text("Edge trim"); Spacer(); Text("\(Int(collage.trim)) px").foregroundColor(.secondary) }
                }
                Text("Cuts this many pixels inside every tile so no gutter or border line is left. Raise it if you can still see a line.")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            .padding(14)
            Divider().padding(.leading, 14)
            HStack(spacing: 10) {
                Button {
                    Task { await model.detect(collage) }
                } label: {
                    Label("Auto-detect", systemImage: "wand.and.stars").frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                Button { collage.excluded = [] } label: { Text("Select all").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
                Button { collage.excluded = Set(0..<collage.layout.tileCount) } label: { Text("None").frame(maxWidth: .infinity) }
                    .buttonStyle(.bordered)
            }
            .padding(14)
        }
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color(.secondarySystemGroupedBackground)))
    }
}

/// The collage with the detected tiles drawn on top. Tiles can be tapped; in Lines mode the gutters can be dragged.
private struct GridPreview: View {
    @ObservedObject var collage: Collage
    let mode: EditorView.Mode
    let onTap: (Int) -> Void

    var body: some View {
        let w = CGFloat(collage.layout.width), h = CGFloat(collage.layout.height)
        let maxW = UIScreen.main.bounds.width - 32
        let maxH: CGFloat = 470
        let s = min(maxW / w, maxH / h)
        let tiles = collage.tiles
        ZStack(alignment: .topLeading) {
            Image(uiImage: collage.preview)
                .resizable()
                .frame(width: w * s, height: h * s)
            ForEach(tiles, id: \.index) { t in
                let selected = !collage.excluded.contains(t.index)
                let r = t.rect
                ZStack {
                    Rectangle()
                        .fill(selected ? Color.accentColor.opacity(mode == .lines ? 0.05 : 0.14) : Color.black.opacity(0.6))
                    Rectangle()
                        .strokeBorder(selected ? Color.accentColor : Color.white.opacity(0.5), lineWidth: 1.5)
                    if mode != .lines {
                        Text(selected ? "\(t.index + 1)" : "✕")
                            .font(.system(size: max(10, min(22, r.width * s * 0.28)), weight: .bold, design: .rounded))
                            .foregroundColor(.white)
                            .shadow(color: .black.opacity(0.7), radius: 2)
                    }
                    if mode == .adjust, collage.overrides[t.index] != nil {
                        Image(systemName: "crop")
                            .font(.caption2)
                            .padding(3)
                            .background(Circle().fill(Color.accentColor))
                            .foregroundColor(.white)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                            .padding(2)
                    }
                }
                .frame(width: CGFloat(r.width) * s, height: CGFloat(r.height) * s)
                .offset(x: CGFloat(r.x) * s, y: CGFloat(r.y) * s)
                .contentShape(Rectangle())
                .onTapGesture { onTap(t.index) }
                .allowsHitTesting(mode != .lines)
            }
            if mode == .lines {
                ForEach(Array(collage.layout.vSeps.enumerated()), id: \.offset) { i, sep in
                    LineHandle(vertical: true, length: h * s, band: max(CGFloat(sep.width) * s, 3))
                        .offset(x: CGFloat(sep.center) * s - 22, y: 0)
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named("grid"))
                                .onChanged { v in
                                    collage.layout.moveVerticalSeparator(i, toCenter: Double(v.location.x / s))
                                    collage.manual = true
                                }
                        )
                }
                ForEach(Array(collage.layout.hSeps.enumerated()), id: \.offset) { i, sep in
                    LineHandle(vertical: false, length: w * s, band: max(CGFloat(sep.width) * s, 3))
                        .offset(x: 0, y: CGFloat(sep.center) * s - 22)
                        .gesture(
                            DragGesture(minimumDistance: 0, coordinateSpace: .named("grid"))
                                .onChanged { v in
                                    collage.layout.moveHorizontalSeparator(i, toCenter: Double(v.location.y / s))
                                    collage.manual = true
                                }
                        )
                }
            }
        }
        .coordinateSpace(name: "grid")
        .frame(width: w * s, height: h * s)
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .shadow(color: .black.opacity(0.25), radius: 8, y: 3)
    }
}

/// A draggable line: a thin visible band with a grab handle, inside a wide invisible hit area.
private struct LineHandle: View {
    let vertical: Bool
    let length: CGFloat
    let band: CGFloat

    var body: some View {
        ZStack {
            Color.clear
            Rectangle()
                .fill(Color.yellow.opacity(0.9))
                .frame(width: vertical ? band : length, height: vertical ? length : band)
            Capsule()
                .fill(Color.yellow)
                .overlay(Capsule().stroke(Color.black.opacity(0.4), lineWidth: 1))
                .frame(width: vertical ? 14 : 44, height: vertical ? 44 : 14)
        }
        .frame(width: vertical ? 44 : length, height: vertical ? length : 44)
        .contentShape(Rectangle())
    }
}
