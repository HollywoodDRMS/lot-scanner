import SwiftUI

/// One scanned card: your photo next to the card it matched, its price for each printing, and ways to fix it
struct CardDetailView: View {
    let cardID: UUID
    @EnvironmentObject var lot: LotStore
    @ObservedObject private var prices = PriceList.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var card: LotCard? { lot.cards.first(where: { $0.id == cardID }) }

    var body: some View {
        NavigationStack {
            Group {
                if let card {
                    content(card)
                } else {
                    Text("This card was removed.").foregroundStyle(Theme.soft)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(AppBackground())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        .preferredColorScheme(.dark)
    }

    @ViewBuilder
    private func content(_ card: LotCard) -> some View {
        let info = lot.info(card)
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                HStack(alignment: .top, spacing: 12) {
                    VStack(spacing: 6) {
                        LocalImage(url: LotStore.cropURL(card.id))
                            .aspectRatio(63.0 / 88.0, contentMode: .fit)
                            .clipShape(RoundedRectangle(cornerRadius: 8))
                        Text("Your card").font(.system(size: 12)).foregroundStyle(Theme.soft)
                    }
                    VStack(spacing: 6) {
                        if let info {
                            WebImage(urls: [info.bigImage, info.smallImage].compactMap { $0 })
                                .aspectRatio(63.0 / 88.0, contentMode: .fit)
                                .clipShape(RoundedRectangle(cornerRadius: 8))
                        } else {
                            RoundedRectangle(cornerRadius: 8).fill(Theme.panel)
                                .aspectRatio(63.0 / 88.0, contentMode: .fit)
                                .overlay(Image(systemName: "questionmark").font(.largeTitle).foregroundStyle(Theme.soft))
                        }
                        Text("Match").font(.system(size: 12)).foregroundStyle(Theme.soft)
                    }
                }

                if card.confidence != .sure {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(info == nil ? "Couldn't tell which card this is" : "Not 100% sure about this one",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(info == nil ? Theme.bad : Theme.warn)
                        Text("It read \(card.read.name.isEmpty ? "no name" : "\"\(card.read.name)\"") and \(card.read.number.map { "number \($0.printed)" } ?? "no number"). Compare the two pictures.")
                            .font(.system(size: 14))
                            .foregroundStyle(Theme.soft)
                        if info != nil {
                            Button {
                                lot.markRight(card.id)
                            } label: {
                                Label("It's the right card", systemImage: "checkmark")
                                    .font(.system(size: 15, weight: .bold))
                                    .padding(.horizontal, 14).padding(.vertical, 8)
                                    .background(Capsule().fill(Theme.value.opacity(0.2)))
                                    .foregroundStyle(Theme.value)
                            }
                        }
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
                }

                if let info {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(info.name).font(.system(size: 24, weight: .bold))
                        Text("\(info.set.name) · \(info.number)\(info.set.year > 0 ? " · \(info.set.year)" : "")")
                            .font(.system(size: 14)).foregroundStyle(Theme.soft)
                        if !info.rarity.isEmpty {
                            Text(info.rarity).font(.system(size: 13)).foregroundStyle(Theme.soft)
                        }
                    }

                    VStack(alignment: .leading, spacing: 8) {
                        Text("Printing").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.soft)
                        if info.prices.isEmpty {
                            Text("No price on TCGplayer for this card yet.").foregroundStyle(Theme.soft)
                        }
                        ForEach(info.prices, id: \.printing) { p in
                            let on = (card.printing ?? info.defaultPrinting) == p.printing
                            Button {
                                lot.setPrinting(card.id, p.printing)
                            } label: {
                                HStack {
                                    Image(systemName: on ? "largecircle.fill.circle" : "circle")
                                        .foregroundStyle(on ? Theme.accent : Theme.soft)
                                    Text(p.printing).foregroundStyle(Color.white)
                                    if p.estimate { Tag(text: "no recent sales", color: Theme.soft) }
                                    Spacer()
                                    Text(money(p.price))
                                        .font(.system(size: 17, weight: .bold))
                                        .monospacedDigit()
                                        .foregroundStyle(on ? Theme.value : Color.white)
                                }
                                .padding(12)
                                .background(RoundedRectangle(cornerRadius: 12).fill(on ? Theme.accent.opacity(0.12) : Theme.panel))
                                .overlay(RoundedRectangle(cornerRadius: 12).stroke(on ? Theme.accent.opacity(0.6) : Theme.line, lineWidth: 1))
                            }
                        }
                        Text("Reverse holos and 1st Editions look alike to the camera, so pick the right printing here.")
                            .font(.system(size: 12)).foregroundStyle(Theme.soft)
                    }
                }

                let others = card.alternatives.compactMap { prices.index.card($0) }
                if !others.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Other versions it could be").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.soft)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(others) { o in
                                    Button { lot.setCard(card.id, to: o) } label: { VersionTile(info: o) }
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                NavigationLink {
                    FixSearchView(cardID: card.id, start: [card.read.name, card.read.number?.number ?? ""]
                        .filter { !$0.isEmpty }.joined(separator: " "))
                } label: {
                    Label("Wrong card? Search for it", systemImage: "magnifyingglass")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(maxWidth: .infinity, minHeight: 48)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
                        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Theme.line, lineWidth: 1))
                }

                HStack(spacing: 10) {
                    if let link = info?.link {
                        Button { openURL(link) } label: {
                            Label("TCGplayer", systemImage: "safari")
                                .font(.system(size: 15, weight: .semibold))
                                .frame(maxWidth: .infinity, minHeight: 44)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
                        }
                    }
                    Button(role: .destructive) {
                        lot.remove(card.id)
                        dismiss()
                    } label: {
                        Label("Not a card / remove", systemImage: "trash")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bad.opacity(0.15)))
                            .foregroundStyle(Theme.bad)
                    }
                }
            }
            .padding(16)
        }
    }
}

private struct VersionTile: View {
    let info: CardInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            WebImage(urls: [info.smallImage].compactMap { $0 })
                .frame(width: 90, height: 126)
                .clipShape(RoundedRectangle(cornerRadius: 6))
            Text(info.name).font(.system(size: 11, weight: .semibold)).lineLimit(1)
            Text(info.set.name).font(.system(size: 10)).foregroundStyle(Theme.soft).lineLimit(1)
            Text(info.price(nil).map { money($0.price) } ?? "–")
                .font(.system(size: 12, weight: .bold)).foregroundStyle(Theme.value)
        }
        .frame(width: 96)
    }
}

/// Search every card by name and number to fix a wrong match
struct FixSearchView: View {
    let cardID: UUID
    @State var start: String
    @EnvironmentObject var lot: LotStore
    @ObservedObject private var prices = PriceList.shared
    @Environment(\.dismiss) private var dismiss
    @State private var results: [CardInfo] = []

    init(cardID: UUID, start: String) {
        self.cardID = cardID
        _start = State(initialValue: start)
    }

    var body: some View {
        List {
            Section {
                TextField("Name and number, like Charizard 4", text: $start)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } footer: {
                Text("Type the name, and the number before the slash if you can see it.")
            }
            ForEach(results) { info in
                Button {
                    lot.setCard(cardID, to: info)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        WebImage(urls: [info.smallImage].compactMap { $0 })
                            .frame(width: 44, height: 62)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.white)
                            Text("\(info.set.name) · \(info.number)").font(.system(size: 12)).foregroundStyle(Theme.soft)
                        }
                        Spacer()
                        Text(info.price(nil).map { money($0.price) } ?? "–")
                            .font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.value)
                    }
                }
                .listRowBackground(Theme.panel)
            }
        }
        .scrollContentBackground(.hidden)
        .background(AppBackground())
        .navigationTitle("Find the card")
        .task(id: start) {
            try? await Task.sleep(nanoseconds: 250_000_000)
            let index = prices.index
            let query = start
            results = await Task.detached { index.search(query) }.value
        }
    }
}
