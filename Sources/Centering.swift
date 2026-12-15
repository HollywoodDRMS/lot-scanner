import CoreGraphics
import Foundation

/// How well the picture is centered on the card, measured from the border widths in the photo.
/// 0.5 is perfect. 0.55 means one side's border takes 55% of the two (written 55/45).
struct Centering: Codable, Hashable {
    let leftRight: Double
    let topBottom: Double

    /// The worse of the two, as the bigger side: 0.55 -> "55/45"
    var worst: Double { max(max(leftRight, 1 - leftRight), max(topBottom, 1 - topBottom)) }

    static func words(_ share: Double) -> String {
        let big = Int((max(share, 1 - share) * 100).rounded())
        return "\(big)/\(100 - big)"
    }

    var leftRightWords: String { Centering.words(leftRight) }
    var topBottomWords: String { Centering.words(topBottom) }

    /// PSA's Gem Mint 10 needs about 55/45 or better on the front (psacard.com/grades)
    var goodForTen: Bool { worst <= 0.555 }

    /// Measures the four borders of a straightened card picture. Nil when the borders can't be found
    /// (full-art cards with no clear border, blurry photos).
    static func measure(_ cg: CGImage) -> Centering? {
        let w = 300
        let h = Int((Double(cg.height) / Double(cg.width) * 300).rounded())
        guard h > 300, h < 600 else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }

        func pixel(_ x: Int, _ y: Int) -> (Double, Double, Double) {
            let i = (y * w + x) * 4
            return (Double(pixels[i]), Double(pixels[i + 1]), Double(pixels[i + 2]))
        }
        // average colour of a column (over the middle of the card) or a row (over the middle)
        func column(_ x: Int) -> (Double, Double, Double) {
            var r = 0.0, g = 0.0, b = 0.0
            let ys = Array(stride(from: h / 5, to: h * 4 / 5, by: 2))
            for y in ys { let p = pixel(x, y); r += p.0; g += p.1; b += p.2 }
            let n = Double(ys.count)
            return (r / n, g / n, b / n)
        }
        func row(_ y: Int) -> (Double, Double, Double) {
            var r = 0.0, g = 0.0, b = 0.0
            let xs = Array(stride(from: w / 5, to: w * 4 / 5, by: 2))
            for x in xs { let p = pixel(x, y); r += p.0; g += p.1; b += p.2 }
            let n = Double(xs.count)
            return (r / n, g / n, b / n)
        }
        func distance(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
            let dr = a.0 - b.0, dg = a.1 - b.1, db = a.2 - b.2
            return (dr * dr + dg * dg + db * db).squareRoot()
        }
        /// Places going inward from one side where the colour changes sharply (edges)
        func peaks(_ count: Int, _ sample: (Int) -> (Double, Double, Double), reach: Double) -> [Int] {
            let hi = Int(Double(count) * reach)
            let profile = (0...(hi + 2)).map { sample($0) }
            var g = [Double](repeating: 0, count: hi + 1)
            for i in 2..<hi { g[i] = distance(profile[i + 2], profile[i - 2]) }
            var out: [Int] = []
            for i in 3..<(hi - 1) where g[i] >= 35 && g[i] >= g[i - 1] && g[i] > g[i + 1] { out.append(i) }
            return out
        }
        /// Possible border widths on one side: from the photo's edge, or from an edge just inside it
        /// (table or shadow first, then the card) to the next edge (where the card's picture frame starts)
        func widths(_ count: Int, _ sample: (Int) -> (Double, Double, Double), outerReach: Double, reach: Double) -> [(Int, Int)] {
            let p = peaks(count, sample, reach: reach)
            var out = p.map { ($0, 0) }
            for o in p where Double(o) <= Double(count) * outerReach {
                out += p.filter { $0 > o + 2 }.map { ($0 - o, 1) }
            }
            return out
        }
        /// A Pokémon card's border is about 3 mm on every side: about 9.5% of its width left + right
        /// and 6.8% of its height top + bottom. Pick the pair of edges that fits that best.
        func pair(_ a: [(Int, Int)], _ b: [(Int, Int)], total: Double) -> (cost: Double, a: Int, b: Int)? {
            var best: (cost: Double, a: Int, b: Int)?
            for (x, ox) in a {
                for (y, oy) in b {
                    if Double(min(x, y)) < total * 0.18 || Double(max(x, y)) > total * 0.82 { continue }
                    let cost = abs(Double(x + y) - total) + 0.5 * Double(ox + oy)
                    if best == nil || cost < best!.cost { best = (cost, x, y) }
                }
            }
            return best
        }
        let lr = pair(widths(w, { column($0) }, outerReach: 0.035, reach: 0.12),
                      widths(w, { column(w - 1 - $0) }, outerReach: 0.035, reach: 0.12), total: 0.095 * Double(w))
        let tb = pair(widths(h, { row($0) }, outerReach: 0.025, reach: 0.09),       // the first row in memory is the top
                      widths(h, { row(h - 1 - $0) }, outerReach: 0.025, reach: 0.09), total: 0.068 * Double(h))
        // no clear border (full-art cards, blurry photos): don't guess
        guard let lr, let tb, lr.cost <= 0.03 * Double(w), tb.cost <= 0.025 * Double(h) else { return nil }
        let left = lr.a, right = lr.b, top = tb.a, bottom = tb.b
        return Centering(leftRight: Double(left) / Double(left + right), topBottom: Double(top) / Double(top + bottom))
    }
}
