#!/usr/bin/env python3
"""Indeterminate <progress> (no value attr) animated bar pixel verification."""
import json, os, subprocess, sys, time
from PIL import Image, ImageChops
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_indet_prog_e2e"
os.makedirs(TMP, exist_ok=True)
PAGE = os.path.join(TMP, "p.html")
open(PAGE, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<style>body{margin:0;background:#000;padding:10px}
progress{display:block;width:200px;height:20px;margin:0 0 20px 0;padding:0;border:none}</style></head><body>
<progress id="indet"></progress>
<progress id="det" value="25" max="100"></progress>
</body></html>''')

p = subprocess.Popen([HOST, "--daemon", "--page", PAGE, "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "300", "--height", "120", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
    r = p.stdout.readline()
    return json.loads(r.decode()) if r else None

s1 = os.path.join(TMP, "f1.png")
s2 = os.path.join(TMP, "f2.png")
try:
    time.sleep(0.4)
    call({"op": "shot", "path": s1})
    time.sleep(0.45)
    call({"op": "shot", "path": s2})
finally:
    try: call({"op": "close"}); p.wait(timeout=5)
    except Exception: p.kill()

im1 = Image.open(s1).convert("RGB")
im2 = Image.open(s2).convert("RGB")

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

def blue_bbox(im, y0, y1):
    xs = [x for y in range(y0, y1) for x in range(0, 210) if im.getpixel((x, y))[2] > 180 and im.getpixel((x, y))[2] - im.getpixel((x, y))[0] > 80]
    return (min(xs), max(xs), len(set(xs))) if xs else None

b1 = blue_bbox(im1, 5, 40)
b2 = blue_bbox(im2, 5, 40)
print("indet blue x-ranges at t1/t2:", b1, b2)
check("indeterminate progress has moving 35%-width thumb (x range shifts over time, width ~70px)",
      b1 is not None and b2 is not None and (b1[0] != b2[0] or b1[1] != b2[1]) and 50 <= b1[2] <= 85, (b1, b2))
# Determinate second bar (y around 60..85) unchanged between frames
diff_det = ImageChops.difference(im1.crop((0, 50, 220, 95)), im2.crop((0, 50, 220, 95))).getbbox()
check("determinate progress bar stays stationary while indeterminate animates", diff_det is None, diff_det)

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
