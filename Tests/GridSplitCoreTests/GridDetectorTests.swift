import XCTest
@testable import GridSplitCore

final class GridDetectorTests: XCTestCase {

    /// Detects, cuts tiles with the default 2 px trim plus the edge cleaner, and checks every tile is inside the true tile
    /// (no gutter or border pixel can survive) and not over-trimmed.
    private func assertClean(_ c: SynthCollage, method: DetectionMethod? = nil, file: StaticString = #filePath, line: UInt = #line) {
        let d = GridDetector.detect(c.image)
        XCTAssertEqual(d.layout.rows, c.rows, "rows", file: file, line: line)
        XCTAssertEqual(d.layout.columns, c.cols, "columns", file: file, line: line)
        if let m = method { XCTAssertEqual(d.method, m, file: file, line: line) }
        guard d.layout.rows == c.rows, d.layout.columns == c.cols else { return }
        let tiles = d.layout.tiles(trim: 3)
        for (t, truth) in zip(tiles, c.truth) {
            var r = IntRect(x: Int(t.rect.x.rounded(.up)), y: Int(t.rect.y.rounded(.up)),
                            width: Int(t.rect.maxX.rounded(.down)) - Int(t.rect.x.rounded(.up)),
                            height: Int(t.rect.maxY.rounded(.down)) - Int(t.rect.y.rounded(.up)))
            if let g = d.gutterColor { r = EdgeCleaner.clean(c.image, rect: r, ref: g, sides: t.sides) }
            XCTAssertGreaterThanOrEqual(r.x, truth.x, "left leak tile \(t.index)", file: file, line: line)
            XCTAssertGreaterThanOrEqual(r.y, truth.y, "top leak tile \(t.index)", file: file, line: line)
            XCTAssertLessThanOrEqual(r.maxX, truth.maxX, "right leak tile \(t.index)", file: file, line: line)
            XCTAssertLessThanOrEqual(r.maxY, truth.maxY, "bottom leak tile \(t.index)", file: file, line: line)
            XCTAssertLessThanOrEqual(r.x - truth.x, 8, "over-trimmed left tile \(t.index)", file: file, line: line)
            XCTAssertLessThanOrEqual(truth.maxX - r.maxX, 8, "over-trimmed right tile \(t.index)", file: file, line: line)
            XCTAssertLessThanOrEqual(r.y - truth.y, 8, "over-trimmed top tile \(t.index)", file: file, line: line)
            XCTAssertLessThanOrEqual(truth.maxY - r.maxY, 8, "over-trimmed bottom tile \(t.index)", file: file, line: line)
        }
    }

    func testWhiteGutters3x6() { assertClean(Synth.collage(rows: 3, cols: 6, gutter: 4), method: .gutters) }
    func testWhiteGutters2x2() { assertClean(Synth.collage(rows: 2, cols: 2, tileWidth: 300, tileHeight: 500, gutter: 3), method: .gutters) }
    func testBlackGuttersWithMargin3x3() { assertClean(Synth.collage(rows: 3, cols: 3, gutter: 6, gutterColor: .black, margin: 10), method: .gutters) }
    func testPinkGutters() { assertClean(Synth.collage(rows: 2, cols: 4, gutter: 5, gutterColor: RGB(250, 205, 215), margin: 4), method: .gutters) }
    func testSingleRowEightPixelGutters() { assertClean(Synth.collage(rows: 1, cols: 5, gutter: 8)) }
    func testSingleColumn() { assertClean(Synth.collage(rows: 4, cols: 1, tileWidth: 200, tileHeight: 200, gutter: 6)) }
    func testNoisyWhiteGutters() { assertClean(Synth.collage(rows: 3, cols: 6, gutter: 4, noise: 6, soften: true)) }
    func testThinGutterSoftened4x3() { assertClean(Synth.collage(rows: 4, cols: 3, tileWidth: 200, tileHeight: 355, gutter: 2, soften: true)) }
    func testOnePixelGutterSoftened() { assertClean(Synth.collage(rows: 4, cols: 3, tileWidth: 200, tileHeight: 355, gutter: 1, gutterColor: .black, soften: true)) }

    func testNoGutters3x6UsesEdges() { assertClean(Synth.collage(rows: 3, cols: 6, gutter: 0), method: .edges) }
    func testNoGutters2x2UsesEdges() { assertClean(Synth.collage(rows: 2, cols: 2, tileWidth: 300, tileHeight: 500, gutter: 0), method: .edges) }
    func testNoGutters2x4Softened() { assertClean(Synth.collage(rows: 2, cols: 4, gutter: 0, soften: true), method: .edges) }

    func testSingleImageIsOneTile() {
        let t = Synth.tile(width: 400, height: 600, index: 4, noise: 3)
        let d = GridDetector.detect(t)
        XCTAssertEqual(d.layout.rows, 1)
        XCTAssertEqual(d.layout.columns, 1)
        XCTAssertEqual(d.method, .none)
    }

    func testWhiteBorderAroundSingleImageIsTrimmedAsMargin() {
        var img = RGBImage(width: 420, height: 620, fill: .white)
        let t = Synth.tile(width: 400, height: 600, index: 2, noise: 3)
        for y in 0..<600 { for x in 0..<400 { img.setPixel(10 + x, 10 + y, t.pixel(x, y)) } }
        let d = GridDetector.detect(img)
        XCTAssertEqual(d.layout.tileCount, 1)
        XCTAssertGreaterThanOrEqual(d.layout.marginLeft, 9)
        XCTAssertGreaterThanOrEqual(d.layout.marginTop, 9)
    }

    func testDetectionOnDownscaledCopyMapsBackToFullSize() {
        let c = Synth.collage(rows: 2, cols: 3, tileWidth: 300, tileHeight: 400, gutter: 8)
        let d = GridDetector.detect(c.image, maxDimension: 500)
        XCTAssertEqual(d.layout.width, c.image.width)
        XCTAssertEqual(d.layout.rows, 2)
        XCTAssertEqual(d.layout.columns, 3)
        let t = d.layout.tiles(trim: 3)
        for (tile, truth) in zip(t, c.truth) {
            XCTAssertGreaterThanOrEqual(tile.rect.x, Double(truth.x) - 0.5)
            XCTAssertLessThanOrEqual(tile.rect.maxX, Double(truth.maxX) + 0.5)
            XCTAssertGreaterThanOrEqual(tile.rect.y, Double(truth.y) - 0.5)
            XCTAssertLessThanOrEqual(tile.rect.maxY, Double(truth.maxY) + 0.5)
        }
    }

    func testGutterColorIsReported() {
        let d = GridDetector.detect(Synth.collage(rows: 2, cols: 2, gutter: 5, gutterColor: .black).image)
        XCTAssertNotNil(d.gutterColor)
        XCTAssertLessThan(d.gutterColor!.distance(to: .black), 20)
    }

    func testTileGeometryIsRowMajorWithCorrectSides() {
        let c = Synth.collage(rows: 2, cols: 3, gutter: 4)
        let d = GridDetector.detect(c.image)
        let t = d.layout.tiles(trim: 0)
        XCTAssertEqual(t.count, 6)
        XCTAssertEqual(t[0].row, 0); XCTAssertEqual(t[0].col, 0)
        XCTAssertEqual(t[4].row, 1); XCTAssertEqual(t[4].col, 1)
        XCTAssertFalse(t[0].sides.left)   // image edge with no border
        XCTAssertTrue(t[0].sides.right)
        XCTAssertTrue(t[0].sides.bottom)
        XCTAssertTrue(t[4].sides.top)
    }
}

final class GridDetectorStressTests: XCTestCase {
    /// 30 collages with random layouts, gutter widths (1-8 px), gutter colours, margins and softness. Every one must
    /// give the right row/column count and clean tiles.
    func testRandomCollagesAreSplitCleanly() {
        var rng = LCG(2026)
        let layouts = [(3, 6), (2, 2), (3, 3), (2, 4), (4, 3), (1, 5), (5, 2)]
        let colors = [RGB.white, RGB.black, RGB(250, 205, 215), RGB(240, 240, 240), RGB(20, 20, 20)]
        let sizes = [(128, 227), (200, 355), (150, 150), (160, 284)]
        var failures: [String] = []
        for i in 0..<30 {
            let (r, c) = layouts[Int(rng.next() * 7) % 7]
            let gutter = [1, 2, 3, 4, 6, 8][Int(rng.next() * 6) % 6]
            let color = colors[Int(rng.next() * 5) % 5]
            let margin = [0, 0, 3, 10][Int(rng.next() * 4) % 4]
            let (tw, th) = sizes[Int(rng.next() * 4) % 4]
            let soften = rng.next() < 0.6
            let col = Synth.collage(rows: r, cols: c, tileWidth: tw, tileHeight: th, gutter: gutter, gutterColor: color,
                                    margin: margin, noise: 2 + rng.next() * 5, soften: soften)
            let d = GridDetector.detect(col.image)
            let label = "case \(i): \(r)x\(c) gutter \(gutter) \(color) margin \(margin) \(tw)x\(th) soften \(soften) -> \(d.layout.rows)x\(d.layout.columns)"
            if d.layout.rows != r || d.layout.columns != c { failures.append(label); continue }
            for (t, truth) in zip(d.layout.tiles(trim: 3), col.truth) {
                var rect = IntRect(x: Int(t.rect.x.rounded(.up)), y: Int(t.rect.y.rounded(.up)),
                                   width: Int(t.rect.maxX.rounded(.down)) - Int(t.rect.x.rounded(.up)),
                                   height: Int(t.rect.maxY.rounded(.down)) - Int(t.rect.y.rounded(.up)))
                if let g = d.gutterColor { rect = EdgeCleaner.clean(col.image, rect: rect, ref: g, sides: t.sides) }
                if rect.x < truth.x || rect.y < truth.y || rect.maxX > truth.maxX || rect.maxY > truth.maxY {
                    failures.append(label + " LEAK tile \(t.index)"); break
                }
            }
        }
        XCTAssertTrue(failures.isEmpty, failures.joined(separator: "\n"))
    }
}
