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
        /// How far in from the edge the border ends
        func border(count: Int, sample: (Int) -> (Double, Double, Double)) -> Int? {
            let start = max(2, count * 15 / 1000), end = max(start + 2, count * 3 / 100)
            var r = 0.0, g = 0.0, b = 0.0
            for i in start..<end { let p = sample(i); r += p.0; g += p.1; b += p.2 }
            let n = Double(end - start)
            let edge = (r / n, g / n, b / n)
            for i in end..<(count / 5) {
                if distance(sample(i), edge) > 38 && distance(sample(i + 1), edge) > 38 && distance(sample(i + 2), edge) > 38 {
                    return i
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
