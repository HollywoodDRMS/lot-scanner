import Foundation

/// A sale you looked up (on eBay's sold listings, at a show...) and typed in
struct Sale: Codable, Identifiable, Hashable {
    var id = UUID()
    /// The card itself, without shipping
    var price: Double
    var shipping: Double = 0
    var date: Date
    var place: String = "eBay"

    var delivered: Double { price + shipping }
}

/// The numbers that describe a list of sales
struct SaleStats {
    let count: Int
    let latest: Sale
    let median7: Double?
    let median30: Double?
    let median90: Double?
    let average: Double
    /// The middle half of the sales
    let low: Double
    let high: Double
    /// Percent change of the median: the newer half against the older half
    let trend: Double?
    /// Sales far away from the others. They're marked, not removed: a rare real sale can look like one.
    let odd: Set<UUID>
    /// The middle price without the odd ones, which one strange sale can't move much
    let typical: Double

    init?(_ all: [Sale], delivered: Bool = false, now: Date = Date()) {
        func value(_ s: Sale) -> Double { delivered ? s.delivered : s.price }
        let sales = all.filter { $0.price > 0 && $0.date <= now.addingTimeInterval(86_400) }.sorted { $0.date > $1.date }
        guard let first = sales.first else { return nil }
        count = sales.count
        latest = first
        func within(_ days: Double) -> Double? {
            SaleStats.median(sales.filter { now.timeIntervalSince($0.date) <= days * 86_400 }.map(value))
        }
        median7 = within(7)
        median30 = within(30)
        median90 = within(90)
        average = sales.map(value).reduce(0, +) / Double(sales.count)

        // Odd ones out: compare each price with the middle one, on a scale where half and double are equally far.
        // Needs five sales before anything can be called odd, and the bar is high (3.5, the usual cut-off for this test).
        let logs = sales.map { log(value($0)) }
        let middle = SaleStats.median(logs) ?? 0
        let spread = SaleStats.median(logs.map { abs($0 - middle) }) ?? 0
        var strange: Set<UUID> = []
        if sales.count >= 5 {
            for (s, l) in zip(sales, logs) where 0.6745 * abs(l - middle) / max(spread, 0.05) > 3.5 { strange.insert(s.id) }
        }
        odd = strange
        let normal = sales.filter { !strange.contains($0.id) }.map(value).sorted()
        typical = SaleStats.median(normal) ?? value(first)
        low = SaleStats.quantile(normal, 0.25)
        high = SaleStats.quantile(normal, 0.75)
        let steady = sales.filter { !strange.contains($0.id) }
        if steady.count >= 6 {
            let half = steady.count / 2
            let new = SaleStats.median(steady.prefix(half).map(value)) ?? 0, old = SaleStats.median(steady.suffix(half).map(value)) ?? 0
            trend = old > 0 ? (new - old) / old * 100 : nil
        } else {
            trend = nil
        }
    }

    static func median(_ list: [Double]) -> Double? { list.isEmpty ? nil : quantile(list.sorted(), 0.5) }

    static func quantile(_ sorted: [Double], _ q: Double) -> Double {
        guard let last = sorted.last else { return 0 }
        let at = q * Double(sorted.count - 1), i = Int(at)
        return i + 1 < sorted.count ? sorted[i] + (sorted[i + 1] - sorted[i]) * (at - Double(i)) : last
    }
}

/// The sales you added, kept apart for every exact version: card, printing, language, and condition or grade
@MainActor
final class SalesStore: ObservableObject {
    static let shared = SalesStore()
    @Published private(set) var sales: [String: [Sale]] = [:]

    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("sales.json")

    init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([String: [Sale]].self, from: data) { sales = saved }
    }

    func add(_ sale: Sale, to key: String) {
        sales[key, default: []].append(sale)
        save()
    }

    func remove(_ id: UUID, from key: String) {
        sales[key]?.removeAll { $0.id == id }
        if sales[key]?.isEmpty == true { sales[key] = nil }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(sales) { try? data.write(to: file, options: .atomic) }
    }
}

// MARK: - Is this a good price?

struct Deal {
    enum Rating: String {
        case excellent = "Excellent deal"
        case good = "Good deal"
        case fair = "Fair price"
        case over = "Overpriced"
        case unknown = "Not enough data"
    }

    let rating: Rating
    /// Asking price compared with market: -20 means 20% below
    let percent: Double?
    /// The most to pay and still make your margin when reselling
    let maxPrice: Double?
    /// What you'd keep if you sold it at market price, after fees and mailing, minus the asking price
    let profit: Double?
    let reason: String

    /// - Parameters:
    ///   - margin: the share of the sale you want to keep as profit (0.2 = 20%)
    ///   - sure: the card and its printing have been confirmed
    static func judge(asking: Double, value: Valuation, net: Double?, margin: Double, sure: Bool) -> Deal {
        guard let market = value.price, market > 0 else {
            return Deal(rating: .unknown, percent: nil, maxPrice: nil, profit: nil, reason: value.words)
        }
        let percent = (asking - market) / market * 100
        let most = net.map { max(0, $0 - market * margin) }
        let profit = net.map { $0 - asking }
        guard sure else {
            return Deal(rating: .unknown, percent: percent, maxPrice: most, profit: profit,
                        reason: "Confirm the card and its printing first. A look-alike version can be worth much more or less.")
        }
        // old prices and lone listings can be far off, so they can't back up a rating
        guard value.basis != .old && value.basis != .listing else {
            return Deal(rating: .unknown, percent: percent, maxPrice: most, profit: profit,
                        reason: "There's no recent market price to compare with. " + value.words)
        }
        let rating: Rating
        let reason: String
        switch percent {
        case ..<(-30):
            rating = .excellent
            reason = "It's more than 30% under market. At prices this low, check that the card is real."
        case ..<(-12):
            rating = .good
            reason = "It's 12–30% under market."
        case ...8:
            rating = .fair
            reason = "It's close to market price."
        default:
            rating = .over
            reason = "It's more than 8% over market."
        }
        let caution = value.basis == .estimate ? " The value is an estimate for this condition, so leave some room." : ""
        return Deal(rating: rating, percent: percent, maxPrice: most, profit: profit, reason: reason + caution)
    }
}
