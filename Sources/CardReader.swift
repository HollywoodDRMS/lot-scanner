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
    /// Glare, blur, a finger... and what it hides
    var problems: PhotoProblems?
}

/// Finds every card in a picture and works out which one it is, all on the phone:
/// 1) find the card and flatten it  2) compare its picture with every card  3) read its text  4) weigh both together
enum CardReader {
    static let context = CIContext(options: [.useSoftwareRenderer: false])

    /// A whole photo: every card in it
    static func read(_ photo: UIImage, index: CardIndex) -> [FoundCard] {
        guard let cg = upright(photo, maxSide: 4032) else { return [] }
        let ci = CIImage(cgImage: cg)
        // every box that could be a card, from different finders (more contrast finds light cards on light tables)
        let boxes = findRectangles(ci) + (contrast(ci).map { findRectangles($0) } ?? []) + Stopwatch.time("second finder") { CardFinder.find(cg) }
        let quads = mostCardLike(ci, boxes)
        let read = quads.compactMap { q in readCard(ci, q, index: index).map { (q, $0) } }
        let all = wholeCards(ci, read, index: index)
        var found = all.filter { card in
            // looks like no card at all and has no readable text: probably not a card
            !(quads.count > 1 && card.match.confidence == .none && card.text.name.isEmpty && card.text.number == nil && likeness(card) < 0.5)
        }
        // never nothing at all: show the best try, so it can be fixed by hand
        if found.isEmpty, let best = all.max(by: { likeness($0) < likeness($1) }) { found = [best] }
        if quads.count >= 2 { found += recoverMissed(ci, cards: quads, index: index) }
        // reading order: top to bottom, then left to right
        return found.sorted { a, b in
            let ay = a.corners.map(\.y).reduce(0, +) / 4, by = b.corners.map(\.y).reduce(0, +) / 4
            let ax = a.corners.map(\.x).reduce(0, +) / 4, bx = b.corners.map(\.x).reduce(0, +) / 4
            return abs(ay - by) > 0.08 ? ay < by : ax < bx
        }
    }

    /// Keeps the boxes whose inside looks most like a real card. Boxes around a part of a card, or around several cards,
    /// look like no card at all, so the picture itself decides which finder was right.
    private static func mostCardLike(_ ci: CIImage, _ boxes: [Quad]) -> [Quad] {
        let aspect = ci.extent.width / max(ci.extent.height, 1)
        guard CardVision.shared.ready, let pictures = CardVision.shared.index else {
            let q = tidy(boxes, aspectFix: aspect)
            return q.isEmpty ? [findDocument(ci) ?? Quad.whole] : q
        }
        func score(_ q: Quad) -> Float {
            guard let look = bestLook(ci, q, pictures, quick: true) else { return 0 }
            guard look.top < 0.6, let hidden = PhotoCheck.map(look.image), hidden.share > 0.03, let clean = PhotoCheck.paintOver(look.image, hidden),
                  let print = CardVision.shared.fingerprint(clean) else { return look.top }
            return max(look.top, pictures.compare(print).max() ?? 0)
        }
        var different: [Quad] = []
        for q in boxes where !different.contains(where: { $0.nearlySame(as: q) }) { different.append(q) }
        var scored = different.map { ($0, score($0)) }
        if !scored.contains(where: { $0.1 > 0.6 }) {
            // nothing looks like a card yet: the outline of a page, and the whole photo
            for q in [findDocument(ci), Quad.whole].compactMap({ $0 }) { scored.append((q, score(q))) }
        }
        var kept: [Quad] = []
        for (q, like) in scored.sorted(by: { $0.1 > $1.1 }) where like > 0.55 && !kept.contains(where: { overlap($0.box, q.box) > 0.4 }) {
            kept.append(q)
        }
        // boxes that look like no known card stay too (glare can hide most of one), the likeliest first, unless they belong to a
        // card that was found or go around one. The whole photo only counts when there's nothing else.
        // (between equally unlikely ones a bigger box wins: it's rather the whole card than a part of it)
        func worth(_ s: (Quad, Float)) -> CGFloat { CGFloat(s.1) + 0.15 * (s.0.box.width * s.0.box.height).squareRoot() }
        for (q, _) in scored.sorted(by: { worth($0) > worth($1) }) where q.box != Quad.whole.box && !kept.contains(where: { overlap($0.box, q.box) > 0.3 }) {
            kept.append(q)
        }
        return kept.isEmpty ? [Quad.whole] : kept
    }

    /// Fast, for the live camera: both finders, sorted out by their shape alone
    /// - Parameter both: also use the second finder (CardFinder)
    static func findCards(_ ci: CIImage, minimumSize: Float, both: Bool = true) -> [Quad] {
        let e = ci.extent
        let k = 240 / max(e.width, e.height, 1)
        let small = ci.transformed(by: CGAffineTransform(translationX: -e.minX, y: -e.minY)).transformed(by: CGAffineTransform(scaleX: k, y: k))
        let outlines = !both ? [] : context.createCGImage(small, from: small.extent.integral).map { CardFinder.find($0, quick: true) } ?? []
        let least = CGFloat(minimumSize)
        return tidy(findRectangles(ci, minimumSize: minimumSize) + outlines.filter { min($0.box.width, $0.box.height) >= least },
                    aspectFix: e.width / max(e.height, 1))
    }

    private static func likeness(_ card: FoundCard) -> Double {
        card.match.candidates.map(\.signals.likeness).max() ?? 0
    }

    /// On older cards the box finder can take the picture frame or the text half for a card of its own. Those look like
    /// no card at all, so for each one: work out where the whole card would be, and use that when it does look like a card.
    private static func wholeCards(_ ci: CIImage, _ read: [(Quad, FoundCard)], index: CardIndex) -> [FoundCard] {
        func weak(_ c: FoundCard) -> Bool { c.match.confidence == .none && likeness(c) < 0.62 }
        guard let pictures = CardVision.shared.index, CardVision.shared.ready, read.contains(where: { weak($0.1) }) else { return read.map(\.1) }
        var done = read.filter { !weak($0.1) }
        var left: [(Quad, FoundCard)] = []
        for (q, card) in read where weak(card) {
            // part of a card that was already put together
            if done.contains(where: { $0.0.box.contains(q.center) }) { continue }
            let tries = q.asPartOfACard(aspect: ci.extent.width / max(ci.extent.height, 1))
            var best: (Quad, Float)?
            for t in tries {
                guard let look = bestLook(ci, t, pictures, quick: true) else { continue }
                if look.top > best?.1 ?? 0 { best = (t, look.top) }
            }
            // (reading the whole card afterwards has the last word)
            if let best, best.1 > 0.5, Double(best.1) > likeness(card) + 0.08,
               !done.contains(where: { overlap($0.0.box, best.0.box) > 0.4 }),
               let whole = readCard(ci, best.0, index: index), whole.match.confidence != .none, likeness(whole) > 0.6 {
                done.append((best.0, whole))
                left.removeAll { best.0.box.contains($0.0.center) }
            } else {
                left.append((q, card))
            }
        }
        return (done + left).map(\.1)
    }

    /// One card at one spot in the picture: straighten it, compare its picture, read it, and decide which card it is
    /// - Parameter before: what an earlier camera frame read off the same card, for when glare or a finger hides it now
    static func readCard(_ ci: CIImage, _ q: Quad, index: CardIndex, before: CardText? = nil) -> FoundCard? {
        let corners = [q.topLeft, q.topRight, q.bottomRight, q.bottomLeft].map { CGPoint(x: $0.x, y: 1 - $0.y) }
        let vision = CardVision.shared
        guard vision.ready, let pictures = vision.index, var look = bestLook(ci, q, pictures) else {
            return flatten(ci, q).flatMap { readTextOnly($0, corners: corners, index: index) }
        }
        // hidden spots: compare again without them, and keep that when it fits a card better
        let hidden = Stopwatch.time("glare check") { PhotoCheck.map(look.image) }
        if let hidden, hidden.share > 0.03, let clean = PhotoCheck.paintOver(look.image, hidden), let print = vision.fingerprint(clean) {
            let likeness = pictures.compare(print), top = likeness.max() ?? 0
            if top > look.top { look = Look(image: look.image, likeness: likeness, top: top) }
        }
        var (text, _) = readText(look.image, languages: ["en-US"], anyTurn: true)
        sharpenNumber(&text, look.image)
        if text.name.isEmpty { sharpenName(&text, look.image) }
        // which language? Only worth the time when the picture could be either, or nothing English was read
        let close = Stopwatch.time("sort") { look.likeness.indices.sorted { look.likeness[$0] > look.likeness[$1] } }.prefix(8)
            .compactMap { index.card(pictures.ids[$0]) }
        // an English name that fits one of those cards, plus its number, can only be read off an English card
        let plainEnglish = CardText.japaneseLetters(text.lines) == 0 && close.contains { c in
            (text.numbers ?? []).contains { Identifier.compare($0, c) == 1 } && CardText.nameScore(text.name, c.name) >= 0.85
        }
        let couldBeJapanese = !plainEnglish && (close.contains { $0.set.japanese || $0.set.game == .onepiece } || text.name.isEmpty)
        var languageKnown = !text.name.isEmpty && text.number != nil && !couldBeJapanese
        if couldBeJapanese {
            let (jp, _) = readText(look.image, languages: ["ja-JP", "en-US"], anyTurn: true)
            languageKnown = !jp.lines.isEmpty
            if CardText.japaneseLetters(jp.lines) >= 6 {
                let english = text
                text = jp
                text.japanese = true
                text.setCode = CardText.findJapaneseSetCode(in: jp.lines)
                // digits are often read better by the English reader
                if text.number == nil { text.number = english.number }
                text.numbers = CardText.unique((text.number.map { [$0] } ?? []) + (english.numbers ?? []))
                if text.hp == 0 { text.hp = english.hp }
                if text.year == nil { text.year = english.year }
            }
        }
        if let before {
            if text.number == nil, let n = before.number {
                text.number = n
                text.numbers = before.numbers
            }
            if text.name.isEmpty, before.japanese == text.japanese { text.name = before.name }
        }
        if text.number == nil { text.part = CardText.findPartOfNumber(in: text.lines) }
        text.stamp = CardText.findStamp(in: text.lines)
        if text.stamp == nil, close.contains(where: { $0.set.game == .onepiece && CardText.compareStamp("", $0) < 0 }) {
            // a card like it exists with a gold stamp, just above the rules text: look there again
            let lines = readStrip(look.image, from: 0.46, to: 0.62)
            text.lines += lines
            text.stamp = CardText.findStamp(in: lines) ?? ""
        }
        let match = Stopwatch.time("identify") {
            Identifier.identify(text, likeness: look.likeness, pictures: pictures, index: index, languageKnown: languageKnown, hidden: hidden)
        }
        let problems = Stopwatch.time("photo problems") {
            PhotoCheck.problems(look.image, map: hidden, text: text, card: match.confidence == .none ? nil : match.card, corners: corners, photo: ci.extent.size)
        }
        // the borders can only be measured when all of them show
        let bordersShow = !problems.cutOff && (hidden?.covered.contains { $0 > 0.5 } ?? false) == false
        return FoundCard(corners: corners, crop: UIImage(cgImage: look.image), text: text, match: match,
                         centering: bordersShow ? Stopwatch.time("centering") { Centering.measure(look.image) } : nil, problems: problems.any || problems.spots != nil ? problems : nil)
    }

    /// The biggest card in a photo, flattened and upright (any side of it)
    static func flatCard(_ photo: UIImage) -> CGImage? {
        guard let cg = upright(photo, maxSide: 4032) else { return nil }
        let ci = CIImage(cgImage: cg)
        guard let q = findCards(ci, minimumSize: 0.3).first ?? findDocument(ci), let flat = flatten(ci, q) else { return nil }
        let up = flat.extent.width > flat.extent.height ? flat.oriented(.right) : flat
        return context.createCGImage(up, from: up.extent)
    }

    /// Without picture matching (it should always be there), go by the text alone
    private static func readTextOnly(_ flat: CIImage, corners: [CGPoint], index: CardIndex) -> FoundCard? {
        guard var best = readBestWay(flat, languages: ["en-US"]) else { return nil }
        var match = Identifier.identify(best.text, likeness: nil, pictures: nil, index: index, languageKnown: false)
        if match.confidence != .sure, let cg = best.image.cgImage {
            let (jp, _) = readText(cg, languages: ["ja-JP", "en-US"])
            if jp.japanese {
                let jpMatch = Identifier.identify(jp, likeness: nil, pictures: nil, index: index, languageKnown: true)
                if jpMatch.chance > match.chance {
                    best = Reading(image: best.image, text: jp, score: best.score)
                    match = jpMatch
                }
            }
        }
        return FoundCard(corners: corners, crop: best.image, text: best.text, match: match,
                         centering: best.image.cgImage.flatMap { Centering.measure($0) })
    }

    private struct Look {
        let image: CGImage
        let likeness: [Float]
        let top: Float
    }

    /// Tries the card each way up (and, when nothing fits well, cropped a little tighter or wider: sleeves, toploaders
    /// and cut-off edges) and keeps the one that looks most like a real card.
    /// Small pictures are plenty for comparing; only the winner is made full size, for reading its text.
    /// - Parameter quick: only find out how much it looks like a card; the picture stays small
    private static func bestLook(_ ci: CIImage, _ q: Quad, _ pictures: CardVision.Index, quick: Bool = false) -> Look? {
        typealias Try = (look: Look, turn: CGImagePropertyOrientation, quad: Quad)
        func look(_ q: Quad, _ turns: [CGImagePropertyOrientation]?) -> Try? {
            guard let small = Stopwatch.time("small picture", { smallFlat(ci, q) }) else { return nil }
            var best: Try?
            for turn in turns ?? (small.width > small.height ? [.right, .left] : [.up, .down]) {
                guard let cg = turn == .up ? small : turned(CIImage(cgImage: small), turn),
                      let print = Stopwatch.time("fingerprint", { CardVision.shared.fingerprint(cg) }) else { continue }
                let likeness = Stopwatch.time("compare") { pictures.compare(print) }
                let top = likeness.max() ?? 0
                if best == nil || top > best!.look.top { best = (Look(image: cg, likeness: likeness, top: top), turn, q) }
            }
            return best
        }
        guard var best = look(q, nil) else { return nil }
        if quick { return best.look }
        if best.look.top < 0.8 {
            for change in [-0.03, -0.06, 0.03] {
                guard let l = look(q.resized(by: change), [best.turn]) else { continue }
                if l.look.top > best.look.top + 0.01 { best = l }
            }
        }
        guard let full = Stopwatch.time("full picture", { flatten(ci, best.quad).flatMap { turned($0, best.turn) } }) else { return nil }
        return Look(image: full, likeness: best.look.likeness, top: best.look.top)
    }

    private static func turned(_ image: CIImage, _ turn: CGImagePropertyOrientation) -> CGImage? {
        let t = image.oriented(turn)
        let moved = t.transformed(by: CGAffineTransform(translationX: -t.extent.minX, y: -t.extent.minY))
        return context.createCGImage(moved, from: moved.extent)
    }

    /// The card straightened, at most 640 pixels tall
    private static func smallFlat(_ ci: CIImage, _ q: Quad) -> CGImage? {
        guard let flat = straighten(ci, q) else { return nil }
        let k = min(1, 640 / max(flat.extent.width, flat.extent.height, 1))
        let small = flat.transformed(by: CGAffineTransform(translationX: -flat.extent.minX, y: -flat.extent.minY))
            .transformed(by: CGAffineTransform(scaleX: k, y: k))
        let size = CGRect(x: 0, y: 0, width: floor(small.extent.width), height: floor(small.extent.height))
        guard size.width >= 1, size.height >= 1 else { return nil }
        return context.createCGImage(small, from: size)
    }

    /// Reads one strip across the card again, bigger and with more contrast
    private static func stripLines(_ cg: CGImage, from: Double, to: Double) -> [Line] {
        let h = CGFloat(cg.height), w = CGFloat(cg.width)
        guard let strip = cg.cropping(to: CGRect(x: 0, y: h * from, width: w, height: h * (to - from)).integral) else { return [] }
        let scale = CIFilter.lanczosScaleTransform()
        scale.inputImage = CIImage(cgImage: strip)
        scale.scale = 2
        scale.aspectRatio = 1
        guard let bigger = scale.outputImage, let strong = contrast(bigger), let big = context.createCGImage(strong, from: strong.extent) else { return [] }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        Stopwatch.time("text") { try? VNImageRequestHandler(cgImage: big, options: [:]).perform([request]) }
        return (request.results ?? []).compactMap { r in
            r.topCandidates(1).first.map { Line(text: $0.string, confidence: $0.confidence, box: r.boundingBox) }
        }
    }

    private static func readStrip(_ cg: CGImage, from: Double, to: Double) -> [String] {
        stripLines(cg, from: from, to: to).map(\.text)
    }

    /// Reads the place where the name is again, bigger and with more contrast (the top, or near the bottom on One Piece cards)
    private static func sharpenName(_ text: inout CardText, _ cg: CGImage) {
        let onePiece = text.number?.number.contains("-") == true
        let from = onePiece ? 0.86 : 0.02
        let lines = stripLines(cg, from: from, to: from + 0.1)
        text.name = name(from: lines, japanese: false) ?? ""
        if text.hp == 0, !onePiece { text.hp = CardText.findHP(in: lines.map(\.text)) }
        text.lines += lines.map(\.text)
    }

    /// Reads the bottom of the card again, bigger and with more contrast, where the number is
    private static func sharpenNumber(_ text: inout CardText, _ cg: CGImage) {
        var found = text.number.map { [$0] } ?? []
        let h = CGFloat(cg.height), w = CGFloat(cg.width)
        if let strip = cg.cropping(to: CGRect(x: 0, y: h * 0.9, width: w, height: h * 0.1).integral) {
            var image = CIImage(cgImage: strip)
            let scale = CIFilter.lanczosScaleTransform()
            scale.inputImage = image
            scale.scale = 2
            scale.aspectRatio = 1
            image = scale.outputImage ?? image
            image = contrast(image) ?? image
            if let big = context.createCGImage(image, from: image.extent) {
                let request = VNRecognizeTextRequest()
                request.recognitionLevel = .accurate
                request.usesLanguageCorrection = false
                Stopwatch.time("text") { try? VNImageRequestHandler(cgImage: big, options: [:]).perform([request]) }
                let lines = (request.results ?? []).flatMap { $0.topCandidates(2).map(\.string) }
                for line in lines { if let n = CardText.findNumber(in: [line]) { found.append(n) } }
                if text.setCode == nil { text.setCode = CardText.findSetCode(in: lines) }
                if text.year == nil { text.year = CardText.findYear(in: lines) }
                text.lines += lines
            }
        }
        text.numbers = CardText.unique(found)
        if text.number == nil { text.number = found.first }
    }

    private static func contrast(_ image: CIImage) -> CIImage? {
        let f = CIFilter.colorControls()
        f.inputImage = image
        f.contrast = 1.35
        f.saturation = 0.6
        let sharp = CIFilter.unsharpMask()
        sharp.inputImage = f.outputImage
        sharp.radius = 2
        sharp.intensity = 0.6
        return sharp.outputImage?.cropped(to: image.extent)
    }

    /// The outline of one card or document filling most of the photo
    private static func findDocument(_ ci: CIImage) -> Quad? {
        let request = VNDetectDocumentSegmentationRequest()
        Stopwatch.time("boxes") { try? VNImageRequestHandler(ciImage: ci, options: [:]).perform([request]) }
        guard let r = request.results?.first, r.confidence > 0.5 else { return nil }
        let q = Quad(topLeft: r.topLeft, topRight: r.topRight, bottomRight: r.bottomRight, bottomLeft: r.bottomLeft)
        let w = q.box.width * ci.extent.width, h = q.box.height * ci.extent.height
        let shape = min(w, h) / max(w, h, 1)
        return shape > 0.55 && shape < 0.9 ? q : nil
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
        Stopwatch.time("text") { try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request]) }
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
                guard let card = readCard(ci, q, index: index), card.match.confidence != .none else { continue }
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
        func nearlySame(as o: Quad) -> Bool {
            let a = box, b = o.box
            return max(abs(a.minX - b.minX), abs(a.maxX - b.maxX), abs(a.minY - b.minY), abs(a.maxY - b.maxY)) < 0.006
        }
        /// Every corner moved away from (or towards) the middle
        func resized(by change: CGFloat) -> Quad {
            let c = CGPoint(x: (topLeft.x + topRight.x + bottomRight.x + bottomLeft.x) / 4,
                            y: (topLeft.y + topRight.y + bottomRight.y + bottomLeft.y) / 4)
            func move(_ p: CGPoint) -> CGPoint {
                CGPoint(x: min(1, max(0, c.x + (p.x - c.x) * (1 + change * 2))), y: min(1, max(0, c.y + (p.y - c.y) * (1 + change * 2))))
            }
            return Quad(topLeft: move(topLeft), topRight: move(topRight), bottomRight: move(bottomRight), bottomLeft: move(bottomLeft))
        }
        /// Where the whole card would be if this box is only its picture frame, its top half or its bottom half
        /// - Parameter aspect: the photo's width divided by its height
        func asPartOfACard(aspect: CGFloat) -> [Quad] {
            func side(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot((a.x - b.x) * aspect, a.y - b.y) }
            // each part is wider than it is tall, so its long side runs across the card
            let wide = side(topLeft, topRight) + side(bottomLeft, bottomRight) >= side(topLeft, bottomLeft) + side(topRight, bottomRight)
            let c = wide ? [topLeft, topRight, bottomRight, bottomLeft] : [topRight, bottomRight, bottomLeft, topLeft]
            // left, right, top and bottom of the part on a card (0 to 1); upside-down cards are the same parts mirrored
            let parts: [(CGFloat, CGFloat, CGFloat, CGFloat)] = [(0.105, 0.895, 0.115, 0.5), (0.06, 0.94, 0.1, 0.48), (0, 1, 0, 0.5), (0, 1, 0.5, 1),
                                                                    (0, 1, 0.54, 1), (0.03, 0.97, 0.52, 0.98), (0.03, 0.97, 0.03, 0.5)]
            return (parts + parts.prefix(2).map { ($0.0, $0.1, 1 - $0.3, 1 - $0.2) }).compactMap { x0, x1, y0, y1 in
                func corner(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                    let u = (x - x0) / (x1 - x0), v = (y - y0) / (y1 - y0)
                    func mix(_ k: KeyPath<CGPoint, CGFloat>) -> CGFloat {
                        (c[0][keyPath: k] * (1 - u) + c[1][keyPath: k] * u) * (1 - v) + (c[3][keyPath: k] * (1 - u) + c[2][keyPath: k] * u) * v
                    }
                    return CGPoint(x: mix(\.x), y: mix(\.y))
                }
                let all = [corner(0, 0), corner(1, 0), corner(1, 1), corner(0, 1)]
                // mostly outside the photo: can't be it
                guard all.allSatisfy({ $0.x > -0.08 && $0.x < 1.08 && $0.y > -0.08 && $0.y < 1.08 }) else { return nil }
                let p = all.map { CGPoint(x: min(1, max(0, $0.x)), y: min(1, max(0, $0.y))) }
                return Quad(topLeft: p[0], topRight: p[1], bottomRight: p[2], bottomLeft: p[3])
            }
        }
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
        Stopwatch.time("boxes") { try? VNImageRequestHandler(ciImage: ci, options: [:]).perform([request]) }
        let quads = (request.results ?? []).map {
            Quad(topLeft: $0.topLeft, topRight: $0.topRight, bottomRight: $0.bottomRight, bottomLeft: $0.bottomLeft)
        }
        return tidy(quads, aspectFix: ci.extent.width / max(ci.extent.height, 1))
    }

    /// Drops boxes around groups of cards, and boxes found twice
    private static func tidy(_ list: [Quad], aspectFix: CGFloat = 1) -> [Quad] {
        var quads = list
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
                // (a box found twice counts once)
                let inside = all.filter { $0.box != outer.box && outer.box.contains($0.center) && overlap($0.box, outer.box) > 0
                    && $0.box.width * $0.box.height < outer.box.width * outer.box.height * 0.6 }
                return inside.contains { a in inside.contains { b in overlap(a.box, b.box) < 0.3 } }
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
    private static func straighten(_ ci: CIImage, _ q: Quad) -> CIImage? {
        let e = ci.extent
        func p(_ v: CGPoint) -> CGPoint { CGPoint(x: e.minX + v.x * e.width, y: e.minY + v.y * e.height) }
        let f = CIFilter.perspectiveCorrection()
        f.inputImage = ci
        f.topLeft = p(q.topLeft)
        f.topRight = p(q.topRight)
        f.bottomRight = p(q.bottomRight)
        f.bottomLeft = p(q.bottomLeft)
        return f.outputImage
    }

    /// The same, big enough to read
    private static func flatten(_ ci: CIImage, _ q: Quad) -> CIImage? {
        guard var out = straighten(ci, q) else { return nil }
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
                                    "counter", "sample", "character", "leader", "don!!",
                                    "たね", "進化", "1進化", "2進化", "サポート", "グッズ", "スタジアム", "ポケモンのどうぐ"]

    /// - Parameter anyTurn: the picture is known to be the right way up (so a number near the top is fine to ignore)
    static func readText(_ cg: CGImage, languages: [String], anyTurn: Bool = false) -> (CardText, Double) {
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = languages
        Stopwatch.time("text " + languages[0]) { try? VNImageRequestHandler(cgImage: cg, options: [:]).perform([request]) }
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
        if !anyTurn, text.number != nil,
           let numberLine = lines.sorted(by: { $0.box.midY < $1.box.midY }).first(where: { CardText.findNumber(in: [$0.text]) != nil }),
           numberLine.box.midY > 0.5 {
            upsideDown = true
        }
        text.setCode = text.japanese ? CardText.findJapaneseSetCode(in: bottomFirst) : CardText.findSetCode(in: bottomFirst)
        text.hp = CardText.findHP(in: topLines.map(\.text))
        // One Piece: power is at the top right, the name near the bottom, above the number
        let onePiece = text.number?.number.contains("-") == true
        if onePiece, text.hp == 0 { text.hp = CardText.findPower(in: topLines.map(\.text)) }
        text.year = CardText.findYear(in: lines.map(\.text))
        if lines.contains(where: { $0.text.range(of: #"(?i)1st edition|edition 1|^edition$"#, options: .regularExpression) != nil }) {
            text.firstEdition = true
        }
        if onePiece {
            let low = lines.filter { $0.box.midY > 0.05 && $0.box.midY < 0.2 }
            text.name = name(from: low.map { Line(text: $0.text, confidence: $0.confidence, box: $0.box.offsetBy(dx: 0, dy: 0.8)) },
                             japanese: text.japanese) ?? ""
        } else {
            text.name = name(from: topLines, japanese: text.japanese) ?? name(from: lines, japanese: text.japanese) ?? ""
        }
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
