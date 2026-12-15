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
        func luma(_ c: (Double, Double, Double)) -> Double { 0.3 * c.0 + 0.59 * c.1 + 0.11 * c.2 }

        /// One side's border width, going inward from the photo's edge:
        /// 1) if the edge of the crop is dark table or shadow, the card starts where it gets much brighter;
        /// 2) the border's colour is sampled just inside that; the border ends where the colour stays different.
        func side(_ count: Int, _ sample: (Int) -> (Double, Double, Double), outerReach: Double, reach: Double) -> Int? {
            let hi = Int(Double(count) * reach)
            let profile = (0...(hi + 2)).map { sample($0) }
            var g = [Double](repeating: 0, count: hi + 1)
            for i in 2..<hi { g[i] = distance(profile[i + 2], profile[i - 2]) }
            var start = 0
            var best: Int?
            for i in 2..<Int(Double(count) * outerReach) where luma(profile[i + 2]) - luma(profile[i - 2]) > 35 {
                if best == nil || g[i] > g[best!] { best = i }
            }
            if let b = best, luma(profile[0]) < luma(profile[b + 3]) - 30 { start = b }
            let a0 = start > 0 ? start + 2 : 1
            let border = (0..<3).map { profile[a0 + $0] }
            let colour = (border.map { $0.0 }.reduce(0, +) / 3, border.map { $0.1 }.reduce(0, +) / 3, border.map { $0.2 }.reduce(0, +) / 3)
            for i in (a0 + 2)..<(hi - 2) where (0..<3).allSatisfy({ distance(profile[i + $0], colour) > 45 }) {
                return i - start
            }
            return nil
        }
        guard let left = side(w, { column($0) }, outerReach: 0.06, reach: 0.12),
              let right = side(w, { column(w - 1 - $0) }, outerReach: 0.06, reach: 0.12),
              let top = side(h, { row($0) }, outerReach: 0.05, reach: 0.09),     // the first row in memory is the top
              let bottom = side(h, { row(h - 1 - $0) }, outerReach: 0.05, reach: 0.09) else { return nil }
        // checks, so a missed edge gives "couldn't measure" instead of a wrong number:
        // borders together are 4–12% of the width and 3–9% of the height, each at least ~2%,
        // and all four about the same size (a card's border is about 3 mm all round)
        let W = Double(w), H = Double(h)
        guard Double(left + right) >= 0.04 * W, Double(left + right) <= 0.12 * W,
              Double(top + bottom) >= 0.03 * H, Double(top + bottom) <= 0.09 * H,
              Double(min(left, right)) >= 0.022 * W, Double(min(top, bottom)) >= 0.016 * H else { return nil }
        let sizes = [left, right, top, bottom].map(Double.init).sorted()
        let middle = (sizes[1] + sizes[2]) / 2
        guard sizes[0] >= middle * 0.55, sizes[3] <= middle * 1.8 else { return nil }
        return Centering(leftRight: Double(left) / Double(left + right), topBottom: Double(top) / Double(top + bottom))
    }
}
