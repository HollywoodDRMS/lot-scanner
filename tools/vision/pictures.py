"""Downloads TCGplayer's small picture of each card once and keeps it, so the fingerprints can be made from it.
Only pictures we don't have yet are fetched, slowly (about 20 a second). The pictures themselves are never published.
Usage: python3 pictures.py catalog.json pictures_dir [max_new] [pictures.bin]   (cards already in pictures.bin are skipped)"""
import concurrent.futures as cf
import json
import os
import struct
import sys
import threading
import time
import urllib.error
import urllib.request

HEADERS = {"User-Agent": "LotScanner/2.0 (github.com/HollywoodDRMS/lot-scanner)"}
PER_SECOND = 20


def path_for(root, pid):
    return os.path.join(root, str(pid % 100), f"{pid}.jpg")


class Pace:
    def __init__(self, per_second):
        self.gap, self.next, self.lock = 1 / per_second, 0.0, threading.Lock()

    def wait(self):
        with self.lock:
            now = time.time()
            at = max(now, self.next)
            self.next = at + self.gap
        time.sleep(max(0, at - now))


def main(catalog, root, max_new, index=None):
    ids = [c[0] for c in json.load(open(catalog, encoding="utf-8"))["cards"]]
    if index and os.path.exists(index):
        data = open(index, "rb").read()
        n = struct.unpack("<I", data[4:8])[0]
        done = set(struct.unpack(f"<{n}i", data[16:16 + 4 * n]))
        # newest cards first
        ids = sorted((i for i in ids if i not in done), reverse=True)
    missing_file = os.path.join(root, "missing.json")
    os.makedirs(root, exist_ok=True)
    missing = json.load(open(missing_file)) if os.path.exists(missing_file) else {}
    today = int(time.time() // 86400)
    # a card without a picture is tried again after a week
    todo = [i for i in ids if not os.path.exists(path_for(root, i)) and today - missing.get(str(i), 0) >= 7][:max_new]
    print(f"{len(ids)} cards, {len(todo)} pictures to get")
    pace, stop = Pace(PER_SECOND), threading.Event()
    counts = {"ok": 0, "none": 0, "failed": 0}

    def one(pid):
        if stop.is_set():
            return
        for attempt in range(3):
            pace.wait()
            try:
                req = urllib.request.Request(f"https://tcgplayer-cdn.tcgplayer.com/product/{pid}_200w.jpg", headers=HEADERS)
                data = urllib.request.urlopen(req, timeout=30).read()
                if len(data) < 1500:
                    raise ValueError("too small")
                p = path_for(root, pid)
                os.makedirs(os.path.dirname(p), exist_ok=True)
                with open(p + ".tmp", "wb") as f:
                    f.write(data)
                os.replace(p + ".tmp", p)
                counts["ok"] += 1
                return
            except urllib.error.HTTPError as e:
                if e.code in (403, 404):
                    missing[str(pid)] = today
                    counts["none"] += 1
                    return
                if e.code == 429:
                    time.sleep(20)
            except Exception:
                time.sleep(2)
        counts["failed"] += 1
        if counts["failed"] > 300 and counts["failed"] > counts["ok"]:
            stop.set()   # the site is down or doesn't want us: stop asking

    with cf.ThreadPoolExecutor(12) as pool:
        for n, _ in enumerate(pool.map(one, todo)):
            if n % 5000 == 4999:
                print(n + 1, counts, flush=True)
    json.dump(missing, open(missing_file, "w"))
    print("done", counts)


if __name__ == "__main__":
    main(sys.argv[1], sys.argv[2], int(sys.argv[3]) if len(sys.argv) > 3 else 10 ** 9, *sys.argv[4:5])
