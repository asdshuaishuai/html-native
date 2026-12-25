#!/usr/bin/env python3
"""<select> dropdown popup interaction + required red-border visual feedback e2e.

Since CI has no visual model, assertions combine:
- DOM state (eval option selected / value snapshot / logs);
- Pixel-level checks via PIL on saved screenshots (popup highlight color appears when open and disappears on close;
  red border #ff4d4f appears on required validation failure and clears after typing).
"""
import json, os, subprocess, sys, time
from PIL import Image
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_select_popup_e2e"
os.makedirs(TMP, exist_ok=True)

SEL_PAGE = os.path.join(TMP, "sel.html")
open(SEL_PAGE, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<meta name="hn-system" content="uptime">
<style>body{margin:0;background:#0f1218;color:#e8eaf0;font-size:13px;padding:10px}
select{width:220px;height:30px;background:#1d273d;color:#fff;border:1px solid #3b5bfd}
</style></head><body>
<select id="s"><option value="a">Alpha</option><option value="b" selected>Beta</option><option value="c">Gamma</option></select>
</body></html>''')

REQ_PAGE = os.path.join(TMP, "req.html")
open(REQ_PAGE, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<style>body{margin:0;background:#0f1218;color:#fff}input{width:220px;height:30px;background:#101828;color:#fff}</style>
</head><body><form><input id="need" name="need" required value=""></form></body></html>''')

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

def run_session(page, script_steps):
    """Start host --daemon, execute list of ops with sleeps, collect stderr, close."""
    p = subprocess.Popen([HOST, "--daemon", "--page", page, "--app-root", TMP, "--wasm", ENGINE,
                          "--width", "480", "--height", "300", "--timeout-ms", "0"],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    def call(o):
        p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
        return json.loads(p.stdout.readline().decode())
    try:
        time.sleep(0.45)
        for op, delay in script_steps:
            if op is not None: call(op)
            if delay > 0: time.sleep(delay)
    finally:
        try:
            call({"op": "close"})
            p.wait(timeout=5)
        except Exception:
            p.kill()
    return p.stderr.read().decode()

def count_popup_blue_pixels(path, y_min=42):
    im = Image.open(path).convert("RGB")
    cnt = 0
    for y in range(y_min, im.height):
        for x in range(4, 240, 2):
            r, g, b = im.getpixel((x, y))
            if b - r > 60 and b > 130:
                cnt += 1
    return cnt

def has_color(path, target, tol=30):
    im = Image.open(path).convert("RGB")
    w, h = im.size
    for y in range(0, h, 2):
        for x in range(0, w, 2):
            r, g, b = im.getpixel((x, y))
            if abs(r - target[0]) <= tol and abs(g - target[1]) <= tol and abs(b - target[2]) <= tol:
                return True
    return False

# Select popup test using coordinates: select box at x=10..230, y=10..40 (padding 10, border 1).
# Click center (100, 25) -> opens popup below select: py0 = b.y + b.h = ~41..46; rows height 26.
# Row 2 (Gamma, index 2) center y = py0 + 2*26 + 13 ≈ 45 + 52 + 13 = 110. Choose x=100.
ev_open = f"{TMP}/open.png"
ev_pick = f"{TMP}/pick.png"
err = run_session(SEL_PAGE, [
    ({"op": "event", "kind": "click", "x": 100, "y": 25}, 0.2),
    ({"op": "shot", "path": ev_open}, 0.15),
    ({"op": "event", "kind": "click", "x": 100, "y": 110}, 0.2),
    ({"op": "shot", "path": ev_pick}, 0.15),
])
check("select popup highlight bar drawn when opened", count_popup_blue_pixels(ev_open) > 100, count_popup_blue_pixels(ev_open))
check("click on row 2 selects option index 2", "select: selected index=2" in err, err[-500:])
check("popup closed after selecting option (blue highlight bar gone)", count_popup_blue_pixels(ev_pick) < 20, count_popup_blue_pixels(ev_pick))

# Keyboard navigation: open via click, press Down (wrap from 2 to 0), Enter to confirm
ev_esc = f"{TMP}/esc.png"
err2 = run_session(SEL_PAGE, [
    ({"op": "event", "kind": "click", "x": 100, "y": 25}, 0.2),
    ({"op": "event", "kind": "key", "key_name": "down"}, 0.1),
    ({"op": "event", "kind": "key", "key_name": "escape"}, 0.2),
    ({"op": "shot", "path": ev_esc}, 0.1),
])
check("Escape closes popup without changing selection", "select: selected index=" not in err2 and count_popup_blue_pixels(ev_esc) < 20, count_popup_blue_pixels(ev_esc))

# Required red border pixel feedback
ev_err = f"{TMP}/invalid.png"
ev_ok = f"{TMP}/valid.png"
err3 = run_session(REQ_PAGE, [
    ({"op": "event", "kind": "click", "target": "need"}, 0.15),
    ({"op": "event", "kind": "keydown", "key_name": "enter"}, 0.2),
    ({"op": "shot", "path": ev_err}, 0.15),
    ({"op": "event", "kind": "text", "value": "ok"}, 0.2),
    ({"op": "shot", "path": ev_ok}, 0.15),
])
check("required validation logs failure", "form: validation failed required id=need" in err3, err3[-400:])
check("invalid required input drawn with red border (#ff4d4f)", has_color(ev_err, (255, 77, 79), 20), ev_err)
check("red border cleared after typing valid text", not has_color(ev_ok, (255, 77, 79), 20), ev_ok)

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
