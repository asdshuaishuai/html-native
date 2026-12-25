#!/usr/bin/env python3
"""Input-field selection e2e: double-click select word, highlight pixels, replace selection
by typing, Backspace deletes selection, and Cmd+A selects input text only (not whole document).
"""
import json, os, subprocess, sys, time
from PIL import Image
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_input_sel_e2e"
os.makedirs(TMP, exist_ok=True)
PAGE = os.path.join(TMP, "in.html")
open(PAGE, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<meta name="hn-system" content="clipboard">
<style>body{margin:0;background:#101828;color:#eee;font-size:16px;padding:12px}
input{width:360px;height:32px;font-size:16px;background:#1c2742;color:#fff;padding:0 6px;border:1px solid #3b5bfd}
p{margin-top:24px;font-size:16px}</style></head><body>
<input id="fld" name="fld" value="hello desktop world">
<p id="other">Outside paragraph text for Cmd+A check</p>
</body></html>''')

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

p = subprocess.Popen([HOST, "--daemon", "--page", PAGE, "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "640", "--height", "260", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
    line = p.stdout.readline()
    return json.loads(line.decode()) if line else None
def val():
    return (call({"op": "eval", "js": 'document.getElementById("fld").value'}) or {}).get("value", "")
def has_sel_blue(path):
    im = Image.open(path).convert("RGB")
    for y in range(12, 48):
        for x in range(12, 360):
            r, g, b = im.getpixel((x, y))
            # selection fill rgba(45,105,215,165) over input bg #1c2742 -> blue dominant
            if b > 150 and b - r > 55:
                return True
    return False

try:
    time.sleep(0.45)
    # Focus input by clicking near left ("hello" area), then double-click around "desktop"
    call({"op": "event", "kind": "click", "target": "fld"})
    time.sleep(0.15)
    # Compute desktop center: input box x=12, padding 6, font-size 16 -> "hello " ~ 40px, "desktop" ~ 58px -> center around x=12+6+40+29 = 87
    dc_x = 86
    call({"op": "event", "kind": "click", "x": dc_x, "y": 28})
    time.sleep(0.12)
    call({"op": "event", "kind": "click", "x": dc_x, "y": 28})
    time.sleep(0.25)
    shot_sel = os.path.join(TMP, "in_sel.png")
    call({"op": "shot", "path": shot_sel})
    check("double-click in input paints input selection highlight", has_sel_blue(shot_sel), shot_sel)

    # Type to replace selected word
    call({"op": "event", "kind": "text", "value": "native"})
    time.sleep(0.25)
    check("typing replaces double-click selected word in input", val() == "hello native world", val())

    # Double-click "native" and delete with Backspace
    # "hello " is ~40px -> "native" center around x = 12+6+40+28 = 86 (roughly same position)
    call({"op": "event", "kind": "click", "x": 86, "y": 28})
    time.sleep(0.12)
    call({"op": "event", "kind": "click", "x": 86, "y": 28})
    time.sleep(0.2)
    call({"op": "event", "kind": "keydown", "key_name": "backspace"})
    time.sleep(0.25)
    v_del = val()
    check("Backspace deletes double-click selected word", "native" not in v_del and "world" in v_del, v_del)

    # Reset input value then test Cmd+A inside input (not document select-all)
    call({"op": "event", "kind": "input", "target": "fld", "value": "hello desktop world"})
    time.sleep(0.15)
    call({"op": "event", "kind": "click", "target": "fld"})
    time.sleep(0.15)
    call({"op": "event", "kind": "key", "key_name": "a", "mods": 8})
    time.sleep(0.2)
    call({"op": "event", "kind": "text", "value": "all replaced"})
    time.sleep(0.25)
    check("Cmd+A inside focused input selects input value (typing replaces whole input)", val() == "all replaced", val())
    # Cmd+C on input selection copies exact input text without inserting 'c'
    call({"op": "event", "kind": "input", "target": "fld", "value": "hello copy test"})
    time.sleep(0.15)
    call({"op": "event", "kind": "click", "target": "fld"})
    time.sleep(0.1)
    call({"op": "event", "kind": "key", "key_name": "a", "mods": 8})
    time.sleep(0.15)
    call({"op": "event", "kind": "key", "key_name": "c", "mods": 8})
    time.sleep(0.4)
    clip_in = subprocess.check_output(["pbpaste"]).decode("utf-8", errors="replace")
    check("Cmd+C on Cmd+A-selected input copies exact input text (no 'c' typed)", clip_in == "hello copy test", repr(clip_in))
finally:
    try: call({"op": "close"}); p.wait(timeout=5)
    except Exception: p.kill()

err_log = ""
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
