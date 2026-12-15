import UIKit
import Vision

/// Picture matching: compares your card's artwork with the real card pictures of every version it could be,
/// to pick the right one when the text alone can't tell (Poké Ball patterns, reprints, Japanese sets).
/// Uses Apple's image "feature prints"; if those aren't available it falls back to a simple picture hash.
actor PictureMatcher {
    static let shared = PictureMatcher()

    private var prints: [Int: VNFeaturePrintObservation] = [:]
    private var hashes: [Int: [Double]] = [:]

    struct Verdict {
        let best: CardInfo
        /// The best version is clearly closer than the next one
        let clear: Bool
    }

    /// Which of these cards looks most like the photo, and a note saying how it went
    func pick(photo: UIImage, from candidates: [CardInfo]) async -> (Verdict?, String) {
        guard candidates.count >= 2 else { return (nil, "only one option") }
        guard let cg = photo.cgImage else { return (nil, "no photo") }
        let mine = PictureMatcher.featurePrint(cg)
        let myHash = PictureMatcher.hash(cg)
        var byPrint: [(CardInfo, Float)] = []
        var byHash: [(CardInfo, Float)] = []
        var loaded = 0
        for card in candidates.prefix(10) {
            guard let theirs = await picture(for: card) else { continue }
            loaded += 1
            if let mine, let fp = theirs.print {
                var d: Float = 0
                if (try? mine.computeDistance(&d, to: fp)) != nil { byPrint.append((card, d)) }
            }
            if let myHash, let h = theirs.hash { byHash.append((card, Float(PictureMatcher.difference(myHash, h)))) }
        }
        // feature prints that all come out (nearly) the same are no use: use the picture hash instead
        let printsWork = byPrint.count >= 2 && (byPrint.map(\.1).max() ?? 0) > 0.01
        var scored = printsWork ? byPrint : byHash
        guard scored.count >= 2 else {
            return (nil, "pictures loaded \(loaded)/\(min(candidates.count, 10))")
        }
        scored.sort { $0.1 < $1.1 }
        let clear = scored[0].1 < scored[1].1 * (printsWork ? 0.88 : 0.85)
        let note = String(format: "%@ best %.3f next %.3f", printsWork ? "print" : "hash", scored[0].1, scored[1].1)
        return (Verdict(best: scored[0].0, clear: clear), note)
    }

    private func picture(for card: CardInfo) async -> (print: VNFeaturePrintObservation?, hash: [Double]?)? {
        if prints[card.id] != nil || hashes[card.id] != nil { return (prints[card.id], hashes[card.id]) }
        for url in [card.smallImage, card.bigImage].compactMap({ $0 }) {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let img = UIImage(data: data), let cg = img.cgImage else { continue }
            let fp = PictureMatcher.featurePrint(cg)
            let h = PictureMatcher.hash(cg)
            prints[card.id] = fp
            hashes[card.id] = h
            return (fp, h)
        }
        return nil
    }

    static func featurePrint(_ cg: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        return request.results?.first
    }

    /// A tiny 16 x 22 grey picture of the card's artwork area, used when feature prints aren't available
    static func hash(_ cg: CGImage) -> [Double]? {
        let w = 16, h = 22
        // the artwork: roughly the top half of the card, inside the border
        let crop = CGRect(x: CGFloat(cg.width) * 0.08, y: CGFloat(cg.height) * 0.1,
                          width: CGFloat(cg.width) * 0.84, height: CGFloat(cg.height) * 0.42)
        guard let art = cg.cropping(to: crop.integral) else { return nil }
        var pixels = [UInt8](repeating: 0, count: w * h)
        let ok: Bool = pixels.withUnsafeMutableBytes { buffer in
            guard let ctx = CGContext(data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w,
                                      space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .medium
            ctx.draw(art, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard ok else { return nil }
        let values = pixels.map(Double.init)
        let mean = values.reduce(0, +) / Double(values.count)
        let spread = max(1, (values.map { ($0 - mean) * ($0 - mean) }.reduce(0, +) / Double(values.count)).squareRoot())
        return values.map { ($0 - mean) / spread }
    }

    static func difference(_ a: [Double], _ b: [Double]) -> Double {
        guard a.count == b.count, !a.isEmpty else { return .infinity }
        return zip(a, b).reduce(0) { $0 + abs($1.0 - $1.1) } / Double(a.count)
    }
}
