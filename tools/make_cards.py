"""Builds cards.json: every English Pokémon card with its card number, set and TCGplayer market prices
(one price per printing: Normal, Holofoil, Reverse Holofoil, 1st Edition...).
Prices come from TCGCSV (tcgcsv.com), a free daily copy of TCGplayer's catalog and prices.
Set codes printed on newer cards (like "PAL" or "SVI") come from the free Pokémon TCG data on GitHub.
Runs once a day on GitHub; the app only reads our copy.
Usage: python3 tools/make_cards.py out/cards.json
"""
import json
import os
import re
import sys
import time
import unicodedata
import urllib.request

BASE = "https://tcgcsv.com/tcgplayer/3"   # 3 = Pokémon (English)
PTCG_SETS = "https://raw.githubusercontent.com/PokemonTCG/pokemon-tcg-data/master/sets/en.json"
HEADERS = {"User-Agent": "LotScanner/1.0 (github.com/HollywoodDRMS/lot-scanner)"}
PLACEHOLDERS = {999.99, 9999.99, 99999.99, 999999.99}


def get(url):
    for attempt in range(4):
        try:
            req = urllib.request.Request(url, headers=HEADERS)
            with urllib.request.urlopen(req, timeout=60) as r:
                return json.load(r)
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


def main(out_path):
    started = time.time()
    codes = {}
    try:
        for s in get(PTCG_SETS):
            if s.get("ptcgoCode"):
                codes.setdefault(set_key(s["name"]), s["ptcgoCode"].upper())
    except RuntimeError:
        print("no set codes today", file=sys.stderr)

    groups = get(f"{BASE}/groups")["results"]
    groups.sort(key=lambda g: g.get("publishedOn") or "")
    printings, rarities = [], []
    p_index, r_index = {}, {}

    def idx(table, index, value):
        if value not in index:
            index[value] = len(table)
            table.append(value)
        return index[value]

    sets, cards = [], []
    for g in groups:
        name = g.get("name", "")
        products = get(f"{BASE}/{g['groupId']}/products")["results"]
        singles = [p for p in products if field(p, "Number")]
        if not singles:
            continue
        prices = get(f"{BASE}/{g['groupId']}/prices")["results"]
        time.sleep(0.15)
        by_product = {}
        for p in prices:
            value, est = price_of(p)
            if value > 0:
                sub = p.get("subTypeName") or "Normal"
                by_product.setdefault(p["productId"], []).append([idx(printings, p_index, sub), value, est])
        key = group_key(name)
        code = codes.get(key) or next((c for k, c in codes.items() if key and k.startswith(key + " ")), "")
        set_index = len(sets)
        sets.append([g["groupId"], name, (g.get("abbreviation") or "").upper(),
                     int((g.get("publishedOn") or "0")[:4] or 0), code])
        for p in singles:
            hp = field(p, "HP")
            cards.append([
                p["productId"],
                clean_name(p.get("name", "")),
                field(p, "Number"),
                set_index,
                int(hp) if hp.isdigit() else 0,
                idx(rarities, r_index, field(p, "Rarity")),
                sorted(by_product.get(p["productId"], []), key=lambda x: x[0]),
            ])
        print(f"{name}: {len(singles)} cards  code={code or '-'} abbr={g.get('abbreviation')}")

    out = {"updated": time.strftime("%Y-%m-%d"), "printings": printings, "rarities": rarities,
           "sets": sets, "cards": cards}
    os.makedirs(os.path.dirname(out_path) or ".", exist_ok=True)
    with open(out_path, "w", encoding="utf-8") as f:
        json.dump(out, f, ensure_ascii=False, separators=(",", ":"))
    priced = sum(1 for c in cards if c[6])
    print(f"{len(cards)} cards ({priced} with a price) in {len(sets)} sets, "
          f"{os.path.getsize(out_path) // 1024} KB, {time.time() - started:.0f}s")


if __name__ == "__main__":
    main(sys.argv[1])
