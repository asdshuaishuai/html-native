#!/usr/bin/env python3
"""<dialog> native declarative behavior e2e (no JS):
- closed <dialog> (without open attr) is not rendered (background box absent);
- commandfor="..." command="show-modal" opens it (rendered box pixels appear);
- form method="dialog" button closes it;
- commandfor default toggle opens/closes on repeated clicks.
"""
import json, os, subprocess, sys, time
from PIL import Image
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_dialog_e2e"
os.makedirs(TMP, exist_ok=True)
PAGE = os.path.join(TMP, "dlg.html")
open(PAGE, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<style>body{margin:0;padding:10px;background:#05070c;color:#fff}button{margin-right:8px;padding:4px 10px}</style>
</head><body>
<button id="b_open" commandfor="d1" command="show-modal">Open Dialog</button>
<button id="b_tog" commandfor="d1">Toggle Dialog</button>
<dialog id="d1">
  <div>Native dialog content</div>
  <form method="dialog"><button id="b_close" type="button">Close via method=dialog</button></form>
</dialog>
</body></html>''')

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

p = subprocess.Popen([HOST, "--daemon", "--page", PAGE, "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "640", "--height", "420", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
    r = p.stdout.readline()
    return json.loads(r.decode()) if r else None

def dialog_bg_present(tag_name):
    path = os.path.join(TMP, f"{tag_name}.png")
    time.sleep(0.2)
    call({"op": "shot", "path": path})
    time.sleep(0.15)
    im = Image.open(path).convert("RGB")
    # dialog background #1b2438 = (27, 36, 56); sample wide grid points
    cnt = 0
    for y in range(0, im.height, 3):
        for x in range(0, im.width, 3):
            r, g, b = im.getpixel((x, y))
            if abs(r - 27) <= 4 and abs(g - 36) <= 4 and abs(b - 56) <= 4:
                cnt += 1
    return cnt > 200  # 320x140+ dialog interior has thousands of bg pixels

try:
    time.sleep(0.5)
    check("closed <dialog> (no open attr) is initially not rendered", not dialog_bg_present("initial"))

    call({"op": "event", "kind": "click", "target": "b_open"})
    time.sleep(0.2)
    check("commandfor + command=show-modal opens dialog (rendered visible)", dialog_bg_present("opened"))

    call({"op": "event", "kind": "click", "target": "b_close"})
    time.sleep(0.2)
    check("form method=dialog button closes dialog (hidden again)", not dialog_bg_present("after_form_close"))

    call({"op": "event", "kind": "click", "target": "b_tog"})
    time.sleep(0.2)
    check("commandfor default command toggles dialog open", dialog_bg_present("tog_open"))
    call({"op": "event", "kind": "click", "target": "b_tog"})
    time.sleep(0.2)
    check("commandfor toggle closes dialog on second click", not dialog_bg_present("tog_closed"))
finally:
    try: call({"op": "close"}); p.wait(timeout=5)
    except Exception: p.kill()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
