"""Compares what the app found in the test photos (test-results.json) with what's really in them (expected.json).
Usage: python3 tools/check_test.py expected.json test-results.json"""
import json
import re
import sys


def simple(s):
    return re.sub(r"[^a-z0-9]+", " ", s.lower()).strip()


def num(s):
    head = (s or "").split("/")[0]
    letters = re.match(r"[A-Za-z]*", head).group(0).upper()
    digits = re.sub(r"\D", "", head[len(letters):])
    return letters + str(int(digits)) if digits else head


def main(expected_path, results_path):
    expected = json.load(open(expected_path))
    results = json.load(open(results_path))
    total = right = found = 0
    for photo, cards in expected.items():
        got = [r for r in results if r["photo"] == photo]
        print(f"\n{photo}: {len(got)} found of {len(cards)}")
        used = set()
        for c in cards:
            total += 1
            hit = None
            for i, r in enumerate(got):
                if i in used:
                    continue
                if simple(c["name"]).split()[0] in simple(r["name"]) and num(c["number"]) == num(r["number"]):
                    hit = i
                    break
            if hit is not None:
                used.add(hit)
                right += 1
                r = got[hit]
                print(f"  OK    {c['name']} {c['number']} -> {r['name']} {r['number']} ({r['set']}) {r['confidence']} ${r['price']:.2f}")
            else:
                print(f"  MISS  {c['name']} {c['number']} ({c['set']})")
        for i, r in enumerate(got):
            if i not in used:
                found += 1
                print(f"  WRONG read '{r['readName']}' '{r['readNumber']}' -> {r['name']} {r['number']} ({r['confidence']})")
    print(f"\n{right} of {total} cards right, {found} wrong or extra")


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2])
