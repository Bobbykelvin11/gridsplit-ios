import Foundation

/// A gutter (the strip between two tiles). `start..<end` in image pixels. Width 0 means a bare edge with no gutter strip.
public struct Separator: Equatable, Codable {
    public var start: Double
    public var end: Double

    public init(start: Double, end: Double) { self.start = start; self.end = max(start, end) }
    public init(center: Double, width: Double = 0) { self.init(start: center - width / 2, end: center + width / 2) }

    public var center: Double { (start + end) / 2 }
    public var width: Double { end - start }

    public mutating func move(toCenter c: Double) {
        let w = width
        start = c - w / 2
        end = c + w / 2
    }
}

/// Which sides of a tile touch a real gutter or border strip (those sides get the extra edge clean-up).
public struct TileSides: Equatable {
    public var left = false, right = false, top = false, bottom = false
    public init(left: Bool = false, right: Bool = false, top: Bool = false, bottom: Bool = false) {
        self.left = left; self.right = right; self.top = top; self.bottom = bottom
    }
}

public struct TileInfo: Equatable {
    public let index: Int
    public let row: Int
    public let col: Int
    /// Tile area in image pixels, after the gutter trim has been applied.
    public let rect: Rect
    public let sides: TileSides
}

/// Rows x columns of tiles inside a collage image, described by outer margins plus the gutters between tiles.
public struct GridLayout: Equatable, Codable {
    public var width: Int
    public var height: Int
    public var marginLeft: Double = 0
    public var marginRight: Double = 0
    public var marginTop: Double = 0
    public var marginBottom: Double = 0
    /// Vertical gutters (between columns), left to right.
    public var vSeps: [Separator] = []
    /// Horizontal gutters (between rows), top to bottom.
    public var hSeps: [Separator] = []

    public init(width: Int, height: Int) { self.width = width; self.height = height }

    public var columns: Int { vSeps.count + 1 }
    public var rows: Int { hSeps.count + 1 }
    public var tileCount: Int { rows * columns }

    /// An evenly divided grid with no gutters.
    public static func uniform(width: Int, height: Int, rows: Int, columns: Int) -> GridLayout {
        var l = GridLayout(width: width, height: height)
        let c = max(1, columns), r = max(1, rows)
        if c > 1 { for i in 1..<c { l.vSeps.append(Separator(center: Double(width) * Double(i) / Double(c))) } }
        if r > 1 { for i in 1..<r { l.hSeps.append(Separator(center: Double(height) * Double(i) / Double(r))) } }
        return l
    }

    /// Re-divide to a new rows x columns count, keeping any outer margins and the gutter width of the first gutter.
    public func resized(rows: Int, columns: Int) -> GridLayout {
        var l = GridLayout(width: width, height: height)
        l.marginLeft = marginLeft; l.marginRight = marginRight; l.marginTop = marginTop; l.marginBottom = marginBottom
        let gw = vSeps.first?.width ?? hSeps.first?.width ?? 0
        let c = max(1, columns), r = max(1, rows)
        let innerW = Double(width) - marginLeft - marginRight, innerH = Double(height) - marginTop - marginBottom
        if c > 1 { for i in 1..<c { l.vSeps.append(Separator(center: marginLeft + innerW * Double(i) / Double(c), width: gw)) } }
        if r > 1 { for i in 1..<r { l.hSeps.append(Separator(center: marginTop + innerH * Double(i) / Double(r), width: gw)) } }
        return l
    }

    private static func spans(margin0: Double, margin1: Double, seps: [Separator], dim: Double) -> [(Double, Double)] {
        var out: [(Double, Double)] = []
        var start = margin0
        for s in seps { out.append((start, s.start)); start = s.end }
        out.append((start, dim - margin1))
        return out
    }

    public func columnSpans() -> [(Double, Double)] {
        GridLayout.spans(margin0: marginLeft, margin1: marginRight, seps: vSeps, dim: Double(width))
    }

    public func rowSpans() -> [(Double, Double)] {
        GridLayout.spans(margin0: marginTop, margin1: marginBottom, seps: hSeps, dim: Double(height))
    }

    /// Row-major tiles. `trim` pulls every edge inward by that many pixels so no gutter or border line can survive.
    public func tiles(trim: Double) -> [TileInfo] {
        let cols = columnSpans(), rws = rowSpans()
        var out: [TileInfo] = []
        let t = max(0, trim)
        for (r, ry) in rws.enumerated() {
            for (c, cx) in cols.enumerated() {
                var x0 = cx.0 + t, x1 = cx.1 - t, y0 = ry.0 + t, y1 = ry.1 - t
                if x1 - x0 < 4 { let m = (cx.0 + cx.1) / 2; x0 = m - 2; x1 = m + 2 }
                if y1 - y0 < 4 { let m = (ry.0 + ry.1) / 2; y0 = m - 2; y1 = m + 2 }
                x0 = max(0, x0); y0 = max(0, y0)
                x1 = min(Double(width), x1); y1 = min(Double(height), y1)
                let sides = TileSides(
                    left: c > 0 ? vSeps[c - 1].width > 0 : marginLeft > 0,
                    right: c < cols.count - 1 ? vSeps[c].width > 0 : marginRight > 0,
                    top: r > 0 ? hSeps[r - 1].width > 0 : marginTop > 0,
                    bottom: r < rws.count - 1 ? hSeps[r].width > 0 : marginBottom > 0)
                out.append(TileInfo(index: r * cols.count + c, row: r, col: c,
                                    rect: Rect(x: x0, y: y0, width: x1 - x0, height: y1 - y0), sides: sides))
            }
        }
        return out
    }

    /// Moves a vertical gutter, keeping a minimum tile width on both sides.
    public mutating func moveVerticalSeparator(_ i: Int, toCenter c: Double, minTile: Double = 16) {
        guard vSeps.indices.contains(i) else { return }
        let lo = (i == 0 ? marginLeft : vSeps[i - 1].end) + minTile + vSeps[i].width / 2
        let hi = (i == vSeps.count - 1 ? Double(width) - marginRight : vSeps[i + 1].start) - minTile - vSeps[i].width / 2
        guard lo <= hi else { return }
        vSeps[i].move(toCenter: min(max(c, lo), hi))
    }

    public mutating func moveHorizontalSeparator(_ i: Int, toCenter c: Double, minTile: Double = 16) {
        guard hSeps.indices.contains(i) else { return }
        let lo = (i == 0 ? marginTop : hSeps[i - 1].end) + minTile + hSeps[i].width / 2
        let hi = (i == hSeps.count - 1 ? Double(height) - marginBottom : hSeps[i + 1].start) - minTile - hSeps[i].width / 2
        guard lo <= hi else { return }
        hSeps[i].move(toCenter: min(max(c, lo), hi))
    }

    /// Scales x and y separately (detection ran on a smaller copy of the picture).
    public func scaled(fx: Double, fy: Double, toWidth w: Int, height h: Int) -> GridLayout {
        var l = GridLayout(width: w, height: h)
        l.marginLeft = marginLeft * fx; l.marginRight = marginRight * fx
        l.marginTop = marginTop * fy; l.marginBottom = marginBottom * fy
        l.vSeps = vSeps.map { Separator(start: $0.start * fx, end: $0.end * fx) }
        l.hSeps = hSeps.map { Separator(start: $0.start * fy, end: $0.end * fy) }
        return l
    }

    /// Scales every coordinate (used when detection ran on a downscaled copy).
    public func scaled(by f: Double, toWidth w: Int, height h: Int) -> GridLayout {
        var l = GridLayout(width: w, height: h)
        l.marginLeft = marginLeft * f; l.marginRight = marginRight * f
        l.marginTop = marginTop * f; l.marginBottom = marginBottom * f
        l.vSeps = vSeps.map { Separator(start: $0.start * f, end: $0.end * f) }
        l.hSeps = hSeps.map { Separator(start: $0.start * f, end: $0.end * f) }
        return l
    }
}
