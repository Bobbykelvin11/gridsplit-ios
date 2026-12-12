import XCTest
@testable import GridSplitCore

final class CropMathTests: XCTestCase {
    private let sizes: [(Double, Double)] = [(128, 340), (128, 227), (300, 500), (1000, 1000), (1600, 900), (90, 160), (4000, 3000), (333, 777), (50, 500)]

    func testCropIsExactlyNineBySixteenAndInsideTheTile() {
        for (w, h) in sizes {
            for zoom in [1.0, 1.5, 2.0, 4.0] {
                let r = CropMath.cropRect(tileWidth: w, tileHeight: h, focusX: 0.5, focusY: 0.5, zoom: zoom)
                XCTAssertEqual(r.width / r.height, 9.0 / 16.0, accuracy: 1e-9, "\(w)x\(h) zoom \(zoom)")
                XCTAssertGreaterThanOrEqual(r.x, -1e-9)
                XCTAssertGreaterThanOrEqual(r.y, -1e-9)
                XCTAssertLessThanOrEqual(r.maxX, w + 1e-9)
                XCTAssertLessThanOrEqual(r.maxY, h + 1e-9)
            }
        }
    }

    func testCropUsesFullWidthOfTallTilesAndFullHeightOfWideTiles() {
        let tall = CropMath.cropRect(tileWidth: 128, tileHeight: 340, focusX: 0.5, focusY: 0.5)
        XCTAssertEqual(tall.width, 128, accuracy: 1e-9)
        XCTAssertEqual(tall.height, 128 * 16 / 9, accuracy: 1e-9)
        let wide = CropMath.cropRect(tileWidth: 1600, tileHeight: 900, focusX: 0.5, focusY: 0.5)
        XCTAssertEqual(wide.height, 900, accuracy: 1e-9)
        XCTAssertEqual(wide.width, 506.25, accuracy: 1e-9)
    }

    func testFocusMovesCropAndIsClamped() {
        let left = CropMath.cropRect(tileWidth: 1600, tileHeight: 900, focusX: 0, focusY: 0.5)
        XCTAssertEqual(left.x, 0, accuracy: 1e-9)
        let right = CropMath.cropRect(tileWidth: 1600, tileHeight: 900, focusX: 1, focusY: 0.5)
        XCTAssertEqual(right.maxX, 1600, accuracy: 1e-9)
        let mid = CropMath.cropRect(tileWidth: 1600, tileHeight: 900, focusX: 0.25, focusY: 0.5)
        XCTAssertEqual(mid.midX, 400, accuracy: 1e-9)
        let beyond = CropMath.cropRect(tileWidth: 1600, tileHeight: 900, focusX: 7, focusY: -3)
        XCTAssertEqual(beyond.maxX, 1600, accuracy: 1e-9)
    }

    func testZoomShrinksTheCrop() {
        let a = CropMath.cropSize(tileWidth: 1000, tileHeight: 2000)
        let b = CropMath.cropSize(tileWidth: 1000, tileHeight: 2000, zoom: 2)
        XCTAssertEqual(b.width, a.width / 2, accuracy: 1e-9)
        XCTAssertEqual(CropMath.cropSize(tileWidth: 1000, tileHeight: 2000, zoom: 0.2).width, a.width, accuracy: 1e-9)
    }

    func testSmartFocusKeepsFaceInUpperThirdWithHeadroom() {
        let face = Rect(x: 0.4, y: 0.10, width: 0.2, height: 0.1)
        let f = CropMath.smartFocus(tileWidth: 128, tileHeight: 340, subject: nil, face: face)
        let r = CropMath.cropRect(tileWidth: 128, tileHeight: 340, focusX: f.x, focusY: f.y)
        let faceTop = 0.10 * 340, faceBottom = 0.20 * 340
        XCTAssertLessThanOrEqual(r.y, faceTop)
        XCTAssertGreaterThanOrEqual(r.maxY, faceBottom)
        XCTAssertEqual(f.x, 0.5, accuracy: 1e-9)
    }

    func testSmartFocusFallsBackToSubjectThenCentre() {
        let s = CropMath.smartFocus(tileWidth: 1000, tileHeight: 1000, subject: Rect(x: 0.6, y: 0.2, width: 0.2, height: 0.2), face: nil)
        XCTAssertEqual(s.x, 0.7, accuracy: 1e-9)
        XCTAssertEqual(s.y, 0.3, accuracy: 1e-9)
        let c = CropMath.smartFocus(tileWidth: 1000, tileHeight: 1000, subject: nil, face: nil)
        XCTAssertEqual(c.x, 0.5)
        XCTAssertEqual(c.y, 0.5)
    }

    func testOutputSizesAreExactNineBySixteen() {
        for w in CropMath.outputWidths {
            let s = CropMath.outputSize(width: w)
            XCTAssertEqual(s.width * 16, s.height * 9)
        }
        XCTAssertEqual(CropMath.outputSize(width: 1080).height, 1920)
        XCTAssertEqual(CropMath.outputSize(width: 1000).width * 16, CropMath.outputSize(width: 1000).height * 9)
    }

    func testFitRectNeverStretchesAndIsCentred() {
        for (w, h) in sizes {
            let r = CropMath.fitRect(srcWidth: Int(w), srcHeight: Int(h), outWidth: 1080, outHeight: 1920)
            XCTAssertLessThanOrEqual(r.width, 1080)
            XCTAssertLessThanOrEqual(r.height, 1920)
            XCTAssertTrue(r.width == 1080 || r.height == 1920, "fills one dimension \(w)x\(h)")
            XCTAssertEqual(Double(r.width) / Double(r.height), w / h, accuracy: 0.6 / Double(min(r.width, r.height)) * 2, "aspect kept \(w)x\(h)")
            XCTAssertLessThanOrEqual(abs(r.x - (1080 - r.width - r.x)), 1)
            XCTAssertLessThanOrEqual(abs(r.y - (1920 - r.height - r.y)), 1)
        }
    }

    func testFitRectOfAnExactNineBySixteenFillsTheCanvas() {
        XCTAssertEqual(CropMath.fitRect(srcWidth: 540, srcHeight: 960, outWidth: 1080, outHeight: 1920), IntRect(x: 0, y: 0, width: 1080, height: 1920))
        XCTAssertTrue(CropMath.nearlyFillsFrame(srcWidth: 1079, srcHeight: 1920))
        XCTAssertTrue(CropMath.nearlyFillsFrame(srcWidth: 540, srcHeight: 960))
        XCTAssertFalse(CropMath.nearlyFillsFrame(srcWidth: 1000, srcHeight: 1000))
        XCTAssertFalse(CropMath.nearlyFillsFrame(srcWidth: 128, srcHeight: 340))
    }

    func testCoverRectAlwaysCoversTheCanvas() {
        for (w, h) in sizes {
            let r = CropMath.coverRect(srcWidth: Int(w), srcHeight: Int(h), outWidth: 1080, outHeight: 1920)
            XCTAssertLessThanOrEqual(r.x, 0)
            XCTAssertLessThanOrEqual(r.y, 0)
            XCTAssertGreaterThanOrEqual(r.maxX, 1080)
            XCTAssertGreaterThanOrEqual(r.maxY, 1920)
            XCTAssertEqual(r.width / r.height, w / h, accuracy: 1e-9)
        }
    }

    func testIntegerSupersetContainsCropAndStaysInImage() {
        let r = Rect(x: 10.4, y: 20.6, width: 99.2, height: 176.3)
        let s = CropMath.integerSuperset(of: r, imageWidth: 128, imageHeight: 340)
        XCTAssertLessThanOrEqual(Double(s.x), r.x)
        XCTAssertLessThanOrEqual(Double(s.y), r.y)
        XCTAssertGreaterThanOrEqual(Double(s.maxX), min(r.maxX, 128))
        XCTAssertLessThanOrEqual(s.maxX, 128)
        XCTAssertLessThanOrEqual(s.maxY, 340)
        let edge = CropMath.integerSuperset(of: Rect(x: 0, y: 0, width: 128, height: 227.5), imageWidth: 128, imageHeight: 340)
        XCTAssertEqual(edge.x, 0)
        XCTAssertEqual(edge.width, 128)
    }

    func testUpscaleDecision() {
        XCTAssertTrue(CropMath.wantsUpscale(cropWidth: 128, outWidth: 1080))
        XCTAssertTrue(CropMath.wantsUpscale(cropWidth: 720, outWidth: 1080))
        XCTAssertTrue(CropMath.wantsUpscale(cropWidth: 721, outWidth: 1080))
        XCTAssertTrue(CropMath.wantsUpscale(cropWidth: 1000, outWidth: 1080))
        XCTAssertFalse(CropMath.wantsUpscale(cropWidth: 1075, outWidth: 1080))
        XCTAssertFalse(CropMath.wantsUpscale(cropWidth: 3000, outWidth: 1080))
        XCTAssertFalse(CropMath.wantsUpscale(cropWidth: 0, outWidth: 1080))
    }
}
