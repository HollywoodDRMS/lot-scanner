import SwiftUI

/// A photo you scanned (or a live camera session)
struct LotPhoto: Identifiable, Codable, Hashable {
    let id: UUID
    let date: Date
    var found: Int
    /// "photo" or "live"
    var kind: String = "photo"
}

/// One card found in a photo
struct LotCard: Identifiable, Codable {
    let id: UUID
    let photo: UUID
    var cardID: Int?
    var printing: String?
    var confidence: MatchConfidence
    var alternatives: [Int]
    let read: CardText
    /// Where it is in the photo (0 to 1, top-left origin)
    let corners: [CGPoint]
    let date: Date
    var condition: Condition = .nm
    var centering: Centering?
    /// Picture matching picked or confirmed this version
    var pictureChecked = false

    // Added in version 2. All optional, so lots saved by older versions still open.
    /// How likely the match is right (0 to 1), and the same for each of `alternatives`
    var chance: Double?
    var chances: [Double]?
    /// "en" or "ja": the language printed on the card itself
    var language: String?
    /// You picked the printing (or there's only one), so the price is for the right one
    var printingPicked: Bool?
    var grade: Grade?
    /// What you paid, and when
    var paid: Double?
    var bought: Date?
    /// You confirmed or corrected this card, for the accuracy count
    var checkedByYou: Bool?
    /// What the scanner said at first, when you corrected it
    var firstGuess: Int?
    /// Glare, blur, a finger... and what it hides
    var problems: PhotoProblems?
}

/// One saved lot in the list of lots
struct LotSummary: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    let created: Date
    var cards: Int
    var value: Double
}

/// Copies of the same card (same version, printing and condition), shown as one row
struct CardStack: Identifiable {
    let cards: [LotCard]
    var id: UUID { cards[0].id }
    var first: LotCard { cards[0] }
    var count: Int { cards.count }
}

@MainActor
final class LotStore: ObservableObject {
    @Published private(set) var lots: [LotSummary] = []
    @Published private(set) var current: LotSummary
    @Published private(set) var photos: [LotPhoto] = []
    @Published private(set) var cards: [LotCard] = []
    /// What the seller wants for this lot (for the offer calculator)
    @Published var asking: Double? { didSet { save() } }
    /// What's happening right now, like "Reading photo 2 of 5…"
    @Published private(set) var working: String?

    private let prices = PriceList.shared
    private let quotes = QuoteStore.shared
    /// What the scanner weighed up for each card (for the test report)
    private var weighed: [UUID: [Candidate]] = [:]
    /// The saved file couldn't be read: never write over it
    private var unreadable = false
    /// True while a lot is being read from the phone (so it isn't saved half-loaded)
    private var loading = false

    nonisolated private static var root: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("lots")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    nonisolated private static func folder(_ lot: UUID) -> URL {
        let url = root.appendingPathComponent(lot.uuidString)
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    /// Pictures live in one shared folder (file names are unique), so they never need moving
    nonisolated private static var pictures: URL {
        let url = root.appendingPathComponent("pictures")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    nonisolated static func photoURL(_ id: UUID) -> URL { pictures.appendingPathComponent("photo-\(id.uuidString).jpg") }
    nonisolated static func cropURL(_ id: UUID) -> URL { pictures.appendingPathComponent("card-\(id.uuidString).jpg") }

    private struct Saved: Codable {
        var photos: [LotPhoto]
        var cards: [LotCard]
        var asking: Double?
    }

    private struct Index: Codable {
        var lots: [LotSummary]
        var current: UUID
    }

    init() {
        let indexFile = LotStore.root.appendingPathComponent("index.json")
        if let data = try? Data(contentsOf: indexFile), let index = try? JSONDecoder().decode(Index.self, from: data),
           let now = index.lots.first(where: { $0.id == index.current }) {
            lots = index.lots
            current = now
        } else {
            let first = LotSummary(id: UUID(), name: LotStore.defaultName(), created: Date(), cards: 0, value: 0)
            lots = [first]
            current = first
        }
        load()
    }

    static func defaultName() -> String {
        "Lot " + Date().formatted(.dateTime.month(.abbreviated).day())
    }

    private func load() {
        loading = true
        defer { loading = false }
        let file = LotStore.folder(current.id).appendingPathComponent("lot.json")
        unreadable = false
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            photos = saved.photos
            cards = saved.cards
            asking = saved.asking
            // keep the lot as version 1 left it, just in case
            let backup = LotStore.folder(current.id).appendingPathComponent("lot-before-v2.json")
            if !FileManager.default.fileExists(atPath: backup.path) { try? data.write(to: backup) }
        } else {
            unreadable = FileManager.default.fileExists(atPath: file.path)
            photos = []
            cards = []
            asking = nil
        }
    }

    private func save() {
        guard !loading else { return }
        if unreadable {
            // set the unreadable file aside instead of losing it
            let old = LotStore.folder(current.id).appendingPathComponent("lot.json")
            try? FileManager.default.moveItem(at: old, to: LotStore.folder(current.id).appendingPathComponent("lot-unreadable-\(Int(Date().timeIntervalSince1970)).json"))
            unreadable = false
        }
        let file = LotStore.folder(current.id).appendingPathComponent("lot.json")
        if let data = try? JSONEncoder().encode(Saved(photos: photos, cards: cards, asking: asking)) {
            try? data.write(to: file, options: .atomic)
        }
        // keep the list of lots up to date
        current.cards = cards.count
        if prices.ready { current.value = total }
        if let i = lots.firstIndex(where: { $0.id == current.id }) { lots[i] = current }
        if let data = try? JSONEncoder().encode(Index(lots: lots, current: current.id)) {
            try? data.write(to: LotStore.root.appendingPathComponent("index.json"), options: .atomic)
        }
    }

    // MARK: Lots

    func newLot(name: String? = nil) {
        let lot = LotSummary(id: UUID(), name: name ?? LotStore.defaultName(), created: Date(), cards: 0, value: 0)
        lots.insert(lot, at: 0)
        current = lot
        load()
        save()
    }

    func open(_ id: UUID) {
        guard let lot = lots.first(where: { $0.id == id }), lot.id != current.id else { return }
        current = lot
        load()
        save()
    }

    func rename(_ id: UUID, to name: String) {
        let clean = name.trimmingCharacters(in: .whitespaces)
        guard !clean.isEmpty, let i = lots.firstIndex(where: { $0.id == id }) else { return }
        lots[i].name = clean
        if current.id == id { current.name = clean }
        save()
    }

    func delete(_ id: UUID) {
        let file = LotStore.folder(id).appendingPathComponent("lot.json")
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            for c in saved.cards { try? FileManager.default.removeItem(at: LotStore.cropURL(c.id)) }
            for p in saved.photos { try? FileManager.default.removeItem(at: LotStore.photoURL(p.id)) }
        }
        try? FileManager.default.removeItem(at: LotStore.folder(id))
        lots.removeAll { $0.id == id }
        if lots.isEmpty {
            newLot()
        } else if current.id == id, let next = lots.first {
            current = next
            load()
            save()
        } else {
            save()
        }
    }

    // MARK: Prices

    func info(_ card: LotCard) -> CardInfo? { card.cardID.flatMap { prices.index.card($0) } }

    /// "ja" or "en": what's printed on the card, or the list's language when it wasn't read
    func language(_ card: LotCard) -> String { card.language ?? info(card)?.set.lang ?? "en" }

    /// The list has this card in the same language, so its price is for this card
    private func rightLanguage(_ card: LotCard, _ info: CardInfo) -> Bool { language(card) == info.set.lang }

    /// Near Mint price for the chosen printing (0 when there isn't one for this card's language)
    func nearMint(_ card: LotCard) -> Double {
        guard let info = info(card) else { return 0 }
        let words = language(card) == "ja" ? "Japanese" : "English"
        if let q = quotes.raw(info.id, condition: .nm, printing: card.printing ?? info.defaultPrinting, language: words), q.status == .current {
            return q.price
        }
        return rightLanguage(card, info) ? info.price(card.printing)?.price ?? 0 : 0
    }

    /// Everything "same version" means: card, printing, language, and condition or grade. Sales are kept by this.
    func saleKey(_ card: LotCard) -> String {
        [String(card.cardID ?? 0), card.printing ?? info(card)?.defaultPrinting ?? "", language(card), card.grade?.title ?? card.condition.rawValue]
            .joined(separator: "|")
    }

    private static let mediumDay: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .medium
        return f
    }()

    /// What the card is worth, and where that number comes from
    func valuation(_ card: LotCard) -> Valuation {
        guard let info = info(card) else { return .unknown("Pick the right card first.") }
        let lang = language(card), words = lang == "ja" ? "Japanese" : "English"
        let printing = card.printing ?? info.defaultPrinting
        func said(_ d: Date?) -> String { d.map { LotStore.mediumDay.string(from: $0) } ?? "" }
        let mine = SaleStats(SalesStore.shared.sales[saleKey(card)] ?? [])

        if let grade = card.grade {
            if let q = quotes.graded(info.id, grade, printing: printing, language: words) {
                let n = q.sales90.map { " from \($0) sale\($0 == 1 ? "" : "s") in 90 days" } ?? ""
                return Valuation(price: q.price, basis: q.status == .current ? .market : .old, source: q.source, updated: said(q.updated),
                                 words: q.status == .current ? "\(grade.title) sold price\(n)." : "The last known \(grade.title) price. It hasn't sold lately.")
            }
            if let mine {
                return Valuation(price: mine.typical, basis: .yourSales, source: "Sales you added", updated: said(mine.latest.date),
                                 words: "The middle of \(mine.count) \(grade.title) sale\(mine.count == 1 ? "" : "s") you added.")
            }
            return .unknown("No \(grade.title) price yet. Add sold prices below, or a JustTCG key in Settings.")
        }
        if let q = quotes.raw(info.id, condition: card.condition, printing: printing, language: words), q.status == .current {
            return Valuation(price: q.price, basis: .market, source: q.source, updated: said(q.updated),
                             words: "Market price for \(words) \(card.condition.title) copies.")
        }
        if let mine, mine.count >= 3 {
            return Valuation(price: mine.typical, basis: .yourSales, source: "Sales you added", updated: said(mine.latest.date),
                             words: "The middle of \(mine.count) sales you added.")
        }
        guard rightLanguage(card, info) else {
            return .unknown("This is a \(words) card and there's no \(words) price for it. The \(info.set.japanese ? "Japanese" : "English") one isn't the same thing.")
        }
        guard let p = info.price(printing), p.price > 0 else { return .unknown("TCGplayer has no price for this card.") }
        if card.condition == .nm {
            return Valuation(price: p.price, basis: p.estimate ? .listing : .market, source: "TCGplayer", updated: prices.updated,
                             words: p.estimate ? "The cheapest listing. There are no recent sales, so it could sell for much less." : "Market price for Near Mint copies.")
        }
        return Valuation(price: p.price * card.condition.share, basis: .estimate, source: "TCGplayer", updated: prices.updated,
                         words: "An estimate: about \(Int(card.condition.share * 100))% of the Near Mint price, not a real \(card.condition.title) price.")
    }

    /// Price for its condition or grade (0 when unknown)
    func value(_ card: LotCard) -> Double { valuation(card).price ?? 0 }

    /// The printing changes the price and nobody has said which one it is
    func printingOpen(_ card: LotCard) -> Bool {
        guard card.printingPicked != true, let info = info(card), info.prices.count > 1 else { return false }
        let p = info.prices.map(\.price)
        guard let low = p.min(), let high = p.max() else { return false }
        return high - low >= 0.5 && high > low * 1.1
    }

    /// Someone should look at this card: not sure which one it is, or which printing
    func needsLook(_ card: LotCard) -> Bool { card.confidence != .sure || printingOpen(card) }

    /// About what you'd keep after selling it (or its bulk price)
    func net(_ card: LotCard) -> Double {
        guard card.cardID != nil else { return 0 }
        let v = value(card)
        return v > 0 ? Sell.net(v, rarity: info(card)?.rarity ?? "") : 0
    }

    var total: Double { cards.reduce(0) { $0 + value($1) } }
    var netTotal: Double { cards.reduce(0) { $0 + net($1) } }

    /// About what the lot was worth 7 days ago (from each card's price trend)
    var totalWeekAgo: Double? {
        var then = 0.0, known = false
        for c in cards {
            let v = value(c)
            if let t = info(c)?.trend7(c.printing), t > -100 {
                then += v / (1 + Double(t) / 100)
                known = true
            } else {
                then += v
            }
        }
        return known ? then : nil
    }

    /// Copies of the same card stacked into one row
    func stacks(_ list: [LotCard]) -> [CardStack] {
        var order: [String] = []
        var groups: [String: [LotCard]] = [:]
        for c in list {
            let key = c.cardID.map { "\($0)|\(c.printing ?? "")|\(language(c))|\(c.grade?.title ?? c.condition.rawValue)|\(printingOpen(c))" } ?? c.id.uuidString
            if groups[key] == nil { order.append(key) }
            groups[key, default: []].append(c)
        }
        return order.compactMap { groups[$0].map { CardStack(cards: $0) } }
    }

    // MARK: Scanning

    private func waitForPrices() async {
        var waited = 0
        while !prices.ready && waited < 60 {
            working = "Loading prices…"
            try? await Task.sleep(nanoseconds: 500_000_000)
            waited += 1
        }
    }

    func add(_ images: [UIImage]) async {
        guard working == nil, !images.isEmpty else { return }
        await waitForPrices()
        let index = prices.index
        for (n, image) in images.enumerated() {
            working = images.count == 1 ? "Finding cards…" : "Reading photo \(n + 1) of \(images.count)…"
            let photoID = UUID()
            let found: [FoundCard] = await Task.detached(priority: .userInitiated) {
                if let small = LotStore.shrink(image, maxSide: 2200), let data = small.jpegData(compressionQuality: 0.8) {
                    try? data.write(to: LotStore.photoURL(photoID))
                }
                return CardReader.read(image, index: index)
            }.value
            let cardsHere = found.map { keep($0, photo: photoID) }
            photos.append(LotPhoto(id: photoID, date: Date(), found: cardsHere.count))
            cards.append(contentsOf: cardsHere)
            save()
        }
        working = nil
    }

    /// Saves a card found by the camera or in a photo
    @discardableResult
    func keep(_ found: FoundCard, photo: UUID, append: Bool = false) -> LotCard {
        let match = found.match
        // not enough to go on: offer the likeliest cards, but don't pick one
        let picked = match.confidence == .none ? nil : match.card
        var options = match.alternatives, chances = match.alternativeChances
        if picked == nil, let c = match.card {
            options.insert(c, at: 0)
            chances.insert(match.chance, at: 0)
        }
        var card = LotCard(id: UUID(), photo: photo, cardID: picked?.id, printing: picked?.defaultPrinting, confidence: match.confidence,
                           alternatives: options.map(\.id), read: found.text,
                           corners: found.corners, date: Date(), condition: .nm, centering: found.centering)
        card.chance = match.chance
        card.chances = chances
        card.problems = found.problems
        // One Piece cards look the same in both languages, so go by the writing on the card
        if found.text.japanese { card.language = "ja" } else if let picked { card.language = picked.set.lang }
        if found.text.firstEdition == true, let first = picked?.prices.first(where: { $0.printing.hasPrefix("1st Edition") }) {
            card.printing = first.printing
        }
        card.printingPicked = (picked?.prices.count ?? 0) <= 1
        weighed[card.id] = match.candidates
        if let small = LotStore.shrink(found.crop, maxSide: 520), let data = small.jpegData(compressionQuality: 0.8) {
            try? data.write(to: LotStore.cropURL(card.id))
        }
        if append {
            cards.append(card)
            save()
        }
        return card
    }

    /// Live scan: one "photo" entry holds every card the camera added in a session
    func startLiveSession() -> UUID {
        let id = UUID()
        photos.append(LotPhoto(id: id, date: Date(), found: 0, kind: "live"))
        save()
        return id
    }

    func endLiveSession(_ id: UUID) {
        let count = cards.filter { $0.photo == id }.count
        if count == 0 {
            photos.removeAll { $0.id == id }
        } else if let i = photos.firstIndex(where: { $0.id == id }) {
            photos[i].found = count
        }
        save()
    }

    nonisolated static func shrink(_ image: UIImage, maxSide: CGFloat) -> UIImage? {
        guard let cg = CardReader.upright(image, maxSide: maxSide) else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: Fixing cards by hand (each change applies to every copy in the stack)

    func setCard(_ ids: [UUID], to info: CardInfo) {
        for id in ids {
            guard let i = cards.firstIndex(where: { $0.id == id }) else { continue }
            if cards[i].checkedByYou != true, cards[i].cardID != info.id { cards[i].firstGuess = cards[i].cardID ?? 0 }
            // the old match becomes one of the other choices
            if let old = cards[i].cardID, old != info.id, !cards[i].alternatives.contains(old) {
                cards[i].alternatives.insert(old, at: 0)
                cards[i].chances?.insert(cards[i].chance ?? 0, at: 0)
            }
            if let k = cards[i].alternatives.firstIndex(of: info.id) {
                cards[i].alternatives.remove(at: k)
                if let n = cards[i].chances?.count, k < n { cards[i].chances?.remove(at: k) }
            }
            cards[i].cardID = info.id
            cards[i].printing = info.defaultPrinting
            cards[i].printingPicked = info.prices.count <= 1
            cards[i].confidence = .sure
            cards[i].chance = nil
            cards[i].checkedByYou = true
            if info.set.game == .pokemon { cards[i].language = info.set.lang }
        }
        save()
    }

    /// Changes something about every copy in the stack
    func change(_ ids: [UUID], _ edit: (inout LotCard) -> Void) {
        for id in ids { if let i = cards.firstIndex(where: { $0.id == id }) { edit(&cards[i]) } }
        save()
    }

    func setPrinting(_ ids: [UUID], _ printing: String) {
        change(ids) { $0.printing = printing; $0.printingPicked = true }
    }

    func setCondition(_ ids: [UUID], _ condition: Condition) {
        for id in ids { if let i = cards.firstIndex(where: { $0.id == id }) { cards[i].condition = condition } }
        save()
    }

    /// Every card in the lot at once ("most of these are Lightly Played")
    func setConditionForAll(_ condition: Condition) {
        for i in cards.indices { cards[i].condition = condition }
        save()
    }

    func markRight(_ ids: [UUID]) {
        change(ids) { $0.confidence = .sure; $0.checkedByYou = true }
    }

    func remove(_ id: UUID) {
        cards.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: LotStore.cropURL(id))
        for i in photos.indices { photos[i].found = cards.filter { $0.photo == photos[i].id }.count }
        save()
    }

    func removePhoto(_ id: UUID) {
        for c in cards where c.photo == id { try? FileManager.default.removeItem(at: LotStore.cropURL(c.id)) }
        cards.removeAll { $0.photo == id }
        photos.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: LotStore.photoURL(id))
        save()
    }

    func clearLot() {
        for p in photos { removePhoto(p.id) }
        photos = []
        cards = []
        save()
    }

    // MARK: Everything, in every lot

    /// Every card in every lot, with the lot's name
    func everything() -> [(lot: String, card: LotCard)] {
        lots.flatMap { l -> [(lot: String, card: LotCard)] in
            if l.id == current.id { return cards.map { (l.name, $0) } }
            let file = LotStore.folder(l.id).appendingPathComponent("lot.json")
            guard let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) else { return [] }
            return saved.cards.map { (l.name, $0) }
        }
    }

    nonisolated private static var historyFile: URL { root.appendingPathComponent("value-history.json") }

    /// What all your lots were worth each day you opened the app
    var valueHistory: [PriceDay] {
        guard let data = try? Data(contentsOf: LotStore.historyFile), let days = try? JSONDecoder().decode([PriceDay].self, from: data) else { return [] }
        return days
    }

    /// Notes today's total (once prices are loaded)
    func noteValue() {
        guard prices.ready else { return }
        let total = everything().reduce(0) { $0 + value($1.card) }
        guard total > 0 else { return }
        var days = valueHistory
        let today = Calendar.current.startOfDay(for: Date())
        days.removeAll { Calendar.current.isDate($0.day, inSameDayAs: today) }
        days.append(PriceDay(day: today, price: total))
        if let data = try? JSONEncoder().encode(days) { try? data.write(to: LotStore.historyFile, options: .atomic) }
    }

    /// A spreadsheet file with every card
    func exportCSV() -> URL? {
        func cell(_ s: String) -> String {
            // a leading = + - @ could be read as a formula by a spreadsheet
            let safe = s.first.map { "=+-@".contains($0) } == true ? "'" + s : s
            return safe.contains(where: { ",\"\n".contains($0) }) ? "\"" + safe.replacingOccurrences(of: "\"", with: "\"\"") + "\"" : safe
        }
        func amount(_ v: Double?) -> String { v.map { String(format: "%.2f", $0) } ?? "" }
        let day = DateFormatter()
        day.dateFormat = "yyyy-MM-dd"
        var rows = ["Lot,Game,Card,Set,Number,Language,Printing,Condition or grade,Value (USD),Where the value comes from,Paid (USD),Bought,Profit or loss (USD),Scanner sure?,TCGplayer id"]
        for (name, c) in everything() {
            let i = info(c), v = valuation(c)
            rows.append([
                cell(name), cell(i?.set.game.title ?? ""), cell(i?.name ?? "Unknown: \(c.read.name)"), cell(i?.set.name ?? ""), cell(i?.number ?? ""),
                language(c) == "ja" ? "Japanese" : "English", cell(printingOpen(c) ? "Not picked yet" : c.printing ?? ""),
                cell(c.grade?.title ?? c.condition.title), amount(v.price), cell("\(v.source) - \(v.words)"), amount(c.paid),
                c.bought.map { day.string(from: $0) } ?? "", amount(v.price.flatMap { p in c.paid.map { p - $0 } }),
                needsLook(c) ? "No" : "Yes", i.map { String($0.id) } ?? "",
            ].joined(separator: ","))
        }
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("Lot Scanner \(day.string(from: Date())).csv")
        // the mark at the start makes Excel read é and Japanese letters properly
        guard (try? ("\u{FEFF}" + rows.joined(separator: "\r\n")).write(to: url, atomically: true, encoding: .utf8)) != nil else { return nil }
        return url
    }

    // MARK: Screenshot step

    /// "-testLot 1": scans the test photos put in Documents/TestLots, then writes what it found to test-results.json
    func runTestIfAsked() async {
        guard UserDefaults.standard.bool(forKey: "testLot") else { return }
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let folder = docs.appendingPathComponent("TestLots")
        let names = ((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? [])
            .filter { $0.hasSuffix(".jpg") }.sorted()
        guard !names.isEmpty else { return }
        newLot(name: "Test lot")
        var report: [[String: Any]] = []
        for name in names {
            guard let image = UIImage(contentsOfFile: folder.appendingPathComponent(name).path) else { continue }
            try? "\(report.count) cards, now \(name)\n".write(to: docs.appendingPathComponent("test-progress.txt"), atomically: true, encoding: .utf8)
            let started = Date()
            let before = cards.count
            await add([image])
            for c in cards[before...] {
                let i = info(c)
                // what every likely card scored, for fitting the weights (tools/vision/fit.py)
                let options: [[String: Any]] = (weighed[c.id] ?? []).map { w in
                    ["id": w.card.id, "score": w.score, "chance": w.chance, "picture": w.signals.picture, "likeness": w.signals.likeness,
                     "hasPicture": w.signals.hasPicture, "number": w.signals.number, "name": w.signals.name, "hp": w.signals.hp,
                     "set": w.signals.set, "language": w.signals.language, "year": w.signals.year, "special": w.signals.special, "stamp": w.signals.stamp]
                }
                report.append([
                    "options": options, "chance": c.chance ?? 0, "language": language(c), "printingOpen": printingOpen(c),
                    "readNumbers": (c.read.numbers ?? []).map(\.printed), "year": c.read.year ?? 0,
                    "glareOn": (c.problems?.glareOn ?? []).map(\.rawValue), "coveredOn": (c.problems?.coveredOn ?? []).map(\.rawValue),
                    "spots": c.problems?.spots ?? [], "blurry": c.problems?.blurry ?? false, "dark": c.problems?.dark ?? false, "cutOff": c.problems?.cutOff ?? false,
                    "corners": c.corners.map { [Double($0.x), Double($0.y)] },
                    "photo": name, "seconds": Date().timeIntervalSince(started),
                    "readName": c.read.name, "readNumber": c.read.number?.printed ?? "", "readCode": c.read.setCode ?? "",
                    "readHP": c.read.hp, "japanese": c.read.japanese, "confidence": c.confidence.rawValue,
                    "centering": c.centering.map { "\($0.leftRightWords) \($0.topBottomWords)" } ?? "",
                    "name": i?.name ?? "", "number": i?.number ?? "", "set": i?.set.name ?? "", "id": i?.id ?? 0,
                    "price": value(c), "lines": c.read.lines,
                ])
            }
            if cards.count == before {
                report.append(["photo": name, "seconds": Date().timeIntervalSince(started), "options": [[String: Any]](), "chance": 0, "language": "",
                               "confidence": "none", "name": "", "number": "", "set": "", "id": 0, "readName": "", "readNumbers": [String]()])
            }
            // saved after every photo, so a test that runs out of time still counts
            if let data = try? JSONSerialization.data(withJSONObject: report) {
                try? data.write(to: docs.appendingPathComponent("test-results.json"), options: .atomic)
            }
        }
        try? Stopwatch.report.write(to: docs.appendingPathComponent("test-times.txt"), atomically: true, encoding: .utf8)
        try? "\(names.count) photos".write(to: docs.appendingPathComponent("test-done.txt"), atomically: true, encoding: .utf8)
        if UserDefaults.standard.bool(forKey: "testAsking") { asking = (total * 0.55).rounded() }
    }
}
