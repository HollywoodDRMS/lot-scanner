# Lot Scanner

Scan Pokémon and One Piece cards, English and Japanese, and see what they're worth. Everything that looks at your
photos runs on the iPhone.

- **Live scan**: point the camera at a table of cards; boxes and prices pop up on each card and it adds each one once.
  **One by one** mode: swap cards under the camera and it beeps as each is added.
- **Photos**: take a photo of many cards at once (table or binder page) or pick photos you already took.
- **Glare, blur, fingers**: says what's in the way and which part it hides, works around it, and marks what it filled in
  from the matching card.
- **Not sure? It says so**: shows the 3 likeliest cards with pictures and a chance, and you tap the right one.
- **Printing**: a photo can't tell holo from reverse holo reliably, so when the prices differ the app asks you.
- **Money**: price per condition (NM to damaged), PSA/BGS/CGC/TAG kept apart, sales you add yourself, price history,
  selling fees, and a deal check (Excellent, Good, Fair, Overpriced, or Insufficient Data).
- **Collection**: what you paid and when, profit or loss, value over time, watchlist, price alerts, CSV export.
- **Condition help**: centering, edge wear from a back photo and a checklist give a condition *range*, never a promised grade.

## Install

Download `LotScanner.ipa` from the latest release and install it with Signulous or Sideloadly.
Install it over the old one: your saved lots stay, and the app keeps a copy of them from before version 2.

## Condition prices (optional)

Without a key, prices are TCGplayer's daily market price, and the prices for played cards are estimates (labelled "estimate").
For real prices per condition and graded prices:

1. Make a free account at [justtcg.com](https://justtcg.com) and copy your API key.
2. In the app: menu > **Selling & price settings** > paste the key.

The key is kept in the iPhone's Keychain and only ever sent to JustTCG. The free plan is for personal use and allows
100 lookups a day, so the app only looks up a card when you ask and remembers the answer for 24 hours.

## How it recognises a card

1. Finds the card in the photo and straightens it, with Apple's rectangle finder and one of its own
   (`Sources/CardFinder.swift`), and spots glare and fingers (`Sources/PhotoCheck.swift`).
2. Turns the picture into a fingerprint (256 numbers) with a small neural network and compares it with every card's
   real picture (`Sources/CardVision.swift`).
3. Reads the name, number, HP or power, set code, year and language (`Sources/CardReader.swift`).
4. Weighs all of it together and works out a chance for every likely card (`Sources/Identifier.swift`).

## How accurate is it

Measured with the app itself on a virtual iPhone, on 420 photos of single cards from the Pokémon and One Piece lists
(December 31, 2026). "Right" means the exact card, set and version (for example the Release Event print, not the normal one).

| Photos | Exactly right | Right one in the top 3 |
|---|---|---|
| Clear (145) | 99.3% | 100% |
| Normal (143) | 94.4% | 100% |
| Hard: strong glare, blur, fingers (132) | 85.6% | 97.0% |
| All (420) | 93.3% | 99.0% |

When it said "sure" (298 photos) it was right every time. In photos of whole tables and binder pages it got 40 of 40 cards.

Please read these with care:

- **The photos are simulated**: real card pictures with glare, blur, sleeves, fingers and tilt added by a program, on plain
  tables. Real photos can be harder. The app counts how often it's right on your own cards (My collection).
- The same photos were used to find and fix mistakes, so cards it has never been tried on may do a little worse.
- Two Base Set test pictures turned out to be Shadowless cards, so the answer key was corrected. Counted the old way, clear
  photos score 97.9%.
- Holo or reverse holo isn't part of the score: a photo can't tell them apart reliably, so the app asks.
- Glare was spotted in 109 of 115 photos that had it (13 false alarms in 267 without). Fingers on a corner were spotted in only
  21 of 48 (15 false alarms in 372).

Run it again with the **Accuracy test** workflow; the results and the photos it got wrong go to the `accuracy` branch.

## Data

Every day GitHub Actions runs `tools/make_cards.py`, which builds `catalog.json` (every English and Japanese Pokémon
card and every English One Piece card with its number, set and TCGplayer market price per printing) from
[TCGCSV](https://tcgcsv.com), a free daily copy of TCGplayer's catalog. Set codes come from the free
[Pokémon TCG data](https://github.com/PokemonTCG/pokemon-tcg-data), Japanese Pokémon names from
[PokeAPI's data](https://github.com/PokeAPI/pokeapi), and price trends from Slab Roller's saved daily prices.
Fingerprints of new cards are added every day too (`vision` branch).

There is no free price source for Japanese One Piece cards: the app names the card and says it has no Japanese price,
rather than showing the English one. You can add sold prices yourself.

Fees used (December 2026): TCGplayer 10.75% + 2.5% + $0.30; eBay trading cards 13.25% + $0.30.
Grading: PSA Value $39.99, Bulk $31.99 (20+ cards). All editable in the app.
