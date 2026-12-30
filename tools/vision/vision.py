"""The picture fingerprints: loads the network, makes fingerprints, and writes pictures.bin for the app.

  python3 vision.py train  catalog.json pictures out_dir version   new network settings + every fingerprint + the app's model
  python3 vision.py update catalog.json pictures out_dir           fingerprints for new cards only (runs daily)

Files in out_dir (published on the "vision" branch):
  pictures.bin       the fingerprints the app compares with (see Sources/CardVision.swift for the layout)
  projection.npz     how the network's output is squeezed into a fingerprint
  vision.json        {"version", "cards", "dim"}
  CardVision.mlpackage.zip   the network for the iPhone (only made by "train")
"""
import json
import os
import struct
import sys
import time

import cv2
import numpy as np

sys.path.insert(0, os.path.dirname(__file__))
from pictures import path_for   # noqa: E402

W, H = 224, 308
MODEL = "vit_small_patch14_dinov2.lvd142m"   # DINOv2 (Meta, Apache 2.0 licence)
DIM = 256
GRID = (4, 3)


def trim(img):
    """TCGplayer's pictures have white space around the card; cut it off so it lines up with a photo of the card"""
    g = img.min(axis=2)
    ys, xs = np.where(g < 236)
    if len(xs) < 100:
        return img
    x0, x1, y0, y1 = xs.min(), xs.max() + 1, ys.min(), ys.max() + 1
    w, h = x1 - x0, y1 - y0
    return img[y0:y1, x0:x1] if 0.64 < w / h < 0.8 and h > img.shape[0] * 0.6 else img


def network():
    """Card picture (RGB, 0 to 255) in, squeezed fingerprint out"""
    import timm
    import torch

    class Net(torch.nn.Module):
        def __init__(self):
            super().__init__()
            self.body = timm.create_model(MODEL, pretrained=True, num_classes=0, img_size=(H, W)).eval()
            cfg = self.body.pretrained_cfg
            self.register_buffer("mean", torch.tensor(cfg["mean"]).view(1, 3, 1, 1) * 255)
            self.register_buffer("std", torch.tensor(cfg["std"]).view(1, 3, 1, 1) * 255)
            self.squeeze = None

        def raw(self, x):
            f = self.body.forward_features((x - self.mean) / self.std)
            n = self.body.num_prefix_tokens
            cls, grid = f[:, 0], f[:, n:]
            grid = grid.reshape(-1, H // 14, W // 14, f.shape[-1]).permute(0, 3, 1, 2)
            # the average over 4 x 3 areas of the card: keeps where things are, not just what's there
            rows = [grid[:, :, a:b] for a, b in cuts(H // 14, GRID[0])]
            cells = [r[:, :, :, a:b].mean((2, 3)) for r in rows for a, b in cuts(W // 14, GRID[1])]
            areas = torch.cat(cells, 1)
            norm = lambda v: v / v.pow(2).sum(1, keepdim=True).sqrt()   # noqa: E731
            return torch.cat([norm(cls), norm(areas)], 1)

        def forward(self, x):
            return self.squeeze(self.raw(x))

    return Net().eval()


def cuts(n, parts):
    return [(n * i // parts, n * (i + 1) // parts) for i in range(parts)]


def batches(net, imgs, size=32):
    import torch
    torch.set_num_threads(os.cpu_count())
    out = []
    with torch.inference_mode():
        for i in range(0, len(imgs), size):
            a = np.stack([cv2.resize(x() if callable(x) else x, (W, H), interpolation=cv2.INTER_AREA)[..., ::-1] for x in imgs[i:i + size]])
            out.append(net(torch.from_numpy(a.transpose(0, 3, 1, 2).astype(np.float32).copy())).numpy())
    return np.concatenate(out)


def set_projection(net, mu, P):
    import torch
    layer = torch.nn.Linear(P.shape[0], P.shape[1])
    with torch.no_grad():
        layer.weight.copy_(torch.from_numpy(P.T.astype(np.float32)))
        layer.bias.copy_(torch.from_numpy((-mu @ P).astype(np.float32)))
    net.squeeze = layer.eval()


def unit(x):
    return x / np.maximum(np.linalg.norm(x, axis=1, keepdims=True), 1e-6)


def write_index(path, ids, prints, version):
    prints = unit(prints)
    small = np.round(prints / np.abs(prints).max(axis=1, keepdims=True) * 127).astype(np.int8)
    with open(path, "wb") as f:
        f.write(b"LSV1" + struct.pack("<III", len(ids), small.shape[1], version))
        f.write(np.asarray(ids, "<i4").tobytes())
        f.write(small.tobytes())


def read_index(path):
    data = open(path, "rb").read()
    n, d, version = struct.unpack("<III", data[4:16])
    ids = np.frombuffer(data, "<i4", n, 16)
    return ids, unit(np.frombuffer(data, np.int8, n * d, 16 + 4 * n).reshape(n, d).astype(np.float32)), version


def loader(pics, i):
    def load():
        img = cv2.imread(path_for(pics, i))
        return trim(img) if img is not None else np.full((H, W, 3), 128, np.uint8)
    return load


def save(out, ids, prints, version):
    write_index(os.path.join(out, "pictures.bin"), ids, prints, version)
    json.dump({"version": version, "cards": len(ids), "dim": prints.shape[1], "network": MODEL}, open(os.path.join(out, "vision.json"), "w"))


def train(catalog, pics, out, version):
    os.makedirs(out, exist_ok=True)
    ids = [c[0] for c in json.load(open(catalog, encoding="utf-8"))["cards"] if os.path.exists(path_for(pics, c[0]))]
    net = network()
    net.squeeze = None
    t = time.time()

    class Raw:
        def __call__(self, x):
            return net.raw(x)
    raw_path = os.path.join(out, "raw.npy")
    raw = batches(Raw(), [loader(pics, i) for i in ids]).astype(np.float32)
    print(f"{len(ids)} fingerprints in {time.time() - t:.0f}s, {raw.shape[1]} numbers each")
    mu = raw.mean(0)
    x = raw - mu
    val, vec = np.linalg.eigh((x.T @ x / len(x)).astype(np.float64))
    top = np.argsort(val)[::-1][:DIM]
    P = (vec[:, top] / np.sqrt(np.sqrt(val[top] + 1e-7))).astype(np.float32)
    np.savez(os.path.join(out, "projection.npz"), mu=mu, P=P)
    save(out, ids, x @ P, version)
    set_projection(net, mu, P)
    export(net, out, version)
    if os.path.exists(raw_path):
        os.remove(raw_path)


def export(net, out, version):
    import coremltools as ct
    import torch
    example = torch.rand(1, 3, H, W) * 255
    with torch.inference_mode():
        traced = torch.jit.trace(net, example, check_trace=False)
    m = ct.convert(traced, inputs=[ct.ImageType(name="image", shape=(1, 3, H, W), color_layout=ct.colorlayout.RGB)],
                   outputs=[ct.TensorType(name="fingerprint")], minimum_deployment_target=ct.target.iOS16,
                   compute_precision=ct.precision.FLOAT16)
    # 8-bit weights: a quarter of the size, nearly the same fingerprints
    import coremltools.optimize.coreml as opt
    m = opt.palettize_weights(m, opt.OptimizationConfig(global_config=opt.OpPalettizerConfig(mode="kmeans", nbits=8)))
    m.short_description = "Turns a card picture into a fingerprint. Based on DINOv2 (Apache 2.0)."
    m.user_defined_metadata["version"] = str(version)
    folder = os.path.join(out, "CardVision.mlpackage")
    m.save(folder)
    os.system(f"cd {out} && rm -f CardVision.mlpackage.zip && zip -qr CardVision.mlpackage.zip CardVision.mlpackage && rm -rf CardVision.mlpackage")
    print("model", os.path.getsize(os.path.join(out, "CardVision.mlpackage.zip")) // 1024, "KB")


def update(catalog, pics, out):
    ids, prints, version = read_index(os.path.join(out, "pictures.bin"))
    have = set(ids.tolist())
    new = [c[0] for c in json.load(open(catalog, encoding="utf-8"))["cards"]
           if c[0] not in have and os.path.exists(path_for(pics, c[0]))]
    print(len(new), "new cards")
    if new:
        net = network()
        z = np.load(os.path.join(out, "projection.npz"))
        set_projection(net, z["mu"], z["P"])
        fresh = unit(batches(net, [loader(pics, i) for i in new]))
        save(out, ids.tolist() + new, np.concatenate([prints, fresh]), version)


if __name__ == "__main__":
    if sys.argv[1] == "train":
        train(sys.argv[2], sys.argv[3], sys.argv[4], int(sys.argv[5]))
    else:
        update(*sys.argv[2:5])
