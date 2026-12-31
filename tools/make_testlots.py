"""Makes test photos of card lots for the screenshot step (the test iPhone has no camera):
real card pictures laid out like photos of a lot: on a table, scattered (some sideways or upside down),
and in a binder page, with a slight camera angle, shadows and glare.
Card pictures come from the free Pokémon TCG data (github.com/PokemonTCG/pokemon-tcg-data).
Writes TestLots/lot-*.jpg and TestLots/expected.json (which card is where).
Usage: python3 tools/make_testlots.py TestLots [cards.json]   (cards.json adds a Japanese test photo)
"""
import io
import json
import math
import os
import random
import sys
import urllib.request

from PIL import Image, ImageDraw, ImageFilter, ImageEnhance

RAW = "https://raw.githubusercontent.com/PokemonTCG/pokemon-tcg-data/master/"
HEADERS = {"User-Agent": "LotScanner/1.0 (github.com/HollywoodDRMS/lot-scanner)"}
# a mix of old and new sets
SETS = ["base1", "base2", "base3", "neo1", "ex12", "dp1", "bw1", "xy1", "sm1", "swsh1", "swsh7",
        "swsh12", "sv1", "sv2", "sv3pt5", "sv4", "sv8", "sv6"]


def fetch(url):
    req = urllib.request.Request(url, headers=HEADERS)
    with urllib.request.urlopen(req, timeout=60) as r:
        return r.read()


def pick_cards(n, seed):
    rnd = random.Random(seed)
    sets = {s["id"]: s for s in json.loads(fetch(RAW + "sets/en.json"))}
    chosen = []
    for sid in rnd.sample(SETS, len(SETS)):
        if len(chosen) >= n:
            break
        try:
            cards = json.loads(fetch(RAW + f"cards/en/{sid}.json"))
        except Exception:
            continue
        for c in rnd.sample(cards, 2):
            if len(chosen) >= n:
                break
            try:
                img = Image.open(io.BytesIO(fetch(c["images"]["large"]))).convert("RGBA")
            except Exception:
                continue
            total = sets[sid].get("printedTotal") or sets[sid].get("total")
            chosen.append({"name": c["name"], "number": f"{c['number']}/{total}", "set": sets[sid]["name"], "img": img})
    return chosen


def japanese_cards(cards_path, n, seed):
    """Modern Japanese cards from our price list, with TCGplayer's pictures (white edges trimmed off)"""
    rnd = random.Random(seed)
    data = json.load(open(cards_path, encoding="utf-8"))
    sets = data["sets"]
    pool = [c for c in data["cards"]
            if len(sets[c[3]]) > 5 and sets[c[3]][5] == "ja" and sets[c[3]][3] >= 2023 and c[6] and "/" in c[2]]
    out = []
    for c in rnd.sample(pool, min(len(pool), n * 3)):
        if len(out) >= n:
            break
        try:
            img = Image.open(io.BytesIO(fetch(f"https://tcgplayer-cdn.tcgplayer.com/product/{c[0]}_in_1000x1000.jpg"))).convert("RGB")
        except Exception:
            continue
        # trim the white space around the card
        gray = img.convert("L").point(lambda v: 255 if v < 235 else 0)
        box = gray.getbbox()
        if not box:
            continue
        img = img.crop(box)
        w, h = img.size
        if not 0.66 < w / h < 0.76:
            continue
        out.append({"name": c[1], "number": c[2], "set": sets[c[3]][1], "img": img.convert("RGBA")})
    return out


def fake_cards(n):
    """No internet (for trying the layout): plain cards with a name and number"""
    out = []
    for i in range(n):
        img = Image.new("RGBA", (734, 1024), (240, 200, 60, 255))
        d = ImageDraw.Draw(img)
        d.rectangle([30, 30, 704, 994], fill=(250, 250, 240, 255))
        d.text((60, 50), f"Card {i}", fill=(0, 0, 0, 255))
        d.text((60, 960), f"{i + 1}/102", fill=(0, 0, 0, 255))
        out.append({"name": f"Card {i}", "number": f"{i + 1}/102", "set": "Fake", "img": img})
    return out


def table(w, h, rnd, dark=True):
    base = (38, 30, 26) if dark else (196, 198, 202)
    img = Image.new("RGB", (w, h), base)
    px = ImageDraw.Draw(img)
    for y in range(0, h, 6):   # wood-ish grain
        shade = rnd.randint(-10, 10)
        px.line([(0, y), (w, y + rnd.randint(-20, 20))], fill=tuple(max(0, min(255, c + shade)) for c in base), width=6)
    return img.filter(ImageFilter.GaussianBlur(2))


def place(bg, card, cx, cy, height, angle, shadow=True):
    c = card.resize((int(height * 734 / 1024), int(height)), Image.LANCZOS)
    # rounded corners
    mask = Image.new("L", c.size, 0)
    ImageDraw.Draw(mask).rounded_rectangle([0, 0, c.size[0] - 1, c.size[1] - 1], radius=int(height * 0.035), fill=255)
    alpha = Image.composite(c.split()[3], Image.new("L", c.size, 0), mask) if c.mode == "RGBA" else mask
    c.putalpha(alpha)
    r = c.rotate(angle, expand=True, resample=Image.BICUBIC)
    if shadow:
        sh = Image.new("RGBA", r.size, (0, 0, 0, 0))
        sh.putalpha(r.split()[3].point(lambda a: int(a * 0.55)))
        sh = sh.filter(ImageFilter.GaussianBlur(14))
        bg.paste(sh, (int(cx - r.size[0] / 2 + 10), int(cy - r.size[1] / 2 + 16)), sh)
    bg.paste(r, (int(cx - r.size[0] / 2), int(cy - r.size[1] / 2)), r)


def camera_angle(img, rnd, amount=0.04):
    w, h = img.size
    d = lambda: rnd.uniform(-amount, amount)
    quad = (w * d(), h * d(), w * d(), h * (1 + d()), w * (1 + d()), h * (1 + d()), w * (1 + d()), h * d())
    return img.transform((w, h), Image.QUAD, quad, resample=Image.BICUBIC)


def finish(img, rnd):
    img = ImageEnhance.Brightness(img).enhance(rnd.uniform(0.9, 1.08))
    return img.filter(ImageFilter.GaussianBlur(0.6))


def main(out_dir, fake=False, cards_path=None):
    os.makedirs(out_dir, exist_ok=True)
    rnd = random.Random(7)
    cards = fake_cards(34) if fake else pick_cards(34, 11)
    print(f"{len(cards)} card pictures")
    expected = {}
    W, H = 4032, 3024

    # 1) 3 x 3 on a table, straight-ish
    img = table(W, H, rnd)
    lot = cards[0:9]
    for i, c in enumerate(lot):
        place(img, c["img"], 760 + (i % 3) * 1250, 520 + (i // 3) * 1000, 900, rnd.uniform(-3, 3))
    img = finish(camera_angle(img, rnd, 0.025), rnd)
    img.save(os.path.join(out_dir, "lot-1-table.jpg"), quality=88)
    expected["lot-1-table.jpg"] = [{k: c[k] for k in ("name", "number", "set")} for c in lot]

    # 2) 12 scattered cards, a couple sideways or upside down
    img = table(W, H, rnd)
    lot = cards[9:21]
    for i, c in enumerate(lot):
        angle = rnd.uniform(-9, 9)
        if i == 4:
            angle += 90
        if i == 9:
            angle += 180
        place(img, c["img"], 560 + (i % 4) * 980 + rnd.randint(-40, 40), 470 + (i // 4) * 1020 + rnd.randint(-30, 30),
              740, angle)
    img = finish(camera_angle(img, rnd, 0.035), rnd)
    img.save(os.path.join(out_dir, "lot-2-scatter.jpg"), quality=86)
    expected["lot-2-scatter.jpg"] = [{k: c[k] for k in ("name", "number", "set")} for c in lot]

    # 3) a 9-pocket binder page, a little glare from the plastic
    img = Image.new("RGB", (W, H), (24, 24, 28))
    page = Image.new("RGB", (2900, 2900), (70, 72, 78))
    pd = ImageDraw.Draw(page)
    lot = cards[21:30]
    for i in range(9):
        x, y = 70 + (i % 3) * 940, 60 + (i // 3) * 950
        pd.rectangle([x, y, x + 880, y + 900], outline=(150, 152, 160), width=6)
    img.paste(page, (566, 62))
    for i, c in enumerate(lot):
        place(img, c["img"], 566 + 70 + 440 + (i % 3) * 940, 62 + 60 + 450 + (i // 3) * 950, 860, rnd.uniform(-1.5, 1.5),
              shadow=False)
    glare = Image.new("L", (W, H), 0)
    gd = ImageDraw.Draw(glare)
    gd.polygon([(1400, 0), (2100, 0), (900, H), (200, H)], fill=60)
    glare = glare.filter(ImageFilter.GaussianBlur(80))
    img = Image.composite(Image.new("RGB", (W, H), (255, 255, 255)), img, glare)
    img = finish(camera_angle(img, rnd, 0.03), rnd)
    img.save(os.path.join(out_dir, "lot-3-binder.jpg"), quality=86)
    expected["lot-3-binder.jpg"] = [{k: c[k] for k in ("name", "number", "set")} for c in lot]

    # 4) Japanese cards on a light table
    if cards_path and os.path.exists(cards_path):
        jp = japanese_cards(cards_path, 6, 5)
        if jp:
            img = table(W, H, rnd, dark=False)
            for i, c in enumerate(jp):
                place(img, c["img"], 760 + (i % 3) * 1250, 800 + (i // 3) * 1350, 1100, rnd.uniform(-4, 4))
            img = finish(camera_angle(img, rnd, 0.03), rnd)
            img.save(os.path.join(out_dir, "lot-4-japanese.jpg"), quality=88)
            expected["lot-4-japanese.jpg"] = [{k: c[k] for k in ("name", "number", "set")} for c in jp]

    # 5) four cards with something wrong: glare on the number, glare on the name, a finger on the corner, blurry
    lot = cards[30:34]
    if len(lot) == 4:
        img = table(W, H, rnd)
        spots = [(1150, 800), (2880, 800), (1150, 2240), (2880, 2240)]
        for c, (x, y) in zip(lot, spots):
            place(img, c["img"], x, y, 1250, rnd.uniform(-4, 4))
        x, y = spots[3]
        area = (x - 560, y - 720, x + 560, y + 720)
        img.paste(img.crop(area).filter(ImageFilter.GaussianBlur(9)), area)
        light = Image.new("L", (W, H), 0)
        ld = ImageDraw.Draw(light)
        x, y = spots[0]
        ld.ellipse([x - 520, y + 470, x + 520, y + 690], fill=250)
        x, y = spots[1]
        ld.ellipse([x - 480, y - 640, x + 160, y - 440], fill=250)
        light = light.filter(ImageFilter.GaussianBlur(24))
        img = Image.composite(Image.new("RGB", (W, H), (255, 255, 252)), img, light)
        x, y = spots[2]
        finger = Image.new("L", (W, H), 0)
        ImageDraw.Draw(finger).rounded_rectangle([x + 170, y + 420, x + 480, y + 1000], radius=150, fill=255)
        img.paste((214, 160, 128), (0, 0), finger.filter(ImageFilter.GaussianBlur(3)))
        img = finish(camera_angle(img, rnd, 0.02), rnd)
        img.save(os.path.join(out_dir, "lot-5-problems.jpg"), quality=86)
        expected["lot-5-problems.jpg"] = [{k: c[k] for k in ("name", "number", "set")} for c in lot]

    with open(os.path.join(out_dir, "expected.json"), "w", encoding="utf-8") as f:
        json.dump(expected, f, ensure_ascii=False, indent=1)
    print("wrote", sorted(os.listdir(out_dir)))


if __name__ == "__main__":
    args = [a for a in sys.argv[1:] if not a.startswith("--")]
    main(args[0], fake="--fake" in sys.argv, cards_path=args[1] if len(args) > 1 else None)
