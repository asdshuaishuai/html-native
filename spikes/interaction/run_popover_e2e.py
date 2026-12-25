#!/usr/bin/env python3
"""Native Popover API e2e (popover + popovertarget, light dismiss, auto mutual exclusion, Esc, manual)."""
import json, os, subprocess, sys, time
from PIL import Image
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_popover_e2e"
os.makedirs(TMP, exist_ok=True)
PAGE = os.path.join(TMP, "pop.html")
open(PAGE, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<style>body{margin:0;padding:10px;background:#05070c;color:#fff}
button{margin-right:8px;padding:4px 10px;background:#7a8aa0;color:#000;border:1px solid #222}
.pop-panel { width: 240px; height: 80px; margin: 12px; border-radius: 8px; }
#pop1 { background: #202b45; }
#pop3 { background: #3c1e32; }
#popm { background: #203c24; }
</style></head><body>
<div>
  <button id="t1" popovertarget="pop1">Pop 1</button>
  <button id="t3" popovertarget="pop3">Pop 3</button>
  <button id="tm" popovertarget="popm" popovertargetaction="show">Show Manual</button>
</div>
<div class="pop-panel" popover id="pop1">Auto popover one</div>
<div class="pop-panel" popover id="pop3">Auto popover three</div>
<div class="pop-panel" popover="manual" id="popm">Manual popover</div>
</body></html>''')

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

p = subprocess.Popen([HOST, "--daemon", "--page", PAGE, "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "700", "--height", "500", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
    r = p.stdout.readline()
    return json.loads(r.decode()) if r else None

def bg_count(rgb, tag):
    path = os.path.join(TMP, f"pop_{tag}.png")
    time.sleep(0.2)
    call({"op": "shot", "path": path})
    time.sleep(0.12)
    im = Image.open(path).convert("RGB")
    cnt = 0
    for y in range(0, im.height, 3):
        for x in range(0, im.width, 3):
            r, g, b = im.getpixel((x, y))
            if abs(r - rgb[0]) <= 4 and abs(g - rgb[1]) <= 4 and abs(b - rgb[2]) <= 4:
                cnt += 1
    return cnt

POP1_C = (32, 43, 69)   # #202b45
POP3_C = (60, 30, 50)   # #3c1e32
POPM_C = (32, 60, 36)   # #203c24

try:
    time.sleep(0.45)
    check("popovers hidden initially", bg_count(POP1_C, "init") < 100, bg_count(POP1_C, "init"))

    call({"op": "event", "kind": "click", "target": "t1"})
    time.sleep(0.1)
    check("popovertarget opens pop1", bg_count(POP1_C, "open1") > 500)

    call({"op": "event", "kind": "click", "x": 600, "y": 420})
    time.sleep(0.2)
    check("light dismiss: clicking outside closes auto popover", bg_count(POP1_C, "dismiss1") < 100, bg_count(POP1_C, "dismiss1"))

    call({"op": "event", "kind": "click", "target": "t1"})
    time.sleep(0.15)
    call({"op": "event", "kind": "click", "target": "t3"})
    time.sleep(0.15)
    c1 = bg_count(POP1_C, "after_t3_1")
    c3 = bg_count(POP3_C, "after_t3_3")
    check("auto popovers are mutually exclusive (opening pop3 closes pop1)", c1 < 100 and c3 > 500, (c1, c3))

    call({"op": "event", "kind": "key", "key_name": "escape"})
    time.sleep(0.2)
    check("Escape key closes open auto popovers", bg_count(POP3_C, "after_esc") < 100)

    call({"op": "event", "kind": "click", "target": "tm"})
    time.sleep(0.15)
    call({"op": "event", "kind": "click", "x": 600, "y": 420})
    time.sleep(0.15)
    check("manual popover is NOT closed by outside click (light dismiss exempt)", bg_count(POPM_C, "manual_outside") > 500)
finally:
    try: call({"op": "close"}); p.wait(timeout=5)
    except Exception: p.kill()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
