import SwiftUI
import Charts

/// How to tell printings apart by eye. The camera can't do it reliably: the pictures are the same, only the shine differs.
enum Printing {
    static func tip(_ printing: String, set: SetInfo) -> String? {
        let p = printing.lowercased(), name = set.name.lowercased()
        if p.contains("1st edition") { return "Has a small \"Edition 1\" stamp near the picture." }
        if p.contains("reverse") {
            if name.contains("legendary collection") { return "Firework pattern sparkles everywhere except the picture." }
            if name.hasPrefix("ex ") || (2003...2007).contains(set.year) && !set.japanese {
                return "Shiny everywhere except the picture. Most sets from this time also have the set's logo stamped on the picture."
            }
            return "Shiny everywhere except the picture."
        }
        if p.contains("holo") { return "Only the picture is shiny." }
        if p.contains("unlimited") { return "No \"Edition 1\" stamp." }
        if p == "normal" { return "Not shiny at all." }
        return nil
    }
}

private struct Panel<Content: View>: View {
    let title: String
    @ViewBuilder let content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.soft)
            content
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
    }
}

private struct Line: View {
    let label: String
    let value: String
    var color = Color.white
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label).foregroundStyle(Theme.soft)
            Spacer()
            Text(value).fontWeight(.semibold).foregroundStyle(color).monospacedDigit()
        }
        .font(.system(size: 14))
    }
}

/// At a shop: type the price on the sticker and see how it compares
struct DealBox: View {
    let card: LotCard
    @EnvironmentObject var lot: LotStore
    @AppStorage("dealMargin") private var margin = 20.0
    @State private var text = UserDefaults.standard.string(forKey: "testDeal") ?? ""
    @FocusState private var typing: Bool

    var body: some View {
        let asking = Double(text.filter { $0.isNumber || $0 == "." })
        let value = lot.valuation(card)
        Panel(title: "Is it a good deal?") {
            HStack {
                Text("Asking price").font(.system(size: 15, weight: .semibold))
                Spacer()
                TextField("$0", text: $text)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 20, weight: .bold))
                    .frame(width: 130)
                    .focused($typing)
                    .toolbar {
                        ToolbarItemGroup(placement: .keyboard) {
                            if typing { Spacer(); Button("Done") { typing = false } }
                        }
                    }
            }
            if let asking, asking > 0 {
                let deal = Deal.judge(asking: asking, value: value, net: value.price == nil ? nil : lot.net(card),
                                      margin: margin / 100, sure: !lot.needsLook(card))
                HStack(spacing: 8) {
                    Image(systemName: icon(deal.rating))
                    Text(deal.rating.rawValue)
                }
                .font(.system(size: 20, weight: .heavy))
                .foregroundStyle(color(deal.rating))
                Text(deal.reason).font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
                if let p = value.price { Line(label: "Worth about", value: money(p)) }
                if let p = deal.percent {
                    Line(label: "Compared with market", value: "\(abs(Int(p.rounded())))% \(p < 0 ? "below" : "above")", color: p <= 0 ? Theme.value : Theme.bad)
                }
                if let m = deal.maxPrice { Line(label: "Most to pay to resell (\(Int(margin))% profit)", value: money(m)) }
                if let p = deal.profit {
                    Line(label: p >= 0 ? "Left after selling it" : "You'd lose selling it", value: money(abs(p)), color: p >= 0 ? Theme.value : Theme.bad)
                }
                Line(label: "How solid is this", value: solid(value))
                Text("Worked out from today's prices, with \(Sell.place.title) fees and mailing. Prices move, so it's never a promise.")
                    .font(.system(size: 12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Type what the seller wants for it.").font(.system(size: 12)).foregroundStyle(Theme.soft)
            }
        }
    }

    private func solid(_ v: Valuation) -> String {
        switch v.basis {
        case .market: return "Good: a real market price"
        case .yourSales: return "Fair: sales you added"
        case .estimate: return "Rough: estimated for condition"
        case .listing, .old: return "Weak: no recent sales"
        case .none: return "No price"
        }
    }

    private func icon(_ r: Deal.Rating) -> String {
        switch r {
        case .excellent: return "star.circle.fill"
        case .good: return "hand.thumbsup.fill"
        case .fair: return "equal.circle.fill"
        case .over: return "hand.thumbsdown.fill"
        case .unknown: return "questionmark.circle.fill"
        }
    }

    private func color(_ r: Deal.Rating) -> Color {
        switch r {
        case .excellent, .good: return Theme.value
        case .fair: return Theme.accent
        case .over: return Theme.bad
        case .unknown: return Theme.warn
        }
    }
}

/// Real sales: links to look them up, and the ones you added with their numbers
struct SalesBox: View {
    let card: LotCard
    let info: CardInfo
    @EnvironmentObject var lot: LotStore
    @ObservedObject private var store = SalesStore.shared
    @ObservedObject private var quotes = QuoteStore.shared
    @AppStorage("salesDelivered") private var delivered = false
    @State private var adding = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        let key = lot.saleKey(card)
        let list = (store.sales[key] ?? []).sorted { $0.date > $1.date }
        Panel(title: "What it really sold for") {
            if let q = quote {
                if let n = q.sales30 { Line(label: "Sales in 30 days", value: "\(n)") }
                if let n = q.sales90 { Line(label: "Sales in 90 days", value: "\(n)") }
                if let a = q.average30 { Line(label: "30-day average", value: money(a)) }
                if let lo = q.low90, let hi = q.high90 { Line(label: "90-day range", value: "\(money(lo)) – \(money(hi))") }
                if let n = q.sales90 ?? q.sales30 {
                    Line(label: "How easily it sells", value: n >= 30 ? "Easily" : n >= 8 ? "Fairly often" : "Rarely")
                }
                Text("From \(q.source).").font(.system(size: 12)).foregroundStyle(Theme.soft)
            }
            if let s = SaleStats(list, delivered: delivered) {
                Toggle("Include shipping", isOn: $delivered).font(.system(size: 14))
                Line(label: "Most recent", value: "\(money(delivered ? s.latest.delivered : s.latest.price)) · \(s.latest.date.formatted(date: .abbreviated, time: .omitted))")
                if let m = s.median7 { Line(label: "Middle price, 7 days", value: money(m)) }
                if let m = s.median30 { Line(label: "Middle price, 30 days", value: money(m)) }
                if let m = s.median90 { Line(label: "Middle price, 90 days", value: money(m)) }
                Line(label: "Average", value: money(s.average))
                Line(label: "Usual range", value: "\(money(s.low)) – \(money(s.high))")
                if let t = s.trend { Line(label: "Trend", value: "\(t >= 0 ? "+" : "")\(Int(t.rounded()))%", color: t >= 0 ? Theme.value : Theme.bad) }
                Line(label: "Sales you added", value: "\(s.count)")
                ForEach(list) { sale in
                    HStack {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("\(money(sale.price))\(sale.shipping > 0 ? " + \(money(sale.shipping)) shipping" : "")").font(.system(size: 14, weight: .semibold))
                            Text("\(sale.place) · \(sale.date.formatted(date: .abbreviated, time: .omitted))\(s.odd.contains(sale.id) ? " · far from the others" : "")")
                                .font(.system(size: 11)).foregroundStyle(s.odd.contains(sale.id) ? Theme.warn : Theme.soft)
                        }
                        Spacer()
                        Button { store.remove(sale.id, from: key) } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.soft).frame(width: 44, height: 36)
                        }
                    }
                }
            } else {
                Text("Look at eBay's sold listings, then add the ones that are exactly this card in this condition. Skip lots, proxies and other versions.")
                    .font(.system(size: 13)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                button("eBay sold", "arrow.up.right.square") { if let u = CardDetailView.ebaySold(search) { openURL(u) } }
                button("Add a sale", "plus") { adding = true }
            }
            if lot.language(card) == "ja" {
                Text("Japanese shops").font(.system(size: 12)).foregroundStyle(Theme.soft)
                HStack(spacing: 8) {
                    button("Yuyu-tei", "arrow.up.right.square") { if let u = URL(string: "https://yuyu-tei.jp") { openURL(u) } }
                    button("Card Rush", "arrow.up.right.square") { if let u = URL(string: "https://www.cardrush.jp") { openURL(u) } }
                }
            }
        }
        .sheet(isPresented: $adding) { AddSaleView(key: key).presentationDetents([.medium]) }
    }

    private var quote: Quote? {
        let words = lot.language(card) == "ja" ? "Japanese" : "English"
        let printing = card.printing ?? info.defaultPrinting
        if let g = card.grade { return quotes.graded(info.id, g, printing: printing, language: words) }
        return quotes.raw(info.id, condition: card.condition, printing: printing, language: words)
    }

    /// Words for eBay: the exact version, minus things that aren't this card
    private var search: String {
        let name = info.name.replacingOccurrences(of: #"\s*\([0-9]+\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[()]"#, with: "", options: .regularExpression)
        var words = [name, info.number.split(separator: "/").first.map(String.init) ?? info.number]
        if lot.language(card) == "ja" { words.append("japanese") }
        if let p = card.printing, p.contains("Reverse") { words.append("reverse holo") }
        if let p = card.printing, p.contains("1st") { words.append("1st edition") }
        if let g = card.grade { words.append(g.title) } else { words.append("-PSA -CGC -BGS") }
        if !info.set.name.localizedCaseInsensitiveContains("jumbo") { words.append("-jumbo") }
        return words.joined(separator: " ") + " -proxy -lot -custom"
    }

    private func button(_ title: String, _ icon: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: icon)
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.accent.opacity(0.15)))
        }
    }
}

private struct AddSaleView: View {
    let key: String
    @Environment(\.dismiss) private var dismiss
    @State private var price = 0.0
    @State private var shipping = 0.0
    @State private var date = Date()
    @State private var place = "eBay"

    var body: some View {
        NavigationStack {
            Form {
                MoneyField(title: "Sold for", value: $price)
                MoneyField(title: "Shipping", value: $shipping)
                DatePicker("Sold on", selection: $date, in: ...Date(), displayedComponents: .date)
                Picker("Where", selection: $place) {
                    ForEach(["eBay", "TCGplayer", "Card show", "Card shop", "Other"], id: \.self) { Text($0) }
                }
            }
            .navigationTitle("Add a sale")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Add") {
                        SalesStore.shared.add(Sale(price: price, shipping: shipping, date: date, place: place), to: key)
                        dismiss()
                    }
                    .disabled(price <= 0)
                }
            }
        }
        .preferredColorScheme(.dark)
    }
}

/// Near Mint price over time
struct HistoryBox: View {
    let card: LotCard
    let info: CardInfo
    @EnvironmentObject var lot: LotStore
    @ObservedObject private var quotes = QuoteStore.shared
    @State private var saved: [PriceDay] = []

    private var days: [PriceDay] {
        let words = lot.language(card) == "ja" ? "Japanese" : "English"
        if let h = quotes.sheets[info.id]?.history["\(card.printing ?? info.defaultPrinting ?? "")|\(words)"], h.count > 2 { return h }
        return lot.language(card) == info.set.lang ? saved : []
    }

    var body: some View {
        Group {
            if days.count > 2 {
                let low = days.map(\.price).min() ?? 0, high = days.map(\.price).max() ?? 1
                let pad = max((high - low) * 0.15, high * 0.02)
                Panel(title: "Price over time") {
                    Chart(days) { d in
                        LineMark(x: .value("Day", d.day), y: .value("Price", d.price))
                            .foregroundStyle(Theme.value).interpolationMethod(.monotone)
                    }
                    .chartYScale(domain: max(0, low - pad)...(high + pad))
                    .chartYAxis { AxisMarks(position: .leading) { v in
                        AxisGridLine().foregroundStyle(Theme.line)
                        AxisValueLabel { if let p = v.as(Double.self) { Text(money(p, cents: high < 20)) } }
                    } }
                    .chartXAxis { AxisMarks(values: .automatic(desiredCount: 4)) { _ in
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    } }
                    .frame(height: 150)
                    Text(caption).font(.system(size: 12)).foregroundStyle(Theme.soft)
                }
            }
        }
        .task(id: info.id) { saved = await PriceHistory.days(info.id) }
    }

    private var caption: String {
        "Near Mint market price. \(quotes.sheets[info.id]?.history.isEmpty == false ? "From JustTCG." : "TCGplayer's highest-priced printing, saved daily.")"
    }
}

/// Daily prices saved by Slab Roller's update (cards worth $1 or more)
enum PriceHistory {
    static func days(_ id: Int) async -> [PriceDay] {
        guard let url = URL(string: "https://raw.githubusercontent.com/HollywoodDRMS/slab-roller/pool/history/\(id % 64).json"),
              let (data, _) = try? await URLSession.shared.data(from: url),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let days = root["days"] as? [String], let all = root["p"] as? [String: [Any]], let mine = all[String(id)] else { return [] }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        f.timeZone = TimeZone(identifier: "UTC")
        return zip(days, mine).compactMap { day, value in
            guard let d = f.date(from: day), let p = (value as? NSNumber)?.doubleValue, p > 0 else { return nil }
            return PriceDay(day: d, price: p)
        }
    }
}

/// What you paid, and how it's doing since
struct OwnedBox: View {
    let card: LotCard
    let ids: [UUID]
    @EnvironmentObject var lot: LotStore
    @ObservedObject private var watch = WatchStore.shared

    var body: some View {
        Panel(title: "Your copy") {
            MoneyField(title: "What you paid", value: Binding(get: { card.paid ?? 0 }, set: { new in
                lot.change(ids) { $0.paid = new > 0 ? new : nil; if new > 0, $0.bought == nil { $0.bought = Date() } }
            }))
            if let paid = card.paid {
                DatePicker("Bought on", selection: Binding(get: { card.bought ?? Date() }, set: { new in lot.change(ids) { $0.bought = new } }),
                           in: ...Date(), displayedComponents: .date)
                if let now = lot.valuation(card).price {
                    let gain = now - paid
                    Line(label: gain >= 0 ? "Up since you bought it" : "Down since you bought it",
                         value: "\(money(abs(gain)))\(paid > 0 ? " (\(Int((abs(gain) / paid * 100).rounded()))%)" : "")", color: gain >= 0 ? Theme.value : Theme.bad)
                }
            }
            if let id = card.cardID { WatchRow(cardID: id, printing: card.printing) }
        }
        .font(.system(size: 15))
    }
}
