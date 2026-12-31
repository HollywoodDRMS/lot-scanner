"""Reads the app's own results on the accuracy test, reports how often it found the exact card, and (with --fit) finds
better weights for Sources/Identifier.swift.
Half the cards are used for fitting and the other half for scoring, so the score isn't flattered.
Usage: python3 fit.py expected.json test-results.json [--fit]"""
import json
import sys
import zlib

import numpy as np

FIELDS = ["picture", "noPicture", "numberSame", "numberClose", "numberOtherSet", "numberDifferent", "name", "hpSame", "hpDifferent",
          "setSame", "setDifferent", "languageSame", "languageDifferent", "yearFits", "yearWrong", "special", "stampFits", "stampWrong", "stampMissing"]


def features(o):
    n = o["number"]
    return [o["picture"] if o["hasPicture"] else 0, 0 if o["hasPicture"] else 1, n == 1, n == 0.5, n == -0.5, n == -1,
            o["name"] - 0.6 if o["name"] >= 0 else 0, o["hp"] > 0, o["hp"] < 0, o["set"] > 0, o["set"] < 0, o["language"] > 0, o["language"] < 0,
            o["year"] > 0, o["year"] < 0, bool(o["special"]), o.get("stamp", 0) == 1, o.get("stamp", 0) == -1, o.get("stamp", 0) == -0.5]


def report(expected, results):
    got = {}
    for r in results:
        got.setdefault(r["photo"], []).append(r)
    table, wrong_sure, lines = {}, 0, []
    bins = [[0, 0] for _ in range(5)]
    sure = sure_right = 0
    for e in expected:
        rs = got.get(e["photo"], [])
        r = max(rs, key=lambda x: x["chance"]) if rs else None
        first = r["options"][0]["id"] if r and r["options"] else 0
        exact = first == e["id"]
        top3 = bool(r) and e["id"] in [o["id"] for o in r["options"][:3]]
        lang = bool(r) and r["language"] == e["language"]
        for key in ((e["kind"], e["level"]), ("ALL", e["level"]), ("ALL", "all")):
            t = table.setdefault(key, [0, 0, 0, 0, 0, 0])
            t[0] += 1
            t[1] += exact
            t[2] += top3
            t[3] += bool(r) and r["confidence"] == "sure"
            t[4] += bool(r) and r["confidence"] == "sure" and not exact
            t[5] += lang
        if r:
            b = bins[min(4, int(r["chance"] * 5))]
            b[0] += 1
            b[1] += exact
            if r["confidence"] == "sure":
                sure += 1
                sure_right += exact
        if not exact:
            lines.append(f"  {e['photo']} {e['level']:6s} {e['language']} {e['name']} {e['number']} [{e['set']}] {e['id']} -> "
                         + (f"{r['name'] or 'no pick'} {r['number']} [{r['set']}] {first} {r['confidence']} {r['chance']:.2f} read '{r['readName']}' {r['readNumbers']}"
                            if r else "nothing found"))
    print("cards / exact version right / right one in the top 3 / marked sure / sure but wrong / language right")
    for (k, lv), t in sorted(table.items()):
        n = t[0]
        print(f"  {k:5s} {lv:7s} {n:4d}  {100 * t[1] / n:5.1f}%  {100 * t[2] / n:5.1f}%  {100 * t[3] / n:5.1f}%  {t[4]:3d}  {100 * t[5] / n:5.1f}%")
    print("when it says a chance, how often it was right:",
          "  ".join(f"{i * 20}-{i * 20 + 20}%: {b[1]}/{b[0]}" for i, b in enumerate(bins)))
    if sure:
        print(f"when marked sure it was right {sure_right} of {sure} times ({100 * sure_right / sure:.1f}%)")
    # did it notice what was wrong with the photo?
    for name, key, real in (("glare", "glareOn", lambda t: t["glare"] > 0.03), ("finger", "coveredOn", lambda t: t["finger"])):
        seen = [(real(e["truth"]), e["truth"][name] == 0 if name == "glare" else not e["truth"]["finger"], bool(r.get(key)), name in r.get("spots", []))
                for e in expected if e.get("truth") for r in [max(got.get(e["photo"], []), key=lambda x: x["chance"], default=None)] if r]
        yes, no = [s[2:] for s in seen if s[0]], [s[2:] for s in seen if s[1]]
        if yes and no:
            print(f"{name}: spotted in {sum(s for _, s in yes)} of {len(yes)} photos that have it, wrongly in {sum(s for _, s in no)} of {len(no)} that don't; "
                  f"warned that it hides something in {sum(w for w, _ in yes)} and wrongly in {sum(w for w, _ in no)}")
    print("\nwrong:")
    print("\n".join(lines))


def fit(expected, results):
    from scipy.optimize import minimize
    truth = {e["photo"]: e["id"] for e in expected}
    rows = []
    for r in results:
        ids = [o["id"] for o in r["options"]]
        t = truth.get(r["photo"])
        if t in ids:
            rows.append((zlib.crc32(str(t).encode()) % 2, np.array([features(o) for o in r["options"]], float), ids.index(t)))
    start = np.array([30, -3, 4, .5, -1, -3, 4, .7, -1.5, 2, -1.5, 1, -4, .3, -1.5, -1, 5, -5, -1.5], float)

    def loss(w, part, keep=0.02):
        s = 0
        for p, X, i in rows:
            if part is None or p == part:
                z = X @ w
                s += np.log(np.exp(z - z.max()).sum()) - (z[i] - z.max())
        return s + keep * (((w - start) / np.maximum(np.abs(start), 1)) ** 2).sum()

    def right(w, part):
        rs = [r for r in rows if part is None or r[0] == part]
        return sum(int(np.argmax(X @ w)) == i for _, X, i in rs), len(rs)
    print("\nweights now:", right(start, None))
    for part in (0, 1):
        w = minimize(loss, start, args=(part, 1.0), method="L-BFGS-B").x
        print(f"fitted on half {part}: that half {right(w, part)}, the other half {right(w, 1 - part)} (before {right(start, 1 - part)})")
    w = minimize(loss, start, args=(None, 1.0), method="L-BFGS-B").x
    print("fitted on all:", right(w, None))
    for f, v in zip(FIELDS, w):
        print(f"        static let {f} = {v:.2f}")


if __name__ == "__main__":
    expected, results = json.load(open(sys.argv[1])), json.load(open(sys.argv[2]))
    done = {}
    for r in results:
        done.setdefault(r["photo"], r["seconds"])
    print(f"{len(done)} of {len(expected)} photos gave a result, {np.median(list(done.values())):.1f} seconds each (on a virtual iPhone)")
    if len(done) < len(expected):
        print(f"NOT COUNTED: {len(expected) - len(done)} photos the test never got to")
        expected = [e for e in expected if e["photo"] in done]
    report(expected, results)
    if "--fit" in sys.argv:
        fit(expected, results)
