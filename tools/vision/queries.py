"""Picks cards to test with and gets a big, clean picture of each (from a different scan than the fingerprints where
one exists). Writes queries/<id>.jpg and queries/queries.json.
Usage: python3 queries.py catalog.json out_dir"""
import io
import json
import os
import random
import re
import sys
import time
import urllib.request

import numpy as np
from PIL import Image

sys.path.insert(0, os.path.join(os.path.dirname(__file__), ".."))
from make_cards import set_key, group_key, norm   # noqa: E402

RAW = "https://raw.githubusercontent.com/PokemonTCG/pokemon-tcg-data/master/"
HEADERS = {"User-Agent": "LotScanner/2.0 (github.com/HollywoodDRMS/lot-scanner)"}


def fetch(url):
    time.sleep(0.06)
    return urllib.request.urlopen(urllib.request.Request(url, headers=HEADERS), timeout=60).read()


def trimmed(img):
    """TCGplayer's big pictures have white space around the card"""
    a = np.asarray(img.convert("L"))
    ys, xs = np.where(a < 238)
    if len(xs) == 0:
        return None
    img = img.crop((xs.min(), ys.min(), xs.max() + 1, ys.max() + 1))
    return img if 0.66 < img.width / img.height < 0.77 else None


def number_key(s):
    head = s.split("/")[0].upper()
    m = re.match(r"([A-Z]*)0*(\d+)(.*)", head)
    return m.group(1) + m.group(2) + m.group(3) if m else head


def main(catalog, out, n_en=320, n_ja=140, n_op=240):
    os.makedirs(out, exist_ok=True)
    data = json.load(open(catalog, encoding="utf-8"))
    sets, cards = data["sets"], data["cards"]
    rnd = random.Random(20261230)
    picked = []

    def keep(kind, c, img, source, same):
        img.convert("RGB").save(os.path.join(out, f"{c[0]}.jpg"), quality=93)
        picked.append({"id": c[0], "kind": kind, "name": c[1], "number": c[2], "set": sets[c[3]][1], "source": source,
                       "same": same})

    # English Pokémon: hi-res scans from the free Pokémon TCG data
    by_set = {}
    for i, s in enumerate(sets):
        if s[5] == "en" and s[6] == "pokemon":
            by_set.setdefault(group_key(s[1]), []).append(i)
    by_place = {}
    for c in cards:
        by_place.setdefault((c[3], number_key(c[2])), []).append(c)
    tcg = [s for s in json.loads(fetch(RAW + "sets/en.json"))]
    pool = []
    for s in tcg:
        for si in by_set.get(set_key(s["name"]), [])[:1]:
            pool.append((s, si))
    rnd.shuffle(pool)
    done = 0
    while done < n_en and pool:
        s, si = pool.pop()
        try:
            theirs = json.loads(fetch(RAW + f"cards/en/{s['id']}.json"))
        except Exception:
            continue
        for t in rnd.sample(theirs, min(4, len(theirs))):
            ours = by_place.get((si, number_key(t["number"])), [])
            ours = [c for c in ours if norm(t["name"]).split(" ")[0] in norm(c[1])]
            if not ours or done >= n_en:
                continue
            try:
                img = Image.open(io.BytesIO(fetch(t["images"]["large"])))
                bg = Image.new("RGB", img.size, (20, 20, 20))
                bg.paste(img, mask=img.convert("RGBA").split()[3])
            except Exception:
                continue
            plain = next((c for c in ours if "(" not in c[1]), ours[0])
            keep("en", plain, bg, "pokemon-tcg-data", [c[0] for c in ours])
            done += 1

    def big(c):
        try:
            return trimmed(Image.open(io.BytesIO(fetch(f"https://tcgplayer-cdn.tcgplayer.com/product/{c[0]}_in_1000x1000.jpg"))).convert("RGB"))
        except Exception:
            return None
    ja = [c for c in cards if sets[c[3]][5] == "ja" and c[6]]
    # One Piece: numbers that have several versions (standard, parallel, manga, SP...) are the hard ones
    groups = {}
    for c in cards:
        if sets[c[3]][6] == "onepiece" and c[6]:
            groups.setdefault(c[2], []).append(c)
    multi = [c for g in groups.values() if len(g) > 1 for c in g]
    single = [g[0] for g in groups.values() if len(g) == 1]
    must = [c for c in cards if c[2] in ("OP18-060", "20/95", "XY106") and sets[c[3]][5] == "en"
            and (c[2] != "20/95" or "Rayquaza" in c[1])]
    for kind, pool, n in (("must", must, 20), ("ja", ja, n_ja), ("op", multi, int(n_op * 0.75)), ("op", single, int(n_op * 0.25))):
        got = 0
        for c in rnd.sample(pool, len(pool)):
            if got >= n or any(p["id"] == c[0] for p in picked):
                if got >= n:
                    break
                continue
            img = big(c)
            if img is not None and img.height > 380:
                keep(kind, c, img, "tcgplayer-large", [c[0]])
                got += 1
    json.dump(picked, open(os.path.join(out, "queries.json"), "w"), ensure_ascii=False, indent=0)
    print({k: sum(1 for p in picked if p["kind"] == k) for k in ("must", "en", "ja", "op")})


if __name__ == "__main__":
    main(*sys.argv[1:3])
