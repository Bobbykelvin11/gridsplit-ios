import Photos
import Foundation

enum PhotoSaverError: LocalizedError {
    case denied
    var errorDescription: String? {
        "GridSplit needs permission to add photos. Open Settings > GridSplit > Photos and allow access."
    }
}

/// Saves finished pictures to the "GridSplit" album in Photos.
enum PhotoSaver {
    private final class Box { var id: String? }

    static func requestAccess() async -> Bool {
        let status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        return status == .authorized || status == .limited
    }

    private static func perform(_ block: @escaping () -> Void) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            PHPhotoLibrary.shared().performChanges(block) { _, error in
                if let error = error { cont.resume(throwing: error) } else { cont.resume() }
            }
        }
    }

    static func album(named name: String) async -> PHAssetCollection? {
        func find() -> PHAssetCollection? {
            let opts = PHFetchOptions()
            opts.predicate = NSPredicate(format: "title = %@", name)
            return PHAssetCollection.fetchAssetCollections(with: .album, subtype: .albumRegular, options: opts).firstObject
        }
        if let a = find() { return a }
        do {
            try await perform { _ = PHAssetCollectionChangeRequest.creationRequestForAssetCollection(withTitle: name) }
        } catch {
            return nil
        }
        return find()
    }

    static func save(_ items: [(data: Data, format: ExportFormat)], to album: PHAssetCollection?) async throws {
        guard !items.isEmpty else { return }
        try await perform {
            let albumRequest: PHAssetCollectionChangeRequest? = album.flatMap { PHAssetCollectionChangeRequest(for: $0) }
            var placeholders: [PHObjectPlaceholder] = []
            for item in items {
                let request = PHAssetCreationRequest.forAsset()
                let options = PHAssetResourceCreationOptions()
                options.uniformTypeIdentifier = item.format.typeIdentifier
                request.addResource(with: .photo, data: item.data, options: options)
                if let p = request.placeholderForCreatedAsset { placeholders.append(p) }
            }
            albumRequest?.addAssets(placeholders as NSArray)
        }
    }
}
