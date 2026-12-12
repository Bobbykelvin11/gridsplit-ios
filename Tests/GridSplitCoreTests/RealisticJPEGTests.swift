import XCTest
import Foundation
@testable import GridSplitCore

/// Regression tests for 1.1.0: real collages are JPEG files. Their thin white gutters ring, bleed and get off-white, which used
/// to make the detector give up and return a single 1 x 1 tile ("the app doesn't do anything").
enum JPEGSim {
    static let lumaQ: [Double] = [
        16, 11, 10, 16, 24, 40, 51, 61, 12, 12, 14, 19, 26, 58, 60, 55, 14, 13, 16, 24, 40, 57, 69, 56, 14, 17, 22, 29, 51, 87, 80, 62,
        18, 22, 37, 56, 68, 109, 103, 77, 24, 35, 55, 64, 81, 104, 113, 92, 49, 64, 78, 87, 103, 121, 120, 101, 72, 92, 95, 98, 112, 100, 103, 99]
    static let chromaQ: [Double] = [
        17, 18, 24, 47, 99, 99, 99, 99, 18, 21, 26, 66, 99, 99, 99, 99, 24, 26, 56, 99, 99, 99, 99, 99, 47, 66, 99, 99, 99, 99, 99, 99] + [Double](repeating: 99, count: 32)

    static let cosT: [[Double]] = (0..<8).map { u in (0..<8).map { x in cos(Double(2 * x + 1) * Double(u) * .pi / 16) } }

    static func dctQuant(_ plane: inout [Double], w: Int, h: Int, q: [Double], scale: Double) {
        let pw = (w + 7) / 8 * 8, ph = (h + 7) / 8 * 8
        var padded = [Double](repeating: 0, count: pw * ph)
        for y in 0..<ph { for x in 0..<pw { padded[y * pw + x] = plane[min(y, h - 1) * w + min(x, w - 1)] - 128 } }
        var blk = [Double](repeating: 0, count: 64), co = [Double](repeating: 0, count: 64), tmp = [Double](repeating: 0, count: 64)
        for by in stride(from: 0, to: ph, by: 8) {
            for bx in stride(from: 0, to: pw, by: 8) {
                for y in 0..<8 { for x in 0..<8 { blk[y * 8 + x] = padded[(by + y) * pw + bx + x] } }
                // forward
                for v in 0..<8 { for x in 0..<8 { var s = 0.0; for y in 0..<8 { s += blk[y * 8 + x] * cosT[v][y] }; tmp[v * 8 + x] = s } }
                for v in 0..<8 { for u in 0..<8 {
                    var s = 0.0; for x in 0..<8 { s += tmp[v * 8 + x] * cosT[u][x] }
                    let cu = u == 0 ? 1 / 2.0.squareRoot() : 1, cv = v == 0 ? 1 / 2.0.squareRoot() : 1
                    let c = 0.25 * cu * cv * s
                    let qq = max(1, (q[v * 8 + u] * scale).rounded())
                    co[v * 8 + u] = (c / qq).rounded() * qq
                } }
                // inverse
                for v in 0..<8 { for x in 0..<8 { var s = 0.0; for u in 0..<8 { let cu = u == 0 ? 1 / 2.0.squareRoot() : 1; s += cu * co[v * 8 + u] * cosT[u][x] }; tmp[v * 8 + x] = s } }
                for y in 0..<8 { for x in 0..<8 {
                    var s = 0.0; for v in 0..<8 { let cv = v == 0 ? 1 / 2.0.squareRoot() : 1; s += cv * tmp[v * 8 + x] * cosT[v][y] }
                    padded[(by + y) * pw + bx + x] = 0.25 * s
                } }
            }
        }
        for y in 0..<h { for x in 0..<w { plane[y * w + x] = padded[y * pw + x] + 128 } }
    }

    /// Round-trips an image through a JPEG-like codec: YCbCr, 4:2:0 chroma, 8x8 DCT with the standard tables at `quality`.
    static func roundTrip(_ img: RGBImage, quality: Int) -> RGBImage {
        let w = img.width, h = img.height
        let scale = quality < 50 ? 50.0 / Double(quality) : 2 - Double(quality) / 50.0
        var Y = [Double](repeating: 0, count: w * h), Cb = Y, Cr = Y
        for i in 0..<(w * h) {
            let r = Double(img.bytes[i * 3]), g = Double(img.bytes[i * 3 + 1]), b = Double(img.bytes[i * 3 + 2])
            Y[i] = 0.299 * r + 0.587 * g + 0.114 * b
            Cb[i] = 128 - 0.168736 * r - 0.331264 * g + 0.5 * b
            Cr[i] = 128 + 0.5 * r - 0.418688 * g - 0.081312 * b
        }
        let cw = (w + 1) / 2, ch = (h + 1) / 2
        var cb = [Double](repeating: 0, count: cw * ch), cr = cb
        for y in 0..<ch { for x in 0..<cw {
            var sb = 0.0, sr = 0.0, n = 0.0
            for dy in 0..<2 { for dx in 0..<2 { let xx = min(w - 1, 2 * x + dx), yy = min(h - 1, 2 * y + dy); sb += Cb[yy * w + xx]; sr += Cr[yy * w + xx]; n += 1 } }
            cb[y * cw + x] = sb / n; cr[y * cw + x] = sr / n
        } }
        dctQuant(&Y, w: w, h: h, q: lumaQ, scale: scale)
        dctQuant(&cb, w: cw, h: ch, q: chromaQ, scale: scale)
        dctQuant(&cr, w: cw, h: ch, q: chromaQ, scale: scale)
        var out = img
        for y in 0..<h { for x in 0..<w {
            let yy = Y[y * w + x], b = cb[(y / 2) * cw + x / 2] - 128, r = cr[(y / 2) * cw + x / 2] - 128
            let R = yy + 1.402 * r, G = yy - 0.344136 * b - 0.714136 * r, B = yy + 1.772 * b
            let o = (y * w + x) * 3
            out.bytes[o] = UInt8(max(0, min(255, R.rounded()))); out.bytes[o + 1] = UInt8(max(0, min(255, G.rounded()))); out.bytes[o + 2] = UInt8(max(0, min(255, B.rounded())))
        } }
        return out
    }
}

final class RealisticJPEGTests: XCTestCase {
    private func check(_ c: SynthCollage, name: String, file: StaticString = #filePath, line: UInt = #line) {
        let d = GridDetector.detect(c.image)
        XCTAssertEqual(d.layout.rows, c.rows, "\(name): rows", file: file, line: line)
        XCTAssertEqual(d.layout.columns, c.cols, "\(name): columns", file: file, line: line)
        guard d.layout.rows == c.rows, d.layout.columns == c.cols else { return }
        let tiles = d.layout.tiles(trim: 3)
        for (t, truth) in zip(tiles, c.truth) {
            // The tile (after the standard 3 px trim) must lie inside the true picture: zero gutter leakage.
            let x0 = Int(t.rect.x.rounded(.up)), y0 = Int(t.rect.y.rounded(.up))
            let x1 = Int((t.rect.x + t.rect.width).rounded(.down)), y1 = Int((t.rect.y + t.rect.height).rounded(.down))
            XCTAssertGreaterThanOrEqual(x0, truth.x, "\(name): left leak", file: file, line: line)
            XCTAssertGreaterThanOrEqual(y0, truth.y, "\(name): top leak", file: file, line: line)
            XCTAssertLessThanOrEqual(x1, truth.x + truth.width, "\(name): right leak", file: file, line: line)
            XCTAssertLessThanOrEqual(y1, truth.y + truth.height, "\(name): bottom leak", file: file, line: line)
            XCTAssertGreaterThan(Double(x1 - x0), 0.8 * Double(truth.width), "\(name): lost too much width", file: file, line: line)
            XCTAssertGreaterThan(Double(y1 - y0), 0.8 * Double(truth.height), "\(name): lost too much height", file: file, line: line)
        }
    }

    private func jpeg(rows: Int, cols: Int, tw: Int, th: Int, gutter: Int, color: RGB = .white, margin: Int = 0, quality: Int, noise: Double = 4) -> SynthCollage {
        var c = Synth.collage(rows: rows, cols: cols, tileWidth: tw, tileHeight: th, gutter: gutter, gutterColor: color, margin: margin, noise: noise)
        c.image = JPEGSim.roundTrip(c.image, quality: quality)
        return c
    }

    func testJPEG3x6TallPortraitThinWhiteGutters() {
        for (g, q) in [(2, 75), (3, 80), (4, 85), (6, 75)] {
            check(jpeg(rows: 3, cols: 6, tw: 250, th: 660, gutter: g, quality: q), name: "3x6 gutter \(g) q\(q)")
        }
    }
    func testJPEG3x6WithOuterWhiteBorder() { check(jpeg(rows: 3, cols: 6, tw: 200, th: 530, gutter: 4, margin: 8, quality: 80), name: "3x6 border") }
    func testJPEG2x2() { check(jpeg(rows: 2, cols: 2, tw: 400, th: 700, gutter: 3, quality: 80), name: "2x2") }
    func testJPEG3x3() { check(jpeg(rows: 3, cols: 3, tw: 300, th: 530, gutter: 4, quality: 75), name: "3x3") }
    func testJPEG2x3() { check(jpeg(rows: 2, cols: 3, tw: 300, th: 530, gutter: 3, quality: 85), name: "2x3") }
    func testJPEG4x4() { check(jpeg(rows: 4, cols: 4, tw: 220, th: 390, gutter: 2, quality: 75), name: "4x4") }
    func testJPEGOffWhiteGutters() { check(jpeg(rows: 3, cols: 6, tw: 250, th: 660, gutter: 4, color: RGB(238, 236, 230), quality: 78), name: "off-white") }
    func testJPEGBlackGutters() { check(jpeg(rows: 3, cols: 6, tw: 250, th: 660, gutter: 3, color: .black, quality: 78), name: "black") }

    func testJPEGGuttersInterruptedByPictureContent() {
        var c = jpeg(rows: 3, cols: 6, tw: 250, th: 660, gutter: 4, quality: 85)
        // Paint "content" across ~12% of a few gutters before the codec so they have gaps.
        var raw = Synth.collage(rows: 3, cols: 6, tileWidth: 250, tileHeight: 660, gutter: 4)
        let gx = 250, gy = 660
        raw.image.fill(IntRect(x: gx - 20, y: 100, width: 44, height: 4 + 40), with: RGB(90, 60, 50)) // crosses vertical gutter 1
        raw.image.fill(IntRect(x: 3 * (250 + 4) + 100, y: gy, width: 90, height: 4), with: RGB(60, 90, 120)) // crosses a horizontal gutter
        raw.image = JPEGSim.roundTrip(raw.image, quality: 80)
        c = raw
        check(c, name: "interrupted gutters")
    }

    func testJPEGLargerCollageIsDownscaledAndStillDetected() { check(jpeg(rows: 3, cols: 6, tw: 330, th: 880, gutter: 5, quality: 80), name: "large 3x6") }
}

final class FixedGridTests: XCTestCase {
    private func check(_ c: SynthCollage, rows: Int, cols: Int, name: String) {
        let d = GridDetector.fixedGrid(c.image, rows: rows, columns: cols)
        XCTAssertEqual(d.layout.rows, rows, name); XCTAssertEqual(d.layout.columns, cols, name)
        let tiles = d.layout.tiles(trim: 3)
        XCTAssertEqual(tiles.count, c.truth.count, name)
        for (t, truth) in zip(tiles, c.truth) {
            XCTAssertGreaterThanOrEqual(Int(t.rect.x.rounded(.up)), truth.x, "\(name) left")
            XCTAssertGreaterThanOrEqual(Int(t.rect.y.rounded(.up)), truth.y, "\(name) top")
            XCTAssertLessThanOrEqual(Int(t.rect.maxX.rounded(.down)), truth.maxX, "\(name) right")
            XCTAssertLessThanOrEqual(Int(t.rect.maxY.rounded(.down)), truth.maxY, "\(name) bottom")
        }
    }
    func testFixed3x6OnWhiteGutters() { check(Synth.collage(rows: 3, cols: 6, tileWidth: 250, tileHeight: 660, gutter: 4, soften: true), rows: 3, cols: 6, name: "3x6") }
    func testFixed2x2OnSoftWhiteGutters() { check(Synth.collage(rows: 2, cols: 2, tileWidth: 300, tileHeight: 500, gutter: 3, noise: 6, soften: true), rows: 2, cols: 2, name: "2x2") }
    func testFixedGridWithNoGuttersSplitsEvenly() {
        let c = Synth.collage(rows: 3, cols: 3, tileWidth: 150, tileHeight: 260, gutter: 0)
        let d = GridDetector.fixedGrid(c.image, rows: 3, columns: 3)
        XCTAssertEqual(d.layout.tileCount, 9)
        for (t, truth) in zip(d.layout.tiles(trim: 0), c.truth) {
            XCTAssertEqual(t.rect.x, Double(truth.x), accuracy: 3); XCTAssertEqual(t.rect.y, Double(truth.y), accuracy: 3)
        }
    }
    func testFixedGridDifferentFromDetectedStillWorks() {
        // Auto finds 3x3; the user asks for 3x3 exactly and for 1x3 (columns only).
        let c = Synth.collage(rows: 3, cols: 3, gutter: 4)
        XCTAssertEqual(GridDetector.fixedGrid(c.image, rows: 1, columns: 3).layout.tileCount, 3)
        XCTAssertEqual(GridDetector.fixedGrid(c.image, rows: 3, columns: 3).layout.tileCount, 9)
    }
}
