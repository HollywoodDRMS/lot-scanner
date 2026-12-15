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
        // The border colour: what the card looks like 3–5% in from each side (the middle of the border on most
        // cards). Shadows and table showing at the very edge of the photo don't count.
        func sideSample(_ count: Int, _ sample: (Int) -> (Double, Double, Double)) -> (Double, Double, Double) {
            var r = 0.0, g = 0.0, b = 0.0, n = 0.0
            for i in (count * 3 / 100)...(count * 5 / 100) { let p = sample(i); r += p.0; g += p.1; b += p.2; n += 1 }
            return (r / n, g / n, b / n)
        }
        let samples = [sideSample(w) { column($0) }, sideSample(w) { column(w - 1 - $0) },
                       sideSample(h) { row($0) }, sideSample(h) { row(h - 1 - $0) }]
        func median(_ v: [Double]) -> Double { let s = v.sorted(); return (s[1] + s[2]) / 2 }
        let borderColour = (median(samples.map { $0.0 }), median(samples.map { $0.1 }), median(samples.map { $0.2 }))
        // all four sides should share that colour, or it isn't a plain border (full-art cards)
        guard samples.allSatisfy({ distance($0, borderColour) < 45 }) else { return nil }

        /// Border width on one side: from where the border colour starts (skipping shadow or table at the edge)
        /// to where the card's picture frame starts
        func border(count: Int, sample: (Int) -> (Double, Double, Double)) -> Int? {
            let limit = count / 5
            var outer: Int?
            for i in 0..<limit where distance(sample(i), borderColour) < 40 {
                outer = i
                break
            }
            guard let start = outer else { return nil }
            for i in (start + 2)..<limit {
                if distance(sample(i), borderColour) > 45 && distance(sample(i + 1), borderColour) > 45
                    && distance(sample(i + 2), borderColour) > 45 {
                    return i - start
                }
            }
            return nil
        }
        guard let left = border(count: w, sample: { column($0) }),
              let right = border(count: w, sample: { column(w - 1 - $0) }),
              let top = border(count: h, sample: { row($0) }),      // the first row in memory is the top of the card
              let bottom = border(count: h, sample: { row(h - 1 - $0) }) else { return nil }
        // borders thinner than 2% or thicker than 15% of the card aren't real borders
        let sides = [Double(left) / Double(w), Double(right) / Double(w), Double(top) / Double(h), Double(bottom) / Double(h)]
        guard sides.allSatisfy({ $0 >= 0.02 && $0 <= 0.15 }) else { return nil }
        return Centering(leftRight: Double(left) / Double(left + right), topBottom: Double(top) / Double(top + bottom))
    }
}
