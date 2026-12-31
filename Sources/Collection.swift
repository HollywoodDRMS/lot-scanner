import SwiftUI
import Charts

// MARK: - Watchlist and price alerts

struct Watch: Codable, Identifiable, Hashable {
    let cardID: Int
    let printing: String?
    let startPrice: Double
    let added: Date
    /// Tell me when it drops to this or lower / climbs to this or higher
    var below: Double?
    var above: Double?

    var id: String { "\(cardID)|\(printing ?? "")" }
}

@MainActor
final class WatchStore: ObservableObject {
    static let shared = WatchStore()
    @Published private(set) var list: [Watch] = []

    private let file = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("watchlist.json")

    init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode([Watch].self, from: data) { list = saved }
    }

    func price(_ w: Watch) -> Double? { PriceList.shared.index.card(w.cardID)?.price(w.printing)?.price }

    /// Past one of its alert prices with today's prices
    func hit(_ w: Watch) -> Bool {
        guard let p = price(w) else { return false }
        return (w.below.map { p <= $0 } ?? false) || (w.above.map { p >= $0 } ?? false)
    }

    var hits: Int { list.filter { hit($0) }.count }

    func contains(_ cardID: Int, _ printing: String?) -> Bool { list.contains { $0.cardID == cardID && $0.printing == printing } }

    func toggle(_ cardID: Int, _ printing: String?) {
        if let i = list.firstIndex(where: { $0.cardID == cardID && $0.printing == printing }) {
            list.remove(at: i)
        } else {
            let now = PriceList.shared.index.card(cardID)?.price(printing)?.price ?? 0
            list.insert(Watch(cardID: cardID, printing: printing, startPrice: now, added: Date()), at: 0)
        }
        save()
    }

    func update(_ w: Watch) {
        if let i = list.firstIndex(where: { $0.id == w.id }) { list[i] = w }
        save()
    }

    private func save() {
        if let data = try? JSONEncoder().encode(list) { try? data.write(to: file, options: .atomic) }
    }
}

struct WatchRow: View {
    let cardID: Int
    let printing: String?
    @ObservedObject private var watch = WatchStore.shared

    var body: some View {
        let on = watch.contains(cardID, printing)
        Button { watch.toggle(cardID, printing) } label: {
            Label(on ? "On your watchlist" : "Add to watchlist", systemImage: on ? "eye.fill" : "eye")
                .font(.system(size: 14, weight: .semibold))
                .frame(maxWidth: .infinity, minHeight: 44)
                .background(RoundedRectangle(cornerRadius: 10).fill(Theme.accent.opacity(on ? 0.3 : 0.15)))
        }
        .buttonStyle(.plain)
        .foregroundStyle(Theme.accent)
    }
}

struct WatchlistView: View {
    @ObservedObject private var watch = WatchStore.shared
    @ObservedObject private var prices = PriceList.shared

    var body: some View {
        List {
            if watch.list.isEmpty {
                Text("Open a card and tap \"Add to watchlist\" to follow its price here.")
                    .foregroundStyle(Theme.soft).listRowBackground(Theme.panel)
            }
            ForEach(watch.list) { w in
                if let info = prices.index.card(w.cardID) {
                    let now = watch.price(w) ?? 0
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 12) {
                            WebImage(urls: [info.smallImage].compactMap { $0 }).frame(width: 44, height: 62)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(info.name).font(.system(size: 15, weight: .semibold))
                                Text("\(info.set.name) · \(w.printing ?? "")").font(.system(size: 12)).foregroundStyle(Theme.soft).lineLimit(1)
                                if watch.hit(w) { Tag(text: "Price alert", color: Theme.gold) }
                            }
                            Spacer()
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(money(now)).font(.system(size: 16, weight: .bold)).monospacedDigit()
                                if w.startPrice > 0 {
                                    let p = Int(((now - w.startPrice) / w.startPrice * 100).rounded())
                                    Text("\(p >= 0 ? "+" : "")\(p)%").font(.system(size: 12, weight: .bold)).foregroundStyle(p >= 0 ? Theme.value : Theme.bad)
                                }
                            }
                        }
                        MoneyField(title: "Alert if it drops to", value: Binding(get: { w.below ?? 0 }, set: { new in
                            var c = w; c.below = new > 0 ? new : nil; watch.update(c)
                        }))
                        MoneyField(title: "Alert if it climbs to", value: Binding(get: { w.above ?? 0 }, set: { new in
                            var c = w; c.above = new > 0 ? new : nil; watch.update(c)
                        }))
                    }
                    .font(.system(size: 14))
                    .listRowBackground(Theme.panel)
                    .swipeActions { Button("Remove", role: .destructive) { watch.toggle(w.cardID, w.printing) } }
                }
            }
            Text("Alerts are checked against today's Near Mint prices each time you open the app.")
                .font(.system(size: 12)).foregroundStyle(Theme.soft).listRowBackground(Color.clear)
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Watchlist")
    }
}

// MARK: - Everything you own, over time

struct CollectionView: View {
    @EnvironmentObject var lot: LotStore
    @State private var file: ExportFile?

    var body: some View {
        let all = lot.everything()
        let values = all.map { lot.value($0.card) }
        let total = values.reduce(0, +)
        let owned = zip(all, values).filter { $0.0.card.paid != nil && $0.1 > 0 }
        let paid = owned.reduce(0) { $0 + ($1.0.card.paid ?? 0) }, worth = owned.reduce(0) { $0 + $1.1 }
        let checked = all.filter { $0.card.checkedByYou == true }
        let right = checked.filter { $0.card.firstGuess == nil }.count
        let days = lot.valueHistory
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                box("Worth today, all lots") {
                    Text(money(total)).font(.system(size: 36, weight: .heavy)).foregroundStyle(Theme.value).monospacedDigit()
                    Text("\(all.count) cards in \(lot.lots.count) lot\(lot.lots.count == 1 ? "" : "s")").font(.system(size: 14)).foregroundStyle(Theme.soft)
                }
                if days.count > 1 {
                    box("Value over time") {
                        Chart(days) { d in
                            LineMark(x: .value("Day", d.day), y: .value("Value", d.price)).foregroundStyle(Theme.value)
                        }
                        .frame(height: 150)
                    }
                }
                box("Bought and still have") {
                    if owned.isEmpty {
                        Text("Type what you paid on a card's page to see how it's doing.").font(.system(size: 14)).foregroundStyle(Theme.soft)
                    } else {
                        row("Paid", money(paid))
                        row("Worth now", money(worth))
                        row(worth >= paid ? "Up" : "Down", money(abs(worth - paid)), worth >= paid ? Theme.value : Theme.bad)
                    }
                }
                box("How often the scanner is right") {
                    if checked.isEmpty {
                        Text("Each time you confirm or fix a card, it counts here. That shows how well it does on your own cards and light.")
                            .font(.system(size: 14)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                    } else {
                        row("Right the first time", "\(right) of \(checked.count) (\(Int((Double(right) / Double(checked.count) * 100).rounded()))%)")
                        Text("Counts only cards you confirmed or fixed. You check the unsure ones more, so its real score is usually higher.")
                            .font(.system(size: 12)).foregroundStyle(Theme.soft).fixedSize(horizontal: false, vertical: true)
                    }
                }
                Button {
                    file = lot.exportCSV().map { ExportFile(url: $0) }
                } label: {
                    Label("Export a spreadsheet (CSV)", systemImage: "tablecells")
                        .font(.system(size: 16, weight: .bold)).foregroundStyle(Color.black)
                        .frame(maxWidth: .infinity, minHeight: 50)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.accent))
                }
                .disabled(all.isEmpty)
            }
            .padding(16)
        }
        .background(AppBackground())
        .navigationTitle("My collection")
        .sheet(item: $file) { f in ActivitySheet(items: [f.url]).presentationDetents([.medium, .large]) }
    }

    struct ExportFile: Identifiable {
        let url: URL
        var id: URL { url }
    }

    private func box<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.soft)
            content()
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.panel))
    }

    private func row(_ label: String, _ value: String, _ color: Color = .white) -> some View {
        HStack {
            Text(label).foregroundStyle(Theme.soft)
            Spacer()
            Text(value).fontWeight(.semibold).foregroundStyle(color).monospacedDigit()
        }
        .font(.system(size: 15))
    }
}
