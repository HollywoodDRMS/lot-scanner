import CoreGraphics
import Foundation

/// A second way to find cards. Apple's rectangle finder often takes a frame or text box printed on the card and misses
/// the card's own edge. This one learns the table's colour from the edges of the photo and outlines whatever isn't table.
/// It needs a fairly plain table, so the two are used together (CardReader tries every outline and keeps the best).
/// Tried out in Python first on the photos version 2 got wrong: it found the card in 58 of 60.
enum CardFinder {
    private static let side = 360

    /// Outlines of everything card-shaped (Vision's corners: 0 to 1, bottom-left origin)
    /// - Parameter quick: for the live camera, which looks many times a second: smaller, and fewer tries
    static func find(_ cg: CGImage, quick: Bool = false) -> [CardReader.Quad] {
        let k = CGFloat(quick ? 240 : side) / CGFloat(max(cg.width, cg.height))
        let w = max(24, Int((CGFloat(cg.width) * k).rounded())), h = max(24, Int((CGFloat(cg.height) * k).rounded()))
        guard let pixels = rgb(cg, w, h), let (away, usual) = distanceFromTable(pixels, w, h) else { return [] }
        var out: [[CGPoint]] = []
        // cut: how thick a finger or shadow touching the card may be before it counts as part of it
        let tries: [(Double, Double)] = quick ? [(3.5, 14)] : [(3.5, 14), (6, 28), (2.5, 9)]
        for cut in quick ? [3] : [4, 16] {
            for (times, least) in tries {
                let limit = Float(max(usual * times, least))
                var mask = away.map { $0 > limit }
                mask = shrink(grow(mask, w, h, 2), w, h, 2)
                fillHoles(&mask, w, h)
                mask = grow(shrink(mask, w, h, cut), w, h, cut)
                for blob in blobs(mask, w, h) where Double(blob.count) >= Double(w * h) * 0.012 {
                    guard let q = corners(blob, w, h) else { continue }
                    let c = middle(q)
                    if out.contains(where: { max(abs(middle($0).x - c.x), abs(middle($0).y - c.y)) < 0.03 }) { continue }
                    out.append(q)
                }
            }
        }
        return out.map { q in
            let p = q.map { CGPoint(x: min(1, max(0, $0.x)), y: min(1, max(0, 1 - $0.y))) }
            return CardReader.Quad(topLeft: p[0], topRight: p[1], bottomRight: p[2], bottomLeft: p[3])
        }
    }

    private static func middle(_ q: [CGPoint]) -> CGPoint {
        CGPoint(x: q.map(\.x).reduce(0, +) / 4, y: q.map(\.y).reduce(0, +) / 4)
    }

    /// The photo made small, 4 numbers per pixel, top row first
    private static func rgb(_ cg: CGImage, _ w: Int, _ h: Int) -> [UInt8]? {
        var data = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = data.withUnsafeMutableBytes { raw in
            guard let space = CGColorSpace(name: CGColorSpace.sRGB),
                  let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        return drawn ? data : nil
    }

    /// How different each pixel is from the table, and how much the table itself usually varies. The table's colour may
    /// change evenly across the photo (light from one side), and things at the edge of the photo are ignored.
    private static func distanceFromTable(_ p: [UInt8], _ w: Int, _ h: Int) -> ([Float], Double)? {
        let m = max(3, Int((Double(min(w, h)) * 0.035).rounded()))
        var edge: [Int] = []
        for y in 0..<h { for x in 0..<w where y < m || y >= h - m || x < m || x >= w - m { edge.append(y * w + x) } }
        func spot(_ i: Int) -> (Double, Double) { (Double(i % w) / Double(w) - 0.5, Double(i / w) / Double(h) - 0.5) }
        var table = [[Double]](repeating: [0, 0, 0], count: 3)
        func far(_ i: Int) -> Double {
            let (x, y) = spot(i)
            var most = 0.0
            for c in 0..<3 { most = max(most, abs(Double(p[i * 4 + c]) - table[c][0] - table[c][1] * x - table[c][2] * y)) }
            return most
        }
        var use = edge, usual = 0.0
        for _ in 0..<4 {
            var a = [[Double]](repeating: [0, 0, 0], count: 3), b = a
            for i in 0..<3 { a[i][i] = 0.001 }
            for i in use {
                let (x, y) = spot(i), v = [1, x, y]
                for r in 0..<3 {
                    for c in 0..<3 {
                        a[r][c] += v[r] * v[c]
                        b[c][r] += v[r] * Double(p[i * 4 + c])
                    }
                }
            }
            for c in 0..<3 {
                guard let s = solve(a, b[c]) else { return nil }
                table[c] = s
            }
            let off = edge.map(far)
            usual = median(off)
            use = zip(edge, off).filter { $0.1 <= max(usual * 2.5, 4) }.map(\.0)
            if use.count < 50 { break }
        }
        return ((0..<(w * h)).map { Float(far($0)) }, usual)
    }

    private static func median(_ v: [Double]) -> Double { v.isEmpty ? 0 : v.sorted()[v.count / 2] }

    private static func solve(_ m: [[Double]], _ b: [Double]) -> [Double]? {
        func det(_ a: [[Double]]) -> Double {
            a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0])
                + a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0])
        }
        let d = det(m)
        guard abs(d) > 1e-9 else { return nil }
        return (0..<3).map { k in
            var a = m
            for r in 0..<3 { a[r][k] = b[r] }
            return det(a) / d
        }
    }

    // MARK: Cleaning up the shape

    /// Whether any pixel within `k` (a square) has the value `v`
    private static func near(_ m: [Bool], _ w: Int, _ h: Int, _ k: Int, _ v: Bool) -> [Bool] {
        var across = [Bool](repeating: false, count: m.count), out = across
        for y in 0..<h {
            var n = 0
            for x in 0..<min(k, w) where m[y * w + x] == v { n += 1 }
            for x in 0..<w {
                if x + k < w, m[y * w + x + k] == v { n += 1 }
                if x - k - 1 >= 0, m[y * w + x - k - 1] == v { n -= 1 }
                across[y * w + x] = n > 0
            }
        }
        for x in 0..<w {
            var n = 0
            for y in 0..<min(k, h) where across[y * w + x] { n += 1 }
            for y in 0..<h {
                if y + k < h, across[(y + k) * w + x] { n += 1 }
                if y - k - 1 >= 0, across[(y - k - 1) * w + x] { n -= 1 }
                out[y * w + x] = n > 0
            }
        }
        return out
    }
    private static func grow(_ m: [Bool], _ w: Int, _ h: Int, _ k: Int) -> [Bool] { near(m, w, h, k, true) }
    private static func shrink(_ m: [Bool], _ w: Int, _ h: Int, _ k: Int) -> [Bool] { near(m, w, h, k, false).map { !$0 } }

    /// Everything that can't be reached from the photo's edge belongs to a card
    private static func fillHoles(_ m: inout [Bool], _ w: Int, _ h: Int) {
        var outside = [Bool](repeating: false, count: m.count)
        var stack: [Int] = []
        func visit(_ i: Int) {
            if !m[i], !outside[i] { outside[i] = true; stack.append(i) }
        }
        for x in 0..<w { visit(x); visit((h - 1) * w + x) }
        for y in 0..<h { visit(y * w); visit(y * w + w - 1) }
        while let i = stack.popLast() {
            let x = i % w
            if x > 0 { visit(i - 1) }
            if x < w - 1 { visit(i + 1) }
            if i >= w { visit(i - w) }
            if i < (h - 1) * w { visit(i + w) }
        }
        m = outside.map { !$0 }
    }

    /// Separate shapes, each a list of pixels
    private static func blobs(_ m: [Bool], _ w: Int, _ h: Int) -> [[Int]] {
        var left = m, out: [[Int]] = []
        for start in m.indices where left[start] {
            left[start] = false
            var blob = [start], at = 0
            while at < blob.count {
                let i = blob[at], x = i % w
                at += 1
                for (ok, j) in [(x > 0, i - 1), (x < w - 1, i + 1), (i >= w, i - w), (i < (h - 1) * w, i + w)] where ok && left[j] {
                    left[j] = false
                    blob.append(j)
                }
            }
            out.append(blob)
        }
        return out
    }

    // MARK: From a shape to four corners

    /// The card's corners (0 to 1, top-left origin, going round clockwise from the top left), or nil if it isn't card-shaped
    private static func corners(_ blob: [Int], _ w: Int, _ h: Int) -> [CGPoint]? {
        var inside = [Bool](repeating: false, count: w * h)
        for i in blob { inside[i] = true }
        let rim: [CGPoint] = blob.filter { i in
            let x = i % w, y = i / w
            if x == 0 || y == 0 || x == w - 1 || y == h - 1 { return true }
            return !(inside[i - 1] && inside[i + 1] && inside[i - w] && inside[i + w])
        }.map { CGPoint(x: Double($0 % w) + 0.5, y: Double($0 / w) + 0.5) }
        let around = hull(rim)
        guard around.count >= 4 else { return nil }
        // the smallest rectangle around it
        var best: (area: CGFloat, u: CGPoint, n: CGPoint, u0: CGFloat, u1: CGFloat, n0: CGFloat, n1: CGFloat)?
        for k in around.indices {
            let a = around[k], b = around[(k + 1) % around.count], length = hypot(b.x - a.x, b.y - a.y)
            guard length > 0.001 else { continue }
            let u = CGPoint(x: (b.x - a.x) / length, y: (b.y - a.y) / length), n = CGPoint(x: -u.y, y: u.x)
            let pu = around.map { $0.x * u.x + $0.y * u.y }, pn = around.map { $0.x * n.x + $0.y * n.y }
            let u0 = pu.min()!, u1 = pu.max()!, n0 = pn.min()!, n1 = pn.max()!
            let area = (u1 - u0) * (n1 - n0)
            if best == nil || area < best!.area { best = (area, u, n, u0, u1, n0, n1) }
        }
        guard let r = best, r.area > 1 else { return nil }
        let long = r.u1 - r.u0, high = r.n1 - r.n0, shape = min(long, high) / max(long, high, 1)
        guard CGFloat(blob.count) / r.area >= 0.78, shape > 0.58, shape < 0.86 else { return nil }
        // a straight line along the middle part of each side (rounded corners and fingers don't count)
        var sides: [[CGPoint]] = [[], [], [], []]
        for p in rim {
            let a = (p.x * r.u.x + p.y * r.u.y - r.u0) / long, b = (p.x * r.n.x + p.y * r.n.y - r.n0) / high
            for (k, (off, along)) in [(abs(b), a), (abs(1 - a), b), (abs(1 - b), a), (abs(a), b)].enumerated()
            where off < 0.12 && along > 0.15 && along < 0.85 { sides[k].append(p) }
        }
        guard sides.allSatisfy({ $0.count >= 8 }) else { return nil }
        let lines = sides.map(line)
        let found = [(3, 0), (0, 1), (1, 2), (2, 3)].compactMap { meet(lines[$0.0], lines[$0.1]) }
        guard found.count == 4 else { return nil }
        // four real corners, opposite sides about as long as each other, and card-shaped
        func step(_ k: Int) -> CGPoint { CGPoint(x: found[(k + 1) % 4].x - found[k].x, y: found[(k + 1) % 4].y - found[k].y) }
        let turns = (0..<4).map { step($0).x * step(($0 + 1) % 4).y - step($0).y * step(($0 + 1) % 4).x }
        guard turns.allSatisfy({ $0 > 0 }) || turns.allSatisfy({ $0 < 0 }) else { return nil }
        let len = (0..<4).map { hypot(step($0).x, step($0).y) }
        let ratio = (len[0] + len[2]) / (len[1] + len[3]), s = min(ratio, 1 / ratio)
        guard s > 0.6, s < 0.84, max(len[0], len[2]) <= 1.25 * min(len[0], len[2]), max(len[1], len[3]) <= 1.25 * min(len[1], len[3]) else { return nil }
        var q = found.map { CGPoint(x: $0.x / CGFloat(w), y: $0.y / CGFloat(h)) }
        guard q.allSatisfy({ $0.x > -0.05 && $0.x < 1.05 && $0.y > -0.05 && $0.y < 1.05 }) else { return nil }
        if turns[0] < 0 { q.reverse() }     // never a mirror image
        let first = q.indices.min { q[$0].x + q[$0].y < q[$1].x + q[$1].y }!
        return (0..<4).map { q[(first + $0) % 4] }
    }

    private static func hull(_ points: [CGPoint]) -> [CGPoint] {
        let s = points.sorted { $0.x == $1.x ? $0.y < $1.y : $0.x < $1.x }
        guard s.count > 2 else { return s }
        func half(_ list: [CGPoint]) -> [CGPoint] {
            var out: [CGPoint] = []
            for p in list {
                while out.count >= 2 {
                    let a = out[out.count - 2], b = out[out.count - 1]
                    if (b.x - a.x) * (p.y - a.y) - (b.y - a.y) * (p.x - a.x) > 0 { break }
                    out.removeLast()
                }
                out.append(p)
            }
            return Array(out.dropLast())
        }
        return half(s) + half(s.reversed())
    }

    private typealias Straight = (at: CGPoint, way: CGPoint)

    /// The straight line that fits most of the points
    private static func line(_ points: [CGPoint]) -> Straight {
        var use = points, out: Straight = (.zero, CGPoint(x: 1, y: 0))
        for _ in 0..<4 {
            let n = CGFloat(use.count)
            let c = CGPoint(x: use.map(\.x).reduce(0, +) / n, y: use.map(\.y).reduce(0, +) / n)
            var xx: CGFloat = 0, yy: CGFloat = 0, xy: CGFloat = 0
            for p in use { xx += (p.x - c.x) * (p.x - c.x); yy += (p.y - c.y) * (p.y - c.y); xy += (p.x - c.x) * (p.y - c.y) }
            let angle = 0.5 * atan2(2 * xy, xx - yy)
            out = (c, CGPoint(x: cos(angle), y: sin(angle)))
            let off = points.map { Double(abs(($0.x - c.x) * -out.way.y + ($0.y - c.y) * out.way.x)) }
            let limit = max(median(off) * 2, 0.7)
            use = zip(points, off).filter { $0.1 <= limit }.map(\.0)
        }
        return out
    }

    private static func meet(_ a: Straight, _ b: Straight) -> CGPoint? {
        let d = a.way.x * b.way.y - a.way.y * b.way.x
        guard abs(d) > 0.000001 else { return nil }
        let t = ((b.at.x - a.at.x) * b.way.y - (b.at.y - a.at.y) * b.way.x) / d
        return CGPoint(x: a.at.x + a.way.x * t, y: a.at.y + a.way.y * t)
    }
}
