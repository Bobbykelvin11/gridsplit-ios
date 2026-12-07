import SwiftUI

struct StyleView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Frame", selection: $model.style.mode) {
                        ForEach(FrameMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(model.style.mode.detail)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    if model.style.mode == .fitColor {
                        Picker("Color", selection: $model.style.backdrop) {
                            ForEach(BackdropChoice.allCases) { Text($0.title).tag($0) }
                        }
                        .pickerStyle(.segmented)
                        if model.style.backdrop == .custom {
                            ColorPicker("Custom color", selection: $model.style.customColor, supportsOpacity: false)
                        }
                    }
                    Picker("Size", selection: $model.style.outputWidth) {
                        ForEach(CropMath.outputWidths, id: \.self) { w in
                            Text("\(w) × \(w / 9 * 16)").tag(w)
                        }
                    }
                } header: { Text("Frame") }

                Section {
                    Toggle("Upscale and sharpen", isOn: $model.style.enhance)
                    if model.style.enhance {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Text("Strength"); Spacer(); Text("\(Int(model.style.enhanceStrength * 100))%").foregroundColor(.secondary) }
                            Slider(value: $model.style.enhanceStrength, in: 0...1)
                        }
                        Toggle("Clean JPEG artifacts", isOn: $model.style.cleanArtifacts)
                    }
                    Text(model.upscalerName)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } header: { Text("Enhance") } footer: {
                    Text("Small pictures can only be improved so far. The sharpest results come from big collages.")
                }

                Section {
                    Toggle("Natural finish", isOn: $model.style.natural)
                    if model.style.natural {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Text("Amount"); Spacer(); Text("\(Int(model.style.naturalStrength * 100))%").foregroundColor(.secondary) }
                            Slider(value: $model.style.naturalStrength, in: 0...1)
                        }
                    }
                } header: { Text("Look") } footer: {
                    Text("Gentle sharpening and a very light film-like grain with neutral colors. No beauty filters.")
                }

                Section {
                    Picker("Format", selection: $model.style.format) {
                        ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text("Quality"); Spacer(); Text("\(Int(model.style.quality * 100))%").foregroundColor(.secondary) }
                        Slider(value: $model.style.quality, in: 0.6...1.0)
                    }
                    Stepper(value: $model.style.defaultTrim, in: 0...24, step: 1) {
                        HStack { Text("Default edge trim"); Spacer(); Text("\(Int(model.style.defaultTrim)) px").foregroundColor(.secondary) }
                    }
                } header: { Text("Save") } footer: {
                    Text("Pictures are saved with no camera data at all. GridSplit never writes EXIF, GPS or a camera make or model, and it never pretends a picture came from a camera.")
                }
            }
            .navigationTitle("Style")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
    }
}
