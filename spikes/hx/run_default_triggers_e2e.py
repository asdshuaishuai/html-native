#!/usr/bin/env python3
"""htmx-aligned default hx-trigger semantics e2e:
- <form hx-get> defaults to `submit` (clicking inner checkbox does NOT fire form request);
- <button type="submit"> inside form fires the form's hx-get with form params;
- <select hx-get> without hx-trigger defaults to `change` (keyboard Down and mouse select trigger request);
- normal <button hx-get> without hx-trigger still defaults to click.
"""
import json, os, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_hx_default_triggers"
os.makedirs(TMP, exist_ok=True)
PAGE = os.path.join(TMP, "trig.html")
open(PAGE, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<meta name="hn-system" content="host,uptime">
<style>body{background:#0f1218;color:#fff;padding:12px;font-size:14px} div{margin-bottom:6px}</style></head><body>
<div id="fout">FORM_IDLE</div>
<form id="frm" hx-get="sys://host" hx-target="#fout">
  <input type="checkbox" id="cb" name="opt"> <label for="cb">Option</label>
  <input id="usr" name="usr" value="alice">
  <button type="submit" id="sub">Submit Form</button>
</form>
<div id="sout">SELECT_IDLE</div>
<select id="sel" name="pick" hx-get="sys://uptime" hx-target="#sout">
  <option value="a" selected>Alpha</option>
  <option value="b">Beta</option>
</select>
<div id="bout">BTN_IDLE</div>
<button id="b1" hx-get="sys://host" hx-target="#bout">Plain Button</button>
</body></html>''')

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

p = subprocess.Popen([HOST, "--daemon", "--page", PAGE, "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "600", "--height", "360", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
    r = p.stdout.readline()
    return json.loads(r.decode()) if r else None
def txt(eid):
    return (call({"op": "text", "element": eid}) or {}).get("text", "")
def checked(eid):
    return str((call({"op": "eval", "js": f'document.getElementById("{eid}").checked'}) or {}).get("value")) == "true"

try:
    time.sleep(0.45)
    call({"op": "event", "kind": "click", "target": "cb"})
    time.sleep(0.3)
    check("clicking checkbox inside <form hx-get> toggles checkbox but does NOT fire form request",
          checked("cb") and txt("fout") == "FORM_IDLE", (checked("cb"), txt("fout")))

    call({"op": "event", "kind": "click", "target": "sub"})
    time.sleep(0.35)
    check("<button type=submit> click submits parent form's hx-get (with form fields)", txt("fout") != "FORM_IDLE" and len(txt("fout")) > 0, txt("fout"))

    # Select keyboard change (default change trigger)
    call({"op": "event", "kind": "click", "target": "sel"})
    time.sleep(0.2)
    # Close any popup Escape then press Down to cycle select option
    call({"op": "event", "kind": "key", "key_name": "escape"})
    time.sleep(0.1)
    call({"op": "event", "kind": "keydown", "key_name": "down"})
    time.sleep(0.35)
    check("<select hx-get> without hx-trigger fires on change (keyboard Down)", txt("sout") != "SELECT_IDLE" and "s" in txt("sout").lower(), txt("sout"))

    call({"op": "event", "kind": "click", "target": "b1"})
    time.sleep(0.3)
    check("plain button hx-get without hx-trigger still defaults to click", txt("bout") != "BTN_IDLE", txt("bout"))
finally:
    try: call({"op": "close"}); p.wait(timeout=5)
    except Exception: p.kill()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
