"""Which picture fingerprint finds the right card most often? Compares models on messy photos of known cards.
Usage: python3 experiment.py catalog.json pictures queries report.txt [gallery_size]"""
import json
import os
import random
import sys
import time

import cv2
import numpy as np
import torch
import timm

sys.path.insert(0, os.path.dirname(__file__))
import messy                          # noqa: E402
from pictures import path_for         # noqa: E402

W, H = 224, 308
torch.set_num_threads(os.cpu_count())


def to_tensor(imgs, mean, std):
    a = np.stack([cv2.resize(i, (W, H), interpolation=cv2.INTER_AREA)[..., ::-1] for i in imgs]).astype(np.float32) / 255
    return torch.from_numpy(((a - mean) / std).transpose(0, 3, 1, 2).astype(np.float32))


def descriptors(name, model, x):
    with torch.inference_mode():
        f = model.forward_features(x)
    out = {}
    if f.ndim == 3:   # ViT: class token + a grid of patch tokens
        n = getattr(model, "num_prefix_tokens", 1)
        cls, grid = f[:, 0], f[:, n:]
        gh, gw = H // 14, W // 14
        grid = grid.reshape(len(x), gh, gw, -1).permute(0, 3, 1, 2)
        out["cls"] = cls
    else:
        grid = f if f.shape[1] > f.shape[-1] else f.permute(0, 3, 1, 2)
    out["mean"] = grid.mean((2, 3))
    out["grid"] = torch.nn.functional.adaptive_avg_pool2d(grid, (4, 3)).flatten(1)
    if "cls" in out:
        out["cls+mean"] = torch.cat([torch.nn.functional.normalize(out["cls"]), torch.nn.functional.normalize(out["mean"])], 1)
    return {k: torch.nn.functional.normalize(v.float()).numpy() for k, v in out.items()}


def run(name, model, mean, std, load, n, batch=32):
    parts, t = {}, time.time()
    for i in range(0, n, batch):
        x = to_tensor([load(j) for j in range(i, min(n, i + batch))], mean, std)
        for k, v in descriptors(name, model, x).items():
            parts.setdefault(k, []).append(v.astype(np.float16))
    return {k: np.concatenate(v) for k, v in parts.items()}, (time.time() - t) / n


def whiten(g, dim):
    mu = g.mean(0)
    x = (g - mu).astype(np.float32)
    val, vec = np.linalg.eigh(x.T @ x / len(x))
    top = np.argsort(val)[::-1][:dim]
    P = vec[:, top] / np.sqrt(val[top] + 1e-6) ** 0.5   # half whitening
    return mu, P


def unit(x):
    return x / np.linalg.norm(x, axis=1, keepdims=True)


def main(catalog, pics, qdir, report, size=16000):
    data = json.load(open(catalog, encoding="utf-8"))
    sets = data["sets"]
    queries = json.load(open(os.path.join(qdir, "queries.json")))
    rnd = random.Random(1)
    have = [c for c in data["cards"] if os.path.exists(path_for(pics, c[0]))]
    need = {i for q in queries for i in q["same"]}
    # every version of the test cards, everything from One Piece, and cards sharing names with the test cards
    names = {q["name"].split(" (")[0] for q in queries}
    first = [c for c in have if c[0] in need or sets[c[3]][6] == "onepiece" or c[1].split(" (")[0] in names]
    seen = {c[0] for c in first}
    rest = [c for c in have if c[0] not in seen]
    gallery = first + rnd.sample(rest, max(0, min(len(rest), size - len(first))))
    ids = np.array([c[0] for c in gallery])
    lines = [f"{len(have)} pictures, gallery {len(gallery)}, {len(queries)} test cards"]
    q_imgs, q_meta = [], []
    for q in queries:
        clean = cv2.imread(os.path.join(qdir, f"{q['id']}.jpg"))
        for level in messy.LEVELS:
            r = np.random.default_rng([q["id"], messy.LEVELS.index(level)])
            p, corners = messy.photo(clean, r, level)
            q_imgs.append(messy.crop(p, corners, off=0.012, rnd=r))
            q_meta.append((q, level))
    for name in ("vit_small_patch14_dinov2.lvd142m", "vit_small_patch14_reg4_dinov2.lvd142m", "mobilenetv4_conv_medium.e500_r256_in1k",
                 "convnextv2_tiny.fcmae_ft_in22k_in1k", "tf_efficientnetv2_s.in21k"):
        try:
            kw = dict(dynamic_img_size=True) if name.startswith("vit") else {}
            model = timm.create_model(name, pretrained=True, num_classes=0, **kw).eval()
            cfg = model.pretrained_cfg
            mean, std = np.float32(cfg["mean"]), np.float32(cfg["std"])
            G, sec = run(name, model, mean, std, lambda j: cv2.imread(path_for(pics, int(ids[j]))), len(ids))
            Q, _ = run(name, model, mean, std, lambda j: q_imgs[j], len(q_imgs))
        except Exception as e:
            lines.append(f"{name}: failed {e!r}"[:300])
            continue
        lines.append(f"\n{name}  {sum(p.numel() for p in model.parameters()) / 1e6:.1f}M parameters, {sec * 1000:.0f} ms a card")
        for k in G:
            for dim in (0, 128, 256):
                g, q = G[k].astype(np.float32), Q[k].astype(np.float32)
                if dim:
                    mu, P = whiten(g, dim)
                    g, q = unit((g - mu) @ P), unit((q - mu) @ P)
                s = q @ g.T
                top = np.argsort(-s, 1)[:, :10]
                res = {}
                for (meta, level), t in zip(q_meta, top):
                    hits = [int(ids[j]) in meta["same"] for j in t]
                    for key in ((meta["kind"], level), ("all", level)):
                        a = res.setdefault(key, [0, 0, 0])
                        a[0] += 1
                        a[1] += hits[0]
                        a[2] += any(hits)
                txt = "  ".join(f"{kk}/{lv} {100 * a[1] / a[0]:.0f}|{100 * a[2] / a[0]:.0f}" for (kk, lv), a in sorted(res.items()))
                lines.append(f"  {k:9s} dim {dim or 'full':>4}: {txt}")
        open(report, "w").write("\n".join(lines))
        print("\n".join(lines[-20:]), flush=True)
    open(report, "w").write("\n".join(lines))


if __name__ == "__main__":
    main(*sys.argv[1:5], *(int(a) for a in sys.argv[5:6]))
