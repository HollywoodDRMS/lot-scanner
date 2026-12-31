import Foundation

/// How well one card fits what was seen. Each signal is independent, so one bad reading can't decide on its own.
struct Signals: Codable {
    /// How alike the pictures are, compared with the most alike card (0 = the closest one, negative = further)
    var picture = 0.0
    /// How alike the pictures are, on its own (1 = same)
    var likeness = 0.0
    var hasPicture = false
    /// Number: 1 = same, 0.5 = one digit off, -0.5 = same number in a set of another size, -1 = different, 0 = not read
    var number = 0.0
    /// Name: 0 to 1, or -1 when no name was read
    var name = -1.0
    /// HP or power: 1 = same, -1 = different, 0 = unknown
    var hp = 0.0
    /// Set code printed on the card: 1 = same, -1 = different, 0 = unknown
    var set = 0.0
    /// Language: 1 = same, -1 = different, 0 = unknown
    var language = 0.0
    /// Copyright year: 1 = fits, -1 = doesn't, 0 = unknown
    var year = 0.0
    /// Stamp or copyright line: 1 = fits, -1 = doesn't, -0.5 = should have a stamp but none was seen, 0 = says nothing
    var stamp = 0.0
    /// A special release (prize packs, world championship decks...), which is rarer to come across
    var special = false
}

struct Candidate {
    let card: CardInfo
    let signals: Signals
    var score = 0.0
    var chance = 0.0
}

/// Decides which card it is from the picture and the text together, and how likely that is.
/// The weights were set by hand and checked on simulated photos (tools/vision/fit.py finds no clearly better ones);
/// see README "How accurate is it".
enum Identifier {
    enum Weight {
        static let picture = 30.0
        static let noPicture = -3.0
        static let numberSame = 4.0
        static let numberClose = 0.5
        static let numberOtherSet = -1.0
        static let numberDifferent = -3.0
        static let name = 4.0
        static let hpSame = 0.7
        static let hpDifferent = -1.5
        static let setSame = 2.0
        static let setDifferent = -1.5
        static let languageSame = 1.0
        static let languageDifferent = -4.0
        static let yearFits = 0.3
        static let yearWrong = -1.5
        static let special = -1.0
        static let stampFits = 5.0
        static let stampWrong = -5.0
        static let stampMissing = -1.5
        /// "None of these": how a card that isn't in the list at all would score
        static let unknownLikeness = 0.55
        static let unknown = 1.5
    }

    static func score(_ s: Signals) -> Double {
        var t = s.hasPicture ? Weight.picture * s.picture : Weight.noPicture
        switch s.number {
        case 1: t += Weight.numberSame
        case 0.5: t += Weight.numberClose
        case -0.5: t += Weight.numberOtherSet
        case -1: t += Weight.numberDifferent
        default: break
        }
        if s.name >= 0 { t += Weight.name * (s.name - 0.6) }
        t += s.hp > 0 ? Weight.hpSame : s.hp < 0 ? Weight.hpDifferent : 0
        t += s.set > 0 ? Weight.setSame : s.set < 0 ? Weight.setDifferent : 0
        t += s.language > 0 ? Weight.languageSame : s.language < 0 ? Weight.languageDifferent : 0
        t += s.year > 0 ? Weight.yearFits : s.year < 0 ? Weight.yearWrong : 0
        if s.special { t += Weight.special }
        t += s.stamp > 0 ? Weight.stampFits : s.stamp == -0.5 ? Weight.stampMissing : s.stamp < 0 ? Weight.stampWrong : 0
        return t
    }

    /// - Parameters:
    ///   - text: what was read off the card
    ///   - likeness: how alike the picture is to each card in `pictures` (nil when picture matching isn't available)
    ///   - languageKnown: the text was checked for Japanese writing
    static func identify(_ input: CardText, likeness: [Float]?, pictures: CardVision.Index?, index: CardIndex,
                         languageKnown: Bool, hidden: HiddenMap? = nil) -> MatchResult {
        var text = input
        if text.japanese, let english = index.englishName(text.name) { text.name = english }
        let numbers = text.numbers ?? (text.number.map { [$0] } ?? [])
        var pool: [Int: CardInfo] = [:]
        func add(_ list: [CardInfo], _ limit: Int) { for c in list.prefix(limit) { pool[c.id] = c } }

        // 1) the cards whose pictures look most like the photo
        var top: Float = 0
        if let likeness, let pictures {
            let order = likeness.indices.sorted { likeness[$0] > likeness[$1] }
            top = order.first.map { likeness[$0] } ?? 0
            for r in order.prefix(60) { if let c = index.card(pictures.ids[r]) { pool[c.id] = c } }
        }
        // 2) the cards the text points at (both languages: a One Piece card's number is the same in Japanese)
        let langs = text.japanese ? ["ja", "en"] : ["en", "ja"]
        for lang in langs {
            for n in numbers {
                add(index.numbered(n, lang: lang), 80)
                if !n.total.isEmpty, !text.name.isEmpty { add(index.inSetOf(n.total, named: text.name, lang: lang), 20) }
            }
            if !text.name.isEmpty {
                // many cards share a name: take the ones that look most alike
                let named = index.named(text.name, lang: lang)
                if let likeness, let pictures {
                    add(named.sorted { (pictures.rows[$0.id].map { likeness[$0] } ?? 0) > (pictures.rows[$1.id].map { likeness[$0] } ?? 0) }, 25)
                } else {
                    add(named, 60)
                }
            }
        }
        guard !pool.isEmpty else { return .nothing }

        var list = pool.values.map { c -> Candidate in
            var s = Signals()
            if let likeness, let row = pictures?.rows[c.id] {
                s.hasPicture = true
                s.likeness = Double(likeness[row])
                s.picture = Double(likeness[row] - top)
            }
            s.number = numbers.map { compare($0, c) }.max() ?? 0
            if numbers.isEmpty, let part = text.part {
                // half a number: it can only speak for a card, not against one
                let real = CardText.catalogNumber(c.number)
                if part.hasPrefix("/") ? real.total == String(part.dropFirst()) : real.number.hasPrefix(part) { s.number = 0.5 }
            }
            if !text.name.isEmpty { s.name = CardText.nameScore(text.name, c.name) }
            if let hidden {
                // a number or name that's partly hidden is easily misread, so a wrong one says nothing
                if s.number < 0, hidden.hides(.number, on: c) { s.number = 0 }
                if s.name >= 0, s.name < 0.6, hidden.hides(.name, on: c) { s.name = -1 }
            }
            if text.hp > 0, c.hp > 0 { s.hp = text.hp == c.hp ? 1 : -1 }
            if let code = text.setCode, !c.set.code.isEmpty || !c.set.abbreviation.isEmpty {
                s.set = c.set.code == code || c.set.abbreviation.uppercased() == code ? 1 : -1
            }
            // One Piece has no Japanese cards in the list, so Japanese writing says nothing against an English entry
            if languageKnown, c.set.game == .pokemon { s.language = text.japanese == c.set.japanese ? 1 : -1 }
            if let year = text.year, c.set.year > 0 {
                // sets come out in the copyright year or just after it (reprints keep the old year)
                s.year = c.set.year - year <= 1 && year - c.set.year <= 1 ? 1 : year > c.set.year + 1 ? -1 : 0
            }
            s.special = CardText.isVariantSet(c.set.name)
            s.stamp = CardText.compareStamp(text.stamp, c)
            return Candidate(card: c, signals: s, score: score(s))
        }
        list.sort { $0.score == $1.score ? $0.card.id < $1.card.id : $0.score > $1.score }

        // chances: every candidate against the others, and against "none of these"
        let unknown = likeness == nil
            ? Weight.unknown + 2
            : list[0].score - Weight.picture * (Double(top) - Weight.unknownLikeness) - Weight.unknown
                - (list[0].signals.number == 1 ? Weight.numberSame : 0)
        let m = max(list[0].score, unknown)
        let sum = list.reduce(exp(unknown - m)) { $0 + exp($1.score - m) }
        for i in list.indices { list[i].chance = exp(list[i].score - m) / sum }

        let best = list[0]
        let others = Array(list.dropFirst().prefix(11))
        var confidence: MatchConfidence = best.chance >= 0.9 ? .sure : best.chance >= 0.35 ? .check : .none
        // the same picture is often printed in several sets, and then only the number tells them apart
        // (or not even the number: then it takes a stamp or a clearly closer picture)
        if confidence == .sure, best.signals.hasPicture {
            let name = CardText.simple(best.card.name), mine = best.signals
            let twin = others.contains { o in
                let s = o.signals
                guard s.hasPicture, CardText.simple(o.card.name) == name else { return false }
                // the number that was read belongs to the other one
                if mine.number < 0, s.number == 1 { return true }
                // an event version of it exists, looks just as close, and no gold stamp could be read: it may have been missed
                if s.stamp == -0.5, mine.stamp == 0, s.number >= mine.number, mine.likeness - s.likeness < 0.02 { return true }
                return s.number >= mine.number && s.stamp >= mine.stamp && mine.likeness - s.likeness < (mine.number == 1 ? 0.06 : 0.12)
            }
            if twin { confidence = .check }
        }
        return MatchResult(card: best.card, confidence: confidence, alternatives: others.map(\.card),
                           chance: best.chance, alternativeChances: others.map(\.chance),
                           candidates: Array(list.prefix(25)))
    }

    /// How a number read off the card compares with a card's real number
    static func compare(_ read: CardText.CardNumber, _ card: CardInfo) -> Double {
        let real = CardText.catalogNumber(card.number)
        if read == real { return 1 }
        if read.number == real.number {
            // the total wasn't read (or isn't printed): the number alone still counts a little
            return read.total.isEmpty || real.total.isEmpty ? 0.5 : -0.5
        }
        let a = Array(read.printed), b = Array(real.printed)
        if a.count == b.count, zip(a, b).filter({ $0 != $1 }).count == 1 { return 0.5 }
        return -1
    }
}
