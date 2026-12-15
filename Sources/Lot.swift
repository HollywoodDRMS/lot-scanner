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
    /// How picture matching went for each card (for the test report)
    private var pictureNotes: [UUID: String] = [:]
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
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            photos = saved.photos
            cards = saved.cards
            asking = saved.asking
        } else {
            photos = []
            cards = []
            asking = nil
        }
    }

    private func save() {
        guard !loading else { return }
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

    /// Near Mint price for the chosen printing
    func nearMint(_ card: LotCard) -> Double { info(card)?.price(card.printing)?.price ?? 0 }

    /// Price for its condition
    func value(_ card: LotCard) -> Double { nearMint(card) * card.condition.share }

    /// About what you'd keep after selling it (or its bulk price)
    func net(_ card: LotCard) -> Double {
        guard card.cardID != nil else { return 0 }
        return Sell.net(value(card), rarity: info(card)?.rarity ?? "")
    }

    var total: Double { cards.reduce(0) { $0 + value($1) } }
    var netTotal: Double { cards.reduce(0) { $0 + net($1) } }

    /// About what the lot was worth 7 days ago (from each card's price trend)
    var totalWeekAgo: Double? {
        var then = 0.0, known = false
        for c in cards {
            let v = value(c)
            if let t = info(c)?.trend7, t > -100 {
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
            let key = c.cardID.map { "\($0)|\(c.printing ?? "")|\(c.condition.rawValue)" } ?? c.id.uuidString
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
        var added: [LotCard] = []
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
            added.append(contentsOf: cardsHere)
            save()
        }
        working = nil
        await checkPictures(added)
    }

    /// Saves a card found by the camera or in a photo
    @discardableResult
    func keep(_ found: FoundCard, photo: UUID, append: Bool = false) -> LotCard {
        let card = LotCard(id: UUID(), photo: photo, cardID: found.match.card?.id,
                           printing: found.match.card?.defaultPrinting, confidence: found.match.confidence,
                           alternatives: found.match.alternatives.map(\.id), read: found.text,
                           corners: found.corners, date: Date(), condition: .nm, centering: found.centering)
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
        let fresh = cards.filter { $0.photo == id }
        Task { await checkPictures(fresh) }
    }

    nonisolated static func shrink(_ image: UIImage, maxSide: CGFloat) -> UIImage? {
        guard let cg = CardReader.upright(image, maxSide: maxSide) else { return nil }
        return UIImage(cgImage: cg)
    }

    /// Picture matching: for cards with look-alike versions, compare the artwork to pick the right one
    func checkPictures(_ list: [LotCard]) async {
        let todo = list.filter { !$0.alternatives.isEmpty && $0.cardID != nil }
        guard !todo.isEmpty else { return }
        for (n, card) in todo.enumerated() {
            working = "Comparing pictures \(n + 1) of \(todo.count)…"
            guard let current = info(card), let photo = UIImage(contentsOfFile: LotStore.cropURL(card.id).path) else { continue }
            let options = [current] + card.alternatives.compactMap { prices.index.card($0) }
            let (result, note) = await PictureMatcher.shared.pick(photo: photo, from: options)
            pictureNotes[card.id] = note
            guard let verdict = result, let i = cards.firstIndex(where: { $0.id == card.id }) else { continue }
            if verdict.best.id != current.id && verdict.clear {
                cards[i].cardID = verdict.best.id
                cards[i].printing = verdict.best.defaultPrinting
                cards[i].alternatives = options.filter { $0.id != verdict.best.id }.map(\.id)
            }
            if verdict.clear {
                cards[i].pictureChecked = true
                if cards[i].confidence == .check { cards[i].confidence = .sure }
            }
        }
        working = nil
        save()
    }

    // MARK: Fixing cards by hand (each change applies to every copy in the stack)

    func setCard(_ ids: [UUID], to info: CardInfo) {
        for id in ids {
            guard let i = cards.firstIndex(where: { $0.id == id }) else { continue }
            cards[i].cardID = info.id
            cards[i].printing = info.defaultPrinting
            cards[i].confidence = .sure
        }
        save()
    }

    func setPrinting(_ ids: [UUID], _ printing: String) {
        for id in ids { if let i = cards.firstIndex(where: { $0.id == id }) { cards[i].printing = printing } }
        save()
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
        for id in ids { if let i = cards.firstIndex(where: { $0.id == id }) { cards[i].confidence = .sure } }
        save()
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
            let started = Date()
            let before = cards.count
            await add([image])
            for c in cards[before...] {
                let i = info(c)
                report.append([
                    "photo": name, "seconds": Date().timeIntervalSince(started),
                    "readName": c.read.name, "readNumber": c.read.number?.printed ?? "", "readCode": c.read.setCode ?? "",
                    "readHP": c.read.hp, "japanese": c.read.japanese, "confidence": c.confidence.rawValue,
                    "picture": c.pictureChecked, "pictureNote": pictureNotes[c.id] ?? "",
                    "centering": c.centering.map { "\($0.leftRightWords) \($0.topBottomWords)" } ?? "",
                    "name": i?.name ?? "", "number": i?.number ?? "", "set": i?.set.name ?? "", "id": i?.id ?? 0,
                    "price": value(c), "lines": c.read.lines,
                ])
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) {
            try? data.write(to: docs.appendingPathComponent("test-results.json"))
        }
        if UserDefaults.standard.bool(forKey: "testAsking") { asking = (total * 0.55).rounded() }
    }
}
