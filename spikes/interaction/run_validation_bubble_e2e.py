#!/usr/bin/env python3
"""Form validation error bubble e2e: required & pattern failure render message bubble below input, clearing on fix."""
import json, os, subprocess, sys, time
from PIL import Image
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_val_bubble_e2e"
os.makedirs(TMP, exist_ok=True)
PAGE = os.path.join(TMP, "vb.html")
open(PAGE, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<style>body{margin:0;background:#0f1218;color:#fff;padding:12px;font-size:13px}
input{display:block;width:220px;height:30px;margin-bottom:22px;background:#1c2742;color:#fff}</style></head><body>
<form>
  <input id="req1" name="req1" required value="">
  <input id="pat1" name="pat1" pattern="[0-9]{4}" data-error="PIN 必须是 4 位数字" value="1234">
</form>
</body></html>''')

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

p = subprocess.Popen([HOST, "--daemon", "--page", PAGE, "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "480", "--height", "240", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
    r = p.stdout.readline()
    return json.loads(r.decode()) if r else None

def bubble_count(tag):
    fp = os.path.join(TMP, f"vb_{tag}.png")
    time.sleep(0.2)
    call({"op": "shot", "path": fp})
    time.sleep(0.12)
    im = Image.open(fp).convert("RGBA")
    # Bubble fill is rgba(58,18,26,245) -> high alpha in RGBA PNG with dark reddish RGB
    cnt = 0
    for y in range(0, im.height, 2):
        for x in range(0, im.width, 2):
            r, g, b, a = im.getpixel((x, y))
            if a > 230 and abs(r - 58) <= 5 and abs(g - 18) <= 5 and abs(b - 26) <= 5:
                cnt += 1
    return cnt

try:
    time.sleep(0.45)
    init_c = bubble_count("init")
    check("no validation bubbles initially", init_c < 20, init_c)

    # Focus req1 and press Enter -> required fails -> bubble appears
    call({"op": "event", "kind": "click", "target": "req1"})
    time.sleep(0.15)
    call({"op": "event", "kind": "keydown", "key_name": "enter"})
    time.sleep(0.2)
    c1 = bubble_count("req_err")
    check("required failure renders error bubble below input", c1 > 50, c1)

    # Fill req1 with text -> bubble clears on valid input
    call({"op": "event", "kind": "text", "value": "Alice"})
    time.sleep(0.25)
    c2 = bubble_count("req_fixed")
    check("bubble disappears after user fills required field", c2 < 20, c2)

    # Pattern failure on pat1 (value="abc" does not match [0-9]{4})
    call({"op": "event", "kind": "input", "target": "pat1", "value": "abc"})
    time.sleep(0.15)
    call({"op": "event", "kind": "click", "target": "pat1"})
    time.sleep(0.15)
    call({"op": "event", "kind": "keydown", "key_name": "enter"})
    time.sleep(0.2)
    c3 = bubble_count("pat_err")
    check("pattern mismatch failure renders custom data-error bubble", c3 > 50, c3)
finally:
    try: call({"op": "close"}); p.wait(timeout=5)
    except Exception: p.kill()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
