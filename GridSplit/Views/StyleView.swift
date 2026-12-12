import SwiftUI

struct StyleView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var testResult = ""

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Quality", selection: $model.style.qualityMode) {
                        ForEach(QualityMode.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    Text(model.style.qualityMode.detail)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                } header: { Text("Quality mode") }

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
                    Toggle("AI upscale small pictures", isOn: $model.style.enhance)
                    if model.style.enhance {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack { Text("Strength"); Spacer(); Text("\(Int(model.style.enhanceStrength * 100))%").foregroundColor(.secondary) }
                            Slider(value: $model.style.enhanceStrength, in: 0...1)
                        }
                        Toggle("Soften JPEG blockiness first", isOn: $model.style.cleanArtifacts)
                    }
                    Text(testResult.isEmpty ? model.upscalerName : testResult)
                        .font(.footnote)
                        .foregroundColor(.secondary)
                    Button {
                        testResult = "Testing…"
                        Task {
                            let r = await Task.detached { Upscaler.shared.selfTest() }.value
                            testResult = r
                        }
                    } label: { Label("Test the AI upscaler", systemImage: "checkmark.seal") }
                } header: { Text("Enhance") } footer: {
                    Text("100% uses the AI result as it is: same colors, no grain, no extra sharpening. Small pictures can only be improved so far.")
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
                    Text("Off by default so every picture keeps its exact original look. Turn on only if you want a light sharpen and fine grain.")
                }

                Section {
                    Picker("Format", selection: $model.style.format) {
                        ForEach(ExportFormat.allCases) { Text($0.title).tag($0) }
                    }
                    .pickerStyle(.segmented)
                    VStack(alignment: .leading, spacing: 4) {
                        HStack { Text("Quality"); Spacer(); Text("\(Int(model.style.quality * 100))%").foregroundColor(.secondary) }
                        Slider(value: $model.style.quality, in: 0.8...1.0)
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
