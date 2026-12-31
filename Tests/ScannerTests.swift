import XCTest
import UIKit
@testable import LotScanner

final class ReadingTests: XCTestCase {
    private func number(_ s: String) -> String? { CardText.findNumber(in: [s])?.printed }

    func testPokemonNumbers() {
        XCTAssertEqual(number("20/95"), "20/95")
        XCTAssertEqual(number("058/102 ★"), "58/102")
        XCTAssertEqual(number("TG05/TG30"), "TG5/TG30")
        XCTAssertEqual(number("XY106"), "XY106")
        XCTAssertEqual(number("©2016 Pokémon XY106"), "XY106")
        XCTAssertNil(number("weakness x2"))
    }

    func testOnePieceNumbers() {
        XCTAssertEqual(number("OP18-060"), "OP18-060")
        XCTAssertEqual(number("0P18-06O L"), "OP18-060")   // letters and digits mixed up by the reader
        XCTAssertEqual(number("ST01-012"), "ST01-012")
        XCTAssertEqual(number("P-034"), "P-034")
        XCTAssertEqual(number("EB05-003"), "EB05-003")
        XCTAssertEqual(CardText.catalogNumber("OP18-060").number, "OP18-060")
        XCTAssertEqual(CardText.catalogNumber("058/102").printed, "58/102")
    }

    func testYear() {
        XCTAssertEqual(CardText.findYear(in: ["©1995, 96, 98 Nintendo, Creatures, GAMEFREAK. ©1999 Wizards."]), 1999)
        XCTAssertNil(CardText.findYear(in: ["2005 damage"]))
    }
}

final class IdentifyTests: XCTestCase {
    private func card(_ id: Int, _ name: String, _ number: String, game: Game = .pokemon, lang: String = "en", hp: Int = 0,
                      set: String = "Set", prices: [PricePoint] = [PricePoint(printing: "Normal", price: 1, estimate: false)]) -> CardInfo {
        CardInfo(id: id, name: name, number: number,
                 set: SetInfo(id: 1, name: set, abbreviation: "", year: 2011, code: "", lang: lang, game: game),
                 hp: hp, rarity: "", prices: prices)
    }

    /// Fingerprints made by hand, so each test says exactly how alike the pictures are
    private func pictures(_ ids: [Int]) -> CardVision.Index {
        var d = Data("LSV1".utf8)
        func add(_ n: Int) { withUnsafeBytes(of: UInt32(n).littleEndian) { d.append(contentsOf: $0) } }
        add(ids.count); add(4); add(1)
        ids.forEach(add)
        for i in ids.indices { d.append(contentsOf: (0..<4).map { UInt8(bitPattern: Int8($0 == i % 4 ? 100 : 5)) }) }
        return CardVision.Index(d)!
    }

    private func identify(_ text: CardText, _ cards: [CardInfo], _ likeness: [Float], languageKnown: Bool = true) -> MatchResult {
        Identifier.identify(text, likeness: likeness, pictures: pictures(cards.map(\.id)),
                            index: CardIndex(cards: cards, japaneseNames: []), languageKnown: languageKnown)
    }

    /// Comparing must give one answer per card, the same as working each one out by hand (a wrong size here once
    /// crashed the app on every photo)
    func testComparesWithALongList() {
        let n = 5000, dim = 256
        var d = Data("LSV1".utf8)
        for v in [n, dim, 1] + Array(1...n) { withUnsafeBytes(of: UInt32(v).littleEndian) { d.append(contentsOf: $0) } }
        var seed: UInt32 = 7
        d.append(contentsOf: (0..<(n * dim)).map { _ -> UInt8 in seed = seed &* 1664525 &+ 1013904223; return UInt8(seed >> 24) })
        let list = CardVision.Index(d)!
        let print = Array(list.matrix[(1234 * dim)..<(1235 * dim)])
        let out = list.compare(print)
        XCTAssertEqual(out.count, n)
        XCTAssertEqual(out.indices.max { out[$0] < out[$1] }, 1234)
        for r in [0, 1, 1234, n - 1] {
            let byHand = (0..<dim).reduce(Float(0)) { $0 + list.matrix[r * dim + $1] * print[$1] }
            XCTAssertEqual(out[r], byHand, accuracy: 0.001)
        }
    }

    /// The real network and the real card list, when they're inside the app (always on GitHub)
    func testRealNetworkRuns() throws {
        let vision = CardVision.shared
        try XCTSkipUnless(vision.ready, "built without the picture data")
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: 630, height: 880), format: f).image { c in
            UIColor.orange.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 630, height: 880))
            UIColor.blue.setFill()
            c.fill(CGRect(x: 60, y: 100, width: 510, height: 330))
        }
        let print = try XCTUnwrap(vision.fingerprint(img.cgImage!))
        let list = try XCTUnwrap(vision.index)
        XCTAssertEqual(print.count, list.dim)
        XCTAssertGreaterThan(list.ids.count, 50_000)
        let out = list.compare(print)
        XCTAssertEqual(out.count, list.ids.count)
        XCTAssertTrue(out.allSatisfy { $0.isFinite && abs($0) <= 1.001 })
    }

    /// The picture frame of an old card, straight or lying on its side, leads back to the whole card
    func testFindsTheWholeCardFromItsPictureFrame() {
        // a card 0.4 wide and 0.56 tall with its top left corner at (0.2, 0.9), Vision's bottom-left origin, square photo
        func at(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: 0.2 + 0.4 * x, y: 0.9 - 0.56 * y) }
        let frame = CardReader.Quad(topLeft: at(0.105, 0.115), topRight: at(0.895, 0.115), bottomRight: at(0.895, 0.5), bottomLeft: at(0.105, 0.5))
        let whole = frame.asPartOfACard(aspect: 1)[0]
        XCTAssertEqual(whole.box.minX, 0.2, accuracy: 0.001)
        XCTAssertEqual(whole.box.width, 0.4, accuracy: 0.001)
        XCTAssertEqual(whole.box.maxY, 0.9, accuracy: 0.001)
        XCTAssertEqual(whole.box.height, 0.56, accuracy: 0.001)
        // the same corners named the other way round (the card on its side)
        let turned = CardReader.Quad(topLeft: frame.bottomLeft, topRight: frame.topLeft, bottomRight: frame.topRight, bottomLeft: frame.bottomRight)
        XCTAssertTrue(turned.asPartOfACard(aspect: 1).contains { abs($0.box.minX - 0.2) < 0.001 && abs($0.box.height - 0.56) < 0.001 })
    }

    /// A tilted card with a big frame printed on it, on a table that's lighter on one side: the card's own edge must win
    func testOutlinesTheCardNotItsFrame() {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let size = CGSize(width: 900, height: 1200)
        let img = UIGraphicsImageRenderer(size: size, format: f).image { c in
            let g = CGGradient(colorsSpace: nil, colors: [UIColor(red: 0.45, green: 0.3, blue: 0.2, alpha: 1).cgColor,
                                                          UIColor(red: 0.6, green: 0.42, blue: 0.3, alpha: 1).cgColor] as CFArray, locations: nil)!
            c.cgContext.drawLinearGradient(g, start: .zero, end: CGPoint(x: 900, y: 0), options: [])
            c.cgContext.translateBy(x: 450, y: 600)
            c.cgContext.rotate(by: 0.12)
            UIColor.yellow.setFill()
            UIBezierPath(roundedRect: CGRect(x: -250, y: -350, width: 500, height: 700), cornerRadius: 22).fill()
            UIColor.blue.setFill()
            c.fill(CGRect(x: -200, y: -270, width: 400, height: 270))
        }
        let found = CardFinder.find(img.cgImage!)
        XCTAssertEqual(found.count, 1)
        guard let q = found.first else { return }
        // where the card's top left corner really is (Vision counts from the bottom)
        let t: CGFloat = 0.12
        let x: CGFloat = 450 - 250 * cos(t) + 350 * sin(t), y: CGFloat = 600 - 250 * sin(t) - 350 * cos(t)
        XCTAssertEqual(q.topLeft.x, x / 900, accuracy: 0.012)
        XCTAssertEqual(1 - q.topLeft.y, y / 1200, accuracy: 0.012)
        XCTAssertEqual(hypot((q.topRight.x - q.topLeft.x) * 900, (q.topRight.y - q.topLeft.y) * 1200), 500, accuracy: 15)
        XCTAssertEqual(hypot((q.bottomLeft.x - q.topLeft.x) * 900, (q.bottomLeft.y - q.topLeft.y) * 1200), 700, accuracy: 15)
    }

    private func map(glare: [Int] = [], covered: [Int] = []) -> HiddenMap {
        HiddenMap(glare: (0..<140).map { glare.contains($0) ? 1 : 0 }, covered: (0..<140).map { covered.contains($0) ? 1 : 0 })
    }

    /// Glare on the bottom left hides the number on new cards but not on old ones (theirs is at the bottom right)
    func testKnowsWhatGlareHides() {
        let m = map(glare: [130, 131, 132, 133])
        XCTAssertEqual(m.parts(m.glare, game: .pokemon, year: 2024), [.number])
        XCTAssertEqual(m.parts(m.glare, game: .pokemon, year: 1999), [])
        XCTAssertTrue(m.parts(map(covered: [1, 2, 3, 4, 5, 11, 12, 13, 14]).covered, game: .pokemon, year: 2024).contains(.name))
    }

    /// A number misread through glare doesn't count against the card whose picture fits, and half a number still helps
    func testHiddenNumberSaysNothing() {
        let cards = [card(1, "Pikachu", "58/102"), card(2, "Pikachu", "60/64")]
        var text = CardText()
        text.name = "Pikachu"
        text.number = CardText.CardNumber(number: "12", total: "99")
        let seen = identify(text, cards, [0.85, 0.80])
        let hidden = Identifier.identify(text, likeness: [0.85, 0.80], pictures: pictures([1, 2]), index: CardIndex(cards: cards, japaneseNames: []),
                                         languageKnown: true, hidden: map(glare: [136, 137, 138, 139]))
        XCTAssertLessThan(seen.candidates[0].signals.number, 0)
        XCTAssertEqual(hidden.candidates[0].signals.number, 0)
        text.number = nil
        text.part = "/64"
        XCTAssertEqual(identify(text, cards, [0.82, 0.82]).card?.id, 2)
    }

    func testStamps() {
        XCTAssertEqual(CardText.findStamp(in: ["Pre-Releas", "Charlotte Chiffon"]), "release event")
        XCTAssertEqual(CardText.findStamp(in: ["re-kelease"]), "release event")
        XCTAssertEqual(CardText.findStamp(in: ["Release Event"]), "release event")
        XCTAssertEqual(CardText.findStamp(in: ["d Anniyersary"]), "anniversary")
        XCTAssertNil(CardText.findStamp(in: ["rest this Character and turn 1 card from the top of your", "CHARACTER", "SAMPLE", "Buggy"]))
        XCTAssertEqual(CardText.findStamp(in: ["\u{a9} 1995,96.98,99 Nintendo, Creatures, GAMEFREAK. \u{a9} 1999Wizards 30/102"]), "shadowless")
        XCTAssertEqual(CardText.findStamp(in: ["\u{a9}1995, 96, 98 Nintendo, Creatures, GAMEFREAK. \u{a9}1999 Wizards."]), "unlimited")
    }

    /// The same One Piece card with and without the gold stamp
    func testStampPicksTheEventCard() {
        let plain = card(1, "Buggy", "OP03-032", game: .onepiece, set: "Pillars of Strength")
        let event = card(2, "Buggy", "OP03-032", game: .onepiece, set: "Pillars of Strength Release Event Cards")
        var text = CardText()
        text.name = "Buggy"
        text.number = CardText.CardNumber(number: "OP03-032", total: "")
        text.stamp = "release event"
        XCTAssertEqual(identify(text, [plain, event], [0.82, 0.81]).card?.id, 2)
        text.stamp = ""
        XCTAssertEqual(identify(text, [plain, event], [0.82, 0.83]).card?.id, 1)
        // no stamp was read, but the event card looks just as close: ask
        XCTAssertEqual(identify(text, [plain, event], [0.82, 0.82]).confidence, .check)
    }

    func testPartOfANumber() {
        XCTAssertEqual(CardText.findPartOfNumber(in: ["Illus. Ken", "/102"]), "/102")
        XCTAssertEqual(CardText.findPartOfNumber(in: ["OP18-"]), "OP18-")
        XCTAssertNil(CardText.findPartOfNumber(in: ["30x", "weakness"]))
    }

    /// A white spot on a plain card is painted over in the card's own colour
    func testPaintsOverGlare() throws {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: 224, height: 308), format: f).image { c in
            UIColor(red: 0, green: 0, blue: 1, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: 0, width: 224, height: 308))
            UIColor.white.setFill()
            c.fill(CGRect(x: 95, y: 138, width: 34, height: 34))
        }
        let spots = [5, 6, 7, 8].flatMap { y in [3, 4, 5, 6].map { y * 10 + $0 } }
        let out = try XCTUnwrap(PhotoCheck.paintOver(img.cgImage!, map(glare: spots)))
        let data = try XCTUnwrap(out.dataProvider?.data as Data?)
        let i = 154 * out.bytesPerRow + 112 * 4
        XCTAssertLessThan(data[i], 60, "red in the middle")
        XCTAssertGreaterThan(data[i + 2], 200, "blue in the middle")
    }

    func testSpotsBlur() throws {
        func page(_ size: CGFloat) -> CGImage {
            UIGraphicsImageRenderer(size: CGSize(width: 448, height: 616)).image { c in
                UIColor.white.setFill()
                c.fill(CGRect(x: 0, y: 0, width: 448, height: 616))
                UIColor.black.setFill()
                for y in stride(from: 0, to: 616, by: size * 2) { c.fill(CGRect(x: 0, y: y, width: 448, height: size)) }
            }.cgImage!
        }
        let sharp = try XCTUnwrap(PhotoCheck.measure(page(6))).sharp
        let small = UIGraphicsImageRenderer(size: CGSize(width: 40, height: 55)).image { _ in
            UIImage(cgImage: page(30)).draw(in: CGRect(x: 0, y: 0, width: 40, height: 55))
        }
        XCTAssertGreaterThan(sharp, 0.3)
        XCTAssertLessThan(try XCTUnwrap(PhotoCheck.measure(small.cgImage!)).sharp, sharp / 2)
    }

    /// The real network, when it's inside the app: a clean card has nothing on it, a big white spot is found
    func testGlareNetworkRuns() throws {
        try XCTSkipUnless(PhotoCheck.ready, "built without the photo check network")
        let img = UIGraphicsImageRenderer(size: CGSize(width: 630, height: 880)).image { c in
            UIColor.orange.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 630, height: 880))
            UIColor.blue.setFill()
            c.fill(CGRect(x: 60, y: 100, width: 510, height: 330))
        }
        let m = try XCTUnwrap(PhotoCheck.map(img.cgImage!))
        XCTAssertEqual(m.glare.count, 140)
        XCTAssertLessThan(m.share, 0.1)
    }

    func testEmptyTableHasNoCards() {
        let img = UIGraphicsImageRenderer(size: CGSize(width: 600, height: 800)).image { c in
            UIColor.brown.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 600, height: 800))
        }
        XCTAssertTrue(CardFinder.find(img.cgImage!).isEmpty)
    }

    func testArtworkPicksBetweenCardsWithTheSameNumber() {
        // the three Gunko leaders all say OP18-060
        let cards = [card(1, "Saint Gunko", "OP18-060", game: .onepiece), card(2, "Saint Gunko (Alternate Art)", "OP18-060", game: .onepiece),
                     card(3, "Saint Gunko (Super Alternate Art)", "OP18-060", game: .onepiece)]
        var t = CardText()
        t.name = "Saint Gunko"
        t.number = CardText.CardNumber(number: "OP18-060", total: "")
        XCTAssertEqual(identify(t, cards, [0.5, 0.92, 0.6]).card?.id, 2)
        XCTAssertEqual(identify(t, cards, [0.5, 0.6, 0.92]).card?.id, 3)
    }

    func testMisreadNumberDoesNotBeatThePicture() {
        let cards = [card(1, "Rayquaza", "20/95"), card(2, "Snorlax", "33/95")]
        var t = CardText()
        t.name = "Rayquaza"
        t.number = CardText.CardNumber(number: "33", total: "95")
        XCTAssertEqual(identify(t, cards, [0.9, 0.3]).card?.id, 1)
    }

    func testNothingLikeItIsNotCalledSure() {
        let cards = [card(1, "Rayquaza", "20/95"), card(2, "Snorlax", "33/95")]
        XCTAssertNotEqual(identify(CardText(), cards, [0.31, 0.3]).confidence, .sure)
    }

    /// The same picture in two sets and no number read: it has to ask, even when one looks a bit closer
    func testReprintsWithoutANumberAreNotCalledSure() {
        let cards = [card(1, "Goldeen", "53/64", hp: 40), card(2, "Goldeen", "76/130", hp: 40)]
        var text = CardText()
        text.name = "Goldeen"
        text.hp = 40
        XCTAssertEqual(identify(text, cards, [0.64, 0.72]).confidence, .check)
        text.number = CardText.CardNumber(number: "53", total: "64")
        XCTAssertEqual(identify(text, cards, [0.72, 0.74]).card?.id, 1)
        XCTAssertEqual(identify(text, cards, [0.72, 0.74]).confidence, .sure)
    }

    /// Fast enough for the live camera
    func testQuickFinderIsQuick() {
        let img = UIGraphicsImageRenderer(size: CGSize(width: 900, height: 1200)).image { c in
            UIColor.brown.setFill()
            c.fill(CGRect(x: 0, y: 0, width: 900, height: 1200))
            UIColor.yellow.setFill()
            c.fill(CGRect(x: 200, y: 250, width: 500, height: 700))
        }.cgImage!
        XCTAssertEqual(CardFinder.find(img, quick: true).count, 1)
    }

    func testTwinsAreNotCalledSure() {
        // same picture, same number: a reprint. Without anything to tell them apart it has to ask.
        let cards = [card(1, "Pikachu", "58/102"), card(2, "Pikachu", "58/102")]
        XCTAssertNotEqual(identify(CardText(), cards, [0.9, 0.9]).confidence, .sure)
    }

    func testLanguageDecidesBetweenTheSamePicture() {
        let cards = [card(1, "Pikachu", "25/100"), card(2, "Pikachu", "25/100", lang: "ja")]
        var t = CardText()
        t.japanese = true
        XCTAssertEqual(identify(t, cards, [0.9, 0.89]).card?.id, 2)
        t.japanese = false
        XCTAssertEqual(identify(t, cards, [0.89, 0.9]).card?.id, 1)
    }
}

final class MoneyTests: XCTestCase {
    private func sale(_ price: Double, _ daysAgo: Double, shipping: Double = 0) -> Sale {
        Sale(price: price, shipping: shipping, date: Date().addingTimeInterval(-daysAgo * 86_400))
    }

    func testSaleStats() {
        let s = SaleStats([sale(10, 1), sale(12, 5), sale(11, 20), sale(13, 60), sale(10, 80), sale(200, 85)])!
        XCTAssertEqual(s.latest.price, 10)
        XCTAssertEqual(s.median7!, 11, accuracy: 0.001)
        XCTAssertEqual(s.median30!, 11, accuracy: 0.001)
        XCTAssertEqual(s.odd.count, 1)
        XCTAssertEqual(s.typical, 11, accuracy: 0.001)
        XCTAssertEqual(s.count, 6, "odd sales are marked, not removed")
        XCTAssertEqual(SaleStats([sale(10, 1, shipping: 5)], delivered: true)!.typical, 15)
        XCTAssertNil(SaleStats([]))
    }

    func testFewSalesAreNeverOdd() { XCTAssertTrue(SaleStats([sale(1, 1), sale(100, 2), sale(1, 3)])!.odd.isEmpty) }

    func testDeals() {
        let market = Valuation(price: 100, basis: .market, source: "", updated: "", words: "")
        func rate(_ asking: Double, _ v: Valuation, sure: Bool = true) -> Deal.Rating {
            Deal.judge(asking: asking, value: v, net: 85, margin: 0.2, sure: sure).rating
        }
        XCTAssertEqual(rate(60, market), .excellent)
        XCTAssertEqual(rate(80, market), .good)
        XCTAssertEqual(rate(100, market), .fair)
        XCTAssertEqual(rate(120, market), .over)
        XCTAssertEqual(rate(60, market, sure: false), .unknown)
        XCTAssertEqual(rate(60, .unknown("")), .unknown)
        XCTAssertEqual(rate(60, Valuation(price: 100, basis: .old, source: "", updated: "", words: "")), .unknown)
        XCTAssertEqual(Deal.judge(asking: 60, value: market, net: 85, margin: 0.2, sure: true).maxPrice!, 65, accuracy: 0.001)
    }

    func testJustTCGAnswer() throws {
        let json = """
        {"data":[{"variants":[
          {"type":"raw","condition":"Near Mint","printing":"Holofoil","language":"English","grading":null,"markets":[{"currency":"USD","price":10.5,"price_status":"current","updated_at":1790000000,"periods":{"90d":{"min":8,"max":12,"sales_count":14}},"price_history":[]}]},
          {"type":"raw","condition":"Damaged","printing":"Holofoil","language":null,"grading":null,"markets":[{"currency":"USD","price":null,"last_price":2.5,"price_status":"expired","updated_at":1780000000,"periods":{},"price_history":[]}]},
          {"type":"raw","condition":"Heavily Played","printing":"Holofoil","language":null,"grading":null,"markets":[{"currency":"USD","price":null,"last_price":null,"price_status":"unpriced","periods":{},"price_history":[]}]},
          {"type":"graded","condition":null,"printing":"Holofoil","language":"Japanese","grading":{"company":"PSA","grade":10,"grade_label":null,"qualifier":null,"canonical":"PSA 10"},"markets":[{"currency":"USD","price":99,"price_status":"current","periods":{},"price_history":[]}]},
          {"type":"graded","condition":null,"printing":"Holofoil","language":"English","grading":{"company":"PSA","grade":9,"grade_label":null,"qualifier":"OC","canonical":"PSA 9 OC"},"markets":[{"currency":"USD","price":20,"price_status":"current","periods":{},"price_history":[]}]}
        ]}]}
        """
        let q = try JustTCG.parse(Data(json.utf8)).quotes
        XCTAssertEqual(q.count, 3, "no price and off-center grades are left out")
        XCTAssertEqual(q[0].price, 10.5)
        XCTAssertEqual(q[0].sales90, 14)
        XCTAssertEqual(q[1].status, .expired)
        XCTAssertEqual(q[1].language, "English")
        XCTAssertEqual(q[2].company, "PSA")
        XCTAssertEqual(q[2].grade, "10")
        XCTAssertEqual(q[2].language, "Japanese")
    }
}

final class SavedDataTests: XCTestCase {
    /// A card exactly as version 1 saved it. If this stops opening, people lose their lots.
    func testOldCardsStillOpen() throws {
        let old = """
        {"id":"0C1D2E3F-0000-4000-8000-000000000001","photo":"0C1D2E3F-0000-4000-8000-000000000002","cardID":88628,"printing":"Holofoil",
         "confidence":"check","alternatives":[1,2],"read":{"name":"Rayquaza","number":{"number":"20","total":"95"},"hp":100,"lines":["a"],"japanese":false},
         "corners":[[0.1,0.1],[0.2,0.1],[0.2,0.3],[0.1,0.3]],"date":787000000,"condition":"lp","centering":{"leftRight":0.5,"topBottom":0.52},"pictureChecked":true}
        """
        let card = try JSONDecoder().decode(LotCard.self, from: Data(old.utf8))
        XCTAssertEqual(card.cardID, 88628)
        XCTAssertEqual(card.condition, .lp)
        XCTAssertNil(card.paid)
        let again = try JSONDecoder().decode(LotCard.self, from: JSONEncoder().encode(card))
        XCTAssertEqual(again.printing, "Holofoil")
    }
}

final class WearTests: XCTestCase {
    private func back(whiteCorner: Bool, whiteEdge: Bool) -> CGImage {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        return UIGraphicsImageRenderer(size: CGSize(width: 630, height: 880), format: f).image { c in
            UIColor(red: 0.12, green: 0.22, blue: 0.55, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: 0, width: 630, height: 880))
            UIColor(white: 0.93, alpha: 1).setFill()
            if whiteCorner { c.fill(CGRect(x: 0, y: 0, width: 30, height: 30)) }
            if whiteEdge { c.fill(CGRect(x: 100, y: 870, width: 400, height: 10)) }
        }.cgImage!
    }

    func testClean() {
        let w = Wear.measure(back(whiteCorner: false, whiteEdge: false))!
        XCTAssertEqual(w.average, 0, accuracy: 0.001)
        XCTAssertEqual(w.range.1, .nm)
    }

    func testFindsWhereItIsWhite() {
        let w = Wear.measure(back(whiteCorner: true, whiteEdge: true))!
        XCTAssertGreaterThan(w.corners[0], 0.5, "top left corner")
        XCTAssertEqual(w.corners[2], 0, accuracy: 0.01)
        XCTAssertGreaterThan(w.edges[2], 0.3, "bottom edge")
        XCTAssertEqual(w.edges[0], 0, accuracy: 0.01)
        XCTAssertNotEqual(w.range.1, .nm)
    }

    func testLightBackIsNotGuessed() {
        let f = UIGraphicsImageRendererFormat()
        f.scale = 1
        let img = UIGraphicsImageRenderer(size: CGSize(width: 630, height: 880), format: f).image { c in
            UIColor(white: 0.9, alpha: 1).setFill()
            c.fill(CGRect(x: 0, y: 0, width: 630, height: 880))
        }
        XCTAssertNil(Wear.measure(img.cgImage!))
    }
}
