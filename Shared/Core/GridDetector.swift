import Foundation

public enum DetectionMethod: String, Codable {
    /// Gutter strips of one uniform colour (white, black, any colour) were found.
    case gutters
    /// No gutters, but straight edges that run the full height or width of the collage.
    case edges
    /// Nothing grid-like found: the whole picture is one tile.
    case none
}

public struct GridDetection {
    public var layout: GridLayout
    public var method: DetectionMethod
    /// The gutter / border colour, when one was identified.
    public var gutterColor: RGB?
    /// 0...1. Gutter grids score 1; edge-only grids score the average edge strength.
    public var confidence: Double
}

/// Finds the rows x columns grid inside a collage picture.
///
/// 1. Gutters: a row or column counts as gutter when at least 85% of its pixels are within a tolerance of one colour
///    (the colour is learned from perfectly uniform lines, white and black are always tried). The colour that gives the most
///    consistent grid wins. Each gutter is grown a few pixels to swallow JPEG ringing and soft edges.
/// 2. Missing gutters: an oversized cell (about 2x its neighbours) is split at the strongest straight edge near the expected position.
/// 3. No gutters at all: straight edges that cross at least 60% of the picture are used as split lines.
public enum GridDetector {
    /// Detection thresholds. `standard` is tried first; the looser presets only run when nothing was found, so real-world collages with
    /// noisy, off-white, interrupted or very thin gutters still split instead of coming back as 1 x 1.
    struct Params {
        var strictFraction = 0.90, strictTolerance = 14
        var nearTolerance = 46, tightTolerance = 22, nearFraction = 0.85, thinRun = 3
        var growTolerance = 50, growFraction = 0.70, growMax = 4
        var edgeStep = 24, edgeFraction = 0.60
        var weakFloor = 0.3, weakMean = 0.35, weakMeanTwo = 0.55
        var stepJump = 20.0
        static let standard = Params()
        static let relaxed = Params(strictFraction: 0.85, strictTolerance: 22, nearTolerance: 60, tightTolerance: 30, nearFraction: 0.72, thinRun: 4,
                                    growTolerance: 66, growFraction: 0.60, growMax: 5, edgeStep: 18, edgeFraction: 0.50,
                                    weakFloor: 0.24, weakMean: 0.30, weakMeanTwo: 0.45, stepJump: 16)
        static let loose = Params(strictFraction: 0.80, strictTolerance: 30, nearTolerance: 72, tightTolerance: 38, nearFraction: 0.62, thinRun: 5,
                                  growTolerance: 80, growFraction: 0.52, growMax: 6, edgeStep: 14, edgeFraction: 0.40,
                                  weakFloor: 0.2, weakMean: 0.26, weakMeanTwo: 0.38, stepJump: 12)
    }

    struct NearProfile {
        var colNear: [Double], rowNear: [Double], colGrow: [Double], rowGrow: [Double]
        var colTight: [Double], rowTight: [Double]
    }

    struct AxisResult {
        var marginA = 0.0
        var marginB = 0.0
        var inner: [Separator] = []
    }

    // MARK: Public API

    public static func detect(_ image: RGBImage, maxDimension: Int = 4096) -> GridDetection {
        let first = detectScaled(image, maxDimension: maxDimension, p: .standard)
        if first.layout.tileCount > 1 { return first }
        // Nothing found: retry with looser thresholds. To avoid inventing a grid in a single picture, a looser result is only
        // trusted when it is made of real gutters and has at least two separators.
        for p in [Params.relaxed, .loose] {
            let d = detectScaled(image, maxDimension: maxDimension, p: p)
            if d.method == .gutters, d.layout.vSeps.count + d.layout.hSeps.count >= 2 { return d }
        }
        return first
    }

    static func detectScaled(_ image: RGBImage, maxDimension: Int, p: Params) -> GridDetection {
        let longSide = max(image.width, image.height)
        if longSide > maxDimension {
            let factor = Int((Double(longSide) / Double(maxDimension)).rounded(.up))
            let small = image.downscaled(by: factor)
            var d = detectDirect(small, p: p)
            let fx = Double(image.width) / Double(small.width)
            // Use one factor for both axes' positions so tiles stay exact in the full-size image.
            let fy = Double(image.height) / Double(small.height)
            var l = GridLayout(width: image.width, height: image.height)
            l.marginLeft = d.layout.marginLeft * fx; l.marginRight = d.layout.marginRight * fx
            l.marginTop = d.layout.marginTop * fy; l.marginBottom = d.layout.marginBottom * fy
            l.vSeps = d.layout.vSeps.map { Separator(start: $0.start * fx, end: $0.end * fx) }
            l.hSeps = d.layout.hSeps.map { Separator(start: $0.start * fy, end: $0.end * fy) }
            d.layout = l
            return d
        }
        return detectDirect(image, p: p)
    }

    // MARK: Core

    static func detectDirect(_ img: RGBImage, p: Params = .standard) -> GridDetection {
        let w = img.width, h = img.height
        var empty = GridLayout(width: w, height: h)
        if w < 32 || h < 32 { return GridDetection(layout: empty, method: .none, gutterColor: nil, confidence: 0) }
        let minTile = [max(16, Int(0.04 * Double(w))), max(16, Int(0.04 * Double(h)))]
        let dims = [w, h]

        // Candidate gutter colours.
        var refs: [RGB] = cluster(strictLineColors(img, p: p), tolerance: 30).prefix(3).map { $0.color }
        for d in [RGB.white, RGB.black] where !refs.contains(where: { $0.distance(to: d) <= 30 }) { refs.append(d) }
        let profiles = refs.map { nearProfile(img, ref: $0, p: p) }
        let means = lineMeans(img)

        // Pick the colour that explains the most gutters.
        var bestScore = -1, bestIndex = 0
        var bestParts: [AxisResult] = []
        var allParts: [[AxisResult]] = []
        for (i, pr) in profiles.enumerated() {
            var parts: [AxisResult] = []
            var score = 0
            for axis in 0..<2 {
                let near = axis == 0 ? pr.colNear : pr.rowNear
                let grow = axis == 0 ? pr.colGrow : pr.rowGrow
                let tight = axis == 0 ? pr.colTight : pr.rowTight
                let runs = findRuns(near: near, tight: tight, grow: grow, dim: dims[axis], means: axis == 0 ? means.col : means.row, ref: refs[i], p: p)
                let r = buildSegments(runs: runs, dim: dims[axis], minTile: minTile[axis])
                score += r.inner.count * 10 + (r.marginA > 0 ? 1 : 0) + (r.marginB > 0 ? 1 : 0)
                parts.append(r)
            }
            allParts.append(parts)
            if score > bestScore { bestScore = score; bestIndex = i; bestParts = parts }
        }
        // Outer borders may be a cleaner uniform colour than the (often blurred) thin gutters between tiles.
        var marginRef: RGB?
        for axis in 0..<2 {
            let cap = 0.06 * Double(axis == 0 ? w : h)
            if bestParts[axis].marginA == 0, let i = allParts.firstIndex(where: { $0[axis].marginA > 0 && $0[axis].marginA <= cap }) {
                bestParts[axis].marginA = allParts[i][axis].marginA; marginRef = marginRef ?? refs[i]
            }
            if bestParts[axis].marginB == 0, let i = allParts.firstIndex(where: { $0[axis].marginB > 0 && $0[axis].marginB <= cap }) {
                bestParts[axis].marginB = allParts[i][axis].marginB; marginRef = marginRef ?? refs[i]
            }
        }
        let gutterFound = bestParts[0].inner.count + bestParts[1].inner.count > 0
        let ref = marginRef ?? refs[bestIndex]

        let edge = edgeProfiles(img, p: p)
        var parts = bestParts
        var edgeStrength: [Double] = []
        var usedEdges = false
        for axis in 0..<2 {
            let edgeProf = axis == 0 ? edge.col : edge.row
            if !parts[axis].inner.isEmpty {
                parts[axis].inner = complete(parts[axis], edge: edgeProf, dim: dims[axis], nearProfile: profiles[bestIndex], axis: axis)
            }
            if parts[axis].inner.isEmpty {
                var peaks = edgePeaks(edgeProf, dim: dims[axis], minTile: minTile[axis], p: p)
                if peaks.isEmpty { peaks = uniformFit(edgeProf, dim: dims[axis], minTile: minTile[axis], p: p) }
                if !peaks.isEmpty {
                    let nears: [[Double]] = gutterFound
                        ? [axis == 0 ? profiles[bestIndex].colNear : profiles[bestIndex].rowNear]
                        : profiles.map { axis == 0 ? $0.colNear : $0.rowNear }
                    parts[axis].inner = refine(peaks: peaks, nears: nears, dim: dims[axis])
                    parts[axis].inner = complete(parts[axis], edge: edgeProf, dim: dims[axis], nearProfile: profiles[bestIndex], axis: axis)
                    edgeStrength.append(contentsOf: peaks.map { edgeProf[$0 - 1] })
                    usedEdges = true
                }
            }
        }

        empty.marginLeft = parts[0].marginA; empty.marginRight = parts[0].marginB
        empty.marginTop = parts[1].marginA; empty.marginBottom = parts[1].marginB
        empty.vSeps = parts[0].inner
        empty.hSeps = parts[1].inner

        let anySeps = !empty.vSeps.isEmpty || !empty.hSeps.isEmpty
        let gutterBased = gutterFound && (bestParts[0].inner.count + bestParts[1].inner.count) > 0
        let method: DetectionMethod = gutterBased ? .gutters : (usedEdges ? .edges : .none)
        let marginsFound = empty.marginLeft + empty.marginRight + empty.marginTop + empty.marginBottom > 0
        var conf = 0.0
        if method == .gutters { conf = 1 } else if method == .edges, !edgeStrength.isEmpty { conf = edgeStrength.reduce(0, +) / Double(edgeStrength.count) }
        return GridDetection(layout: empty, method: method,
                             gutterColor: (anySeps || marginsFound) && (gutterFound || marginsFound) ? ref : nil,
                             confidence: conf)
    }

    // MARK: Profiles

    static func strictLineColors(_ img: RGBImage, p: Params) -> [RGB] {
        let w = img.width, h = img.height
        var colSum = [Int](repeating: 0, count: w * 3), rowSum = [Int](repeating: 0, count: h * 3)
        img.bytes.withUnsafeBufferPointer { p in
            for y in 0..<h {
                var o = y * w * 3
                var rr = 0, rg = 0, rb = 0
                for x in 0..<w {
                    let r = Int(p[o]), g = Int(p[o + 1]), b = Int(p[o + 2])
                    colSum[x * 3] += r; colSum[x * 3 + 1] += g; colSum[x * 3 + 2] += b
                    rr += r; rg += g; rb += b
                    o += 3
                }
                rowSum[y * 3] = rr; rowSum[y * 3 + 1] = rg; rowSum[y * 3 + 2] = rb
            }
        }
        let colMean = colSum.map { Double($0) / Double(h) }
        let rowMean = rowSum.map { Double($0) / Double(w) }
        var colOK = [Int](repeating: 0, count: w), rowOK = [Int](repeating: 0, count: h)
        let tol = Double(p.strictTolerance)
        img.bytes.withUnsafeBufferPointer { p in
            for y in 0..<h {
                var o = y * w * 3
                var ok = 0
                let rm0 = rowMean[y * 3], rm1 = rowMean[y * 3 + 1], rm2 = rowMean[y * 3 + 2]
                for x in 0..<w {
                    let r = Double(p[o]), g = Double(p[o + 1]), b = Double(p[o + 2])
                    let dc = max(abs(r - colMean[x * 3]), abs(g - colMean[x * 3 + 1]), abs(b - colMean[x * 3 + 2]))
                    if dc <= tol { colOK[x] += 1 }
                    let dr = max(abs(r - rm0), abs(g - rm1), abs(b - rm2))
                    if dr <= tol { ok += 1 }
                    o += 3
                }
                rowOK[y] = ok
            }
        }
        var out: [RGB] = []
        for x in 0..<w where Double(colOK[x]) / Double(h) >= p.strictFraction {
            out.append(RGB(colMean[x * 3], colMean[x * 3 + 1], colMean[x * 3 + 2]))
        }
        for y in 0..<h where Double(rowOK[y]) / Double(w) >= p.strictFraction {
            out.append(RGB(rowMean[y * 3], rowMean[y * 3 + 1], rowMean[y * 3 + 2]))
        }
        return out
    }

    /// Mean colour of every column and every row.
    static func lineMeans(_ img: RGBImage) -> (col: [RGB], row: [RGB]) {
        let w = img.width, h = img.height
        var colSum = [Int](repeating: 0, count: w * 3), rowSum = [Int](repeating: 0, count: h * 3)
        img.bytes.withUnsafeBufferPointer { p in
            for y in 0..<h {
                var o = y * w * 3
                var rr = 0, rg = 0, rb = 0
                for x in 0..<w {
                    let r = Int(p[o]), g = Int(p[o + 1]), b = Int(p[o + 2])
                    colSum[x * 3] += r; colSum[x * 3 + 1] += g; colSum[x * 3 + 2] += b
                    rr += r; rg += g; rb += b
                    o += 3
                }
                rowSum[y * 3] = rr; rowSum[y * 3 + 1] = rg; rowSum[y * 3 + 2] = rb
            }
        }
        let cols = (0..<w).map { RGB(Double(colSum[$0 * 3]) / Double(h), Double(colSum[$0 * 3 + 1]) / Double(h), Double(colSum[$0 * 3 + 2]) / Double(h)) }
        let rows = (0..<h).map { RGB(Double(rowSum[$0 * 3]) / Double(w), Double(rowSum[$0 * 3 + 1]) / Double(w), Double(rowSum[$0 * 3 + 2]) / Double(w)) }
        return (cols, rows)
    }

    struct ColorCluster { var color: RGB; var votes: Int }

    static func cluster(_ colors: [RGB], tolerance: Double) -> [ColorCluster] {
        var cl: [ColorCluster] = []
        for c in colors {
            var placed = false
            for i in cl.indices where cl[i].color.distance(to: c) <= tolerance {
                let n = Double(cl[i].votes)
                cl[i].color = RGB((cl[i].color.r * n + c.r) / (n + 1), (cl[i].color.g * n + c.g) / (n + 1), (cl[i].color.b * n + c.b) / (n + 1))
                cl[i].votes += 1
                placed = true
                break
            }
            if !placed { cl.append(ColorCluster(color: c, votes: 1)) }
        }
        return cl.enumerated().sorted { a, b in a.element.votes != b.element.votes ? a.element.votes > b.element.votes : a.offset < b.offset }.map { $0.element }
    }

    static func nearProfile(_ img: RGBImage, ref: RGB, p prm: Params) -> NearProfile {
        let w = img.width, h = img.height
        var colNear = [Int](repeating: 0, count: w), colGrow = [Int](repeating: 0, count: w)
        var rowNear = [Int](repeating: 0, count: h), rowGrow = [Int](repeating: 0, count: h)
        var colTight = [Int](repeating: 0, count: w), rowTight = [Int](repeating: 0, count: h)
        let r0 = Int(ref.r.rounded()), g0 = Int(ref.g.rounded()), b0 = Int(ref.b.rounded())
        img.bytes.withUnsafeBufferPointer { p in
            for y in 0..<h {
                var o = y * w * 3
                var rn = 0, rg = 0, rt = 0
                for x in 0..<w {
                    let d = max(abs(Int(p[o]) - r0), abs(Int(p[o + 1]) - g0), abs(Int(p[o + 2]) - b0))
                    if d <= prm.tightTolerance { colTight[x] += 1; rt += 1 }
                    if d <= prm.nearTolerance { colNear[x] += 1; rn += 1 }
                    if d <= prm.growTolerance { colGrow[x] += 1; rg += 1 }
                    o += 3
                }
                rowNear[y] = rn; rowGrow[y] = rg; rowTight[y] = rt
            }
        }
        return NearProfile(colNear: colNear.map { Double($0) / Double(h) },
                           rowNear: rowNear.map { Double($0) / Double(w) },
                           colGrow: colGrow.map { Double($0) / Double(h) },
                           rowGrow: rowGrow.map { Double($0) / Double(w) },
                           colTight: colTight.map { Double($0) / Double(h) },
                           rowTight: rowTight.map { Double($0) / Double(w) })
    }

    /// Straight-edge strength: fraction of the line's pixels with a step of at least `p.edgeStep` against the previous pixel.
    /// `col[i]` is the edge between column i and i+1; `row[i]` the edge between row i and i+1.
    static func edgeProfiles(_ img: RGBImage, p prm: Params) -> (col: [Double], row: [Double]) {
        let w = img.width, h = img.height
        var col = [Int](repeating: 0, count: max(0, w - 1)), row = [Int](repeating: 0, count: max(0, h - 1))
        img.bytes.withUnsafeBufferPointer { p in
            for y in 0..<h {
                var o = y * w * 3
                var rowCount = 0
                for x in 0..<w {
                    if x > 0 {
                        let d = max(abs(Int(p[o]) - Int(p[o - 3])), abs(Int(p[o + 1]) - Int(p[o - 2])), abs(Int(p[o + 2]) - Int(p[o - 1])))
                        if d >= prm.edgeStep { col[x - 1] += 1 }
                    }
                    if y > 0 {
                        let up = o - w * 3
                        let d = max(abs(Int(p[o]) - Int(p[up])), abs(Int(p[o + 1]) - Int(p[up + 1])), abs(Int(p[o + 2]) - Int(p[up + 2])))
                        if d >= prm.edgeStep { rowCount += 1 }
                    }
                    o += 3
                }
                if y > 0 { row[y - 1] = rowCount }
            }
        }
        return (col.map { Double($0) / Double(h) }, row.map { Double($0) / Double(w) })
    }

    // MARK: Gutters

    private static func runs(of values: [Double], dim: Int, p: Params) -> [(start: Int, end: Int)] {
        var out: [(start: Int, end: Int)] = []
        var x = 0
        while x < dim {
            if values[x] >= p.nearFraction {
                let s = x
                while x < dim && values[x] >= p.nearFraction { x += 1 }
                out.append((s, x))
            } else {
                x += 1
            }
        }
        return out
    }

    /// Gutter candidates: runs that match the gutter colour tightly (any width), plus runs of at most 3 lines that match loosely
    /// (a 1-3 px gutter is blurred by JPEG and chroma subsampling, so its lines never match tightly).
    static func findRuns(near: [Double], tight: [Double], grow: [Double], dim: Int, means: [RGB], ref: RGB, p: Params) -> [(start: Int, end: Int)] {
        var cand = runs(of: tight, dim: dim, p: p)
        for r in runs(of: near, dim: dim, p: p) where r.end - r.start <= p.thinRun {
            cand.append(r)
        }
        var runs = cand
        runs.sort { $0.start < $1.start }
        var union: [(start: Int, end: Int)] = []
        for r in runs {
            if let last = union.last, r.start <= last.end { union[union.count - 1].end = max(last.end, r.end) } else { union.append(r) }
        }
        runs = union
        let maxInner = Int(0.10 * Double(dim)), maxEdge = Int(0.08 * Double(dim))
        runs = runs.filter { r in
            let touches = r.start == 0 || r.end == dim
            return (r.end - r.start) <= (touches ? maxEdge : maxInner)
        }
        var grown: [(start: Int, end: Int)] = []
        for var r in runs {
            var n = 0
            while n < p.growMax, r.start > 0, grow[r.start - 1] >= p.growFraction { r.start -= 1; n += 1 }
            n = 0
            while n < p.growMax, r.end < dim, grow[r.end] >= p.growFraction { r.end += 1; n += 1 }
            grown.append(r)
        }
        // A real gutter has a sharp step to at least one neighbouring line. Smooth gradients and plain backdrops have
        // uniform lines too, but their lines change gradually, so they are not mistaken for gutters.
        grown = grown.filter { r in
            let touchesStart = r.start == 0, touchesEnd = r.end == dim
            if (touchesStart || touchesEnd) && (r.end - r.start) <= 12 { return true }   // thin border strip
            var differs = false
            if !touchesStart, means[r.start - 1].distance(to: means[r.start]) > p.stepJump { differs = true }
            if !touchesEnd, means[r.end].distance(to: means[r.end - 1]) > p.stepJump { differs = true }
            return differs
        }
        grown.sort { $0.start < $1.start }
        var merged: [(start: Int, end: Int)] = []
        for r in grown {
            if let last = merged.last, r.start <= last.end {
                merged[merged.count - 1].end = max(last.end, r.end)
            } else {
                merged.append(r)
            }
        }
        return merged
    }

    /// Turns gutter runs into margins + inner separators, dropping any separator that would leave a tile smaller than `minTile`.
    static func buildSegments(runs: [(start: Int, end: Int)], dim: Int, minTile: Int) -> AxisResult {
        var res = AxisResult()
        var inner: [(start: Int, end: Int)] = []
        for r in runs {
            if r.start == 0 { res.marginA = Double(r.end) }
            else if r.end == dim { res.marginB = Double(dim - r.start) }
            else { inner.append(r) }
        }
        var a = Int(res.marginA), b = Int(res.marginB)
        var changed = true
        while changed && !inner.isEmpty {
            changed = false
            var prevEnd = a
            for i in 0...inner.count {
                let segEnd = i < inner.count ? inner[i].start : dim - b
                if segEnd - prevEnd < minTile {
                    if i == 0 {
                        a = inner[0].end; inner.remove(at: 0)
                    } else if i == inner.count {
                        b = dim - inner[inner.count - 1].start; inner.removeLast()
                    } else {
                        inner[i - 1].end = inner[i].end; inner.remove(at: i)
                    }
                    changed = true
                    break
                }
                if i < inner.count { prevEnd = inner[i].end }
            }
        }
        res.marginA = Double(a); res.marginB = Double(b)
        res.inner = inner.map { Separator(start: Double($0.start), end: Double($0.end)) }
        return res
    }

    /// Splits cells that are about twice their neighbours' size (a gutter the colour test missed, usually a very thin one).
    static func complete(_ part: AxisResult, edge: [Double], dim: Int, nearProfile: NearProfile, axis: Int) -> [Separator] {
        var inner = part.inner
        let near = axis == 0 ? nearProfile.colNear : nearProfile.rowNear
        for _ in 0..<3 {
            var bounds: [(Double, Double)] = []
            var st = part.marginA
            for s in inner { bounds.append((st, s.start)); st = s.end }
            bounds.append((st, Double(dim) - part.marginB))
            let sizes = bounds.map { $0.1 - $0.0 }.sorted()
            let med = sizes[(sizes.count - 1) / 2]
            guard med > 0 else { break }
            var added = false
            for (s, e) in bounds {
                let k = Int(((e - s) / med).rounded())
                guard k >= 2, (e - s) >= 1.7 * med else { continue }
                var newPeaks: [Int] = []
                for j in 1..<k {
                    let expected = s + (e - s) * Double(j) / Double(k)
                    let lo = max(0, Int(expected - 0.15 * med)), hi = min(edge.count - 1, Int(expected + 0.15 * med))
                    guard lo <= hi else { continue }
                    var p = lo
                    for i in lo...hi where edge[i] > edge[p] { p = i }
                    if edge[p] >= 0.35 { newPeaks.append(p + 1) }
                }
                if newPeaks.count == k - 1 {
                    inner.append(contentsOf: refine(peaks: newPeaks, nears: [near], dim: dim))
                    inner.sort { $0.start < $1.start }
                    added = true
                    break
                }
            }
            if !added { break }
        }
        return inner
    }

    // MARK: Edges

    /// Strong straight edges, strongest first, at least `minTile` apart and away from the borders. Returned as split positions
    /// (the index of the first pixel of the right/lower tile), sorted.
    static func edgePeaks(_ prof: [Double], dim: Int, minTile: Int, p: Params) -> [Int] {
        let order = prof.indices.sorted { prof[$0] != prof[$1] ? prof[$0] > prof[$1] : $0 < $1 }
        var taken = [Bool](repeating: false, count: prof.count)
        var peaks: [Int] = []
        for i in order {
            if prof[i] < p.edgeFraction { break }
            if i + 1 < minTile || i + 1 > dim - minTile { continue }
            let lo = max(0, i - minTile + 1), hi = min(prof.count - 1, i + minTile - 1)
            if taken[lo...hi].contains(true) { continue }
            taken[i] = true
            peaks.append(i + 1)
        }
        return peaks.sorted()
    }

    /// Weak edges (similar neighbouring pictures): accept an evenly spaced set of n-1 split lines when every one of them
    /// sits on a clear edge peak. The largest n that fits wins, so a 6-column grid is not mistaken for 3 columns.
    static func uniformFit(_ prof: [Double], dim: Int, minTile: Int, p: Params) -> [Int] {
        guard prof.count > 8 else { return [] }
        let base = prof.sorted()[Int(0.9 * Double(prof.count - 1))]
        let threshold = max(p.weakFloor, 2.5 * base)
        let win = max(3, Int(0.03 * Double(dim)))
        for n in stride(from: 12, through: 2, by: -1) {
            if dim / n < minTile { continue }
            var peaks: [Int] = []
            var sum = 0.0
            var ok = true
            for j in 1..<n {
                let expected = dim * j / n
                let lo = max(0, expected - win), hi = min(prof.count - 1, expected + win)
                guard lo <= hi else { ok = false; break }
                var p = lo
                for i in lo...hi where prof[i] > prof[p] { p = i }
                if prof[p] < threshold { ok = false; break }
                peaks.append(p + 1)
                sum += prof[p]
            }
            if ok, sum / Double(n - 1) >= (n == 2 ? p.weakMeanTwo : p.weakMean) { return peaks }
        }
        return []
    }

    /// Turns bare edge positions into separators; when a thin gutter strip sits right at the edge, its true extent is used.
    static func refine(peaks: [Int], nears: [[Double]], dim: Int, reach: Int = 5) -> [Separator] {
        var out: [Separator] = []
        for p in peaks {
            var best: (Int, Int)?
            for near in nears {
                let base = max(0, p - reach - 1), upper = min(dim, p + reach + 1)
                guard base < upper else { continue }
                var groups: [(Int, Int)] = []
                for i in base..<upper where near[i] >= 0.7 {
                    if let last = groups.last, last.1 == i { groups[groups.count - 1].1 = i + 1 } else { groups.append((i, i + 1)) }
                }
                guard !groups.isEmpty else { continue }
                let g = groups.min { min(abs($0.0 - p), abs($0.1 - p)) < min(abs($1.0 - p), abs($1.1 - p)) }!
                if g.1 - g.0 <= 3 * reach, min(abs(g.0 - p), abs(g.1 - p)) <= 2 {
                    if best == nil || (g.1 - g.0) > (best!.1 - best!.0) { best = g }
                }
            }
            if let b = best { out.append(Separator(start: Double(b.0), end: Double(b.1))) }
            else { out.append(Separator(center: Double(p), width: 0)) }
        }
        return out.sorted { $0.start < $1.start }
    }
}

/// Final safety net: after a tile is cut, any outermost line that is still gutter-coloured is shaved off.
public enum EdgeCleaner {
    public static func clean(_ img: RGBImage, rect: IntRect, ref: RGB, sides: TileSides,
                             tolerance: Double = 40, maxTrim: Int = 8, fraction: Double = 0.8) -> IntRect {
        var x0 = max(0, rect.x), y0 = max(0, rect.y)
        var x1 = min(img.width, rect.maxX), y1 = min(img.height, rect.maxY)
        let w = img.width

        func columnMatches(_ x: Int) -> Bool {
            var n = 0
            for y in y0..<y1 {
                let o = (y * w + x) * 3
                let d = max(abs(Double(img.bytes[o]) - ref.r), abs(Double(img.bytes[o + 1]) - ref.g), abs(Double(img.bytes[o + 2]) - ref.b))
                if d <= tolerance { n += 1 }
            }
            return Double(n) / Double(y1 - y0) >= fraction
        }
        func rowMatches(_ y: Int) -> Bool {
            var n = 0
            for x in x0..<x1 {
                let o = (y * w + x) * 3
                let d = max(abs(Double(img.bytes[o]) - ref.r), abs(Double(img.bytes[o + 1]) - ref.g), abs(Double(img.bytes[o + 2]) - ref.b))
                if d <= tolerance { n += 1 }
            }
            return Double(n) / Double(x1 - x0) >= fraction
        }

        var tl = 0, tr = 0, tt = 0, tb = 0
        var changed = true
        while changed {
            changed = false
            if sides.left, tl < maxTrim, x1 - x0 > 8, columnMatches(x0) { x0 += 1; tl += 1; changed = true }
            if sides.right, tr < maxTrim, x1 - x0 > 8, columnMatches(x1 - 1) { x1 -= 1; tr += 1; changed = true }
            if sides.top, tt < maxTrim, y1 - y0 > 8, rowMatches(y0) { y0 += 1; tt += 1; changed = true }
            if sides.bottom, tb < maxTrim, y1 - y0 > 8, rowMatches(y1 - 1) { y1 -= 1; tb += 1; changed = true }
        }
        return IntRect(x: x0, y: y0, width: x1 - x0, height: y1 - y0)
    }
}
