"""Draws the app icon: a fan of cards inside camera scan corners. Run: python3 tools/make_icon.py"""
import json
import os
from PIL import Image, ImageDraw, ImageFilter

S = 2048
OUT = os.path.join(os.path.dirname(__file__), "..", "Resources", "Assets.xcassets", "AppIcon.appiconset")


def card(w, h, face, edge):
    img = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(img)
    d.rounded_rectangle([0, 0, w - 1, h - 1], radius=int(w * 0.07), fill=edge)
    d.rounded_rectangle([int(w * 0.06), int(w * 0.06), w - int(w * 0.06), h - int(w * 0.06)], radius=int(w * 0.04), fill=face)
    d.rounded_rectangle([int(w * 0.12), int(h * 0.12), w - int(w * 0.12), int(h * 0.52)], radius=int(w * 0.03),
                        fill=tuple(min(255, c + 40) for c in face[:3]) + (255,))
    for i in range(3):
        y = int(h * (0.62 + i * 0.09))
        d.rounded_rectangle([int(w * 0.14), y, int(w * (0.86 - i * 0.12)), y + int(h * 0.035)], radius=8,
                            fill=(255, 255, 255, 120))
    return img


def main():
    bg = Image.new("RGB", (S, S))
    px = ImageDraw.Draw(bg)
    for y in range(S):
        t = y / S
        px.line([(0, y), (S, y)], fill=(int(20 + 10 * t), int(36 + 8 * t), int(52 - 10 * t)))
    glow = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    ImageDraw.Draw(glow).ellipse([S * 0.18, S * 0.12, S * 0.82, S * 0.76], fill=(79, 179, 255, 70))
    bg.paste(glow.filter(ImageFilter.GaussianBlur(160)), (0, 0), glow.filter(ImageFilter.GaussianBlur(160)))

    w, h = 640, 893
    faces = [((240, 90, 70, 255), (255, 214, 90, 255), -16, -330),
             ((70, 150, 240, 255), (255, 214, 90, 255), 0, 0),
             ((70, 200, 120, 255), (255, 214, 90, 255), 16, 330)]
    for face, edge, angle, dx in faces:
        c = card(w, h, face, edge).rotate(angle, expand=True, resample=Image.BICUBIC)
        shadow = Image.new("RGBA", c.size, (0, 0, 0, 0))
        shadow.putalpha(c.split()[3].point(lambda a: int(a * 0.5)))
        shadow = shadow.filter(ImageFilter.GaussianBlur(30))
        x, y = S // 2 - c.size[0] // 2 + dx, S // 2 - c.size[1] // 2 + 60 + abs(dx) // 6
        bg.paste(shadow, (x + 20, y + 40), shadow)
        bg.paste(c, (x, y), c)

    d = ImageDraw.Draw(bg)
    m, L, t = 230, 360, 70
    col = (255, 255, 255)
    for (x, y, sx, sy) in [(m, m, 1, 1), (S - m, m, -1, 1), (m, S - m, 1, -1), (S - m, S - m, -1, -1)]:
        d.rounded_rectangle([min(x, x + sx * L), min(y, y + sy * t), max(x, x + sx * L), max(y, y + sy * t)], radius=30, fill=col)
        d.rounded_rectangle([min(x, x + sx * t), min(y, y + sy * L), max(x, x + sx * t), max(y, y + sy * L)], radius=30, fill=col)
    # the price tag
    d.rounded_rectangle([S * 0.56, S * 0.66, S * 0.86, S * 0.80], radius=60, fill=(70, 217, 138))
    d.ellipse([S * 0.585, S * 0.71, S * 0.62, S * 0.745], fill=(20, 40, 30))

    os.makedirs(OUT, exist_ok=True)
    bg.resize((1024, 1024), Image.LANCZOS).save(os.path.join(OUT, "icon-1024.png"))
    with open(os.path.join(OUT, "Contents.json"), "w") as f:
        json.dump({"images": [{"filename": "icon-1024.png", "idiom": "universal", "platform": "ios", "size": "1024x1024"}],
                   "info": {"author": "xcode", "version": 1}}, f, indent=2)
    with open(os.path.join(OUT, "..", "Contents.json"), "w") as f:
        json.dump({"info": {"author": "xcode", "version": 1}}, f, indent=2)


if __name__ == "__main__":
    main()
