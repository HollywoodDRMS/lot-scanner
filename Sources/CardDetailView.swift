import SwiftUI

/// One scanned card (or a stack of copies): your photo next to the match, price per printing and condition,
/// centering, price trend, whether grading could pay off, and ways to fix it
struct CardDetailView: View {
    let ids: [UUID]
    @EnvironmentObject var lot: LotStore
    @ObservedObject private var prices = PriceList.shared
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    private var copies: [LotCard] { ids.compactMap { id in lot.cards.first(where: { $0.id == id }) } }

    var body: some View {
        NavigationStack {
            Group {
                if let card = copies.first {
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
        let liveIDs = copies.map(\.id)
        ScrollViewReader { proxy in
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
                        Text(card.pictureChecked ? "Match (picture checked)" : "Match")
                            .font(.system(size: 12)).foregroundStyle(Theme.soft)
                    }
                }

                if copies.count > 1 {
                    Label("You have \(copies.count) copies in this lot. Changes here apply to all of them.", systemImage: "square.stack.3d.up.fill")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.accent)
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
                                lot.markRight(liveIDs)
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
                        Text("\(info.set.name) · \(info.number)\(info.set.year > 0 ? " · \(String(info.set.year))" : "")")
                            .font(.system(size: 14)).foregroundStyle(Theme.soft)
                        HStack(spacing: 6) {
                            if !info.rarity.isEmpty { Text(info.rarity).font(.system(size: 13)).foregroundStyle(Theme.soft) }
                            if info.set.japanese { Tag(text: "Japanese", color: Color(hex: 0xff7a9a)) }
                        }
                    }

                    priceBox(card, info)
                    printingBox(card, info, ids: liveIDs)
                    conditionBox(card, ids: liveIDs)
                    centeringBox(card)
                    gradingBox(card, info).id("grading")
                }

                let others = card.alternatives.compactMap { prices.index.card($0) }
                if !others.isEmpty {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("Other versions it could be").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.soft)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(others) { o in
                                    Button { lot.setCard(liveIDs, to: o) } label: { VersionTile(info: o) }
                                        .buttonStyle(.plain)
                                }
                            }
                        }
                    }
                }

                NavigationLink {
                    FixSearchView(ids: liveIDs, start: [card.read.japanese ? "" : card.read.name, card.read.number?.number ?? ""]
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
                        if copies.isEmpty { dismiss() }
                    } label: {
                        Label(copies.count > 1 ? "Remove one copy" : "Not a card / remove", systemImage: "trash")
                            .font(.system(size: 15, weight: .semibold))
                            .frame(maxWidth: .infinity, minHeight: 44)
                            .background(RoundedRectangle(cornerRadius: 12).fill(Theme.bad.opacity(0.15)))
                            .foregroundStyle(Theme.bad)
                    }
                }
            }
            .padding(16)
        }
        .onAppear {
            // screenshot step only: show the lower half of this screen
            if UserDefaults.standard.bool(forKey: "detailBottom") {
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { withAnimation { proxy.scrollTo("grading", anchor: .bottom) } }
            }
        }
        }
    }

    // MARK: Boxes

    private func priceBox(_ card: LotCard, _ info: CardInfo) -> some View {
        let value = lot.value(card)
        let net = lot.net(card)
        return VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .firstTextBaseline) {
                Text(money(value)).font(.system(size: 32, weight: .heavy)).foregroundStyle(Theme.value).monospacedDigit()
                if copies.count > 1 {
                    Text("each · \(money(value * Double(copies.count))) for \(copies.count)")
                        .font(.system(size: 13)).foregroundStyle(Theme.soft)
                }
                Spacer()
            }
            HStack(spacing: 8) {
                if let t = info.trend7 { TrendTag(change: nil, percent: t, label: "7 days") }
                if let t = info.trend30 { TrendTag(change: nil, percent: t, label: "30 days") }
                if info.trend7 == nil && info.trend30 == nil {
                    Text("No price trend yet for this card").font(.system(size: 12)).foregroundStyle(Theme.soft)
                }
            }
            Text(Sell.isBulk(value)
                 ? "Under \(money(Sell.bulkUnder)): this usually sells as bulk, about \(money(net)) each."
                 : "Selling on \(Sell.place.title) you'd keep about \(money(net)) after fees and mailing.")
                .font(.system(size: 13))
                .foregroundStyle(Theme.soft)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
    }

    private func printingBox(_ card: LotCard, _ info: CardInfo, ids: [UUID]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Printing (Near Mint price)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.soft)
            if info.prices.isEmpty {
                Text("No price on TCGplayer for this card yet.").foregroundStyle(Theme.soft)
            }
            ForEach(info.prices, id: \.printing) { p in
                let on = (card.printing ?? info.defaultPrinting) == p.printing
                Button {
                    lot.setPrinting(ids, p.printing)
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
            if info.prices.count > 1 {
                Text("Reverse holos and 1st Editions look alike to the camera, so pick the right printing here.")
                    .font(.system(size: 12)).foregroundStyle(Theme.soft)
            }
        }
    }

    private func conditionBox(_ card: LotCard, ids: [UUID]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Condition").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.soft)
            HStack(spacing: 6) {
                ForEach(Condition.allCases) { c in
                    let on = card.condition == c
                    Button {
                        lot.setCondition(ids, c)
                    } label: {
                        VStack(spacing: 2) {
                            Text(c.short).font(.system(size: 15, weight: .bold))
                            Text("\(Int(c.share * 100))%").font(.system(size: 10))
                        }
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .foregroundStyle(on ? Color.black : Color.white)
                        .background(RoundedRectangle(cornerRadius: 10).fill(on ? Theme.accent : Theme.panel))
                    }
                }
            }
            Text("\(card.condition.title). Played cards sell for less than Near Mint; the % is a rough guide.")
                .font(.system(size: 12)).foregroundStyle(Theme.soft)
        }
    }

    @ViewBuilder
    private func centeringBox(_ card: LotCard) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Centering (front)").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.soft)
            if let c = card.centering {
                HStack(spacing: 16) {
                    CenteringDiagram(centering: c).frame(width: 64, height: 88)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("Left/right \(c.leftRightWords)").font(.system(size: 15, weight: .semibold))
                        Text("Top/bottom \(c.topBottomWords)").font(.system(size: 15, weight: .semibold))
                        Label(c.goodForTen ? "Centered enough for a PSA 10" : "Too off-center for a PSA 10",
                              systemImage: c.goodForTen ? "checkmark.seal.fill" : "xmark.seal.fill")
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(c.goodForTen ? Theme.value : Theme.warn)
                    }
                }
                Text("Measured from your photo, so take it as a guide. PSA 10 needs about 55/45 or better on the front.")
                    .font(.system(size: 12)).foregroundStyle(Theme.soft)
            } else {
                Text("Couldn't measure this card's borders from the photo (full-art cards and blurry photos are hard).")
                    .font(.system(size: 13)).foregroundStyle(Theme.soft)
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
    }

    @ViewBuilder
    private func gradingBox(_ card: LotCard, _ info: CardInfo) -> some View {
        let raw = lot.nearMint(card)
        let breakEven = Sell.breakEven(raw: raw)
        VStack(alignment: .leading, spacing: 8) {
            Text("Worth grading?").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.soft)
            Text("A PSA 10 would need to sell for at least \(money(breakEven)) to beat selling it raw.")
                .font(.system(size: 15, weight: .semibold))
                .fixedSize(horizontal: false, vertical: true)
            Text("That covers the card (\(money(raw))), grading (\(money(Sell.gradingCost))), fees and mailing. Check what PSA 10s really sell for:")
                .font(.system(size: 12)).foregroundStyle(Theme.soft)
                .fixedSize(horizontal: false, vertical: true)
            if let c = card.centering, !c.goodForTen {
                Label("Its centering (\(Centering.words(c.worst))) makes a 10 unlikely.", systemImage: "exclamationmark.triangle.fill")
                    .font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.warn)
            }
            HStack(spacing: 8) {
                SearchButton(title: "eBay sold", url: ebaySold(info))
                SearchButton(title: "PriceCharting", url: priceCharting(info))
            }
        }
        .padding(12)
        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
    }

    private func query(_ info: CardInfo) -> String {
        let number = info.number.split(separator: "/").first.map(String.init) ?? info.number
        return "\(info.name) \(number) \(info.set.japanese ? "japanese " : "")"
    }

    private func ebaySold(_ info: CardInfo) -> URL? {
        var c = URLComponents(string: "https://www.ebay.com/sch/i.html")
        c?.queryItems = [URLQueryItem(name: "_nkw", value: query(info) + "PSA 10"),
                         URLQueryItem(name: "LH_Sold", value: "1"), URLQueryItem(name: "LH_Complete", value: "1")]
        return c?.url
    }

    private func priceCharting(_ info: CardInfo) -> URL? {
        var c = URLComponents(string: "https://www.pricecharting.com/search-products")
        c?.queryItems = [URLQueryItem(name: "q", value: query(info)), URLQueryItem(name: "type", value: "prices")]
        return c?.url
    }

    private struct SearchButton: View {
        let title: String
        let url: URL?
        @Environment(\.openURL) private var openURL
        var body: some View {
            Button { if let url { openURL(url) } } label: {
                Label(title, systemImage: "arrow.up.right.square")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 40)
                    .background(RoundedRectangle(cornerRadius: 10).fill(Theme.accent.opacity(0.15)))
            }
        }
    }
}

/// A little card drawing showing where the picture sits inside the borders
private struct CenteringDiagram: View {
    let centering: Centering
    var body: some View {
        GeometryReader { geo in
            let w = geo.size.width, h = geo.size.height
            let side = w * 0.16, ends = h * 0.12
            let left = side * 2 * centering.leftRight, top = ends * 2 * centering.topBottom
            ZStack(alignment: .topLeading) {
                RoundedRectangle(cornerRadius: 5).fill(Theme.gold.opacity(0.85))
                RoundedRectangle(cornerRadius: 2).fill(Theme.bg)
                    .frame(width: w - side * 2, height: h - ends * 2)
                    .offset(x: left, y: top)
            }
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
    let ids: [UUID]
    @State var start: String
    @EnvironmentObject var lot: LotStore
    @ObservedObject private var prices = PriceList.shared
    @Environment(\.dismiss) private var dismiss
    @State private var results: [CardInfo] = []

    init(ids: [UUID], start: String) {
        self.ids = ids
        _start = State(initialValue: start)
    }

    var body: some View {
        List {
            Section {
                TextField("Name and number, like Charizard 4", text: $start)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            } footer: {
                Text("Type the English name, and the number before the slash if you can see it. Japanese cards use their English names here.")
            }
            ForEach(results) { info in
                Button {
                    lot.setCard(ids, to: info)
                    dismiss()
                } label: {
                    HStack(spacing: 12) {
                        WebImage(urls: [info.smallImage].compactMap { $0 })
                            .frame(width: 44, height: 62)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 4) {
                                Text(info.name).font(.system(size: 15, weight: .semibold)).foregroundStyle(Color.white)
                                if info.set.japanese { Tag(text: "JP", color: Color(hex: 0xff7a9a)) }
                            }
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
