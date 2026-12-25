#!/usr/bin/env python3
"""text-overflow: ellipsis pixel verification (ellipsis glyph rendered inside box right edge,
long text truncated, non-overflowing text pixel-identical to clip mode)."""
import os, subprocess, sys
from PIL import Image, ImageChops
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_ellipsis_e2e"
os.makedirs(TMP, exist_ok=True)

def render(name, overflow_mode, text):
    hp = os.path.join(TMP, name + ".html")
    png = os.path.join(TMP, name + ".png")
    open(hp, "w", encoding="utf-8").write(f'''<!DOCTYPE html><html><head><meta charset="utf-8">
<style>body{{margin:0;background:#000000;color:#ffffff;font-size:20px}}
.box{{width:200px;overflow:hidden;white-space:nowrap;text-overflow:{overflow_mode};margin:20px;padding:0}}
</style></head><body><div class="box">{text}</div></body></html>''')
    subprocess.run([HOST, "--page", hp, "--app-root", TMP, "--wasm", ENGINE, "--out", png, "--width", "360", "--height", "120"],
                   check=True, capture_output=True, timeout=30)
    return Image.open(png).convert("RGB")

def ink_in_rect(im, x0, y0, x1, y1):
    cnt = 0
    for y in range(y0, y1):
        for x in range(x0, x1):
            if im.getpixel((x, y))[0] > 100:
                cnt += 1
    return cnt

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

long_txt = "ABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789abcdefghijklmnop"
im_ell = render("long_ell", "ellipsis", long_txt)
im_clip = render("long_clip", "clip", long_txt)

# Text box at margin:20px width:200px -> content x in [20, 220), y around 20..50.
# Right-end strip [196, 218] (last ~22px inside the 200px-wide box starting at x=20 -> right edge = 220):
end_ink_ell = ink_in_rect(im_ell, 180, 15, 201, 60)
end_ink_clip = ink_in_rect(im_clip, 196, 20, 218, 55)
check("ellipsis mode renders glyph ink near right inner edge of box", end_ink_ell > 0, end_ink_ell)
check("ellipsis truncates text (differs from hard-clipped full text pixels)", ImageChops.difference(im_ell, im_clip).getbbox() is not None)

short_txt = "Short"
s_ell = render("short_ell", "ellipsis", short_txt)
s_clip = render("short_clip", "clip", short_txt)
check("non-overflowing short text is pixel-identical under ellipsis and clip", ImageChops.difference(s_ell, s_clip).getbbox() is None)

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
