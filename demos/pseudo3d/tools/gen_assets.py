#!/usr/bin/env python3
"""生成伪 3D 演示资产（PNG 预览 + PPM 引擎输入）。可复现：python3 gen_assets.py"""
from PIL import Image, ImageDraw, ImageFilter, ImageFont
import math, os

OUT = os.path.join(os.path.dirname(__file__), "..", "assets")
os.makedirs(OUT, exist_ok=True)

CJK = "/System/Library/Fonts/Hiragino Sans GB.ttc"
LATIN = "/System/Library/Fonts/SFNS.ttf"
LATIN_BOLD = "/System/Library/Fonts/Supplemental/Arial Bold.ttf"

def font(path, size):
    try:
        return ImageFont.truetype(path, size)
    except Exception:
        return ImageFont.load_default()

def vgrad(w, h, top, bot):
    img = Image.new("RGB", (w, h))
    px = img.load()
    for y in range(h):
        t = y / max(1, h - 1)
        c = tuple(int(top[i] + (bot[i] - top[i]) * t) for i in range(3))
        for x in range(w):
            px[x, y] = c
    return img

def glow(img, cx, cy, r, color, strength=1.0):
    w, h = img.size
    layer = Image.new("RGBA", (w, h), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    for k in range(10, 0, -1):
        rr = int(r * k / 10)
        a = int(46 * strength * (11 - k) / 10)
        d.ellipse((cx - rr, cy - rr, cx + rr, cy + rr), fill=color + (a,))
    layer = layer.filter(ImageFilter.GaussianBlur(radius=max(2, r // 8)))
    img.alpha_composite(layer) if img.mode == "RGBA" else None

def make_card():
    w, h = 720, 440
    base = vgrad(w, h, (13, 18, 46), (44, 15, 74)).convert("RGBA")
    glow(base, 560, 80, 210, (88, 120, 255), 1.6)
    glow(base, 120, 360, 180, (255, 84, 160), 1.2)
    d = ImageDraw.Draw(base, "RGBA")
    # grid perspective lines
    for i in range(-8, 9):
        x = w // 2 + i * 52
        d.line([(w // 2, 150), (x, h)], fill=(140, 170, 255, 26), width=1)
    for j in range(6):
        y = 170 + int(44 * (j / 5) ** 1.8)
        d.line([(0, y), (w, y)], fill=(140, 170, 255, 22), width=1)
    # ring / orb
    for k, (cx, cy, r, col) in enumerate([(560, 120, 78, (120, 230, 255, 230)), (560, 120, 56, (16, 22, 48, 255)), (560, 120, 36, (255, 210, 120, 240))]):
        d.ellipse((cx - r, cy - r, cx + r, cy + r), outline=col, width=8 if k == 0 else 0, fill=col if k > 0 else None)
    # title
    d.text((48, 54), "NEB", font=font(LATIN_BOLD, 74), fill=(245, 248, 255, 255))
    d.text((52, 138), "PSEUDO 3D / WASM", font=font(LATIN_BOLD, 22), fill=(120, 220, 255, 255))
    d.text((50, 286), "星云 · 伪三维", font=font(CJK, 46), fill=(245, 248, 255, 255))
    d.text((52, 352), "HTML + CSS 超集  ·  MoonBit 引擎", font=font(CJK, 22), fill=(196, 204, 232, 255))
    # chips
    for i, (t, col) in enumerate([("CSS 3D", (120, 220, 255, 255)), ("MESH", (255, 190, 110, 255)), ("WASM", (180, 255, 190, 255))]):
        x = 52 + i * 118
        d.rounded_rectangle((x, 394, x + 100, 422), radius=14, fill=(255, 255, 255, 22), outline=col, width=1)
        d.text((x + 18, 398), t, font=font(LATIN_BOLD, 14), fill=col)
    # border
    d.rounded_rectangle((8, 8, w - 9, h - 9), radius=28, outline=(255, 255, 255, 36), width=2)
    return base.convert("RGB")

def make_mesh():
    w, h = 640, 420
    img = vgrad(w, h, (6, 10, 26), (64, 12, 72)).convert("RGBA")
    glow(img, 190, 150, 170, (40, 200, 255), 1.5)
    glow(img, 470, 260, 190, (255, 70, 140), 1.4)
    d = ImageDraw.Draw(img, "RGBA")
    # sun + horizon
    d.ellipse((430, 70, 590, 230), fill=(255, 196, 96, 240))
    for i in range(8):
        y = 240 + i * 22
        d.rectangle((0, y, w, y + 8), fill=(8, 10, 28, 255))
    # neon grid
    for i in range(-12, 13):
        d.line([(w // 2, 250), (w // 2 + i * 70, h)], fill=(120, 255, 235, 90), width=2)
    for j in range(7):
        y = 255 + int(170 * (j / 6) ** 1.7)
        d.line([(0, y), (w, y)], fill=(120, 255, 235, 80), width=2)
    # floating glyph
    d.text((34, 28), "MESH", font=font(LATIN_BOLD, 64), fill=(245, 248, 255, 255))
    d.text((38, 102), "IMAGE / WAVE / NORMAL", font=font(LATIN_BOLD, 18), fill=(140, 240, 255, 255))
    d.text((34, 350), "图像网格 · 波浪 · 透视", font=font(CJK, 30), fill=(245, 248, 255, 255))
    return img.convert("RGB")

def make_cube():
    w = h = 512
    img = vgrad(w, h, (20, 26, 66), (98, 24, 88)).convert("RGBA")
    glow(img, 256, 240, 210, (90, 160, 255), 1.5)
    d = ImageDraw.Draw(img, "RGBA")
    d.ellipse((96, 80, 416, 400), outline=(255, 255, 255, 60), width=2)
    d.ellipse((140, 124, 372, 356), outline=(120, 240, 255, 160), width=4)
    d.ellipse((190, 174, 322, 306), outline=(255, 204, 120, 220), width=6)
    d.text((154, 196), "N", font=font(LATIN_BOLD, 126), fill=(245, 248, 255, 255))
    d.text((150, 350), "NEB · 3D", font=font(LATIN_BOLD, 26), fill=(190, 240, 255, 255))
    return img.convert("RGB")

def save(name, img):
    png = os.path.join(OUT, name + ".png")
    ppm = os.path.join(OUT, name + ".ppm")
    img.save(png)
    with open(ppm, "wb") as f:
        f.write(b"P6\n%d %d\n255\n" % (img.width, img.height))
        f.write(img.tobytes())
    print(name, img.size, "png", os.path.getsize(png), "ppm", os.path.getsize(ppm))

save("card", make_card())
save("mesh", make_mesh())
save("cube", make_cube())
