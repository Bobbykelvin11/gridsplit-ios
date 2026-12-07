import Vision
import CoreGraphics

/// Finds the face / person / most salient object in a tile so Smart Crop can keep it in frame. All on-device.
enum SubjectFinder {
    static func find(in cg: CGImage) -> SubjectInfo {
        var info = SubjectInfo(subject: nil, face: nil)
        let handler = VNImageRequestHandler(cgImage: cg, options: [:])
        let faces = VNDetectFaceRectanglesRequest()
        let humans = VNDetectHumanRectanglesRequest()
        humans.upperBodyOnly = false
        let saliency = VNGenerateAttentionBasedSaliencyImageRequest()
        do {
            try handler.perform([faces, humans, saliency])
        } catch {
            return info
        }
        if let f = (faces.results ?? []).max(by: { area($0.boundingBox) < area($1.boundingBox) }) {
            info.face = topLeft(f.boundingBox)
        }
        if let h = (humans.results ?? []).max(by: { area($0.boundingBox) < area($1.boundingBox) }) {
            info.subject = topLeft(h.boundingBox)
        } else if let s = saliency.results?.first, let objects = s.salientObjects, !objects.isEmpty {
            var box = objects[0].boundingBox
            for o in objects.dropFirst() { box = box.union(o.boundingBox) }
            info.subject = topLeft(box)
        }
        return info
    }

    private static func area(_ r: CGRect) -> CGFloat { r.width * r.height }

    /// Vision uses a bottom-left origin; the rest of the app uses top-left.
    private static func topLeft(_ r: CGRect) -> Rect {
        Rect(x: Double(r.minX), y: Double(1 - r.maxY), width: Double(r.width), height: Double(r.height))
    }
}
