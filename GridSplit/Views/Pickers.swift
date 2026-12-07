import SwiftUI
import PhotosUI
import UniformTypeIdentifiers

/// System photo picker (no Photos permission needed). Several collages can be picked at once.
struct PhotoPicker: UIViewControllerRepresentable {
    var onPicked: ([(name: String, data: Data)]) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.selectionLimit = 0
        config.filter = .images
        config.preferredAssetRepresentationMode = .current
        let vc = PHPickerViewController(configuration: config)
        vc.delegate = context.coordinator
        return vc
    }

    func updateUIViewController(_ uiViewController: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPicked: onPicked) }

    /// Thread-safe box for the pictures that finish loading on background queues.
    final class Collector: @unchecked Sendable {
        private let lock = NSLock()
        private var items: [(Int, String, Data)] = []
        func add(_ i: Int, _ name: String, _ data: Data) { lock.lock(); items.append((i, name, data)); lock.unlock() }
        func sortedItems() -> [(Int, String, Data)] { lock.lock(); defer { lock.unlock() }; return items }
    }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPicked: ([(name: String, data: Data)]) -> Void
        init(onPicked: @escaping ([(name: String, data: Data)]) -> Void) { self.onPicked = onPicked }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard !results.isEmpty else { return }
            let group = DispatchGroup()
            let collector = Collector()
            for (i, r) in results.enumerated() {
                let provider = r.itemProvider
                guard provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) else { continue }
                group.enter()
                provider.loadDataRepresentation(forTypeIdentifier: UTType.image.identifier) { data, _ in
                    if let data = data { collector.add(i, provider.suggestedName ?? "Collage \(i + 1)", data) }
                    group.leave()
                }
            }
            group.notify(queue: .main) { [onPicked] in
                let items = collector.sortedItems().sorted { $0.0 < $1.0 }.map { (name: $0.1, data: $0.2) }
                onPicked(items)
            }
        }
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}
