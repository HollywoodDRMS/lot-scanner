import SwiftUI

/// Card condition. Prices in the list are Near Mint; the others are a rough share of that.
enum Condition: String, Codable, CaseIterable, Identifiable {
    case nm, lp, mp, hp, dmg

    var id: String { rawValue }

    var short: String {
        switch self {
        case .nm: return "NM"
        case .lp: return "LP"
        case .mp: return "MP"
        case .hp: return "HP"
        case .dmg: return "DMG"
        }
    }

    var title: String {
        switch self {
        case .nm: return "Near Mint"
        case .lp: return "Lightly Played"
        case .mp: return "Moderately Played"
        case .hp: return "Heavily Played"
        case .dmg: return "Damaged"
        }
    }

    /// How to recognise it (short versions of TCGplayer's condition guide)
    var looks: String {
        switch self {
        case .nm: return "almost no wear. A tiny mark or two is fine."
        case .lp: return "light edge wear or small scratches, no creases."
        case .mp: return "clear wear, scratches or whitening on several edges."
        case .hp: return "heavy wear all over, maybe a small crease."
        case .dmg: return "creases, bends, water damage, writing, tears or peeling."
        }
    }

    /// A rough share of the Near Mint price, only used (and labelled as an estimate) when there's no real price
    var share: Double {
        switch self {
        case .nm: return 1
        case .lp: return 0.85
        case .mp: return 0.7
        case .hp: return 0.5
        case .dmg: return 0.35
        }
    }
}

/// Where you'd sell, and what it costs. Fees checked December 2026:
/// TCGplayer 10.75% commission + 2.5% + $0.30 (help.tcgplayer.com/hc/en-us/articles/201357836),
/// eBay trading cards 13.25% + $0.30 per order (ebay.com/help/selling/fees-credits-invoices/selling-fees?id=4822).
enum SellPlace: String, CaseIterable, Identifiable {
    case tcgplayer, ebay, local

    var id: String { rawValue }

    var title: String {
        switch self {
        case .tcgplayer: return "TCGplayer"
        case .ebay: return "eBay"
        case .local: return "In person"
        }
    }

    var percent: Double {
        switch self {
        case .tcgplayer: return 0.1325
        case .ebay: return 0.1325
        case .local: return 0
        }
    }

    var fixed: Double {
        switch self {
        case .tcgplayer, .ebay: return 0.30
        case .local: return 0
        }
    }

    var feeWords: String {
        switch self {
        case .tcgplayer: return "13.25% + $0.30 a sale"
        case .ebay: return "13.25% + $0.30 a sale"
        case .local: return "no fees"
        }
    }
}

/// Your selling settings (More > Selling)
enum Sell {
    static var place: SellPlace { SellPlace(rawValue: UserDefaults.standard.string(forKey: "sellPlace") ?? "") ?? .tcgplayer }
    /// Cards worth less than this go in the bulk box
    static var bulkUnder: Double { UserDefaults.standard.object(forKey: "bulkUnder") as? Double ?? 1.0 }
    /// What bulk sells for, each
    static var bulkCommon: Double { UserDefaults.standard.object(forKey: "bulkCommon") as? Double ?? 0.01 }
    static var bulkOther: Double { UserDefaults.standard.object(forKey: "bulkOther") as? Double ?? 0.05 }
    /// Your cost to mail each card you sell (envelope, toploader, stamp)
    static var shipping: Double {
        UserDefaults.standard.object(forKey: "shipCost") as? Double ?? (place == .local ? 0 : 1.0)
    }
    /// PSA's cheapest tiers, December 2026: Bulk $31.99 (20+ cards), Value $39.99, both for cards worth up to $500
    /// (cardgrade.io/blog/psa-bulk-grading-returns-december-2026)
    static var gradingCost: Double { UserDefaults.standard.object(forKey: "gradeCost") as? Double ?? 39.99 }

    static func isBulk(_ value: Double) -> Bool { value < bulkUnder }

    /// About what you'd keep after selling one card worth this much
    static func net(_ value: Double, rarity: String) -> Double {
        if isBulk(value) {
            let common = rarity.isEmpty || rarity == "Common" || rarity == "Uncommon"
            return common ? bulkCommon : bulkOther
        }
        let p = place
        return max(0, value * (1 - p.percent) - p.fixed - shipping)
    }

    /// The least a graded copy would have to sell for to cover the raw card, grading and selling it
    static func breakEven(raw: Double) -> Double {
        let p = place == .local ? SellPlace.ebay : place
        return (raw + gradingCost + p.fixed + shipping) / (1 - p.percent)
    }
}

struct SellSettingsView: View {
    @AppStorage("sellPlace") private var place = SellPlace.tcgplayer.rawValue
    @AppStorage("bulkUnder") private var bulkUnder = 1.0
    @AppStorage("bulkCommon") private var bulkCommon = 0.01
    @AppStorage("bulkOther") private var bulkOther = 0.05
    @AppStorage("shipCost") private var shipCost = 1.0
    @AppStorage("gradeCost") private var gradeCost = 39.99
    @AppStorage("dealMargin") private var margin = 20.0
    @ObservedObject private var quotes = QuoteStore.shared
    @State private var key = ""

    var body: some View {
        Form {
            Section {
                Picker("Selling on", selection: $place) {
                    ForEach(SellPlace.allCases) { Text($0.title).tag($0.rawValue) }
                }
                Text("Fees: \(SellPlace(rawValue: place)?.feeWords ?? "")")
                    .foregroundStyle(Theme.soft)
                MoneyField(title: "Your cost to mail each sale", value: $shipCost)
            } footer: {
                Text("TCGplayer: 10.75% commission plus 2.5% + $0.30 payment fee. eBay trading cards: 13.25% plus $0.30 an order. Fees as of December 2026.")
            }
            Section {
                MoneyField(title: "Cards under this are bulk", value: $bulkUnder)
                MoneyField(title: "Bulk commons & uncommons, each", value: $bulkCommon)
                MoneyField(title: "Other bulk (rares, holos), each", value: $bulkOther)
            } header: {
                Text("Bulk")
            } footer: {
                Text("Cheap cards usually sell by the box, not one at a time. $0.01 each is $10 per 1,000.")
            }
            Section {
                SecureField("Paste your JustTCG key", text: $key)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(quotes.hasKey ? "Save the new key" : "Save the key") {
                    quotes.setKey(key)
                    key = ""
                }
                .disabled(key.isEmpty)
                if quotes.hasKey {
                    Label("A key is saved on this iPhone", systemImage: "checkmark.seal.fill").foregroundStyle(Theme.value)
                    Button("Remove the key", role: .destructive) { quotes.setKey("") }
                }
                Link("Get a key at justtcg.com", destination: URL(string: "https://justtcg.com")!)
            } header: {
                Text("Prices for each condition")
            } footer: {
                Text("JustTCG has separate prices for Near Mint, Lightly Played and so on, and sold prices for PSA, BGS and CGC cards. Its free plan is for personal use: 100 lookups a day. The key stays in this iPhone's Keychain and is only sent to JustTCG.")
            }
            Section {
                MoneyField(title: "Profit you want when reselling, %", value: $margin, plain: true)
            } header: {
                Text("Deal checker")
            }
            Section {
                MoneyField(title: "Grading cost per card", value: $gradeCost)
            } header: {
                Text("Grading")
            } footer: {
                Text("PSA's prices in December 2026: Value $39.99, Bulk $31.99 each when you send 20 or more. Both are for cards worth up to $500.")
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Selling")
    }
}

struct MoneyField: View {
    let title: String
    @Binding var value: Double
    var plain = false

    var body: some View {
        HStack {
            Text(title)
            Spacer()
            Group {
                if plain {
                    TextField("0", value: $value, format: .number)
                } else {
                    TextField("0.00", value: $value, format: .currency(code: "USD"))
                }
            }
            .keyboardType(.decimalPad)
            .multilineTextAlignment(.trailing)
            .frame(width: 100)
        }
    }
}
