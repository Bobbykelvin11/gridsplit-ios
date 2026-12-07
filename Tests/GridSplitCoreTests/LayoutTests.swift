import XCTest
@testable import GridSplitCore

final class LayoutTests: XCTestCase {
    func testUniformGridEvenlyDivides() {
        let l = GridLayout.uniform(width: 600, height: 900, rows: 3, columns: 2)
        XCTAssertEqual(l.rows, 3)
        XCTAssertEqual(l.columns, 2)
        let tiles = l.tiles(trim: 0)
        XCTAssertEqual(tiles.count, 6)
        XCTAssertEqual(tiles[0].rect, Rect(x: 0, y: 0, width: 300, height: 300))
        XCTAssertEqual(tiles[5].rect, Rect(x: 300, y: 600, width: 300, height: 300))
        XCTAssertFalse(tiles[0].sides.right)   // no gutter strip, nothing to clean
    }

    func testTrimShrinksEveryEdgeButNeverOutsideImage() {
        let l = GridLayout.uniform(width: 400, height: 400, rows: 2, columns: 2)
        let t = l.tiles(trim: 3)
        XCTAssertEqual(t[0].rect, Rect(x: 3, y: 3, width: 194, height: 194))
        XCTAssertEqual(t[3].rect.maxX, 397)
        XCTAssertEqual(t[3].rect.maxY, 397)
    }

    func testResizeKeepsMarginsAndGutterWidth() {
        var l = GridLayout(width: 1000, height: 1000)
        l.marginLeft = 10; l.marginRight = 10; l.marginTop = 10; l.marginBottom = 10
        l.vSeps = [Separator(center: 500, width: 6)]
        let r = l.resized(rows: 2, columns: 4)
        XCTAssertEqual(r.columns, 4)
        XCTAssertEqual(r.rows, 2)
        XCTAssertEqual(r.vSeps[0].width, 6)
        XCTAssertEqual(r.marginLeft, 10)
        let tiles = r.tiles(trim: 0)
        XCTAssertGreaterThanOrEqual(tiles[0].rect.x, 10)
    }

    func testMovingSeparatorIsClampedBetweenNeighbours() {
        var l = GridLayout.uniform(width: 900, height: 300, rows: 1, columns: 3)
        l.moveVerticalSeparator(0, toCenter: 5000)
        XCTAssertLessThanOrEqual(l.vSeps[0].center, l.vSeps[1].start - 16)
        l.moveVerticalSeparator(1, toCenter: -100)
        XCTAssertGreaterThanOrEqual(l.vSeps[1].center, l.vSeps[0].end + 16)
        l.moveVerticalSeparator(0, toCenter: 250)
        XCTAssertEqual(l.vSeps[0].center, 250)
    }

    func testTinyCellsNeverCollapseToNothing() {
        var l = GridLayout.uniform(width: 20, height: 20, rows: 2, columns: 2)
        l.vSeps[0].move(toCenter: 10)
        for t in l.tiles(trim: 9) {
            XCTAssertGreaterThanOrEqual(t.rect.width, 4)
            XCTAssertGreaterThanOrEqual(t.rect.height, 4)
        }
    }

    func testEdgeCleanerShavesLeftoverGutterLines() {
        var img = RGBImage(width: 100, height: 100, fill: RGB(120, 80, 40))
        img.fill(IntRect(x: 0, y: 0, width: 3, height: 100), with: .white)
        img.fill(IntRect(x: 0, y: 97, width: 100, height: 3), with: .white)
        let r = EdgeCleaner.clean(img, rect: IntRect(x: 0, y: 0, width: 100, height: 100), ref: .white,
                                  sides: TileSides(left: true, right: true, top: true, bottom: true))
        XCTAssertEqual(r.x, 3)
        XCTAssertEqual(r.maxY, 97)
        XCTAssertEqual(r.y, 0)
        XCTAssertEqual(r.maxX, 100)
    }

    func testEdgeCleanerLeavesUnflaggedSidesAndRealContent() {
        var img = RGBImage(width: 60, height: 60, fill: RGB(120, 80, 40))
        img.fill(IntRect(x: 0, y: 0, width: 2, height: 60), with: .white)
        let untouched = EdgeCleaner.clean(img, rect: IntRect(x: 0, y: 0, width: 60, height: 60), ref: .white, sides: TileSides())
        XCTAssertEqual(untouched, IntRect(x: 0, y: 0, width: 60, height: 60))
        let content = EdgeCleaner.clean(RGBImage(width: 60, height: 60, fill: RGB(120, 80, 40)), rect: IntRect(x: 0, y: 0, width: 60, height: 60),
                                        ref: .white, sides: TileSides(left: true, right: true, top: true, bottom: true))
        XCTAssertEqual(content, IntRect(x: 0, y: 0, width: 60, height: 60))
    }

    func testEdgeCleanerNeverTrimsMoreThanTheLimit() {
        let img = RGBImage(width: 100, height: 100, fill: .white)
        let r = EdgeCleaner.clean(img, rect: IntRect(x: 0, y: 0, width: 100, height: 100), ref: .white,
                                  sides: TileSides(left: true, right: true, top: true, bottom: true), maxTrim: 5)
        XCTAssertEqual(r, IntRect(x: 5, y: 5, width: 90, height: 90))
    }
}
