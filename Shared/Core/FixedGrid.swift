import Foundation

extension GridDetector {
    /// A grid with exactly `rows` x `columns` tiles (the one-tap "3x6", "2x2" ... buttons).
    /// If auto-detection already finds that grid, that result is used. Otherwise the picture is divided evenly and every split
    /// line is snapped onto the nearest real gutter (or, with no gutters, the nearest straight edge) inside a +-10% window,
    /// so thin white lines are still removed even when the tiles are not perfectly equal.
    public static func fixedGrid(_ img: RGBImage, rows: Int, columns: Int) -> GridDetection {
        let rows = min(max(rows, 1), 40), columns = min(max(columns, 1), 40)
        let det = detect(img)
        if det.layout.rows == rows && det.layout.columns == columns { return det }
        let w = img.width, h = img.height
        var layout = GridLayout(width: w, height: h)
        if w < 32 || h < 32 { return GridDetection(layout: GridLayout.uniform(width: w, height: h, rows: rows, columns: columns), method: .none, gutterColor: nil, confidence: 0) }

        var refs: [RGB] = cluster(strictLineColors(img, p: .standard), tolerance: 30).prefix(2).map { $0.color }
        for d in [RGB.white, RGB.black] where !refs.contains(where: { $0.distance(to: d) <= 30 }) { refs.append(d) }
        if let g = det.gutterColor, !refs.contains(where: { $0.distance(to: g) <= 12 }) { refs.insert(g, at: 0) }
        let profiles = refs.map { nearProfile(img, ref: $0, p: .relaxed) }
        let edge = edgeProfiles(img, p: .relaxed)

        struct Snap { var seps: [Separator]; var marginA: Double; var marginB: Double; var gutters: Int; var ref: Int }
        func snap(dim: Int, n: Int, axis: Int) -> Snap {
            let nears: [[Double]] = profiles.map { axis == 0 ? $0.colNear : $0.rowNear }
            let e = axis == 0 ? edge.col : edge.row
            let cell = Double(dim) / Double(n)
            var seps: [Separator] = []
            var gutters = 0
            var votes = [Int](repeating: 0, count: refs.count)
            for j in 1..<max(n, 1) {
                let exp = Int((cell * Double(j)).rounded())
                let win = max(3, Int(0.10 * cell))
                var bestX = -1, bestScore = 0.0, bestRef = 0
                for x in max(0, exp - win)...min(dim - 1, exp + win) {
                    for (ri, nr) in nears.enumerated() {
                        let sc = nr[x] - 0.004 * Double(abs(x - exp))
                        if sc > bestScore { bestScore = sc; bestX = x; bestRef = ri }
                    }
                }
                if bestX >= 0, bestScore >= 0.6 {
                    let nr = nears[bestRef]
                    var lo = bestX, hi = bestX
                    while lo > 0, nr[lo - 1] >= 0.55, bestX - lo < 12 { lo -= 1 }
                    while hi < dim - 1, nr[hi + 1] >= 0.55, hi - bestX < 12 { hi += 1 }
                    seps.append(Separator(start: Double(lo), end: Double(hi + 1)))
                    gutters += 1; votes[bestRef] += 1
                    continue
                }
                var pk = -1, pv = 0.0
                for x in max(0, exp - win)...min(dim - 2, exp + win) where e[x] > pv { pv = e[x]; pk = x }
                if pk >= 0, pv >= 0.25 { seps.append(Separator(center: Double(pk + 1))) } else { seps.append(Separator(center: Double(exp))) }
            }
            // Outer borders are only trimmed when real gutters were found (so a picture's own white edge is never cut).
            let ref = votes.indices.max { votes[$0] < votes[$1] } ?? 0
            var mA = 0.0, mB = 0.0
            if gutters > 0 || n == 1 {
                let nr = nears[ref], cap = max(2, Int(0.08 * Double(dim)))
                var a = 0; while a < cap, a < dim, nr[a] >= 0.8 { a += 1 }
                var b = 0; while b < cap, b < dim, nr[dim - 1 - b] >= 0.8 { b += 1 }
                if gutters > 0 { mA = Double(a); mB = Double(b) }
            }
            return Snap(seps: seps, marginA: mA, marginB: mB, gutters: gutters, ref: ref)
        }
        let sx = snap(dim: w, n: columns, axis: 0), sy = snap(dim: h, n: rows, axis: 1)
        layout.vSeps = sx.seps; layout.hSeps = sy.seps
        layout.marginLeft = sx.marginA; layout.marginRight = sx.marginB
        layout.marginTop = sy.marginA; layout.marginBottom = sy.marginB
        let found = sx.gutters + sy.gutters > 0
        let refIndex = sx.gutters >= sy.gutters ? sx.ref : sy.ref
        return GridDetection(layout: layout, method: found ? .gutters : .none, gutterColor: found ? refs[refIndex] : nil, confidence: found ? 1 : 0)
    }
}
