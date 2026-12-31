"""Makes the accuracy test: simulated phone photos of single cards, and which exact card each one is.
Usage: python3 make_photos.py catalog.json queries out_dir [how_many]"""
import json
import os
import random
import sys

import cv2
import numpy as np
from PIL import Image, ImageDraw, ImageFont

sys.path.insert(0, os.path.dirname(__file__))
import messy   # noqa: E402

FONT = "/usr/share/fonts/opentype/noto/NotoSansCJK-Bold.ttc"


def japanese_print(card):
    """A stand-in for a Japanese One Piece card (we have no pictures of real ones): the English card with Japanese
    writing over its rules box and name"""
    img = Image.fromarray(card[..., ::-1]).convert("RGB")
    d = ImageDraw.Draw(img)
    w, h = img.size
    d.rectangle([w * 0.08, h * 0.66, w * 0.92, h * 0.83], fill=(245, 240, 225))
    f = ImageFont.truetype(FONT, int(h * 0.021))
    lines = ["【起動メイン】【ターン1回】自分の場のドン‼を", "自分のデッキの上から1枚をライフの上に加える。", "その後、自分の手札1枚を捨てる。相手のキャラ",
             "1枚までを、持ち主の手札に戻す。【相手のターン中】", "自分のリーダーはパワー+1000。"]
    for i, t in enumerate(lines):
        d.text((w * 0.1, h * (0.67 + i * 0.031)), t, font=f, fill=(20, 20, 20))
    d.rectangle([w * 0.25, h * 0.885, w * 0.75, h * 0.925], fill=(30, 30, 40))
    d.text((w * 0.36, h * 0.887), "聖なる軍子", font=ImageFont.truetype(FONT, int(h * 0.028)), fill=(255, 255, 255))
    return np.asarray(img)[..., ::-1].copy()


def main(catalog, qdir, out, count=420):
    os.makedirs(out, exist_ok=True)
    data = json.load(open(catalog, encoding="utf-8"))
    cards = {c[0]: c for c in data["cards"]}
    queries = json.load(open(os.path.join(qdir, "queries.json")))
    rnd = random.Random(5)
    jobs = []
    must = [q for q in queries if q["kind"] == "must"]
    for q in must:
        for level in messy.LEVELS:
            for take in range(3):
                jobs.append((q, level, take, "en"))
    for q in [q for q in must if q["number"] == "OP18-060"] + rnd.sample([q for q in queries if q["kind"] == "op"], 20):
        jobs.append((q, "clear" if len(jobs) % 2 else "normal", 9, "ja"))
    rest = [q for q in queries if q["kind"] != "must"]
    rnd.shuffle(rest)
    for i, q in enumerate(rest):
        if len(jobs) >= count:
            break
        jobs.append((q, messy.LEVELS[i % 3], 0, "ja" if q["kind"] == "ja" else "en"))
    # The Pokémon TCG data's Base Set pictures are really the first print run: their copyright line says "98, 99", so the
    # right answer for those is the Shadowless card (checked by eye)
    shadowless = {c[2]: c[0] for c in data["cards"] if data["sets"][c[3]][1] == "Base Set (Shadowless)"}
    expected = []
    for n, (q, level, take, lang) in enumerate(jobs):
        clean = cv2.imread(os.path.join(qdir, f"{q['id']}.jpg"))
        if lang == "ja" and q["kind"] != "ja":
            clean = japanese_print(clean)
        r = np.random.default_rng([q["id"], messy.LEVELS.index(level), take, 77])
        turn = {4: 90, 9: 180}.get(n % 12)
        truth = {}
        p, _ = messy.photo(clean, r, level, size=1300, angle=None if turn is None else turn + r.uniform(-5, 5), truth=truth)
        name = f"p{n:04d}.jpg"
        cv2.imwrite(os.path.join(out, name), p, [cv2.IMWRITE_JPEG_QUALITY, 90])
        c = cards[q["id"]]
        answer = shadowless.get(c[2], q["id"]) if q["kind"] == "en" and q["set"] == "Base Set" else q["id"]
        expected.append({"photo": name, "id": answer, "same": q["same"], "kind": q["kind"], "level": level, "language": lang,
                         "name": q["name"], "number": q["number"], "set": q["set"], "turned": turn is not None,
                         "printings": len(c[6]), "truth": truth})
    json.dump(expected, open(os.path.join(out, "expected.json"), "w"), ensure_ascii=False, indent=0)
    print(len(expected), "photos")


if __name__ == "__main__":
    main(*sys.argv[1:4], *(int(a) for a in sys.argv[4:5]))
