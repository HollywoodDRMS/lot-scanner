import SwiftUI

/// A photo you scanned
struct LotPhoto: Identifiable, Codable, Hashable {
    let id: UUID
    let date: Date
    var found: Int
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
}

@MainActor
final class LotStore: ObservableObject {
    @Published private(set) var photos: [LotPhoto] = []
    @Published private(set) var cards: [LotCard] = []
    /// What's happening right now, like "Reading photo 2 of 5…"
    @Published private(set) var working: String?

    private let prices = PriceList.shared
    nonisolated private static var folder: URL {
        let url = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0].appendingPathComponent("lot")
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private var file: URL { LotStore.folder.appendingPathComponent("lot.json") }

    private struct Saved: Codable {
        var photos: [LotPhoto]
        var cards: [LotCard]
    }

    init() {
        if let data = try? Data(contentsOf: file), let saved = try? JSONDecoder().decode(Saved.self, from: data) {
            photos = saved.photos
            cards = saved.cards
        }
    }

    private func save() {
        if let data = try? JSONEncoder().encode(Saved(photos: photos, cards: cards)) {
            try? data.write(to: file, options: .atomic)
        }
    }

    nonisolated static func photoURL(_ id: UUID) -> URL { folder.appendingPathComponent("photo-\(id.uuidString).jpg") }
    nonisolated static func cropURL(_ id: UUID) -> URL { folder.appendingPathComponent("card-\(id.uuidString).jpg") }

    // MARK: Prices

    func info(_ card: LotCard) -> CardInfo? { card.cardID.flatMap { prices.index.card($0) } }

    func value(_ card: LotCard) -> Double { info(card)?.price(card.printing)?.price ?? 0 }

    var total: Double { cards.reduce(0) { $0 + value($1) } }

    // MARK: Scanning

    func add(_ images: [UIImage]) async {
        guard working == nil, !images.isEmpty else { return }
        // the price list loads in the background when the app opens: wait for it (up to 30 seconds)
        var waited = 0
        while !prices.ready && waited < 60 {
            working = "Loading prices…"
            try? await Task.sleep(nanoseconds: 500_000_000)
            waited += 1
        }
        let index = prices.index
        for (n, image) in images.enumerated() {
            working = images.count == 1 ? "Finding cards…" : "Reading photo \(n + 1) of \(images.count)…"
            let photoID = UUID()
            let results: [(FoundCard, MatchResult)] = await Task.detached(priority: .userInitiated) {
                if let small = LotStore.shrink(image, maxSide: 2200), let data = small.jpegData(compressionQuality: 0.8) {
                    try? data.write(to: LotStore.photoURL(photoID))
                }
                return CardReader.read(image).map { found in (found, index.match(found.text)) }
            }.value
            var added: [LotCard] = []
            for (found, match) in results {
                let card = LotCard(id: UUID(), photo: photoID, cardID: match.card?.id,
                                   printing: match.card?.defaultPrinting, confidence: match.confidence,
                                   alternatives: match.alternatives.map(\.id), read: found.text,
                                   corners: found.corners, date: Date())
                if let small = LotStore.shrink(found.crop, maxSide: 520), let data = small.jpegData(compressionQuality: 0.8) {
                    try? data.write(to: LotStore.cropURL(card.id))
                }
                added.append(card)
            }
            photos.append(LotPhoto(id: photoID, date: Date(), found: added.count))
            cards.append(contentsOf: added)
            save()
        }
        working = nil
    }

    nonisolated static func shrink(_ image: UIImage, maxSide: CGFloat) -> UIImage? {
        guard let cg = CardReader.upright(image, maxSide: maxSide) else { return nil }
        return UIImage(cgImage: cg)
    }

    // MARK: Fixing cards by hand

    func setCard(_ id: UUID, to info: CardInfo) {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[i].cardID = info.id
        cards[i].printing = info.defaultPrinting
        cards[i].confidence = .sure
        save()
    }

    func setPrinting(_ id: UUID, _ printing: String) {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[i].printing = printing
        save()
    }

    func markRight(_ id: UUID) {
        guard let i = cards.firstIndex(where: { $0.id == id }) else { return }
        cards[i].confidence = .sure
        save()
    }

    func remove(_ id: UUID) {
        cards.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: LotStore.cropURL(id))
        save()
    }

    func removePhoto(_ id: UUID) {
        for c in cards where c.photo == id { try? FileManager.default.removeItem(at: LotStore.cropURL(c.id)) }
        cards.removeAll { $0.photo == id }
        photos.removeAll { $0.id == id }
        try? FileManager.default.removeItem(at: LotStore.photoURL(id))
        save()
    }

    func startOver() {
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
        startOver()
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
                    "readHP": c.read.hp, "confidence": c.confidence.rawValue,
                    "name": i?.name ?? "", "number": i?.number ?? "", "set": i?.set.name ?? "", "id": i?.id ?? 0,
                    "price": value(c), "lines": c.read.lines,
                ])
            }
        }
        if let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted]) {
            try? data.write(to: docs.appendingPathComponent("test-results.json"))
        }
    }
}
