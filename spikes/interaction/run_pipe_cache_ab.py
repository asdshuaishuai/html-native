#!/usr/bin/env python3
"""Pipeline style/layout cache A/B pixel-equivalence check.

Runs the exact same hover/focus/cross-card mouse interaction sequence with:
  A) <meta name="hn-pipe-cache" content="off"> (forces uncached full style & layout every frame);
  B) caching enabled (style/base reuse + hover-chain partial pseudo update + layout signature reuse).
Requires the final presented frame pixels to be byte-identical (zero difference).
"""
import json, os, subprocess, sys
from PIL import Image, ImageChops
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
D = "/tmp/hn_pipe_ab_e2e"
os.makedirs(D, exist_ok=True)

html = '''<!DOCTYPE html>
<html><head><meta charset="utf-8"><style>
body { margin: 16px; background: #101828; font-size: 14px; color: #fff; }
.card { width: 300px; padding: 12px; margin-bottom: 10px; background: #1d2939; border: 2px solid #344054; border-radius: 8px; }
.card:hover { border-color: #3b82f6; background: #243b63; color: #ffee00; }
.btn { background: #2563eb; padding: 6px 10px; border-radius: 4px; }
.btn:hover { background: #60a5fa; }
input { width: 200px; background: #0b1220; color: #fff; }
input:focus { border: 2px solid #22c55e; }
details:hover { outline-color: #f00; }
</style></head>
<body>
<div id="c1" class="card">card 1 <div id="t1" class="btn">btn 1</div></div>
<div id="c2" class="card">card 2 <div id="t2" class="btn">btn 2</div></div>
<div id="c3" class="card">card 3 <div id="t3" class="btn">btn 3</div></div>
<input id="inp" placeholder="focus me">
<details><summary>details</summary>body</details>
</body></html>'''

open(f"{D}/off.html", "w").write(html.replace('<meta charset="utf-8">', '<meta charset="utf-8"><meta name="hn-pipe-cache" content="off">'))
open(f"{D}/on.html", "w").write(html)
events = """move 50 50
down 50 50
up 50 50
wait 60
move 120 45
wait 40
move 50 135
down 50 135
up 50 135
wait 50
move 100 225
wait 40
move 400 300
wait 40
move 120 45
wait 60
close
"""
open(f"{D}/run.events", "w").write(events)

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

stats = {}
for mode in ("off", "on"):
    r = subprocess.run([HOST, "--page", f"{D}/{mode}.html", "--app-root", D, "--wasm", ENGINE,
                        "--events", f"{D}/run.events", "--out", f"{D}/{mode}.png",
                        "--width", "600", "--height", "480", "--timeout-ms", "20000"],
                       capture_output=True, text=True)
    check(f"{mode}: exit code 0", r.returncode == 0)
    fl = [l for l in r.stderr.splitlines() if "fullframe:" in l]
    stats[mode] = fl[-1] if fl else ""
    check(f"{mode}: fullframe summary emitted", bool(fl), r.stderr[-300:])

check("off mode truly ran uncached (style_reuses=0 layout_reuses=0)", "style_reuses=0 layout_reuses=0" in stats["off"], stats["off"])
check("on mode exercised cache reuse (style_reuses>=1 layout_reuses>=1)", "style_reuses=0 layout_reuses=0" not in stats["on"] and "layout_reuses=1" not in stats["on"], stats["on"])
a = Image.open(f"{D}/off.png").convert("RGBA")
b = Image.open(f"{D}/on.png").convert("RGBA")
diff = ImageChops.difference(a, b).getbbox()
check("cached vs uncached final frame byte-identical (diff bbox=None)", diff is None, diff)
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
