import UIKit
import Vision

/// Picture matching: compares your card's artwork with the real card pictures of every version it could be,
/// to pick the right one when the text alone can't tell (Poké Ball patterns, reprints, Japanese sets).
actor PictureMatcher {
    static let shared = PictureMatcher()

    private var prints: [Int: VNFeaturePrintObservation] = [:]

    struct Verdict {
        let best: CardInfo
        /// The best version is clearly closer than the next one
        let clear: Bool
    }

    /// Which of these cards looks most like the photo (nil if pictures couldn't be loaded)
    func pick(photo: UIImage, from candidates: [CardInfo]) async -> Verdict? {
        guard candidates.count >= 2, let cg = photo.cgImage, let mine = PictureMatcher.featurePrint(cg) else { return nil }
        var scored: [(CardInfo, Float)] = []
        for card in candidates.prefix(10) {
            guard let theirs = await featurePrint(of: card) else { continue }
            var d: Float = 0
            if (try? mine.computeDistance(&d, to: theirs)) != nil { scored.append((card, d)) }
        }
        guard scored.count >= 2 else { return nil }
        scored.sort { $0.1 < $1.1 }
        return Verdict(best: scored[0].0, clear: scored[0].1 < scored[1].1 * 0.88)
    }

    private func featurePrint(of card: CardInfo) async -> VNFeaturePrintObservation? {
        if let hit = prints[card.id] { return hit }
        for url in [card.smallImage, card.bigImage].compactMap({ $0 }) {
            var request = URLRequest(url: url)
            request.timeoutInterval = 15
            guard let (data, response) = try? await URLSession.shared.data(for: request),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  let img = UIImage(data: data), let cg = img.cgImage,
                  let fp = PictureMatcher.featurePrint(cg) else { continue }
            prints[card.id] = fp
            return fp
        }
        return nil
    }

    static func featurePrint(_ cg: CGImage) -> VNFeaturePrintObservation? {
        let request = VNGenerateImageFeaturePrintRequest()
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        return request.results?.first
    }
}
