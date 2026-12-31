# Lot Scanner

Scan Pokémon and One Piece cards, English and Japanese, and see what they're worth. Everything that looks at your
photos runs on the iPhone.

- **Live scan**: point the camera at a table of cards; boxes and prices pop up on each card and it adds each one once.
  **One by one** mode: swap cards under the camera and it beeps as each is added.
- **Photos**: take a photo of many cards at once (table or binder page) or pick photos you already took.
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

1. Finds the card in the photo and straightens it.
2. Turns the picture into a fingerprint (256 numbers) with a small neural network and compares it with every card's
   real picture (`Sources/CardVision.swift`).
3. Reads the name, number, HP or power, set code, year and language (`Sources/CardReader.swift`).
4. Weighs all of it together and works out a chance for every likely card (`Sources/Identifier.swift`).

<!-- accuracy -->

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
