#!/usr/bin/env python3
"""Input clipboard trio (Cmd+X/C/V), drag selection and Shift+Arrow selection e2e."""
import json, os, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_clip_keys_e2e"
os.makedirs(TMP, exist_ok=True)
PAGE = os.path.join(TMP, "clip.html")
open(PAGE, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<meta name="hn-system" content="clipboard">
<style>body{margin:0;background:#101828;color:#eee;padding:10px}
input{width:360px;height:30px;font-size:16px;padding:0 6px;background:#1c2742;color:#fff;border:1px solid #3b5bfd}</style>
</head><body><input id="fld" name="fld" value="abcdef"></body></html>''')

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

orig_clip = subprocess.check_output(["pbpaste"]).decode("utf-8", errors="replace")
subprocess.run(["pbcopy"], input="PASTED_TOKEN".encode("utf-8"), check=True)

p = subprocess.Popen([HOST, "--daemon", "--page", PAGE, "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "520", "--height", "160", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
    line = p.stdout.readline()
    return json.loads(line.decode()) if line else None
def val():
    return (call({"op": "eval", "js": 'document.getElementById("fld").value'}) or {}).get("value", "")
def set_val(v):
    call({"op": "event", "kind": "input", "target": "fld", "value": v}); time.sleep(0.15)

try:
    time.sleep(0.45)
    # 1. Cmd+V paste into focused input
    call({"op": "event", "kind": "click", "target": "fld"})
    time.sleep(0.15)
    set_val("abc")
    call({"op": "event", "kind": "key", "key_name": "v", "mods": 8})
    time.sleep(0.35)
    check("Cmd+V pastes system clipboard text into input", val() == "abcPASTED_TOKEN", val())

    # 2. Drag selection inside input: from left of 'a' to middle, then type 'X' to replace
    set_val("abcdef")
    call({"op": "event", "kind": "click", "target": "fld"})
    time.sleep(0.1)
    # Find input left box x=10, padding 6 -> start at x=14, drag to x=50
    call({"op": "event", "kind": "down", "x": 14, "y": 25})
    for dx in (20, 30, 40, 50):
        call({"op": "event", "kind": "move", "x": dx, "y": 25})
    call({"op": "event", "kind": "up", "x": 50, "y": 25})
    time.sleep(0.15)
    call({"op": "event", "kind": "text", "value": "Z"})
    time.sleep(0.2)
    v_drag = val()
    check("input drag selection replaced by typed character", v_drag.startswith("Z") and len(v_drag) < 6 and v_drag != "abcdef", v_drag)

    # 3. Shift+Arrow selection: Home -> Shift+Right twice -> type 'XY'
    set_val("abcdef")
    call({"op": "event", "kind": "click", "target": "fld"})
    time.sleep(0.1)
    call({"op": "event", "kind": "keydown", "key_name": "home"})
    time.sleep(0.1)
    call({"op": "event", "kind": "key", "key_name": "right", "mods": 1})
    time.sleep(0.1)
    call({"op": "event", "kind": "key", "key_name": "right", "mods": 1})
    time.sleep(0.1)
    call({"op": "event", "kind": "text", "value": "XY"})
    time.sleep(0.2)
    check("Shift+Right selects 2 chars and typing replaces them ('abcdef' -> 'XYcdef')", val() == "XYcdef", val())

    # 4. Cmd+X cut selected word (Cmd+A then partial Shift selection or double-click 'cutme')
    set_val("keep cutme end")
    call({"op": "event", "kind": "click", "target": "fld"})
    time.sleep(0.1)
    # Cut all via Cmd+A then Cmd+X simplest deterministic check:
    call({"op": "event", "kind": "key", "key_name": "a", "mods": 8})
    time.sleep(0.12)
    call({"op": "event", "kind": "key", "key_name": "x", "mods": 8})
    time.sleep(0.35)
    clip_cut = subprocess.check_output(["pbpaste"]).decode("utf-8", errors="replace")
    check("Cmd+X removes selected text from input and places it on system clipboard",
          val() == "" and clip_cut == "keep cutme end", (val(), clip_cut))
finally:
    try: call({"op": "close"}); p.wait(timeout=5)
    except Exception: p.kill()
    subprocess.run(["pbcopy"], input=orig_clip.encode("utf-8"), check=True)

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
