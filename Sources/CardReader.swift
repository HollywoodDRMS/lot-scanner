import UIKit
import Vision
import CoreImage
import CoreImage.CIFilterBuiltins

/// One card found in a photo: where it is, a flat picture of it, and the text read off it
struct FoundCard {
    /// Corners in the photo, 0 to 1, top-left origin: top-left, top-right, bottom-right, bottom-left
    let corners: [CGPoint]
    let crop: UIImage
    let text: CardText
}

/// Finds every card in a photo and reads its name and number (all on the phone, with Apple's Vision)
enum CardReader {
    private static let context = CIContext(options: [.useSoftwareRenderer: false])

    static func read(_ photo: UIImage) -> [FoundCard] {
        guard let cg = upright(photo, maxSide: 4032) else { return [] }
        let width = CGFloat(cg.width), height = CGFloat(cg.height)
        var quads = findRectangles(cg)
        // nothing card-shaped found: treat the whole photo as one card
        if quads.isEmpty {
            quads = [Quad(topLeft: CGPoint(x: 0, y: 1), topRight: CGPoint(x: 1, y: 1),
                          bottomRight: CGPoint(x: 1, y: 0), bottomLeft: CGPoint(x: 0, y: 0))]
        }
        let ci = CIImage(cgImage: cg)
        var found: [FoundCard] = []
        for q in quads {
            guard let flat = flatten(ci, q, width: width, height: height) else { continue }
            guard let best = readBestWay(flat) else { continue }
            // a "card" with no readable text at all is probably not a card
            if best.text.name.isEmpty && best.text.number == nil && quads.count > 1 { continue }
            let corners = [q.topLeft, q.topRight, q.bottomRight, q.bottomLeft].map { CGPoint(x: $0.x, y: 1 - $0.y) }
            found.append(FoundCard(corners: corners, crop: best.image, text: best.text))
        }
        // reading order: top to bottom, then left to right
        return found.sorted { a, b in
            let ay = a.corners.map(\.y).reduce(0, +) / 4, by = b.corners.map(\.y).reduce(0, +) / 4
            let ax = a.corners.map(\.x).reduce(0, +) / 4, bx = b.corners.map(\.x).reduce(0, +) / 4
            return abs(ay - by) > 0.08 ? ay < by : ax < bx
        }
    }

    // MARK: Finding the cards

    struct Quad {
        // Vision's corners: 0 to 1, bottom-left origin
        var topLeft, topRight, bottomRight, bottomLeft: CGPoint
        var box: CGRect {
            let xs = [topLeft.x, topRight.x, bottomRight.x, bottomLeft.x]
            let ys = [topLeft.y, topRight.y, bottomRight.y, bottomLeft.y]
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
        var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }
    }

    static func findRectangles(_ cg: CGImage) -> [Quad] {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.55
        request.maximumAspectRatio = 0.86
        request.minimumSize = 0.08
        request.maximumObservations = 0
        request.quadratureTolerance = 25
        request.minimumConfidence = 0.4
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        let aspectFix = CGFloat(cg.width) / CGFloat(cg.height)
        var quads = (request.results ?? []).map {
            Quad(topLeft: $0.topLeft, topRight: $0.topRight, bottomRight: $0.bottomRight, bottomLeft: $0.bottomLeft)
        }
        // how card-shaped a box is in real pixels (a card is 63 x 88 mm)
        func cardLike(_ q: Quad) -> CGFloat {
            let w = q.box.width * aspectFix, h = q.box.height
            let r = min(w, h) / max(w, h)
            return abs(r - 0.716)
        }
        // drop boxes around a group of cards (like a whole binder page)
        if quads.count > 1 {
            let all = quads
            quads.removeAll { outer in
                all.filter { $0.box != outer.box && outer.box.contains($0.center) }.count >= 2
            }
        }
        // one box inside another (a card in a sleeve or a pocket): keep the more card-shaped one
        quads.sort { $0.box.width * $0.box.height > $1.box.width * $1.box.height }
        var kept: [Quad] = []
        for q in quads {
            if let i = kept.firstIndex(where: { overlap($0.box, q.box) > 0.6 }) {
                if cardLike(q) < cardLike(kept[i]) - 0.03 { kept[i] = q }
                continue
            }
            kept.append(q)
        }
        return kept
    }

    private static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        return (i.width * i.height) / min(a.width * a.height, b.width * b.height)
    }

    /// Straightens one card into a flat, upright-ish picture
    private static func flatten(_ ci: CIImage, _ q: Quad, width: CGFloat, height: CGFloat) -> CIImage? {
        func p(_ v: CGPoint) -> CGPoint { CGPoint(x: v.x * width, y: v.y * height) }
        let f = CIFilter.perspectiveCorrection()
        f.inputImage = ci
        f.topLeft = p(q.topLeft)
        f.topRight = p(q.topRight)
        f.bottomRight = p(q.bottomRight)
        f.bottomLeft = p(q.bottomLeft)
        guard var out = f.outputImage else { return nil }
        // small text reads better when the card is at least 1,300 pixels tall
        let tall = max(out.extent.width, out.extent.height)
        if tall < 1300 {
            let s = CIFilter.lanczosScaleTransform()
            s.inputImage = out
            s.scale = Float(1300 / tall)
            s.aspectRatio = 1
            out = s.outputImage ?? out
        }
        return out.transformed(by: CGAffineTransform(translationX: -out.extent.minX, y: -out.extent.minY))
    }

    // MARK: Reading the text

    private struct Reading {
        let image: UIImage
        let text: CardText
        let score: Double
    }

    /// Cards can be sideways or upside down in the photo: try each way and keep the one that reads best
    private static func readBestWay(_ flat: CIImage) -> Reading? {
        let landscape = flat.extent.width > flat.extent.height
        let turns: [CGImagePropertyOrientation] = landscape ? [.right, .left] : [.up, .down]
        var best: Reading?
        for turn in turns {
            let turned = flat.oriented(turn)
            let moved = turned.transformed(by: CGAffineTransform(translationX: -turned.extent.minX, y: -turned.extent.minY))
            guard let cg = context.createCGImage(moved, from: moved.extent) else { continue }
            let (text, score) = readText(cg)
            if best == nil || score > best!.score {
                best = Reading(image: UIImage(cgImage: cg), text: text, score: score)
            }
            // a clear read the first way round is good enough
            if score > 60 && text.number != nil { break }
        }
        return best
    }

    private struct Line {
        let text: String
        let confidence: Float
        let box: CGRect   // 0 to 1, bottom-left origin
    }

    private static let skipWords = ["basic", "stage", "trainer", "supporter", "item", "stadium", "evolves",
                                    "pokemon tool", "pokémon tool", "energy", "put ", "level-up", "restored", "tera"]

    static func readText(_ cg: CGImage) -> (CardText, Double) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        let lines: [Line] = (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            return Line(text: top.string, confidence: top.confidence, box: obs.boundingBox)
        }
        var text = CardText()
        text.lines = lines.map(\.text)
        // the number is near the bottom: look there first
        let bottomFirst = lines.sorted { $0.box.midY < $1.box.midY }.map(\.text)
        text.number = CardText.findNumber(in: bottomFirst)
        text.setCode = CardText.findSetCode(in: bottomFirst)
        let topLines = lines.filter { $0.box.midY > 0.72 }
        text.hp = CardText.findHP(in: topLines.map(\.text))
        text.name = name(from: topLines) ?? name(from: lines) ?? ""
        let letters = lines.filter { $0.confidence > 0.4 }.reduce(0) { $0 + $1.text.count }
        let score = Double(letters) + (text.number != nil ? 60 : 0) + (text.name.isEmpty ? 0 : 20)
        return (text, score)
    }

    /// The card's name: the biggest words near the top that aren't "Basic", "Stage 1", "HP 70" and so on
    private static func name(from lines: [Line]) -> String? {
        let candidates: [(String, CGFloat)] = lines.compactMap { line in
            var t = line.text
            t = t.replacingOccurrences(of: #"(?i)\bHP ?[0-9]{2,3}\b|\b[0-9]{2,3} ?HP\b"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"(?i)^(basic|stage ?[12]|stage)\s+"#, with: "", options: .regularExpression)
            t = t.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters).union(.decimalDigits))
            let lower = t.lowercased()
            guard t.filter(\.isLetter).count >= 3, line.confidence > 0.3,
                  !skipWords.contains(where: { lower.hasPrefix($0) }), t.count <= 28 else { return nil }
            return (t, line.box.height)
        }
        return candidates.max { $0.1 < $1.1 }?.0
    }

    // MARK: Pictures

    /// The photo's pixels the right way up (phone photos are often stored sideways with a "rotate me" note)
    static func upright(_ image: UIImage, maxSide: CGFloat) -> CGImage? {
        let size = image.size
        let scale = min(1, maxSide / max(size.width, size.height))
        if image.imageOrientation == .up, scale == 1, let cg = image.cgImage { return cg }
        let target = CGSize(width: floor(size.width * scale), height: floor(size.height * scale))
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let drawn = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            image.draw(in: CGRect(origin: .zero, size: target))
        }
        return drawn.cgImage
    }
}
