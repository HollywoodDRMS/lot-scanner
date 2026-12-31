"""Builds the card lists: every English and Japanese Pokémon card and every English One Piece card, with its card
number, set and TCGplayer market prices (one price per printing: Normal, Holofoil, Reverse Holofoil, 1st Edition...).
  catalog.json  Pokémon and One Piece, for app version 2 and newer
  cards.json    Pokémon only, in the old format, so older copies of the app keep working
Prices come from TCGCSV (tcgcsv.com), a free daily copy of TCGplayer's catalog and prices.
Set codes printed on newer cards (like "PAL" or "SVI") come from the free Pokémon TCG data on GitHub.
Runs once a day on GitHub; the app only reads our copy.
Usage: python3 tools/make_cards.py out/cards.json   (catalog.json is written next to it)
"""
import csv
import datetime
import io
import json
import os
import re
import sys
import time
import unicodedata
import urllib.request

TCGCSV = "https://tcgcsv.com/tcgplayer"
# TCGplayer has no Japanese One Piece cards, so those can be recognised but not priced
CATEGORIES = [(3, "en", "pokemon"), (85, "ja", "pokemon"), (68, "en", "onepiece")]
POKEAPI_NAMES = "https://raw.githubusercontent.com/PokeAPI/pokeapi/master/data/v2/csv/pokemon_species_names.csv"
# Slab Roller's saved daily prices (cards worth $1+), used for the price trends
HISTORY = "https://raw.githubusercontent.com/HollywoodDRMS/slab-roller/pool/history/{}.json"
PTCG_SETS = "https://raw.githubusercontent.com/PokemonTCG/pokemon-tcg-data/master/sets/en.json"
HEADERS = {"User-Agent": "LotScanner/1.0 (github.com/HollywoodDRMS/lot-scanner)"}
PLACEHOLDERS = {999.99, 9999.99, 99999.99, 999999.99}


def get(url, raw=False):
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=60) as r:
                return r.read() if raw else json.load(r)
        except Exception as e:
            print(f"retry {attempt + 1}: {url}: {e}", file=sys.stderr)
            time.sleep(3 * (attempt + 1))
    raise RuntimeError("kept failing: " + url)


def field(product, name):
    for item in product.get("extendedData") or []:
        if item.get("name") == name:
            return (item.get("value") or "").strip()
    return ""


def price_of(p):
    """What it really sold for (TCGplayer market price). With no recent sales, the cheapest listing as an estimate."""
    market = p.get("marketPrice") or 0
    if market > 0 and round(market, 2) not in PLACEHOLDERS:
        return round(float(market), 2), 0
    asks = [x for x in (p.get("lowPrice") or 0, p.get("midPrice") or 0) if x > 0 and round(x, 2) not in PLACEHOLDERS]
    return (round(float(min(asks)), 2), 1) if asks else (0.0, 1)


# matching TCGplayer's set names to the Pokémon TCG data's (for the printed set codes)

def norm(s):
    s = s.replace("—", " ").replace("–", " ")
    s = unicodedata.normalize("NFKD", s).encode("ascii", "ignore").decode().lower().replace("&", "and")
    return re.sub(r"[^a-z0-9]+", " ", s).strip()


ALIAS = {"sm": "sun and moon", "heartgold soulsilver": "heartgold and soulsilver",
         "scarlet and violet 151": "151", "base set": "base"}


def set_key(s):
    s = norm(re.sub(r"\(.*?\)", "", s))
    s = re.sub(r"^(ex|hs|pop) (?=.)", "", s)
    s = re.sub(r" base set$", "", s)
    return ALIAS.get(s, s)


def group_key(g):
    return set_key(re.sub(r"^[A-Za-z]{1,5}\d*[a-z]?\s*[:\-]\s+", "", g))


def clean_name(name):
    # "Charizard - 4/102" -> "Charizard"
    return re.sub(r"\s+-\s+[A-Za-z]*\d+[a-z]?/[A-Za-z]*\d+$", "", name).strip()


def japanese_names():
    """Japanese Pokémon names -> English (ピカチュウ -> Pikachu), from PokeAPI's data on GitHub"""
    try:
        rows = list(csv.DictReader(io.StringIO(get(POKEAPI_NAMES, raw=True).decode("utf-8"))))
    except Exception as e:
        print("no Japanese names today:", e, file=sys.stderr)
        return []
    english = {r["pokemon_species_id"]: r["name"] for r in rows if r["local_language_id"] == "9"}
    out = set()
    for r in rows:
        if r["local_language_id"] in ("1", "11") and r["pokemon_species_id"] in english:
            out.add((r["name"], english[r["pokemon_species_id"]]))
    return sorted(out, key=lambda x: -len(x[0]))


DEFAULT_PRINTINGS = ["Normal", "Unlimited", "Holofoil", "Unlimited Holofoil"]


def trend_fits(prices, printings, last):
    """Slab Roller saves one price per card: its priciest printing. Only use the change when that's also the printing
    the app shows first (CardInfo.defaultPrinting), or a cheap Unlimited card would get its 1st Edition's ups and downs"""
    named = {printings[p[0]]: p[1] for p in prices}
    if not named or (len(named) > 1 and any(n.startswith("1st Edition") for n in named)):
        return False
    shown = next((named[n] for n in DEFAULT_PRINTINGS if n in named), prices[0][1])
    return abs(last / 100 - shown) <= shown * 0.15


def price_trends():
    """productId -> ([% change over 7 days, % change over 30 days] (null when there's no older price), last price in cents)"""
    out = {}
    for shard in range(64):
        try:
            h = get(HISTORY.format(shard))
        except RuntimeError:
            continue
        days = [datetime.date.fromisoformat(d) for d in h.get("days", [])]
        if not days:
            continue
        for pid, series in h.get("p", {}).items():
            points = [(d, v) for d, v in zip(days, series) if v]
            if len(points) < 2:
                continue
            last_day, last = points[-1]
            res = []
            for back in (7, 30):
                old = [v for d, v in points if d <= last_day - datetime.timedelta(days=back - 2)]
                res.append(round((last - old[-1]) * 100 / old[-1]) if old and old[-1] > 0 else None)
            if any(r is not None for r in res):
                out[pid] = (res, last)
    return out


def main(out_path):
    started = time.time()
    codes = {}
    try:
        for s in get(PTCG_SETS):
            if s.get("ptcgoCode"):
                codes.setdefault(set_key(s["name"]), s["ptcgoCode"].upper())
    except RuntimeError:
        print("no set codes today", file=sys.stderr)

    printings, rarities = [], []
    p_index, r_index = {}, {}

    def idx(table, index, value):
        if value not in index:
            index[value] = len(table)
            table.append(value)
        return index[value]

    sets, cards = [], []
    for category, lang, game in CATEGORIES:
        groups = get(f"{TCGCSV}/{category}/groups")["results"]
        groups.sort(key=lambda g: g.get("publishedOn") or "")
        for g in groups:
            name = g.get("name", "")
            products = get(f"{TCGCSV}/{category}/{g['groupId']}/products")["results"]
            singles = [p for p in products if field(p, "Number")]
            if not singles:
                continue
            prices = get(f"{TCGCSV}/{category}/{g['groupId']}/prices")["results"]
            time.sleep(0.15)
            by_product = {}
            for p in prices:
                value, est = price_of(p)
                if value > 0:
                    sub = p.get("subTypeName") or "Normal"
                    by_product.setdefault(p["productId"], []).append([idx(printings, p_index, sub), value, est])
            code = ""
            if lang == "en" and game == "pokemon":
                key = group_key(name)
                code = codes.get(key) or next((c for k, c in codes.items() if key and k.startswith(key + " ")), "")
            set_index = len(sets)
            sets.append([g["groupId"], name, (g.get("abbreviation") or "").upper(),
                         int((g.get("publishedOn") or "0")[:4] or 0), code, lang, game])
            for p in singles:
                # One Piece cards have power (or life, on leaders) where Pokémon have HP
                hp = field(p, "HP") if game == "pokemon" else field(p, "Power")
                cards.append([
                    p["productId"],
                    clean_name(p.get("name", "")),
                    field(p, "Number"),
                    set_index,
                    int(hp) if hp.isdigit() else 0,
                    idx(rarities, r_index, field(p, "Rarity")),
                    sorted(by_product.get(p["productId"], []), key=lambda x: x[0]),
                ])
            print(f"[{lang}] {name}: {len(singles)} cards  code={code or '-'} abbr={g.get('abbreviation')}")

    trends = price_trends()
    for c in cards:
        t = trends.get(str(c[0]))
        if t and trend_fits(c[6], printings, t[1]):
            c.append(t[0])
    print(f"price trends for {sum(1 for c in cards if len(c) > 7)} cards")

    out = {"updated": time.strftime("%Y-%m-%d"), "printings": printings, "rarities": rarities,
           "sets": sets, "cards": cards, "jpNames": japanese_names()}
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)

    def write(path, data):
        with open(path, "w", encoding="utf-8") as f:
            json.dump(data, f, ensure_ascii=False, separators=(",", ":"))
    write(os.path.join(os.path.dirname(out_path), "catalog.json"), out)
    # the old list: Pokémon only (One Piece sets come last, so the set numbers stay the same)
    write(out_path, {**out, "sets": [s[:6] for s in sets if s[6] == "pokemon"],
                     "cards": [c for c in cards if sets[c[3]][6] == "pokemon"]})
    priced = sum(1 for c in cards if c[6])
    print(f"{len(cards)} cards ({priced} with a price) in {len(sets)} sets, "
          f"{os.path.getsize(out_path) // 1024} KB, {time.time() - started:.0f}s")


if __name__ == "__main__":
    main(sys.argv[1])
