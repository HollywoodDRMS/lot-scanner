import Foundation

// Every English and Japanese Pokémon card and English One Piece card, with its number, set and TCGplayer market
// price for each printing. Made once a day by tools/make_cards.py (on GitHub) and stored in catalog.json.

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
    /// "en" or "ja"
    let lang: String
    var game: Game = .pokemon

    var japanese: Bool { lang == "ja" }
}

enum Game: String, Codable {
    case pokemon, onepiece

    var title: String { self == .pokemon ? "Pokémon" : "One Piece" }
}

struct CardInfo: Identifiable, Hashable {
    let id: Int          // TCGplayer product id
    let name: String
    let number: String   // as printed, like "058/102"
    let set: SetInfo
    let hp: Int
    let rarity: String
    let prices: [PricePoint]
    /// How much the price moved: % over the last 7 and 30 days (from saved daily prices)
    var trend7: Int?
    var trend30: Int?

    var smallImage: URL? { URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/\(id)_200w.jpg") }
    var bigImage: URL? { URL(string: "https://tcgplayer-cdn.tcgplayer.com/product/\(id)_in_1000x1000.jpg") }
    var link: URL? { URL(string: "https://www.tcgplayer.com/product/\(id)") }

    /// "Alternate Art", "Manga", "SP"... when the name says which version it is
    var version: String? {
        guard let r = name.range(of: #"\(([^()]*[A-Za-z][^()]*)\)[^()]*$"#, options: .regularExpression) else { return nil }
        return name[r].trimmingCharacters(in: CharacterSet(charactersIn: "() "))
    }

    /// The printing to use unless you pick another: plain Normal or Unlimited first, then Holofoil
    var defaultPrinting: String? {
        let order = ["Normal", "Unlimited", "Holofoil", "Unlimited Holofoil"]
        for want in order where prices.contains(where: { $0.printing == want }) { return want }
        return prices.first?.printing
    }

    /// The 7-day change is known for the usual printing only
    func trend7(_ printing: String?) -> Int? {
        printing == nil || printing == defaultPrinting ? trend7 : nil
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
    /// Other cards it could be, likeliest first
    let alternatives: [CardInfo]
    /// How likely `card` is right (0 to 1), and the same for each of the alternatives
    var chance: Double = 0
    var alternativeChances: [Double] = []
    /// Why, for the test report
    var candidates: [Candidate] = []

    static let nothing = MatchResult(card: nil, confidence: .none, alternatives: [])
}

@MainActor
final class PriceList: ObservableObject {
    static let shared = PriceList()

    @Published private(set) var ready = false
    @Published private(set) var updated = ""
    @Published private(set) var count = 0

    private(set) var index = CardIndex(cards: [], japaneseNames: [])

    /// Japanese Pokémon names -> English, like ピカチュウ -> Pikachu
    private(set) var japaneseNames: [(String, String)] = []

    private let remote = URL(string: "https://raw.githubusercontent.com/HollywoodDRMS/lot-scanner/data/catalog.json")
    private var cacheFile: URL {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("catalog.json")
    }

    init() {
        let cached = cacheFile
        Task.detached(priority: .userInitiated) {
            var data: Data? = try? Data(contentsOf: cached)
            if data == nil, let url = Bundle.main.url(forResource: "catalog", withExtension: "json") {
                data = try? Data(contentsOf: url)
            }
            // keep whichever copy is newer: the one saved on the phone or the one inside the app
            if let bundled = Bundle.main.url(forResource: "catalog", withExtension: "json"),
               let b = try? Data(contentsOf: bundled), let d = data,
               PriceList.stamp(of: b) > PriceList.stamp(of: d) {
                data = b
            }
            let parsed = data.flatMap { PriceList.parse($0) }
            await MainActor.run {
                if let parsed { self.install(parsed) }
            }
            await self.refresh()
            await CardVision.shared.refresh()
        }
    }

    private func install(_ parsed: Parsed) {
        index = CardIndex(cards: parsed.cards, japaneseNames: parsed.japaneseNames)
        japaneseNames = parsed.japaneseNames
        updated = parsed.updated
        count = parsed.cards.count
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

    struct Parsed {
        let updated: String
        let cards: [CardInfo]
        let japaneseNames: [(String, String)]
    }

    nonisolated static func parse(_ data: Data) -> Parsed? {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let printings = root["printings"] as? [String],
              let rarities = root["rarities"] as? [String],
              let rawSets = root["sets"] as? [[Any]],
              let rawCards = root["cards"] as? [[Any]] else { return nil }
        let sets: [SetInfo] = rawSets.map { s in
            SetInfo(id: s[0] as? Int ?? 0, name: s[1] as? String ?? "", abbreviation: s[2] as? String ?? "",
                    year: s[3] as? Int ?? 0, code: s[4] as? String ?? "", lang: s.count > 5 ? (s[5] as? String ?? "en") : "en",
                    game: s.count > 6 ? (Game(rawValue: s[6] as? String ?? "") ?? .pokemon) : .pokemon)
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
            let trend = c.count > 7 ? (c[7] as? [Any] ?? []) : []
            cards.append(CardInfo(id: id, name: c[1] as? String ?? "", number: c[2] as? String ?? "", set: sets[si],
                                  hp: c[4] as? Int ?? 0, rarity: ri >= 0 && ri < rarities.count ? rarities[ri] : "",
                                  prices: prices,
                                  trend7: trend.count > 0 ? trend[0] as? Int : nil,
                                  trend30: trend.count > 1 ? trend[1] as? Int : nil))
        }
        let names: [(String, String)] = (root["jpNames"] as? [[String]] ?? []).compactMap { $0.count == 2 ? ($0[0], $0[1]) : nil }
        return Parsed(updated: root["updated"] as? String ?? "", cards: cards, japaneseNames: names)
    }
}

// MARK: - Finding a card from what the camera read

struct CardIndex {
    let cards: [CardInfo]
    let japaneseNames: [(String, String)]
    // keys start with the language, like "en|58/102", so English and Japanese cards don't mix
    private var byNumber: [String: [Int]] = [:]
    private var byTotal: [String: [Int]] = [:]
    private var byStart: [String: [Int]] = [:]
    private var byID: [Int: Int] = [:]

    init(cards: [CardInfo], japaneseNames: [(String, String)]) {
        self.cards = cards
        self.japaneseNames = japaneseNames
        for (i, c) in cards.enumerated() {
            let lang = c.set.lang
            let n = CardText.catalogNumber(c.number)
            byNumber[lang + "|" + n.number + "/" + n.total, default: []].append(i)
            if !n.total.isEmpty { byTotal[lang + "|" + n.total, default: []].append(i) }
            let s = CardText.simple(c.name)
            if s.count >= 3 { byStart[lang + "|" + String(s.prefix(3)), default: []].append(i) }
            byID[c.id] = i
        }
    }

    /// The English name for a Japanese name read off a card (ピカチュウex -> Pikachu)
    func englishName(_ japanese: String) -> String? {
        japaneseNames.first(where: { japanese.contains($0.0) })?.1
    }

    func card(_ id: Int) -> CardInfo? { byID[id].map { cards[$0] } }

    /// Cards with exactly this number ("58/102", "OP18-060")
    func numbered(_ n: CardText.CardNumber, lang: String) -> [CardInfo] {
        (byNumber[lang + "|" + n.number + "/" + n.total] ?? []).map { cards[$0] }
    }

    /// Cards in sets of this size whose name fits
    func inSetOf(_ total: String, named name: String, lang: String) -> [CardInfo] {
        (byTotal[lang + "|" + total] ?? []).map { cards[$0] }.filter { CardText.nameScore(name, $0.name) >= 0.8 }
    }

    /// Cards with (nearly) this name
    func named(_ name: String, lang: String) -> [CardInfo] {
        let s = CardText.simple(name)
        guard s.count >= 3 else { return [] }
        return (byStart[lang + "|" + String(s.prefix(3))] ?? []).map { cards[$0] }
            .filter { CardText.nameScore(name, $0.name) >= 0.85 }
    }

    /// Search by name and/or number, for fixing a card by hand
    func search(_ text: String, limit: Int = 60) -> [CardInfo] {
        let q = CardText.simple(text)
        guard q.count >= 2 else { return [] }
        // "charizard 4/102" -> name "charizard", number 4
        let words = q.split(separator: " ").map(String.init)
        // "OP18-060": the whole number finds every version of that One Piece card
        if let code = CardText.findOnePieceNumber(in: [text.uppercased()]) {
            let hits = cards.filter { $0.set.game == .onepiece && CardText.catalogNumber($0.number).number == code.number }
            if !hits.isEmpty { return Array(hits.sorted { ($0.prices.first?.price ?? 0) > ($1.prices.first?.price ?? 0) }.prefix(limit)) }
        }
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
    /// Japanese writing was found on the card
    var japanese: Bool = false
    // Added in version 2. Optional, so cards saved by older versions still open.
    /// Every number that was read, when more than one looked possible
    var numbers: [CardNumber]?
    /// The newest copyright year on the card
    var year: Int?
    /// "1st Edition" was read on the card
    var firstEdition: Bool?
    /// What a stamp or the copyright line says about the version; "" when the app looked and there was none
    var stamp: String?
    /// Only a piece of the number could be read: "/102" or "OP18-"
    var part: String?

    static func hasJapanese(_ s: String) -> Bool {
        s.unicodeScalars.contains { (0x3040...0x30FF).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }
    }

    /// How many Japanese letters were read (a few can be misread symbols; a Japanese card has dozens)
    static func japaneseLetters(_ lines: [String]) -> Int {
        lines.reduce(0) { $0 + $1.unicodeScalars.filter { (0x3041...0x30FA).contains($0.value) || (0x4E00...0x9FFF).contains($0.value) }.count }
    }

    static func unique(_ list: [CardNumber]) -> [CardNumber] {
        var out: [CardNumber] = []
        for n in list where !out.contains(n) { out.append(n) }
        return out
    }

    /// The set code on Japanese cards, like "SV2a" or "M1L"
    static func findJapaneseSetCode(in lines: [String]) -> String? {
        for line in lines {
            if let r = line.range(of: #"\b(SV|S|SM|M|XY|BW|DP|ADV|PCG|L)[0-9]{1,2}[a-zA-Z]{0,2}\b"#,
                                  options: [.regularExpression, .caseInsensitive]) {
                return String(line[r]).uppercased()
            }
        }
        return nil
    }

    struct CardNumber: Codable, Hashable {
        var number: String
        var total: String
        var printed: String { total.isEmpty ? number : "\(number)/\(total)" }
    }

    /// "058/102" -> 58 and 102, "TG05/TG30" -> TG5 and TG30, "SWSH050" -> SWSH50
    static func catalogNumber(_ text: String) -> CardNumber {
        let t = text.uppercased().replacingOccurrences(of: " ", with: "")
        // One Piece: "OP18-060", "ST01-012", "P-034"
        if t.range(of: #"^[A-Z]{1,3}[0-9]{0,2}-[0-9]{3}$"#, options: .regularExpression) != nil {
            return CardNumber(number: t, total: "")
        }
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

    /// A One Piece number ("OP18-060"), fixing letters and digits that look alike
    static func findOnePieceNumber(in lines: [String]) -> CardNumber? {
        let pattern = #"(?<![A-Za-z0-9])(?:([O0Q]P|ST|5T|EB|E8|PRB|PR8)[ .]?([0-9OQDIl|SBZ]{2})|P) ?[-–—‐.] ?([0-9OQDIl|SBZ]{3})(?![0-9A-Za-z])"#
        guard let re = try? NSRegularExpression(pattern: pattern) else { return nil }
        for line in lines {
            let ns = line as NSString
            for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                func digits(_ i: Int, _ count: Int) -> String? {
                    guard m.range(at: i).location != NSNotFound, let d = fixDigits(ns.substring(with: m.range(at: i))) else { return nil }
                    return String(repeating: "0", count: max(0, count - d.count)) + d
                }
                guard let last = digits(3, 3) else { continue }
                guard m.range(at: 1).location != NSNotFound else { return CardNumber(number: "P-" + last, total: "") }
                guard let set = digits(2, 2) else { continue }
                let letters = ["0P": "OP", "QP": "OP", "5T": "ST", "E8": "EB", "PR8": "PRB"]
                let read = ns.substring(with: m.range(at: 1))
                return CardNumber(number: (letters[read] ?? read) + set + "-" + last, total: "")
            }
        }
        return nil
    }

    /// Gold stamps on One Piece event cards ("Pre-Release", "Release Event", "2nd Anniversary"...), and what the copyright
    /// line says about a Base Set card: the first print run (Shadowless) says "1995, 96, 98, 99 Nintendo", Unlimited leaves out the 99
    static func findStamp(in lines: [String]) -> String? {
        for line in lines {
            let t = line.lowercased()
            if let r = t.range(of: #"95[ .,:;]*96[ .,:;]*98[ .,:;]*(99[ .,:;]*)?nin"#, options: .regularExpression) {
                return t[r].contains("99") ? "shadowless" : "unlimited"
            }
        }
        // a stamp stands alone; the same words can be part of a sentence in the rules
        for line in lines where line.count <= 24 {
            let t = simple(line).replacingOccurrences(of: " ", with: "")
            guard t.count >= 6 else { continue }
            if t.contains("annivers") || ratio(t, "2ndanniversary") >= 0.75 { return "anniversary" }
            for (word, means) in [("prerelease", "release event"), ("releaseevent", "release event"), ("finalist", "finalist"), ("participant", "participa"),
                                  ("winner", "winner"), ("championship", "championship")] {
                if ratio(t, word) >= 0.72 || t.contains(word) { return means }
            }
        }
        return nil
    }

    /// 1: the stamp fits this card, -1: it doesn't, -0.5: this card should have a stamp and none was seen, 0: says nothing
    static func compareStamp(_ stamp: String?, _ card: CardInfo) -> Double {
        guard let stamp else { return 0 }
        let set = card.set.name.lowercased(), all = set + " " + card.name.lowercased()
        if stamp == "shadowless" || stamp == "unlimited" {
            guard set.hasPrefix("base set"), !set.contains("2") else { return 0 }
            return set.contains("shadowless") == (stamp == "shadowless") ? 1 : -1
        }
        guard card.set.game == .onepiece else { return 0 }
        let event = ["release event", "anniversary", "finalist", "participa", "winner", "championship", "top players", "regional"].contains { all.contains($0) }
        if stamp.isEmpty { return event ? -0.5 : 0 }
        if all.contains(stamp) {
            // "Release Event Cards (2nd Anniversary Tournament)" cards are stamped with the anniversary only
            return stamp == "release event" && all.contains("anniversary") ? 0 : 1
        }
        return -1
    }

    /// A piece of a number, when the rest is hidden: "/102" (the set's size) or "OP18-" (the One Piece set)
    static func findPartOfNumber(in lines: [String]) -> String? {
        for line in lines {
            let t = line.uppercased()
            if let r = t.range(of: #"(?<![A-Z0-9])(OP|ST|EB|PRB)[0-9]{2} ?-"#, options: .regularExpression) {
                return t[r].filter { $0 != " " }
            }
            if let r = t.range(of: #"(?<![0-9])/ ?[0-9]{2,3}(?![0-9])"#, options: .regularExpression), let n = Int(t[r].filter(\.isNumber)), n >= 10 {
                return "/\(n)"
            }
        }
        return nil
    }

    /// The newest copyright year ("©1999-2000 Nintendo" -> 2000)
    static func findYear(in lines: [String]) -> Int? {
        var best: Int?
        for line in lines where line.range(of: #"(?i)nintendo|creatures|game ?freak|wizards|pok[eé]mon|©|bandai|shueisha"#, options: .regularExpression) != nil {
            guard let re = try? NSRegularExpression(pattern: #"(?<![0-9])(199[5-9]|20[0-3][0-9])(?![0-9])"#) else { continue }
            let ns = line as NSString
            for m in re.matches(in: line, range: NSRange(location: 0, length: ns.length)) {
                if let y = Int(ns.substring(with: m.range)), y > best ?? 0 { best = y }
            }
        }
        return best
    }

    /// Finds the card number ("58/102", "TG05/TG30", a promo like "SWSH050", or One Piece's "OP18-060") in the text
    /// read off a card
    static func findNumber(in lines: [String]) -> CardNumber? {
        if let op = findOnePieceNumber(in: lines) { return op }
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

    /// One Piece power (5000, 12000) — always in thousands
    static func findPower(in lines: [String]) -> Int {
        for line in lines {
            if let r = line.range(of: #"(?<![0-9])[1-9][0-9]?000(?![0-9])"#, options: .regularExpression) { return Int(line[r]) ?? 0 }
        }
        return 0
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
        name.range(of: "shadowless|1st edition|celebrations|trick or trade|mcdonald|prize pack|world championship|release event|pre-release|tournament|jumbo|deck exclusives|league",
                   options: [.regularExpression, .caseInsensitive]) != nil
    }
}
