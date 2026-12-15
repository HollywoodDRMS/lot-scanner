import UIKit
import Vision
import CoreImage
import CoreImage.CIFilterBuiltins

/// One card found in a photo or camera frame: where it is, a flat picture of it, what was read off it,
/// which card that is, and how well it's centered
struct FoundCard {
    /// Corners in the picture, 0 to 1, top-left origin: top-left, top-right, bottom-right, bottom-left
    let corners: [CGPoint]
    let crop: UIImage
    let text: CardText
    let match: MatchResult
    let centering: Centering?
}

/// Finds every card in a picture and reads its name and number (all on the phone, with Apple's Vision)
enum CardReader {
    static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// A whole photo: every card in it
    static func read(_ photo: UIImage, index: CardIndex) -> [FoundCard] {
        guard let cg = upright(photo, maxSide: 4032) else { return [] }
        let ci = CIImage(cgImage: cg)
        var quads = findRectangles(ci)
        // nothing card-shaped found: treat the whole photo as one card
        if quads.isEmpty { quads = [Quad.whole] }
        var found: [FoundCard] = quads.compactMap { q in
            guard let card = readCard(ci, q, index: index) else { return nil }
            // a "card" with no readable text at all is probably not a card
            if card.text.name.isEmpty && card.text.number == nil && quads.count > 1 { return nil }
            return card
        }
        if quads.count >= 2 { found += recoverMissed(ci, cards: quads, index: index) }
        // reading order: top to bottom, then left to right
        return found.sorted { a, b in
            let ay = a.corners.map(\.y).reduce(0, +) / 4, by = b.corners.map(\.y).reduce(0, +) / 4
            let ax = a.corners.map(\.x).reduce(0, +) / 4, bx = b.corners.map(\.x).reduce(0, +) / 4
            return abs(ay - by) > 0.08 ? ay < by : ax < bx
        }
    }

    /// One card at one spot in the picture: straighten it, read it, find it, measure its centering
    static func readCard(_ ci: CIImage, _ q: Quad, index: CardIndex) -> FoundCard? {
        guard let flat = flatten(ci, q) else { return nil }
        guard var best = readBestWay(flat, languages: ["en-US"]) else { return nil }
        var match = index.match(best.text)
        // not sure, or no English name: try reading it as a Japanese card
        if match.confidence != .sure || best.text.name.isEmpty {
            if let cg = best.image.cgImage {
                var (jp, _) = readText(cg, languages: ["ja-JP", "en-US"])
                if jp.japanese {
                    jp.setCode = jp.setCode ?? CardText.findJapaneseSetCode(in: jp.lines)
                    let jpMatch = index.match(jp)
                    if jpMatch.card != nil, rank(jpMatch.confidence) >= rank(match.confidence) {
                        best = Reading(image: best.image, text: jp, score: best.score)
                        match = jpMatch
                    }
                }
            }
        }
        let corners = [q.topLeft, q.topRight, q.bottomRight, q.bottomLeft].map { CGPoint(x: $0.x, y: 1 - $0.y) }
        let centering = best.image.cgImage.flatMap { Centering.measure($0) }
        return FoundCard(corners: corners, crop: best.image, text: best.text, match: match, centering: centering)
    }

    private static func rank(_ c: MatchConfidence) -> Int {
        switch c {
        case .sure: return 2
        case .check: return 1
        case .none: return 0
        }
    }

    /// Cards the box finder missed: look for card numbers on the whole photo that aren't inside a found card,
    /// and read a card-sized area around each one (the number sits at the bottom left or bottom right)
    private static func recoverMissed(_ ci: CIImage, cards: [Quad], index: CardIndex) -> [FoundCard] {
        guard let cg = context.createCGImage(ci, from: ci.extent) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        let ws = cards.map(\.box.width).sorted(), hs = cards.map(\.box.height).sorted()
        let w = ws[ws.count / 2], h = hs[hs.count / 2]
        var out: [FoundCard] = []
        var taken = cards.map(\.box)
        for obs in request.results ?? [] {
            guard let text = obs.topCandidates(1).first?.string, CardText.findNumber(in: [text]) != nil else { continue }
            let b = obs.boundingBox
            if taken.contains(where: { $0.insetBy(dx: -0.01, dy: -0.01).contains(CGPoint(x: b.midX, y: b.midY)) }) { continue }
            var best: FoundCard?
            // number at the bottom left (newer cards) or bottom right (older cards)
            for left in [true, false] {
                let x = left ? b.minX - w * 0.06 : b.maxX - w * 0.94
                let box = CGRect(x: x, y: b.minY - h * 0.03, width: w, height: h)
                    .intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
                guard box.width > w * 0.8, box.height > h * 0.8 else { continue }
                let q = Quad(topLeft: CGPoint(x: box.minX, y: box.maxY), topRight: CGPoint(x: box.maxX, y: box.maxY),
                             bottomRight: CGPoint(x: box.maxX, y: box.minY), bottomLeft: CGPoint(x: box.minX, y: box.minY))
                guard let card = readCard(ci, q, index: index), card.match.card != nil else { continue }
                if best == nil || rank(card.match.confidence) > rank(best!.match.confidence) { best = card }
            }
            if let best {
                out.append(best)
                let xs = best.corners.map(\.x), ys = best.corners.map { 1 - $0.y }
                taken.append(CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!))
            }
        }
        return out
    }

    // MARK: Finding the cards

    struct Quad {
        // Vision's corners: 0 to 1, bottom-left origin
        var topLeft, topRight, bottomRight, bottomLeft: CGPoint

        static let whole = Quad(topLeft: CGPoint(x: 0, y: 1), topRight: CGPoint(x: 1, y: 1),
                                bottomRight: CGPoint(x: 1, y: 0), bottomLeft: CGPoint(x: 0, y: 0))
        var box: CGRect {
            let xs = [topLeft.x, topRight.x, bottomRight.x, bottomLeft.x]
            let ys = [topLeft.y, topRight.y, bottomRight.y, bottomLeft.y]
            return CGRect(x: xs.min()!, y: ys.min()!, width: xs.max()! - xs.min()!, height: ys.max()! - ys.min()!)
        }
        var center: CGPoint { CGPoint(x: box.midX, y: box.midY) }
        /// The box with a top-left origin (like the screen)
        var screenBox: CGRect { CGRect(x: box.minX, y: 1 - box.maxY, width: box.width, height: box.height) }
    }

    static func findRectangles(_ ci: CIImage, minimumSize: Float = 0.08) -> [Quad] {
        let request = VNDetectRectanglesRequest()
        request.minimumAspectRatio = 0.55
        request.maximumAspectRatio = 0.86
        request.minimumSize = minimumSize
        request.maximumObservations = 0
        request.quadratureTolerance = 25
        request.minimumConfidence = 0.4
        try? VNImageRequestHandler(ciImage: ci, options: [:]).perform([request])
        let aspectFix = ci.extent.width / max(ci.extent.height, 1)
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
                let outer = kept[i].box, inner = q.box
                let sizeShare = (inner.width * inner.height) / max(outer.width * outer.height, 0.0001)
                // much smaller inside: it's the picture or a text box on the card, keep the whole card
                if sizeShare > 0.72 && cardLike(q) < cardLike(kept[i]) - 0.03 { kept[i] = q }
                continue
            }
            kept.append(q)
        }
        return kept
    }

    static func overlap(_ a: CGRect, _ b: CGRect) -> CGFloat {
        let i = a.intersection(b)
        guard !i.isNull else { return 0 }
        return (i.width * i.height) / min(a.width * a.height, b.width * b.height)
    }

    /// Straightens one card into a flat picture
    private static func flatten(_ ci: CIImage, _ q: Quad) -> CIImage? {
        let e = ci.extent
        func p(_ v: CGPoint) -> CGPoint { CGPoint(x: e.minX + v.x * e.width, y: e.minY + v.y * e.height) }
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

    struct Reading {
        let image: UIImage
        let text: CardText
        let score: Double
    }

    /// Cards can be sideways or upside down: try each way and keep the one that reads best
    private static func readBestWay(_ flat: CIImage, languages: [String]) -> Reading? {
        let landscape = flat.extent.width > flat.extent.height
        let turns: [CGImagePropertyOrientation] = landscape ? [.right, .left] : [.up, .down]
        var best: Reading?
        for turn in turns {
            let turned = flat.oriented(turn)
            let moved = turned.transformed(by: CGAffineTransform(translationX: -turned.extent.minX, y: -turned.extent.minY))
            guard let cg = context.createCGImage(moved, from: moved.extent) else { continue }
            let (text, score) = readText(cg, languages: languages)
            if best == nil || score > best!.score {
                best = Reading(image: UIImage(cgImage: cg), text: text, score: score)
            }
            // a clear read the first way round (number found, near the bottom) is good enough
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
                                    "pokemon tool", "pokémon tool", "energy", "put ", "level-up", "restored", "tera",
                                    "たね", "進化", "1進化", "2進化", "サポート", "グッズ", "スタジアム", "ポケモンのどうぐ"]

    static func readText(_ cg: CGImage, languages: [String]) -> (CardText, Double) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = languages
        try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request])
        let lines: [Line] = (request.results ?? []).compactMap { obs in
            guard let top = obs.topCandidates(1).first else { return nil }
            return Line(text: top.string, confidence: top.confidence, box: obs.boundingBox)
        }
        var text = CardText()
        text.lines = lines.map(\.text)
        let topLines = lines.filter { $0.box.midY > 0.74 }
        text.japanese = topLines.contains { CardText.hasJapanese($0.text) }
        // the number is near the bottom: look there first
        let bottomFirst = lines.sorted { $0.box.midY < $1.box.midY }.map(\.text)
        text.number = CardText.findNumber(in: bottomFirst)
        // Vision can read upside-down text too: if the number is in the top half, the card is the wrong way up
        var upsideDown = false
        if text.number != nil,
           let numberLine = lines.sorted(by: { $0.box.midY < $1.box.midY }).first(where: { CardText.findNumber(in: [$0.text]) != nil }),
           numberLine.box.midY > 0.5 {
            upsideDown = true
        }
        text.setCode = text.japanese ? CardText.findJapaneseSetCode(in: bottomFirst) : CardText.findSetCode(in: bottomFirst)
        text.hp = CardText.findHP(in: topLines.map(\.text))
        text.name = name(from: topLines, japanese: text.japanese) ?? name(from: lines, japanese: text.japanese) ?? ""
        let letters = lines.filter { $0.confidence > 0.4 }.reduce(0) { $0 + $1.text.count }
        var score = Double(letters) + (text.number != nil ? 60 : 0) + (text.name.isEmpty ? 0 : 20)
        if upsideDown {
            score -= 150
            text.number = nil
        }
        return (text, score)
    }

    /// The card's name: the biggest words near the top that aren't "Basic", "Stage 1", "HP 70" and so on
    private static func name(from lines: [Line], japanese: Bool) -> String? {
        let candidates: [(String, CGFloat)] = lines.compactMap { line in
            var t = line.text
            t = t.replacingOccurrences(of: #"(?i)\bHP ?[0-9]{2,3}\b|\b[0-9]{2,3} ?HP\b"#, with: "", options: .regularExpression)
            t = t.replacingOccurrences(of: #"(?i)^(basic|stage ?[12]|stage)\s+"#, with: "", options: .regularExpression)
            t = t.trimmingCharacters(in: CharacterSet.whitespaces.union(.punctuationCharacters).union(.decimalDigits))
            let lower = t.lowercased()
            if japanese {
                guard CardText.hasJapanese(t), !skipWords.contains(where: { lower.hasPrefix($0) }) else { return nil }
                return (t, nameWeight(line.box))
            }
            guard t.filter(\.isLetter).count >= 3, line.confidence > 0.3,
                  !skipWords.contains(where: { lower.hasPrefix($0) }), t.count <= 28,
                  !["weakness", "resistance", "retreat", "retreat cost", "illus"].contains(lower) else { return nil }
            return (t, nameWeight(line.box))
        }
        return candidates.max { $0.1 < $1.1 }?.0
    }

    /// Bigger text and text nearer the top make a better name
    private static func nameWeight(_ box: CGRect) -> CGFloat {
        box.height * (box.midY > 0.84 ? 1.0 : box.midY > 0.74 ? 0.75 : 0.4)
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
