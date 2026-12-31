"""Turns a clean card picture into something like a phone photo: bad cropping, sleeves, glare, blur, poor light,
fingers, low resolution. Used to test the scanner. These are simulated photos, not real ones."""
import cv2
import numpy as np

LEVELS = ("clear", "normal", "hard")


def rounded(card):
    """White or see-through scan corners become the table"""
    h, w = card.shape[:2]
    mask = np.zeros((h, w), np.uint8)
    r = int(h * 0.036)
    cv2.rectangle(mask, (r, 0), (w - r, h), 255, -1)
    cv2.rectangle(mask, (0, r), (w, h - r), 255, -1)
    for x, y in ((r, r), (w - r - 1, r), (r, h - r - 1), (w - r - 1, h - r - 1)):
        cv2.circle(mask, (x, y), r, 255, -1)
    return mask


def table(h, w, rnd):
    base = np.array(rnd.choice([[28, 32, 40], [200, 204, 208], [60, 90, 120], [90, 60, 40], [45, 45, 45], [235, 235, 235]]), float)
    noise = cv2.resize(rnd.normal(0, 1, (h // 40 + 2, w // 8 + 2)), (w, h), interpolation=cv2.INTER_CUBIC)
    return np.clip(base + noise[..., None] * rnd.uniform(2, 12), 0, 255)


def photo(card, rnd, level="normal", size=900, angle=None, truth=None):
    """card: BGR uint8. truth: a dict that gets what was done to the photo. Returns a photo of the one card (BGR uint8) and where its corners are (tl, tr, br, bl)"""
    k = {"clear": 0.45, "normal": 1.0, "hard": 1.8}[level]
    ch = size
    cw = int(ch * 63 / 88)
    card = cv2.resize(card, (cw, ch), interpolation=cv2.INTER_AREA if card.shape[0] > ch else cv2.INTER_CUBIC).astype(float)
    H, W = int(ch * 1.35), int(cw * 1.5)
    bg = table(H, W, rnd)
    # holo shine: a faint rainbow across the card
    if rnd.random() < 0.4:
        yy, xx = np.mgrid[0:ch, 0:cw]
        phase = (xx * rnd.uniform(-1, 1) + yy * rnd.uniform(-1, 1)) / cw * rnd.uniform(4, 14)
        shine = np.stack([np.sin(phase), np.sin(phase + 2.1), np.sin(phase + 4.2)], -1)
        card = card + shine * rnd.uniform(5, 22) * k
    src = np.float32([[0, 0], [cw, 0], [cw, ch], [0, ch]])
    ox, oy = (W - cw) / 2, (H - ch) / 2
    j = 0.035 * k * cw
    dst = src + np.float32([ox, oy]) + rnd.uniform(-j, j, (4, 2)).astype(np.float32)
    a = np.deg2rad(rnd.uniform(-7, 7) * k if angle is None else angle)
    c = np.float32([W / 2, H / 2])
    R = np.float32([[np.cos(a), -np.sin(a)], [np.sin(a), np.cos(a)]])
    turned = abs(np.sin(a)) > 0.7
    if turned:   # a sideways card needs a wide photo
        H, W = W, H
        bg = table(H, W, rnd)
    dst = (dst - c) @ R.T + np.float32([W / 2, H / 2])
    M = cv2.getPerspectiveTransform(src, dst.astype(np.float32))
    warped = cv2.warpPerspective(card, M, (W, H), flags=cv2.INTER_AREA)
    mask = cv2.warpPerspective(rounded(card).astype(float) / 255, M, (W, H))[..., None]
    # shadow
    shadow = cv2.GaussianBlur(np.roll(mask[..., 0], (int(8 * k), int(6 * k)), (0, 1)), (0, 0), 12)[..., None]
    out = bg * (1 - 0.45 * shadow)
    # a sleeve: a clear edge around the card and a slightly milky look
    if rnd.random() < 0.35:
        big = cv2.dilate(mask[..., 0], np.ones((int(cw * 0.05) | 1,) * 2))[..., None]
        out = out * (1 - big * 0.35) + 215 * big * 0.35
        warped = warped * 0.93 + 15
    out = out * (1 - mask) + warped * mask
    # glare
    shiny = np.zeros((H, W), np.float32)
    for _ in range(int(rnd.integers(0, 2 + int(k)))):
        g = np.zeros((H, W), np.float32)
        x, y = rnd.uniform(0.2, 0.8) * W, rnd.uniform(0.15, 0.85) * H
        cv2.ellipse(g, (int(x), int(y)), (int(rnd.uniform(0.05, 0.16) * W * k), int(rnd.uniform(0.02, 0.09) * H * k)),
                    rnd.uniform(0, 180), 0, 360, 1.0, -1)
        g = cv2.GaussianBlur(g, (0, 0), rnd.uniform(8, 28))
        strength = rnd.uniform(0.35, 0.8) * min(1.2, k)
        out = out + (255 - out) * g[..., None] * strength
        shiny = np.maximum(shiny, g * strength)
    # light: brightness, contrast, warm or cold, uneven
    grad = np.linspace(1 - 0.18 * k * rnd.random(), 1 + 0.1 * k * rnd.random(), W)[None, :, None]
    out = (out - 128) * rnd.uniform(1 - 0.22 * k, 1 + 0.12 * k) + 128 + rnd.uniform(-32, 20) * k
    out = out * grad * (1 + rnd.uniform(-0.09, 0.09, 3) * k)
    # a finger or another card over one corner or edge
    finger = level == "hard" and rnd.random() < 0.35
    if finger:
        x, y = dst[int(rnd.integers(0, 4))]
        cv2.ellipse(out, (int(x), int(y)), (int(cw * 0.13), int(ch * 0.12)), rnd.uniform(0, 180), 0, 360, (120, 150, 205), -1)
    out = np.clip(out, 0, 255)
    # blur: out of focus or moving
    s = rnd.uniform(0.2, 1.0) * k * size / 900
    out = cv2.GaussianBlur(out, (0, 0), max(0.3, s))
    if rnd.random() < 0.3 * k:
        n = max(3, int(rnd.uniform(3, 7) * k * size / 900))
        kernel = np.zeros((n, n), np.float32)
        kernel[n // 2] = 1 / n
        rot = cv2.getRotationMatrix2D((n / 2 - 0.5, n / 2 - 0.5), rnd.uniform(0, 180), 1)
        kernel = cv2.warpAffine(kernel, rot, (n, n))
        out = cv2.filter2D(out, -1, kernel / max(kernel.sum(), 1e-3))
    out = np.clip(out + rnd.normal(0, 3.0 * k, out.shape), 0, 255).astype(np.uint8)
    if truth is not None:
        on = mask[..., 0] > 0.5
        # glare: the share of the card where it hides more than half of the print
        truth.update(glare=round(float((shiny[on] > 0.5).mean()), 4), finger=bool(finger), blur=round(float(s / size * 900), 2))
    ok, data = cv2.imencode(".jpg", out, [cv2.IMWRITE_JPEG_QUALITY, int(rnd.uniform(94 - 18 * k, 95))])
    return cv2.imdecode(data, 1), dst


def crop(img, corners, w=448, h=616, off=0.0, rnd=None):
    """Flat picture of the card, with the corners a little off, like a real card finder gets them"""
    q = np.float32(corners)
    if off and rnd is not None:
        q = q + rnd.normal(0, off * np.linalg.norm(q[1] - q[0]), (4, 2)).astype(np.float32)
    M = cv2.getPerspectiveTransform(q, np.float32([[0, 0], [w, 0], [w, h], [0, h]]))
    return cv2.warpPerspective(img, M, (w, h), flags=cv2.INTER_AREA, borderMode=cv2.BORDER_REPLICATE)
