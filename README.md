# Lot Scanner

Scan bulk Pokémon card lots and see what they're worth.

- **Live scan**: point the camera at a table of cards; boxes and prices pop up on each card and it adds each one once.
  **One by one** mode: swap cards under the camera and it beeps as each is added.
- **Photos**: take a photo of many cards at once (table or binder page) or pick photos you already took.
- **Picture matching**: compares the artwork with every version it could be (Poké Ball patterns, reprints, Japanese sets).
- **Japanese cards**: reads Japanese text and prices Japanese cards.
- **Money**: lot total, cards worth pulling, what you'd really get after selling fees and bulk rates,
  a lot offer calculator, and 7/30-day price trends.
- **Condition**: centering measured from the photo (PSA 10 needs about 55/45), a condition picker, and a
  "worth grading?" break-even price.
- **Lots**: save many lots, stack duplicates, share a lot picture.

## Install

Download `LotScanner.ipa` from the latest release and install it with Sideloadly.

## Data

Every day GitHub Actions runs `tools/make_cards.py`, which builds `cards.json` (every English and Japanese
Pokémon card with its number, set and TCGplayer market price per printing) from [TCGCSV](https://tcgcsv.com),
a free daily copy of TCGplayer's catalog. Set codes come from the free
[Pokémon TCG data](https://github.com/PokemonTCG/pokemon-tcg-data), Japanese Pokémon names from
[PokeAPI's data](https://github.com/PokeAPI/pokeapi), and price trends from Slab Roller's saved daily prices.

Fees used (December 2026): TCGplayer 10.75% + 2.5% + $0.30; eBay trading cards 13.25% + $0.30.
Grading: PSA Value $39.99, Bulk $31.99 (20+ cards). All editable in the app.
