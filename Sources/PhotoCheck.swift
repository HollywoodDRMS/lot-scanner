import UIKit
import CoreML

/// What's wrong with a card's photo, and which parts of the card can't be seen because of it
struct PhotoProblems: Codable, Hashable {
    enum Part: String, Codable, CaseIterable { case name, picture, text, number }
    var glareOn: [Part] = []
    var coveredOn: [Part] = []
    var blurry = false
    var dark = false
    var cutOff = false
    var tooFar = false
    /// Parts nothing could be read from, so what the app shows for them comes from the matched card
    var filledIn: [Part] = []
    /// Something is on the card, even if only on a corner where nothing is printed (for the test report)
    var spots: [String]?

    var any: Bool { !glareOn.isEmpty || !coveredOn.isEmpty || blurry || dark || cutOff || tooFar }
    var hidden: Set<Part> { Set(glareOn + coveredOn) }

    /// One or two words, for a small label
    var short: String? {
        if !coveredOn.isEmpty { return "Something's on it" }
        if !glareOn.isEmpty { return "Glare" }
        if cutOff { return "Cut off" }
        if dark { return "Too dark" }
        if tooFar { return "Too far" }
        return blurry ? "Blurry" : nil
    }

    /// What to do about it
    var tip: String? {
        if !coveredOn.isEmpty { return "Something is covering the card. Move your finger away." }
        if !glareOn.isEmpty { return "There's glare on the card. Tilt it a little, or move the light." }
        if cutOff { return "Part of the card is outside the picture. Move back a bit." }
        if dark { return "It's too dark. Turn on a light." }
        if tooFar { return "Move closer to the card." }
        return blurry ? "It's blurry. Hold still for a second." : nil
    }

    static func words(_ parts: [Part]) -> String {
        let w = parts.map(\.rawValue)
        return w.count <= 1 ? w.first ?? "" : w.dropLast().joined(separator: ", ") + " and " + w.last!
    }
}

/// How much of every spot on a card is hidden (14 rows of 10, from the top left; 0 = clear, 1 = hidden)
struct HiddenMap {
    static let rows = 14, cols = 10
    let glare: [Float]
    let covered: [Float]

    func hidden(_ i: Int) -> Float { max(glare[i], covered[i]) }
    /// The share of the card that can't be seen
    var share: Double { Double((0..<glare.count).filter { hidden($0) > 0.5 }.count) / Double(max(1, glare.count)) }

    /// Where each part is printed (0 to 1: left, right, top, bottom)
    static func place(_ part: PhotoProblems.Part, game: Game, year: Int) -> CGRect {
        switch (part, game) {
        case (.name, .pokemon): return CGRect(x: 0.1, y: 0.02, width: 0.6, height: 0.09)
        case (.picture, .pokemon): return CGRect(x: 0.08, y: 0.12, width: 0.84, height: 0.36)
        case (.text, .pokemon): return CGRect(x: 0.08, y: 0.52, width: 0.84, height: 0.36)
        // since Sun & Moon (2017) the number is at the bottom left, before that at the bottom right
        case (.number, .pokemon): return CGRect(x: year >= 2017 ? 0.05 : 0.68, y: 0.93, width: 0.27, height: 0.06)
        case (.name, .onepiece): return CGRect(x: 0.2, y: 0.87, width: 0.6, height: 0.06)
        case (.picture, .onepiece): return CGRect(x: 0.08, y: 0.08, width: 0.84, height: 0.5)
        case (.text, .onepiece): return CGRect(x: 0.08, y: 0.62, width: 0.84, height: 0.2)
        case (.number, .onepiece): return CGRect(x: 0.68, y: 0.93, width: 0.27, height: 0.06)
        }
    }

    private func amount(_ list: [Float], _ r: CGRect) -> Double {
        var n = 0.0, all = 0.0
        for y in 0..<HiddenMap.rows {
            for x in 0..<HiddenMap.cols {
                let spot = CGRect(x: CGFloat(x) / 10, y: CGFloat(y) / 14, width: 0.1, height: 1.0 / 14).intersection(r)
                guard !spot.isNull else { continue }
                let a = Double(spot.width * spot.height)
                all += a
                if list[y * HiddenMap.cols + x] > 0.5 { n += a }
            }
        }
        return all > 0 ? n / all : 0
    }

    /// Small parts are gone when a third is hidden; the picture and the text only count when a good piece is
    func parts(_ list: [Float], game: Game, year: Int) -> [PhotoProblems.Part] {
        PhotoProblems.Part.allCases.filter { part in
            amount(list, HiddenMap.place(part, game: game, year: year)) > (part == .picture || part == .text ? 0.12 : 0.3)
        }
    }

    func hides(_ part: PhotoProblems.Part, on card: CardInfo) -> Bool {
        let r = HiddenMap.place(part, game: card.set.game, year: card.set.year)
        return amount(glare, r) + amount(covered, r) > 0.3
    }
}

/// Finds what's wrong with a card photo. Glare and fingers are spotted by a small network (CardCheck.mlpackage, made by
/// tools/vision/check.py); blur, darkness and size are measured.
enum PhotoCheck {
    private static let model: MLModel? = {
        let config = MLModelConfiguration()
        #if targetEnvironment(simulator)
        config.computeUnits = .cpuOnly
        #endif
        return Bundle.main.url(forResource: "CardCheck", withExtension: "mlmodelc").flatMap { try? MLModel(contentsOf: $0, configuration: config) }
    }()
    static var ready: Bool { model != nil }

    /// - Parameter cg: the flat card, right way up
    static func map(_ cg: CGImage) -> HiddenMap? {
        guard let model, let buffer = CardVision.pixels(cg, 160, 224),
              let input = try? MLDictionaryFeatureProvider(dictionary: ["image": MLFeatureValue(pixelBuffer: buffer)]),
              let out = (try? model.prediction(from: input))?.featureValue(for: "hidden")?.multiArrayValue,
              out.count == 2 * HiddenMap.rows * HiddenMap.cols else { return nil }
        func layer(_ k: Int) -> [Float] {
            (0..<HiddenMap.rows).flatMap { y in (0..<HiddenMap.cols).map { x in out[[0, k, y, x] as [NSNumber]].floatValue } }
        }
        return HiddenMap(glare: layer(0), covered: layer(1))
    }

    /// The card with the hidden spots painted over in the colours around them. Not a real picture of what's there: it only
    /// stops a bright spot or a finger from counting as part of the card when it's compared with other cards.
    static func paintOver(_ cg: CGImage, _ map: HiddenMap) -> CGImage? {
        let w = CardVision.width, h = CardVision.height, n = w * h
        var px = [UInt8](repeating: 0, count: n * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let info = CGImageAlphaInfo.premultipliedLast.rawValue
        let drawn: Bool = px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: info)
            else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        // how much each pixel can be trusted, blended between the spots
        var trust = [Float](repeating: 0, count: n)
        for y in 0..<h {
            let gy = min(max((Float(y) + 0.5) / Float(h) * 14 - 0.5, 0), 13), y0 = Int(gy), y1 = min(13, y0 + 1), fy = gy - Float(y0)
            for x in 0..<w {
                let gx = min(max((Float(x) + 0.5) / Float(w) * 10 - 0.5, 0), 9), x0 = Int(gx), x1 = min(9, x0 + 1), fx = gx - Float(x0)
                let top = map.hidden(y0 * 10 + x0) * (1 - fx) + map.hidden(y0 * 10 + x1) * fx
                let low = map.hidden(y1 * 10 + x0) * (1 - fx) + map.hidden(y1 * 10 + x1) * fx
                trust[y * w + x] = 1 - min(1, max(0, (top * (1 - fy) + low * fy) * 1.6 - 0.2))
            }
        }
        // the average of the trusted pixels around each one, from further and further away until there are enough
        var filled = [Float](repeating: 0, count: n * 3), done = [Bool](repeating: false, count: n)
        for radius in [6, 16, 36, 90] {
            let weight = average(trust, w, h, radius)
            let colours = (0..<3).map { c in average((0..<n).map { Float(px[$0 * 4 + c]) * trust[$0] }, w, h, radius) }
            for i in 0..<n where !done[i] && (weight[i] > 0.25 || radius == 90 && weight[i] > 0.01) {
                done[i] = true
                for c in 0..<3 { filled[i * 3 + c] = colours[c][i] / weight[i] }
            }
        }
        for i in 0..<n where done[i] && trust[i] < 1 {
            for c in 0..<3 {
                px[i * 4 + c] = UInt8(min(255, max(0, Float(px[i * 4 + c]) * trust[i] + filled[i * 3 + c] * (1 - trust[i]))))
            }
        }
        return px.withUnsafeMutableBytes { raw in
            CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4, space: space, bitmapInfo: info)?.makeImage()
        }
    }

    /// The average of a square around every pixel
    private static func average(_ v: [Float], _ w: Int, _ h: Int, _ r: Int) -> [Float] {
        func pass(_ v: [Float], _ count: Int, _ length: Int, _ step: Int, _ next: Int) -> [Float] {
            var out = v
            for line in 0..<count {
                let start = line * next
                var sum: Float = 0, n: Float = 0
                for k in 0..<min(r, length) { sum += v[start + k * step]; n += 1 }
                for k in 0..<length {
                    if k + r < length { sum += v[start + (k + r) * step]; n += 1 }
                    if k - r - 1 >= 0 { sum -= v[start + (k - r - 1) * step]; n -= 1 }
                    out[start + k * step] = sum / n
                }
            }
            return out
        }
        return pass(pass(v, h, w, 1, w), w, h, w, 1)
    }

    /// How sharp the print is, and how bright the brightest parts are (0 to 255)
    static func measure(_ cg: CGImage) -> (sharp: Double, bright: Double)? {
        let w = 448, h = 616
        var px = [UInt8](repeating: 0, count: w * h)
        let drawn: Bool = px.withUnsafeMutableBytes { raw in
            guard let ctx = CGContext(data: raw.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(),
                                      bitmapInfo: CGImageAlphaInfo.none.rawValue) else { return false }
            ctx.interpolationQuality = .high
            ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return nil }
        var light = [Int](repeating: 0, count: 256), edges = [Int](repeating: 0, count: 1025)
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x, v = Int(px[i])
                light[v] += 1
                edges[min(1024, abs(Int(px[i - 1]) + Int(px[i + 1]) + Int(px[i - w]) + Int(px[i + w]) - 4 * v))] += 1
            }
        }
        func at(_ share: Double, _ counts: [Int]) -> Double {
            let want = Int(Double(counts.reduce(0, +)) * share)
            var sum = 0
            for (v, n) in counts.enumerated() {
                sum += n
                if sum >= want { return Double(v) }
            }
            return Double(counts.count - 1)
        }
        let bright = at(0.95, light)
        return (at(0.95, edges) / (bright - at(0.05, light) + 10), bright)
    }

    /// Everything put together, once the card is known
    static func problems(_ cg: CGImage, map: HiddenMap?, text: CardText, card: CardInfo?, corners: [CGPoint], photo: CGSize) -> PhotoProblems {
        var p = PhotoProblems()
        let game = card?.set.game ?? .pokemon, year = card?.set.year ?? 2020
        if let map {
            p.glareOn = map.parts(map.glare, game: game, year: year)
            p.coveredOn = map.parts(map.covered, game: game, year: year)
            if map.glare.filter({ $0 > 0.5 }).count >= 2 { p.spots = ["glare"] }
            if map.covered.filter({ $0 > 0.5 }).count >= 2 { p.spots = (p.spots ?? []) + ["finger"] }
        }
        let unread = text.name.isEmpty || text.number == nil
        if let m = measure(cg) {
            // blurry matters when it kept something from being read
            p.blurry = m.sharp < 0.12 && unread
            p.dark = m.bright < 70
        }
        // on 1 to 3 sides of the photo: cut off. On all four it's a picture that was already cropped to the card.
        let edge: CGFloat = 0.004
        let sides = [corners.contains { $0.x < edge }, corners.contains { $0.x > 1 - edge }, corners.contains { $0.y < edge }, corners.contains { $0.y > 1 - edge }]
        p.cutOff = sides.contains(true) && sides.contains(false)
        if corners.count == 4 {
            func long(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot((a.x - b.x) * photo.width, (a.y - b.y) * photo.height) }
            p.tooFar = unread && max(long(corners[0], corners[1]), long(corners[1], corners[2])) < 420
        }
        if card != nil, p.any {
            if text.name.isEmpty { p.filledIn.append(.name) }
            if text.number == nil { p.filledIn.append(.number) }
        }
        return p
    }
}
