"""Trains the small network that spots what's hidden on a card photo: glare, and fingers or other things on top.
Cards are clean pictures with glare and fingers painted on, so it's known exactly which spots are hidden.

  python3 check.py train pictures out_dir      makes out_dir/CardCheck.mlpackage.zip and out_dir/check.json (how well it does)
  python3 check.py show  pictures out.jpg      a sheet of training examples to look at

In:  "image", the flat card, 160 x 224.   Out: "hidden", 2 x 14 x 10: how much of each spot has glare / is covered (0 to 1)"""
import glob
import json
import os
import shutil
import sys

import cv2
import numpy as np

W, H = 160, 224
ROWS, COLS = 14, 10


def blob(rnd, x, y, rx, ry, angle, soft):
    m = np.zeros((H, W), np.float32)
    cv2.ellipse(m, (int(x), int(y)), (max(1, int(rx)), max(1, int(ry))), angle, 0, 360, 1.0, -1)
    return cv2.GaussianBlur(m, (0, 0), soft)


def example(card, rnd):
    """A made-up photo of the flat card, and how much of every spot is hidden by glare and by things on top"""
    c = cv2.resize(card, (W, H), interpolation=cv2.INTER_AREA).astype(np.float32)
    # the card finder is a little off: some table shows, or an edge is missing
    j = rnd.normal(0, 0.015, (4, 2)) * W
    src = np.float32([[0, 0], [W, 0], [W, H], [0, H]])
    table = np.float32(rnd.uniform(15, 245, 3) * 0.5 + rnd.uniform(15, 245) * 0.5)
    M = cv2.getPerspectiveTransform(src, np.float32(src + j))
    c = cv2.warpPerspective(c, M, (W, H), borderMode=cv2.BORDER_CONSTANT, borderValue=[float(v) for v in table])
    if rnd.random() < 0.35:   # holo shine isn't glare: the print still shows through
        yy, xx = np.mgrid[0:H, 0:W]
        p = (xx * rnd.uniform(-1, 1) + yy * rnd.uniform(-1, 1)) / W * rnd.uniform(4, 16)
        c += np.stack([np.sin(p), np.sin(p + 2.1), np.sin(p + 4.2)], -1) * rnd.uniform(5, 30)
    if rnd.random() < 0.3:    # sleeve
        c = c * rnd.uniform(0.85, 0.95) + rnd.uniform(8, 25)
    glare, over = np.zeros((H, W), np.float32), np.zeros((H, W), np.float32)
    if rnd.random() < 0.55:
        tint = np.float32([255, 255, 255]) * (1 + rnd.uniform(-0.08, 0.02, 3))
        for _ in range(int(rnd.integers(1, 4))):
            if rnd.random() < 0.3:   # a streak, like a lamp in a sleeve
                g = blob(rnd, rnd.uniform(0, W), rnd.uniform(0, H), rnd.uniform(0.4, 1.3) * W, rnd.uniform(0.015, 0.08) * W,
                         rnd.uniform(0, 180), rnd.uniform(1, 6))
            else:
                g = blob(rnd, rnd.uniform(0, W), rnd.uniform(0, H), rnd.uniform(0.04, 0.34) * W, rnd.uniform(0.03, 0.2) * H,
                         rnd.uniform(0, 180), rnd.uniform(1, 9))
            g = np.clip(g * rnd.uniform(0.3, 1.25), 0, 1)
            c = c + (tint - c) * g[..., None]
            glare = np.maximum(glare, g)
    if rnd.random() < 0.35:
        for _ in range(int(rnd.integers(1, 3))):
            s = rnd.random()      # mostly fingers from the side, sometimes something else
            base = np.float32([120, 150, 205]) * s + np.float32([60, 85, 140]) * (1 - s) if rnd.random() < 0.75 else np.float32(rnd.uniform(10, 245, 3))
            base = base * rnd.uniform(0.6, 1.2) + rnd.normal(0, 8, 3)
            side = int(rnd.integers(0, 4))
            x, y = [(rnd.uniform(0, W), 0), (W, rnd.uniform(0, H)), (rnd.uniform(0, W), H), (0, rnd.uniform(0, H))][side]
            long, thin = rnd.uniform(0.12, 0.45) * W, rnd.uniform(0.07, 0.16) * W
            m = blob(rnd, x, y, long, thin, (90 if side in (0, 2) else 0) + rnd.normal(0, 25), rnd.uniform(0.5, 1.5))
            yy, xx = np.mgrid[0:H, 0:W]
            light = 1 + 0.25 * np.sin((xx * rnd.uniform(-1, 1) + yy * rnd.uniform(-1, 1)) / W * 3 + rnd.uniform(0, 6))
            shade = cv2.GaussianBlur(m, (0, 0), 4)[..., None] * rnd.uniform(0, 0.4)
            c = c * (1 - shade * (1 - m[..., None]))
            c = c * (1 - m[..., None]) + base * light[..., None] * m[..., None]
            over = np.maximum(over, m)
            glare = glare * (1 - m)
    c = (c - 128) * rnd.uniform(0.6, 1.15) + 128 + rnd.uniform(-55, 25)
    c = c * (1 + rnd.uniform(-0.1, 0.1, 3)) * np.linspace(rnd.uniform(0.75, 1), 1, W)[None, ::int(rnd.choice([-1, 1])), None]
    if rnd.random() < 0.5:
        c = cv2.GaussianBlur(c, (0, 0), rnd.uniform(0.3, 1.6))
    c = np.clip(c + rnd.normal(0, rnd.uniform(0.5, 6), c.shape), 0, 255).astype(np.uint8)
    # glare hides the print once it's more than about half
    hide = np.clip((glare - 0.35) / 0.3, 0, 1)
    cells = [m.reshape(ROWS, H // ROWS, COLS, W // COLS).mean((1, 3)) for m in (hide, over)]
    return c, np.clip(np.stack(cells), 0, 1).astype(np.float32)


def network():
    import torch
    from torch import nn

    def block(i, o, s=1):
        return nn.Sequential(nn.Conv2d(i, i, 3, s, 1, groups=i, bias=False), nn.BatchNorm2d(i), nn.ReLU(),
                             nn.Conv2d(i, o, 1, bias=False), nn.BatchNorm2d(o), nn.ReLU())

    class Net(nn.Module):
        def __init__(self):
            super().__init__()
            self.near = nn.Sequential(nn.Conv2d(3, 24, 3, 2, 1, bias=False), nn.BatchNorm2d(24), nn.ReLU(), block(24, 32), block(32, 48, 2), block(48, 48),
                                      block(48, 80, 2), block(80, 80), block(80, 128, 2), block(128, 128))
            # the light on the whole card says what counts as bright
            self.all = nn.Sequential(nn.Conv2d(128, 32, 1), nn.ReLU(), nn.Conv2d(32, 128, 1))
            self.far = nn.Sequential(block(128, 128), block(128, 128))
            self.out = nn.Conv2d(128, 2, 1)

        def forward(self, x):
            f = self.near(x / 127.5 - 1)
            f = f + self.all(f.mean((2, 3), keepdim=True))
            return torch.sigmoid(self.out(self.far(f)))

    return Net()


def load(root, most):
    from vision import trim
    files = sorted(glob.glob(os.path.join(root, "*", "*.jpg")))
    np.random.default_rng(3).shuffle(files)
    out = []
    for f in files:
        i = cv2.imread(f)
        if i is not None and i.shape[0] > 150:
            out.append(cv2.resize(trim(i), (W, H), interpolation=cv2.INTER_AREA))
        if len(out) >= most:
            break
    return out


def make(args):
    cards, seed = args
    rnd = np.random.default_rng(seed)
    pairs = [example(c, rnd) for c in cards]
    return np.stack([p[0] for p in pairs]), np.stack([p[1] for p in pairs])


def train(root, out):
    import time
    from concurrent.futures import ProcessPoolExecutor

    import torch
    import torch.nn.functional as F
    os.makedirs(out, exist_ok=True)
    cards = load(root, 9000)
    test, cards = cards[:800], cards[800:]     # tested on cards it never saw
    print(len(cards), "cards to learn from,", len(test), "to test on")
    torch.manual_seed(1)
    net, batch, steps = network(), 64, 5200
    print(sum(p.numel() for p in net.parameters()), "numbers in the network")
    export(network().eval(), out)     # stop now, not after an hour, if it can't be turned into an iPhone network
    opt = torch.optim.AdamW(net.parameters(), 3e-3, weight_decay=1e-3)
    plan = torch.optim.lr_scheduler.OneCycleLR(opt, 3e-3, total_steps=steps)
    rnd, started = np.random.default_rng(5), time.time()
    tensor = lambda x: torch.from_numpy(x[..., ::-1].copy()).permute(0, 3, 1, 2).float()   # noqa: E731
    with ProcessPoolExecutor() as pool:
        jobs = (([cards[i] for i in rnd.integers(0, len(cards), batch)], s) for s in range(steps))
        waiting = [pool.submit(make, next(jobs)) for _ in range(16)]
        for step in range(steps):
            x, y = waiting.pop(0).result()
            j = next(jobs, None)
            if j:
                waiting.append(pool.submit(make, j))
            y = torch.from_numpy(y)
            loss = F.binary_cross_entropy(net(tensor(x)), y, weight=1 + 2 * y)
            opt.zero_grad()
            loss.backward()
            opt.step()
            plan.step()
            if step % 400 == 0:
                print(step, round(float(loss), 4), f"{time.time() - started:.0f} s", flush=True)
    net.eval()
    x, y = make((test, 999))
    with torch.inference_mode():
        p = torch.cat([net(tensor(x[i:i + 64])) for i in range(0, len(x), 64)]).numpy()
    report = {}
    for k, name in enumerate(("glare", "covered")):
        said, real = p[:, k] > 0.5, y[:, k] > 0.5
        clean = y[:, k].max((1, 2)) < 0.05
        big = real.sum((1, 2)) >= 3
        report[name] = {"spots found": round(float((said & real).sum() / max(1, real.sum())), 3),
                        "found spots that are real": round(float((said & (y[:, k] > 0.2)).sum() / max(1, said.sum())), 3),
                        "photos with it that were noticed": round(float((said[big].sum((1, 2)) >= 2).mean()), 3),
                        "photos without it, wrongly flagged": round(float((said[clean].sum((1, 2)) >= 2).mean()), 3)}
    print(json.dumps(report, indent=1))
    json.dump(report, open(os.path.join(out, "check.json"), "w"), indent=1)
    export(net, out)


def export(net, out):
    """The network for the iPhone"""
    import torch
    import coremltools as ct
    sample = torch.rand(1, 3, H, W) * 255
    m = ct.convert(torch.jit.trace(net, sample), inputs=[ct.ImageType(name="image", shape=(1, 3, H, W), color_layout=ct.colorlayout.RGB)],
                   outputs=[ct.TensorType(name="hidden")], minimum_deployment_target=ct.target.iOS16, compute_precision=ct.precision.FLOAT16)
    m.short_description = "Finds glare and fingers on a card photo."
    work = os.path.join(out, "check-tmp")
    m.save(os.path.join(work, "CardCheck.mlpackage"))
    shutil.make_archive(os.path.join(out, "CardCheck.mlpackage"), "zip", work, "CardCheck.mlpackage")
    shutil.rmtree(work)


def show(root, out):
    files = sorted(glob.glob(os.path.join(root, "**", "*.jpg"), recursive=True))
    rnd, tiles = np.random.default_rng(1), []
    for n in range(40):
        c, y = example(cv2.imread(files[n % len(files)]), rnd)
        big = cv2.resize(y.transpose(1, 2, 0), (W, H), interpolation=cv2.INTER_NEAREST)
        marked = c.astype(float) * 0.6
        marked[..., 2] += big[..., 0] * 100
        marked[..., 0] += big[..., 1] * 100
        tiles.append(np.hstack([c, marked.astype(np.uint8)]))
    cv2.imwrite(out, np.vstack([np.hstack(tiles[k:k + 8]) for k in range(0, 40, 8)]))


if __name__ == "__main__":
    {"train": train, "show": show}[sys.argv[1]](*sys.argv[2:4])
