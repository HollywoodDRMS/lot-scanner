import Foundation
import Security

/// One price from one source, for one exact kind of copy
struct Quote: Codable, Hashable {
    enum Status: String, Codable {
        /// A market price that's in effect now
        case current
        /// The source stopped seeing sales, so this is the last price it knew
        case expired
    }

    let source: String
    /// "Near Mint"... for a raw card, nil for a graded one
    let condition: String?
    let printing: String?
    /// "English", "Japanese"
    let language: String
    /// "PSA", "BGS", "CGC", "TAG"
    let company: String?
    let grade: String?
    let price: Double
    let status: Status
    let updated: Date?
    var sales30: Int?
    var sales90: Int?
    var low90: Double?
    var high90: Double?
    var average30: Double?
}

struct PriceDay: Codable, Hashable, Identifiable {
    let day: Date
    let price: Double
    var id: Date { day }
}

/// Everything one source knows about one card
struct QuoteSheet: Codable {
    let fetched: Date
    let quotes: [Quote]
    /// Daily Near Mint prices by printing
    var history: [String: [PriceDay]] = [:]
    var hasGraded: Bool?

    var stale: Bool { Date().timeIntervalSince(fetched) > 24 * 3600 }
}

enum ProviderError: LocalizedError {
    case noKey, badKey, tooMany, notFound, offline(String)

    var errorDescription: String? {
        switch self {
        case .noKey: return "Add your JustTCG key in Settings to see prices for each condition."
        case .badKey: return "JustTCG didn't accept the key. Check it in Settings."
        case .tooMany: return "You've used today's JustTCG lookups. Prices will load again later."
        case .notFound: return "JustTCG doesn't have this card."
        case .offline(let why): return "Couldn't reach JustTCG (\(why))."
        }
    }
}

/// A place prices come from. Adding or replacing a source means writing one of these; the rest of the app
/// only sees `Quote`s.
protocol PriceProvider {
    var name: String { get }
    /// `cardID` is the app's own id for the exact version of the card (TCGplayer's product id)
    func sheet(cardID: Int, graded: Bool) async throws -> QuoteSheet
}

/// JustTCG: prices for each condition, printing and language, and for graded cards.
/// Needs a key from justtcg.com. The free plan is for personal use: 100 lookups a day, 1,000 a month.
/// Fields follow JustTCG's own SDK (justtcg-js 0.7, API v2).
struct JustTCG: PriceProvider {
    let name = "JustTCG"

    static let keyName = "justtcg-api-key"
    static var key: String? { Keychain.read(keyName) }

    func sheet(cardID: Int, graded: Bool) async throws -> QuoteSheet {
        guard let key = JustTCG.key, !key.isEmpty else { throw ProviderError.noKey }
        var c = URLComponents(string: "https://api.justtcg.com/v2/cards")!
        c.queryItems = [URLQueryItem(name: "tcgplayer_id", value: String(cardID)),
                        URLQueryItem(name: "graded", value: graded ? "only" : "exclude"),
                        URLQueryItem(name: "include", value: "periods,price_history")]
        var request = URLRequest(url: c.url!)
        request.setValue(key, forHTTPHeaderField: "x-api-key")
        request.timeoutInterval = 20
        for attempt in 0..<3 {
            let data: Data, response: URLResponse
            do {
                (data, response) = try await URLSession.shared.data(for: request)
            } catch {
                if attempt == 2 { throw ProviderError.offline("no internet") }
                try await Task.sleep(nanoseconds: 1_000_000_000 << UInt64(attempt))
                continue
            }
            switch (response as? HTTPURLResponse)?.statusCode ?? 0 {
            case 200: return try JustTCG.parse(data)
            case 401, 403: throw ProviderError.badKey
            case 404: throw ProviderError.notFound
            case 429:
                // the free plan allows 10 a minute: wait once, then give up for now
                if attempt >= 1 { throw ProviderError.tooMany }
                try await Task.sleep(nanoseconds: 7_000_000_000)
            case let code:
                if attempt == 2 { throw ProviderError.offline("error \(code)") }
                try await Task.sleep(nanoseconds: 1_000_000_000 << UInt64(attempt))
            }
        }
        throw ProviderError.offline("no answer")
    }

    static func parse(_ data: Data) throws -> QuoteSheet {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ProviderError.offline("odd answer") }
        let cards = root["data"] as? [[String: Any]] ?? (root["data"] as? [String: Any]).map { [$0] } ?? []
        guard let card = cards.first else { throw ProviderError.notFound }
        func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }
        func date(_ v: Any?) -> Date? { number(v).map { Date(timeIntervalSince1970: $0) } }
        var quotes: [Quote] = []
        var history: [String: [PriceDay]] = [:]
        for v in card["variants"] as? [[String: Any]] ?? [] {
            guard let market = (v["markets"] as? [[String: Any]])?.first, market["currency"] as? String ?? "USD" == "USD" else { continue }
            let grading = v["grading"] as? [String: Any]
            let expired = market["price_status"] as? String == "expired"
            // no price and nothing known: leave it out instead of guessing
            guard let price = number(market[expired ? "last_price" : "price"]), price > 0 else { continue }
            let periods = market["periods"] as? [String: [String: Any]] ?? [:]
            let company = grading?["company"] as? String
            var grade: String?
            if let grading {
                // off-center and other qualified grades are priced apart, so they're not the plain grade
                if grading["qualifier"] is String { continue }
                let n = number(grading["grade"]).map { $0 == $0.rounded() ? String(Int($0)) : String($0) }
                grade = [n, grading["grade_label"] as? String].compactMap { $0 }.joined(separator: " ")
            }
            let q = Quote(source: "JustTCG", condition: v["condition"] as? String, printing: v["printing"] as? String,
                          language: v["language"] as? String ?? "English", company: company?.uppercased(), grade: grade,
                          price: price, status: expired ? .expired : .current, updated: date(market["updated_at"]),
                          sales30: number(periods["30d"]?["sales_count"]).map { Int($0) },
                          sales90: number(periods["90d"]?["sales_count"]).map { Int($0) },
                          low90: number(periods["90d"]?["min"]), high90: number(periods["90d"]?["max"]),
                          average30: number(periods["30d"]?["avg"]))
            quotes.append(q)
            if q.condition == "Near Mint", q.company == nil, let points = market["price_history"] as? [[String: Any]] {
                let days = points.compactMap { p -> PriceDay? in
                    guard let t = number(p["t"]), let value = number(p["p"]) else { return nil }
                    return PriceDay(day: Date(timeIntervalSince1970: t), price: value)
                }
                if days.count > 1 { history["\(q.printing ?? "")|\(q.language)"] = days.sorted { $0.day < $1.day } }
            }
        }
        return QuoteSheet(fetched: Date(), quotes: quotes, history: history)
    }
}

/// Small secrets, kept in the iPhone's Keychain
enum Keychain {
    static func read(_ name: String) -> String? {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: name,
                                    kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }

    static func write(_ name: String, _ value: String) {
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: name]
        SecItemDelete(query as CFDictionary)
        guard !value.isEmpty else { return }
        var item = query
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }
}

/// Prices looked up so far, kept on the phone for a day so the same card isn't asked for twice
@MainActor
final class QuoteStore: ObservableObject {
    static let shared = QuoteStore()

    @Published private(set) var sheets: [Int: QuoteSheet] = [:]
    @Published private(set) var problems: [Int: String] = [:]
    @Published private(set) var loading: Set<Int> = []
    @Published private(set) var hasKey = !(JustTCG.key ?? "").isEmpty

    private let provider: PriceProvider
    private let file = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("quotes.json")

    init(provider: PriceProvider = JustTCG()) {
        self.provider = provider
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Int: QuoteSheet].self, from: data) { sheets = saved }
    }

    func setKey(_ key: String) {
        Keychain.write(JustTCG.keyName, key.trimmingCharacters(in: .whitespacesAndNewlines))
        hasKey = !(JustTCG.key ?? "").isEmpty
        problems = [:]
    }

    /// Looks a card up unless we already have today's prices
    func load(_ cardID: Int, graded: Bool = false, again: Bool = false) async {
        guard hasKey, !loading.contains(cardID) else { return }
        if !again, let s = sheets[cardID], !s.stale, !graded || s.hasGraded == true { return }
        loading.insert(cardID)
        defer { loading.remove(cardID) }
        do {
            // graded prices are a second lookup, so they're only fetched for cards you marked as graded
            let fresh = try await provider.sheet(cardID: cardID, graded: graded)
            let old = sheets[cardID].flatMap { $0.stale ? nil : $0 }
            let kept = (old?.quotes ?? []).filter { ($0.company != nil) != graded }
            sheets[cardID] = QuoteSheet(fetched: Date(), quotes: fresh.quotes + kept, history: graded ? old?.history ?? [:] : fresh.history,
                                        hasGraded: graded || old?.hasGraded == true)
            problems[cardID] = nil
            if let data = try? JSONEncoder().encode(sheets) { try? data.write(to: file, options: .atomic) }
        } catch {
            problems[cardID] = error.localizedDescription
        }
    }

    func raw(_ cardID: Int, condition: Condition, printing: String?, language: String) -> Quote? {
        sheets[cardID]?.quotes.first {
            $0.company == nil && $0.condition == condition.title && $0.language == language
                && ($0.printing == printing || printing == nil)
        }
    }

    func graded(_ cardID: Int, _ grade: Grade, printing: String?, language: String) -> Quote? {
        let fits = sheets[cardID]?.quotes.filter {
            $0.company == grade.company.rawValue && $0.grade == grade.grade && $0.language == language
        } ?? []
        // graded prices for some cards aren't split by printing
        return fits.first { $0.printing == printing } ?? (fits.count == 1 && fits[0].printing == nil ? fits[0] : nil)
    }
}

/// A professional grade. A PSA 10 and a CGC 10 are different things with different prices.
struct Grade: Codable, Hashable {
    enum Company: String, Codable, CaseIterable, Identifiable {
        case psa = "PSA", bgs = "BGS", cgc = "CGC", tag = "TAG"
        var id: String { rawValue }
        var grades: [String] {
            switch self {
            case .psa: return ["10", "9", "8", "7", "6", "5", "4", "3", "2", "1"]
            default: return ["10", "9.5", "9", "8.5", "8", "7.5", "7", "6", "5", "4", "3", "2", "1"]
            }
        }
    }
    var company: Company
    var grade: String
    var title: String { "\(company.rawValue) \(grade)" }
}

/// What a card is worth, and how solid that number is
struct Valuation: Hashable {
    enum Basis: Hashable {
        /// A market price for exactly this version, printing, language and condition
        case market
        /// Cheapest listing, because there were no recent sales
        case listing
        /// Worked out from the Near Mint price
        case estimate
        /// The middle of sold prices you added
        case yourSales
        /// An old price; the source hasn't seen sales lately
        case old
        case none
    }

    let price: Double?
    let basis: Basis
    let source: String
    let updated: String
    /// One plain sentence about where the number comes from
    let words: String

    var solid: Bool { basis == .market || basis == .yourSales }

    static func unknown(_ words: String) -> Valuation { Valuation(price: nil, basis: .none, source: "", updated: "", words: words) }
}
