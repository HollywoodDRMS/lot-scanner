import Foundation

// Every English Pokémon card with its number, set and TCGplayer market price for each printing.
// Made once a day by tools/make_cards.py (on GitHub) and stored in cards.json.

struct PricePoint: Hashable {
    let printing: String
    let price: Double
    /// No recent sales, so this is the cheapest listing instead
    let estimate: Bool
}

struct SetInfo: Hashable {
    let id: Int
    let name: String
    let abbreviation: String
    let year: Int
    /// The code printed on newer cards, like "PAL"
    let code: String
}

struct CardInfo: Identifiable, Hashable {
    let id: Int          // TCGplayer product id
    let name: String
    let number: String   // as printed, like "058/102"
    let set: SetInfo
    let hp: Int
    let rarity: String
    let prices: [PricePoint]

    var smallImage: URL? { URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/\(id)_200w.jpg") }
    var bigImage: URL? { URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/\(id)_in_1000x1000.jpg") }
    var link: URL? { URL(string: "https://www.tcgplayer.com/product/\(id)") }

    /// The printing to use unless you pick another: plain Normal or Unlimited first, then Holofoil
    var defaultPrinting: String? {
        let order = ["Normal", "Unlimited", "Holofoil", "Unlimited Holofoil"]
        for want in order where prices.contains(where: { $0.printing == want }) { return want }
        return prices.first?.printing
    }

    func price(_ printing: String?) -> PricePoint? {
        prices.first(where: { $0.printing == (printing ?? defaultPrinting) }) ?? prices.first
    }
}

/// How sure the app is that it found the right card
enum MatchConfidence: String, Codable {
    case sure, check, none
}

struct MatchResult {
    let card: CardInfo?
    let confidence: MatchConfidence
    /// Other cards it could be (same number, or same name)
    let alternatives: [CardInfo]
}

@MainActor
final class PriceList: ObservableObject {
    static let shared = PriceList()

    @Published private(set) var ready = false
    @Published private(set) var updated = ""
    @Published private(set) var count = 0

    private(set) var index = CardIndex(cards: [])

    private let remote = URL(string: "https://raw.githubusercontent.com/HollywoodDRMS/lot-scanner/data/cards.json")
    private var cacheFile: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("cards.json")
    }

    init() {
        let cached = cacheFile
        Task.detached(priority: .userInitiated) {
            var data: Data? = try? Data(contentsOf: cached)
            if data == nil, let url = Bundle.main.url(forResource: "cards", withExtension: "json") {
                data = try? Data(contentsOf: url)
            }
            // keep whichever copy is newer: the one saved on the phone or the one inside the app
            if let bundled = Bundle.main.url(forResource: "cards", withExtension: "json"),
               let b = try? Data(contentsOf: bundled), let d = data,
               PriceList.stamp(of: b) > PriceList.stamp(of: d) {
                data = b
            }
            let parsed = data.flatMap { PriceList.parse($0) }
            await MainActor.run {
                if let parsed { self.install(parsed) }
            }
            await self.refresh()
        }
    }

    private func install(_ parsed: (String, [CardInfo])) {
        index = CardIndex(cards: parsed.1)
        updated = parsed.0
        count = parsed.1.count
        ready = true
    }

    /// Gets today's prices from GitHub when they're newer than ours
    func refresh() async {
        guard let remote else { return }
        var request = URLRequest(url: remote)
        request.cachePolicy = .reloadIgnoringLocalCacheData
        request.timeoutInterval = 60
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return }
        guard PriceList.stamp(of: data) > updated else { return }
        let parsed = await Task.detached(priority: .utility) { PriceList.parse(data) }.value
        guard let parsed else { return }
        install(parsed)
        try? data.write(to: cacheFile, options: .atomic)
    }

    /// The "updated" date at the start of the file, without reading the whole thing
    nonisolated static func stamp(of data: Data) -> String {
        let head = String(decoding: data.prefix(64), as: UTF8.self)
        guard let r = head.range(of: #""updated":"([0-9-]+)""#, options: .regularExpression) else { return "" }
        return String(head[r]).components(separatedBy: "\"").dropLast().last ?? ""
    }

    nonisolated static func parse(_ data: Data) -> (String, [CardInfo])? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let printings = root["printings"] as? [String],
              let rarities = root["rarities"] as? [String],
              let rawSets = root["sets"] as? [[Any]],
              let rawCards = root["cards"] as? [[Any]] else { return nil }
        let sets: [SetInfo] = rawSets.map { s in
            SetInfo(id: s[0] as? Int ?? 0, name: s[1] as? String ?? "", abbreviation: s[2] as? String ?? "",
                    year: s[3] as? Int ?? 0, code: s[4] as? String ?? "")
        }
        var cards: [CardInfo] = []
        cards.reserveCapacity(rawCards.count)
        for c in rawCards {
            guard c.count >= 7, let id = c[0] as? Int, let si = c[3] as? Int, si < sets.count else { continue }
            let prices: [PricePoint] = (c[6] as? [[Any]] ?? []).compactMap { p in
                guard p.count >= 3, let pi = p[0] as? Int, pi < printings.count else { return nil }
                let value = (p[1] as? Double) ?? Double(p[1] as? Int ?? 0)
                return PricePoint(printing: printings[pi], price: value, estimate: (p[2] as? Int ?? 0) == 1)
            }
            let ri = c[5] as? Int ?? -1
            cards.append(CardInfo(id: id, name: c[1] as? String ?? "", number: c[2] as? String ?? "", set: sets[si],
                                  hp: c[4] as? Int ?? 0, rarity: ri >= 0 && ri < rarities.count ? rarities[ri] : "",
                                  prices: prices))
        }
        return (root["updated"] as? String ?? "", cards)
    }
}

// MARK: - Finding a card from what the camera read

struct CardIndex {
    let cards: [CardInfo]
    private var byNumber: [String: [Int]] = [:]
    private var byTotal: [String: [Int]] = [:]
    private var byStart: [String: [Int]] = [:]
    private var byID: [Int: Int] = [:]

    init(cards: [CardInfo]) {
        self.cards = cards
        for (i, c) in cards.enumerated() {
            let n = CardText.catalogNumber(c.number)
            byNumber[n.number + "/" + n.total, default: []].append(i)
            if !n.total.isEmpty { byTotal[n.total, default: []].append(i) }
            let s = CardText.simple(c.name)
            if s.count >= 3 { byStart[String(s.prefix(3)), default: []].append(i) }
            byID[c.id] = i
        }
    }

    func card(_ id: Int) -> CardInfo? { byID[id].map { cards[$0] } }

    /// Finds the card from its name, number, set code and HP as read off the photo
    func match(_ read: CardText) -> MatchResult {
        func score(_ c: CardInfo) -> Double {
            var s = CardText.nameScore(read.name, c.name)
            if read.hp > 0 && c.hp == read.hp { s += 0.15 }
            if let code = read.setCode, c.set.code == code || c.set.abbreviation == code { s += 0.3 }
            if CardText.isVariantSet(c.set.name) { s -= 0.05 }
            if c.name.contains("(") { s -= 0.02 }
            if c.prices.isEmpty { s -= 0.03 }
            return s
        }
        if let number = read.number {
            var found = (byNumber[number.number + "/" + number.total] ?? []).map { cards[$0] }
            if let code = read.setCode {
                let same = found.filter { $0.set.code == code || $0.set.abbreviation == code }
                if !same.isEmpty { found = same }
            }
            if !found.isEmpty {
                let ranked = found.sorted { score($0) > score($1) }
                let best = ranked[0]
                let name = CardText.nameScore(read.name, best.name)
                let sure = name >= 0.7 || (found.count == 1 && name >= 0.4)
                return MatchResult(card: best, confidence: sure ? .sure : .check, alternatives: Array(ranked.dropFirst().prefix(12)))
            }
            // the number may be misread: same set size, and a name that matches well
            if !number.total.isEmpty {
                let close = (byTotal[number.total] ?? []).map { cards[$0] }
                    .filter { CardText.nameScore(read.name, $0.name) >= 0.8 }
                    .sorted { score($0) > score($1) }
                if let best = close.first {
                    return MatchResult(card: best, confidence: .check, alternatives: Array(close.dropFirst().prefix(12)))
                }
            }
        }
        // no number: go by the name (and HP) alone
        let s = CardText.simple(read.name)
        if s.count >= 3 {
            var close = (byStart[String(s.prefix(3))] ?? []).map { cards[$0] }
                .filter { CardText.nameScore(read.name, $0.name) >= 0.85 }
            if read.hp > 0 {
                let sameHP = close.filter { $0.hp == read.hp }
                if !sameHP.isEmpty { close = sameHP }
            }
            close.sort { score($0) > score($1) }
            if let best = close.first {
                return MatchResult(card: best, confidence: .check, alternatives: Array(close.dropFirst().prefix(12)))
            }
        }
        return MatchResult(card: nil, confidence: .none, alternatives: [])
    }

    /// Search by name and/or number, for fixing a card by hand
    func search(_ text: String, limit: Int = 60) -> [CardInfo] {
        let q = CardText.simple(text)
        guard q.count >= 2 else { return [] }
        // "charizard 4/102" -> name "charizard", number 4
        let words = q.split(separator: " ").map(String.init)
        let numberWord = words.first(where: { $0.allSatisfy(\.isNumber) })
        let nameWords = words.filter { !$0.allSatisfy(\.isNumber) }
        var out: [(CardInfo, Double)] = []
        for c in cards {
            let name = CardText.simple(c.name)
            if !nameWords.allSatisfy({ name.contains($0) }) { continue }
            if let numberWord {
                let n = CardText.catalogNumber(c.number)
                let want = numberWord.split(separator: "/").first.map(String.init) ?? numberWord
                if n.number.uppercased() != (Int(want).map(String.init) ?? want).uppercased() { continue }
            }
            let rank = (c.prices.first?.price ?? 0)
            out.append((c, rank))
            if out.count > 2000 { break }
        }
        return out.sorted { $0.1 > $1.1 }.prefix(limit).map { $0.0 }
    }
}

/// What was read off one card, and the helpers for comparing names and numbers
struct CardText: Codable, Hashable {
    var name: String = ""
    var number: CardNumber?
    var setCode: String?
    var hp: Int = 0
    var lines: [String] = []

    struct CardNumber: Codable, Hashable {
        var number: String
        var total: String
        var printed: String { total.isEmpty ? number : "\(number)/\(total)" }
    }

    /// "058/102" -> 58 and 102, "TG05/TG30" -> TG5 and TG30, "SWSH050" -> SWSH50
    static func catalogNumber(_ text: String) -> CardNumber {
        let t = text.uppercased().replacingOccurrences(of: " ", with: "")
        let parts = t.split(separator: "/", maxSplits: 1).map(String.init)
        func key(_ s: String) -> String {
            let letters = String(s.prefix(while: { $0.isLetter }))
            let rest = s.dropFirst(letters.count)
            let digits = String(rest.prefix(while: { $0.isNumber }))
            guard let n = Int(digits) else { return s }
            return letters + String(n)
        }
        return CardNumber(number: parts.isEmpty ? t : key(parts[0]), total: parts.count > 1 ? key(parts[1]) : "")
    }

    private static let prefixes: Set<String> = ["TG", "GG", "SV", "RC", "H", "SH", "SL", "AR", "RT", "BW", "XY", "SM", "SWSH", "DP", "HGSS"]

    private static func fixDigits(_ s: String) -> String? {
        let map: [Character: Character] = ["O": "0", "o": "0", "D": "0", "Q": "0", "I": "1", "l": "1", "|": "1", "i": "1",
                                           "S": "5", "s": "5", "B": "8", "Z": "2", "z": "2", "G": "6"]
        let fixed = String(s.map { map[$0] ?? $0 })
        guard let n = Int(fixed) else { return nil }
        return String(n)
    }

    /// Finds the card number ("58/102", "TG05/TG30", or a promo like "SWSH050") in the text read off a card
    static func findNumber(in lines: [String]) -> CardNumber? {
        let pattern = #"(?<![A-Za-z0-9])([A-Z]{1,4})?([0-9OoIl|DQSZ]{1,3}) ?[/⁄] ?([A-Z]{1,4})?([0-9OoIl|DQSZ]{1,3})(?![0-9])"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        for line in lines {
            let ns = line as NSString
            for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                func group(_ i: Int) -> String? {
                    let r = m.range(at: i)
                    return r.location == NSNotFound ? nil : ns.substring(with: r)
                }
                var p1 = group(1), p2 = group(3)
                if let p = p1, !prefixes.contains(p) { p1 = nil }
                if let p = p2, !prefixes.contains(p) { p2 = nil }
                guard let d1 = group(2).flatMap(fixDigits), let d2 = group(4).flatMap(fixDigits),
                      Int(d2) ?? 0 > 0 else { continue }
                return CardNumber(number: (p1 ?? "") + d1, total: (p2 ?? "") + d2)
            }
        }
        let promo = #"\b(SWSH|SVP|SM|XY|BW|DP|HGSS|SV) ?0*([0-9]{1,3})\b"#
        for line in lines {
            if let r = line.range(of: promo, options: .regularExpression) {
                let text = String(line[r]).replacingOccurrences(of: " ", with: "")
                let letters = String(text.prefix(while: { $0.isLetter }))
                if let n = Int(text.dropFirst(letters.count)) { return CardNumber(number: letters + String(n), total: "") }
            }
        }
        return nil
    }

    /// The set code printed on newer cards: "PAL EN 123/193" -> "PAL"
    static func findSetCode(in lines: [String]) -> String? {
        for line in lines {
            if let r = line.range(of: #"\b[A-Z]{3}(?= ?EN\b)"#, options: .regularExpression) { return String(line[r]) }
        }
        return nil
    }

    static func findHP(in lines: [String]) -> Int {
        for line in lines {
            if let r = line.range(of: #"HP ?[0-9]{2,3}|[0-9]{2,3} ?HP"#, options: .regularExpression) {
                let digits = line[r].filter(\.isNumber)
                if let n = Int(digits), n >= 30, n <= 400 { return n }
            }
        }
        return 0
    }

    /// Lowercase letters and numbers only, no accents or (notes)
    static func simple(_ s: String) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "en_US"))
        t = t.replacingOccurrences(of: #"\(.*?\)"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[^a-z0-9]+"#, with: " ", options: .regularExpression)
        return t.trimmingCharacters(in: .whitespaces)
    }

    static func ratio(_ a: String, _ b: String) -> Double {
        let x = Array(a), y = Array(b)
        if x.isEmpty || y.isEmpty { return 0 }
        if x == y { return 1 }
        var prev = Array(0...y.count)
        for i in 1...x.count {
            var cur = [i] + Array(repeating: 0, count: y.count)
            for j in 1...y.count {
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (x[i - 1] == y[j - 1] ? 0 : 1))
            }
            prev = cur
        }
        return 1 - Double(prev[y.count]) / Double(max(x.count, y.count))
    }

    /// 0 to 1: how close the name read off the photo is to a card's name
    static func nameScore(_ read: String, _ card: String) -> Double {
        let a = simple(read), b = simple(card)
        guard !a.isEmpty else { return 0 }
        var r = ratio(a, b)
        if let fa = a.split(separator: " ").first, let fb = b.split(separator: " ").first {
            r = max(r, ratio(String(fa), String(fb)) * 0.92)
        }
        if a.count >= 4 && b.hasPrefix(a) { r = max(r, 0.9) }
        return r
    }

    static func isVariantSet(_ name: String) -> Bool {
        name.range(of: "shadowless|1st edition|celebrations|trick or trade|mcdonald|prize pack|world championship|jumbo|deck exclusives|league",
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
}
