# Lot Scanner

Scan bulk Pokémon card lots and see what they're worth.

Take a photo of many cards at once (on a table or in a binder page), or pick photos you already took.
The app finds every card in the picture, reads its name and number on the phone (with Apple's Vision),
looks up its TCGplayer market price, adds up the lot, and flags the cards worth pulling out.

## Install

Download `LotScanner.ipa` from the latest release and install it with Sideloadly.

## Prices

Every day GitHub Actions runs `tools/make_cards.py`, which builds `cards.json` (every English Pokémon card
with its number, set and TCGplayer market price per printing) from [TCGCSV](https://tcgcsv.com), a free daily
copy of TCGplayer's catalog. The app reads our copy from the `data` branch. Set codes printed on newer cards
come from the free [Pokémon TCG data](https://github.com/PokemonTCG/pokemon-tcg-data).

Prices are near-mint market prices. Damaged cards sell for less.
