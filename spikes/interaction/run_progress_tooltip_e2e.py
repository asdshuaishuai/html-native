#!/usr/bin/env python3
"""<progress> fill ratio rendering and title hover tooltip timing e2e (pixel-level)."""
import json, os, subprocess, sys, time
from PIL import Image, ImageChops
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_prog_tt_e2e"
os.makedirs(TMP, exist_ok=True)

# 1. <progress> fill ratio check
p_page = os.path.join(TMP, "prog.html")
p_png = os.path.join(TMP, "prog.png")
open(p_page, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<style>body{margin:0;background:#000}progress{display:block;width:200px;height:20px;margin:0 0 10px 0;padding:0;border:none}</style>
</head><body>
<progress id="p25" value="25" max="100"></progress>
<progress id="p75" value="75" max="100"></progress>
</body></html>''')
subprocess.run([HOST, "--page", p_page, "--app-root", TMP, "--wasm", ENGINE, "--out", p_png, "--width", "300", "--height", "100"],
               check=True, capture_output=True, timeout=30)
im = Image.open(p_png).convert("RGB")

def fill_cols(y):
    # find contiguous blue fill width from left x=0..210 (bar starts at x=0 because body margin 0)
    cnt = 0
    for x in range(0, 210):
        r, g, b = im.getpixel((x, y))
        if b > 180 and b - r > 80:
            cnt += 1
    return cnt

# Find exact y centers of the two progress bars by scanning rows with blue fill
ys = [y for y in range(im.height) if sum(1 for x in range(0, 40) if im.getpixel((x, y))[2] > 180 and im.getpixel((x, y))[2] - im.getpixel((x, y))[0] > 80) > 20]
y1 = ys[len(ys)//6] if ys else 8
y2 = ys[5*len(ys)//6] if ys else 36
c1 = fill_cols(y1)
c2 = fill_cols(y2)

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

check("progress 25% fills ~50px of 200px bar", abs(c1 - 50) <= 10, c1)
check("progress 75% fills ~150px of 200px bar", abs(c2 - 150) <= 10, c2)

# 2. Tooltip hover delay and dismissal via daemon move events
t_page = os.path.join(TMP, "tt.html")
open(t_page, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<style>body{margin:0;background:#0b0e14;color:#eee;font-size:14px}</style></head><body>
<div id="h" title="Save your work quickly" style="margin:20px;width:120px;height:36px;background:#1c2742;border:1px solid #3b5bfd">HoverMe</div>
</body></html>''')
p = subprocess.Popen([HOST, "--daemon", "--page", t_page, "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "420", "--height", "220", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
    r = p.stdout.readline()
    return json.loads(r.decode()) if r else None
try:
    time.sleep(0.45)
    # Hover over the div (20..140 x, 20..56 y): (60, 36)
    call({"op": "event", "kind": "move", "x": 60, "y": 36})
    time.sleep(0.2)
    s0 = os.path.join(TMP, "tt_early.png")
    call({"op": "shot", "path": s0})
    time.sleep(0.75)  # now >600ms total hover
    s1 = os.path.join(TMP, "tt_late.png")
    call({"op": "shot", "path": s1})
    time.sleep(0.35)
    # Move away to empty area (350, 180) -> tooltip should disappear on repaint
    call({"op": "event", "kind": "move", "x": 350, "y": 180})
    time.sleep(0.4)
    s2 = os.path.join(TMP, "tt_left.png")
    call({"op": "shot", "path": s2})

    im0 = Image.open(s0).convert("RGB")
    im1 = Image.open(s1).convert("RGB")
    im2 = Image.open(s2).convert("RGB")
    # Tooltip box appears below element: y ~ 60..90, x ~ 20..200
    diff_appear = ImageChops.difference(im0.crop((15, 58, 240, 95)), im1.crop((15, 58, 240, 95))).getbbox()
    diff_gone = ImageChops.difference(im1.crop((15, 58, 240, 95)), im2.crop((15, 58, 240, 95))).getbbox()
    check("tooltip appears after hover delay in element-below region", diff_appear is not None, diff_appear)
    check("tooltip disappears when mouse moves away", diff_gone is not None, diff_gone)
finally:
    try: call({"op": "close"}); p.wait(timeout=5)
    except Exception: p.kill()

# <meter> zone coloring: optimum zone green, suboptimal yellow, worst red
m_page = os.path.join(TMP, "meter.html")
m_png = os.path.join(TMP, "meter.png")
open(m_page, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<style>body{margin:0;background:#000}meter{display:block;width:120px;height:16px;margin:0 0 8px 0;padding:0}</style>
</head><body>
<meter id="mg" min="0" max="100" low="30" high="70" optimum="50" value="50"></meter>
<meter id="my" min="0" max="100" low="30" high="70" optimum="50" value="80"></meter>
<meter id="mr" min="0" max="100" low="30" high="70" optimum="90" value="10"></meter>
</body></html>''')
subprocess.run([HOST, "--page", m_page, "--app-root", TMP, "--wasm", ENGINE, "--out", m_png, "--width", "200", "--height", "120"],
               check=True, capture_output=True, timeout=30)
mim = Image.open(m_png).convert("RGB")
def color_stats(pred):
    pts = [(x, y) for y in range(mim.height) for x in range(mim.width) if pred(mim.getpixel((x, y)))]
    if not pts: return 0, 0
    return len(pts), max(p[0] for p in pts) + 1

gn, gx = color_stats(lambda c: c[1] > 170 and c[0] < 80)
yn, yx = color_stats(lambda c: c[0] > 200 and c[1] > 160 and c[2] < 60)
rn, rx = color_stats(lambda c: c[0] > 200 and c[1] < 100 and c[2] < 100)
check("meter optimum value -> green fill ~60px wide", gn > 500 and abs(gx - 60) <= 8, (gn, gx))
check("meter suboptimal value -> yellow fill ~96px wide", yn > 800 and abs(yx - 96) <= 8, (yn, yx))
check("meter worst value -> red fill ~12px wide", rn > 80 and abs(rx - 12) <= 6, (rn, rx))

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
