import SwiftUI
import PhotosUI

struct HomeView: View {
    @EnvironmentObject var lot: LotStore
    @ObservedObject private var prices = PriceList.shared
    @AppStorage("flagAt") private var flagAt: Double = 5
    @AppStorage("stackCopies") private var stackCopies = true
    @AppStorage("sellPlace") private var sellPlace = SellPlace.tcgplayer.rawValue
    @State private var filter = Filter.all
    @State private var picked: CardStack?
    @State private var showCamera = false
    @State private var showLive = false
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var showPhotos = false
    @State private var showLots = false
    @State private var showSelling = false
    @State private var showCollection = false
    @State private var showWatch = false
    @ObservedObject private var watch = WatchStore.shared
    @ObservedObject private var quotes = QuoteStore.shared
    @State private var sharing: SharedPicture?

    enum Filter: String, CaseIterable {
        case all = "All"
        case flagged = "Worth pulling"
        case check = "Check"
    }

    static let flagChoices: [Double] = [1, 2, 3, 5, 10, 20, 50, 100]

    private var sorted: [LotCard] {
        let list = lot.cards.map { ($0, lot.value($0)) }.sorted { $0.1 > $1.1 }.map { $0.0 }
        switch filter {
        case .all: return list
        case .flagged: return list.filter { lot.value($0) >= flagAt }
        case .check: return list.filter { lot.needsLook($0) }
        }
    }

    private var rows: [CardStack] {
        stackCopies ? lot.stacks(sorted) : sorted.map { CardStack(cards: [$0]) }
    }

    private var flagged: [LotCard] { lot.cards.filter { lot.value($0) >= flagAt } }
    private var toCheck: Int { lot.cards.filter { lot.needsLook($0) }.count }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    lotHeader
                    if watch.hits > 0 {
                        Button { showWatch = true } label: {
                            Label("\(watch.hits) price alert\(watch.hits == 1 ? "" : "s") on your watchlist", systemImage: "bell.fill")
                                .font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.gold)
                                .padding(12).frame(maxWidth: .infinity, alignment: .leading)
                                .background(RoundedRectangle(cornerRadius: 12).fill(Theme.gold.opacity(0.12)))
                        }
                    }
                    summary
                    scanButtons
                    if let working = lot.working {
                        HStack(spacing: 10) {
                            ProgressView().tint(Theme.accent)
                            Text(working).font(.system(size: 15, weight: .medium))
                        }
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(RoundedRectangle(cornerRadius: 12).fill(Theme.panel))
                    }
                    if lot.cards.isEmpty && lot.working == nil {
                        EmptyLot()
                    } else {
                        MoneyPanel()
                        Picker("Show", selection: $filter) {
                            ForEach(Filter.allCases, id: \.self) { f in
                                Text(f == .check && toCheck > 0 ? "Check (\(toCheck))" : f.rawValue).tag(f)
                            }
                        }
                        .pickerStyle(.segmented)
                        LazyVStack(spacing: 8) {
                            ForEach(rows) { stack in
                                LotRow(stack: stack, flagAt: flagAt)
                                    .contentShape(Rectangle())
                                    .onTapGesture { picked = stack }
                            }
                        }
                        if rows.isEmpty {
                            Text(filter == .flagged ? "No cards worth \(money(flagAt, cents: false)) or more yet." : "Nothing to check.")
                                .foregroundStyle(Theme.soft)
                                .frame(maxWidth: .infinity)
                                .padding(.top, 20)
                        }
                    }
                    footer
                }
                .padding(16)
            }
            .background(AppBackground())
            .navigationTitle("Lot Scanner")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Menu {
                        Button { showLots = true } label: { Label("All lots (\(lot.lots.count))", systemImage: "tray.full") }
                        Button { showCollection = true } label: { Label("My collection", systemImage: "chart.line.uptrend.xyaxis") }
                        Button { showWatch = true } label: { Label(watch.hits > 0 ? "Watchlist (\(watch.hits) alert\(watch.hits == 1 ? "" : "s"))" : "Watchlist", systemImage: "eye") }
                        Button { showPhotos = true } label: { Label("Photos in this lot (\(lot.photos.count))", systemImage: "photo.stack") }
                        Button { shareLot() } label: { Label("Share a lot picture", systemImage: "square.and.arrow.up") }
                            .disabled(lot.cards.isEmpty)
                        Toggle(isOn: $stackCopies) { Label("Stack duplicates", systemImage: "square.stack.3d.up") }
                        Menu {
                            ForEach(Condition.allCases) { c in
                                Button(c.title) { lot.setConditionForAll(c) }
                            }
                        } label: { Label("Set every card's condition", systemImage: "sparkles") }
                        Button { showSelling = true } label: { Label("Selling & price settings", systemImage: "gearshape") }
                    } label: {
                        Image(systemName: "ellipsis.circle")
                    }
                }
            }
            .navigationDestination(isPresented: $showPhotos) { PhotoListView() }
            .navigationDestination(isPresented: $showLots) { LotsView() }
            .navigationDestination(isPresented: $showSelling) { SellSettingsView() }
            .navigationDestination(isPresented: $showCollection) { CollectionView() }
            .navigationDestination(isPresented: $showWatch) { WatchlistView() }
            .task(id: prices.updated) { lot.noteValue() }
            .sheet(item: $picked) { stack in
                CardDetailView(ids: stack.cards.map(\.id))
                    .environmentObject(lot)
            }
            .sheet(item: $sharing) { p in
                ActivitySheet(items: [p.image]).presentationDetents([.medium, .large])
            }
            .fullScreenCover(isPresented: $showCamera) {
                CameraPicker { image in
                    Task { await lot.add([image]) }
                }
                .ignoresSafeArea()
            }
            .fullScreenCover(isPresented: $showLive) {
                LiveScanView().environmentObject(lot)
            }
            .onChange(of: photoItems) { items in
                guard !items.isEmpty else { return }
                Task {
                    var images: [UIImage] = []
                    for item in items {
                        if let data = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: data) {
                            images.append(img)
                        }
                    }
                    photoItems = []
                    await lot.add(images)
                }
            }
            .task(id: lot.working == nil && !lot.cards.isEmpty) { autoOpenIfAsked() }
            .onAppear {
                if UserDefaults.standard.string(forKey: "fakeCamera") != nil {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { showLive = true }
                }
            }
        }
    }

    private var lotHeader: some View {
        Button { showLots = true } label: {
            HStack(spacing: 8) {
                Image(systemName: "tray.full.fill").foregroundStyle(Theme.accent)
                Text(lot.current.name).font(.system(size: 17, weight: .bold)).lineLimit(1)
                Image(systemName: "chevron.down").font(.system(size: 11, weight: .bold)).foregroundStyle(Theme.soft)
                Spacer()
                if lot.lots.count > 1 {
                    Text("\(lot.lots.count) lots").font(.system(size: 13)).foregroundStyle(Theme.soft)
                }
            }
        }
        .buttonStyle(.plain)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Lot value (market)")
                .font(.system(size: 14, weight: .medium))
                .foregroundStyle(Theme.soft)
            HStack(alignment: .firstTextBaseline, spacing: 10) {
                Text(money(lot.total))
                    .font(.system(size: 44, weight: .heavy))
                    .monospacedDigit()
                    .foregroundStyle(Theme.value)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                if let then = lot.totalWeekAgo, then > 0, abs(lot.total - then) >= 0.01 {
                    TrendTag(change: lot.total - then, percent: Int(((lot.total - then) / then * 100).rounded()), label: "7 days")
                }
            }
            HStack(spacing: 8) {
                Text("\(lot.cards.count) \(lot.cards.count == 1 ? "card" : "cards")")
                Text("·")
                Menu {
                    ForEach(HomeView.flagChoices, id: \.self) { v in
                        Button {
                            flagAt = v
                        } label: {
                            if v == flagAt { Label("\(money(v, cents: false)) or more", systemImage: "checkmark") }
                            else { Text("\(money(v, cents: false)) or more") }
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "flag.fill")
                        Text("\(flagged.count) worth \(money(flagAt, cents: false))+")
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold))
                    }
                    .foregroundStyle(Theme.gold)
                }
            }
            .font(.system(size: 15, weight: .semibold))
            if !flagged.isEmpty {
                Text("Pull these out: \(money(flagged.reduce(0) { $0 + lot.value($1) })) of the lot is in \(flagged.count) \(flagged.count == 1 ? "card" : "cards").")
                    .font(.system(size: 13))
                    .foregroundStyle(Theme.soft)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 18).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 18).stroke(Theme.line, lineWidth: 1))
    }

    private var scanButtons: some View {
        VStack(spacing: 10) {
            Button {
                showLive = true
            } label: {
                Label("Live scan", systemImage: "viewfinder")
                    .font(.system(size: 17, weight: .bold))
                    .frame(maxWidth: .infinity, minHeight: 54)
                    .foregroundStyle(Color.black)
                    .background(RoundedRectangle(cornerRadius: 14).fill(Theme.accent))
            }
            .disabled(lot.working != nil)
            HStack(spacing: 10) {
                Button {
                    showCamera = true
                } label: {
                    Label("Photo", systemImage: "camera.fill")
                        .font(.system(size: 15, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .foregroundStyle(Color.white)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.6), lineWidth: 1))
                }
                .disabled(!CameraPicker.available || lot.working != nil)
                .opacity(CameraPicker.available ? 1 : 0.4)
                PhotosPicker(selection: $photoItems, maxSelectionCount: 20, matching: .images) {
                    Label("Choose photos", systemImage: "photo.on.rectangle")
                        .font(.system(size: 15, weight: .bold))
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .foregroundStyle(Color.white)
                        .background(RoundedRectangle(cornerRadius: 14).fill(Theme.panel))
                        .overlay(RoundedRectangle(cornerRadius: 14).stroke(Theme.accent.opacity(0.6), lineWidth: 1))
                }
                .disabled(lot.working != nil)
            }
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            if prices.ready {
                Text("Prices: TCGplayer market price, updated \(prices.updated). \(prices.count.formatted()) cards.")
            } else {
                Text("Loading prices…")
            }
            Text("Set each card's condition on its page. Other conditions are estimates unless you add a JustTCG key.")
        }
        .font(.system(size: 11))
        .foregroundStyle(Theme.soft.opacity(0.8))
        .padding(.top, 8)
    }

    private func shareLot() {
        let image = LotSharePicture.render(lot: lot, flagAt: flagAt)
        if let image { sharing = SharedPicture(image: image) }
    }

    /// Screenshot step only: open things by themselves
    private func autoOpenIfAsked() {
        guard lot.working == nil, !lot.cards.isEmpty else { return }
        let d = UserDefaults.standard
        if d.bool(forKey: "autoDetail"), picked == nil {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                // "-detailCard OP18-060" opens that card, "-detailUnsure 1" one the scanner isn't sure about
                let want = d.string(forKey: "detailCard")
                // "-detailProblem 1" one with glare or something else in the way
                let hidden = rows.first { $0.first.problems?.filledIn.isEmpty == false } ?? rows.first { $0.first.problems?.any == true }
                picked = d.bool(forKey: "detailProblem") ? hidden : d.bool(forKey: "detailUnsure") ? rows.first { $0.first.confidence != .sure }
                    : rows.first { s in want == nil || lot.info(s.first)?.number == want } ?? rows.first
            }
        } else if d.bool(forKey: "autoPhoto"), !showPhotos {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { showPhotos = true }
        } else if d.bool(forKey: "autoShare") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                if let img = LotSharePicture.render(lot: lot, flagAt: flagAt) {
                    let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
                    try? img.pngData()?.write(to: docs.appendingPathComponent("share-preview.png"))
                    sharing = SharedPicture(image: img)
                }
            }
        } else if d.bool(forKey: "autoCollection"), !showCollection {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { showCollection = true }
        } else if d.bool(forKey: "autoSettings"), !showSelling {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { showSelling = true }
        } else if d.bool(forKey: "autoLots"), !showLots {
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { showLots = true }
        }
    }
}

/// Market value vs what you'd really get, and the offer calculator
private struct MoneyPanel: View {
    @EnvironmentObject var lot: LotStore
    @AppStorage("sellPlace") private var sellPlace = SellPlace.tcgplayer.rawValue
    @State private var askingText = ""
    @FocusState private var typing: Bool

    var body: some View {
        let market = lot.total
        let net = lot.netTotal
        let bulk = lot.cards.filter { $0.cardID != nil && Sell.isBulk(lot.value($0)) }.count
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("You'd really get about").font(.system(size: 13)).foregroundStyle(Theme.soft)
                    Text(money(net)).font(.system(size: 24, weight: .bold)).monospacedDigit()
                }
                Spacer()
                VStack(alignment: .trailing, spacing: 2) {
                    Text("Selling on \(Sell.place.title)").font(.system(size: 12)).foregroundStyle(Theme.soft)
                    Text("\(bulk) bulk \(bulk == 1 ? "card" : "cards")").font(.system(size: 12)).foregroundStyle(Theme.soft)
                }
            }
            Text("After \(Sell.place.feeWords), \(money(Sell.shipping)) mailing per sale, and cards under \(money(Sell.bulkUnder)) sold as bulk.")
                .font(.system(size: 12))
                .foregroundStyle(Theme.soft)
                .fixedSize(horizontal: false, vertical: true)
            Divider().overlay(Theme.line)
            HStack {
                Text("Seller's price").font(.system(size: 15, weight: .semibold))
                Spacer()
                TextField("$0", text: $askingText)
                    .keyboardType(.decimalPad)
                    .multilineTextAlignment(.trailing)
                    .font(.system(size: 17, weight: .bold))
                    .frame(width: 120)
                    .focused($typing)
                    .onChange(of: askingText) { text in
                        lot.asking = Double(text.replacingOccurrences(of: "$", with: "").replacingOccurrences(of: ",", with: ""))
                    }
            }
            if let asking = lot.asking, asking > 0, market > 0 {
                let ofMarket = Int((asking / market * 100).rounded())
                let ofNet = net > 0 ? Int((asking / net * 100).rounded()) : 0
                VStack(alignment: .leading, spacing: 6) {
                    OfferLine(label: "That's", value: "\(ofMarket)% of market value")
                    OfferLine(label: "And", value: "\(ofNet)% of what you'd get selling it")
                    OfferLine(label: net >= asking ? "You'd come out about" : "You'd be short about",
                              value: money(abs(net - asking)), color: net >= asking ? Theme.value : Theme.bad)
                    Text("Many resellers offer about 50–70% of market value for a lot: that's \(money(market * 0.5, cents: false))–\(money(market * 0.7, cents: false)) here.")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.soft)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } else {
                Text("Type what the seller wants to see how it compares.")
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.soft)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 16).stroke(Theme.line, lineWidth: 1))
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { typing = false }
            }
        }
        .onAppear { askingText = lot.asking.map { String(format: "%.2f", $0) } ?? "" }
        .onChange(of: lot.current.id) { _ in askingText = lot.asking.map { String(format: "%.2f", $0) } ?? "" }
        .id(sellPlace)
    }

    private struct OfferLine: View {
        let label: String
        let value: String
        var color: Color = .white
        var body: some View {
            HStack {
                Text(label).foregroundStyle(Theme.soft)
                Spacer()
                Text(value).fontWeight(.semibold).foregroundStyle(color)
            }
            .font(.system(size: 14))
        }
    }
}

struct TrendTag: View {
    let change: Double?
    let percent: Int
    let label: String

    var body: some View {
        let up = percent >= 0
        HStack(spacing: 3) {
            Image(systemName: percent == 0 ? "arrow.right" : up ? "arrow.up.right" : "arrow.down.right")
            Text("\(percent > 0 ? "+" : "")\(percent)% \(label)")
        }
        .font(.system(size: 11, weight: .bold))
        .padding(.horizontal, 6).padding(.vertical, 2)
        .foregroundStyle(up ? Theme.value : Theme.bad)
        .background(Capsule().fill((up ? Theme.value : Theme.bad).opacity(0.15)))
    }
}

private struct EmptyLot: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("How to scan a lot")
                .font(.system(size: 18, weight: .bold))
            Tip(icon: "viewfinder", text: "Live scan: point the camera at your cards and move slowly. Prices pop up on each card and it adds them for you.")
            Tip(icon: "rectangle.stack.fill", text: "One by one (in Live scan): hold the camera still and swap cards under it. It beeps as each one is added.")
            Tip(icon: "square.grid.3x3.fill", text: "Photos: lay 9 to 20 cards on a plain, dark table with a little space between them, in bright light without glare.")
            Tip(icon: "checkmark.seal.fill", text: "Cards marked Check are ones it wasn't sure about. Tap them to confirm or fix.")
        }
        .padding(16)
        .background(RoundedRectangle(cornerRadius: 16).fill(Theme.panel))
    }

    private struct Tip: View {
        let icon: String
        let text: String
        var body: some View {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: icon).foregroundStyle(Theme.accent).frame(width: 24)
                Text(text).font(.system(size: 15)).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

struct LotRow: View {
    @EnvironmentObject var lot: LotStore
    let stack: CardStack
    let flagAt: Double

    var body: some View {
        let card = stack.first
        let info = lot.info(card)
        let value = lot.value(card)
        let flag = value >= flagAt
        HStack(spacing: 12) {
            ZStack(alignment: .bottomTrailing) {
                LocalImage(url: LotStore.cropURL(card.id))
                    .frame(width: 46, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
                if stack.count > 1 {
                    Text("×\(stack.count)")
                        .font(.system(size: 11, weight: .heavy))
                        .padding(.horizontal, 4).padding(.vertical, 1)
                        .background(Capsule().fill(Theme.accent))
                        .foregroundStyle(Color.black)
                        .offset(x: 6, y: 4)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(info?.name ?? (card.read.name.isEmpty ? "Couldn't read this card" : "\"\(card.read.name)\""))
                    .font(.system(size: 16, weight: .semibold))
                    .lineLimit(1)
                if let info {
                    Text("\(info.set.name) · \(info.number)")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.soft)
                        .lineLimit(1)
                }
                HStack(spacing: 6) {
                    if lot.printingOpen(card) { Tag(text: "Which printing?", color: Theme.warn) }
                    else if let p = card.printing, info?.prices.count ?? 0 > 1 { Tag(text: p, color: Theme.accent) }
                    if let g = card.grade { Tag(text: g.title, color: Theme.gold) }
                    else if card.condition != .nm { Tag(text: card.condition.short, color: Theme.soft) }
                    if info != nil, lot.language(card) == "ja" { Tag(text: "JP", color: Color(hex: 0xff7a9a)) }
                    if card.confidence == .check { Tag(text: "Check", color: Theme.warn) }
                    if card.confidence == .none { Tag(text: "Tap to fix", color: Theme.bad) }
                    if flag { Tag(text: "Pull", color: Theme.gold) }
                    if let t = info?.trend7(card.printing), abs(t) >= 5 { TrendTag(change: nil, percent: t, label: "") }
                }
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text(lot.valuation(card).price == nil ? "–" : money(value * Double(stack.count)))
                    .font(.system(size: 17, weight: .bold))
                    .monospacedDigit()
                    .foregroundStyle(flag ? Theme.gold : Color.white)
                if stack.count > 1, info != nil {
                    Text("\(money(value)) each").font(.system(size: 11)).foregroundStyle(Theme.soft)
                }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(flag ? Theme.gold.opacity(0.1) : Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(flag ? Theme.gold.opacity(0.7) : Theme.line, lineWidth: 1))
    }
}

struct Tag: View {
    let text: String
    let color: Color
    var body: some View {
        Text(text)
            .font(.system(size: 11, weight: .bold))
            .padding(.horizontal, 7)
            .padding(.vertical, 2)
            .foregroundStyle(color)
            .background(Capsule().fill(color.opacity(0.15)))
            .lineLimit(1)
    }
}

/// A picture saved on the phone
struct LocalImage: View {
    let url: URL
    var body: some View {
        if let img = UIImage(contentsOfFile: url.path) {
            Image(uiImage: img).resizable().scaledToFill()
        } else {
            Rectangle().fill(Color.white.opacity(0.06))
        }
    }
}

/// The iPhone camera (for a single photo)
struct CameraPicker: UIViewControllerRepresentable {
    let onPhoto: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    static var available: Bool { UIImagePickerController.isSourceTypeAvailable(.camera) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onPhoto(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) { parent.dismiss() }
    }
}
