#!/usr/bin/env python3
"""Form constraints & hx input/change triggers e2e (Phase 1 form fidelity):
- maxlength truncates input by Unicode codepoint (not bytes);
- hx-trigger="input" fires when user types (and NOT on initial load);
- hx-trigger="change" fires when checkbox toggled;
- required validation blocks Enter-submit and focuses first invalid field until filled.
"""
import json, os, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_form_constraints"
os.makedirs(TMP, exist_ok=True)
HTML = os.path.join(TMP, "form.html")
open(HTML, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<meta name="hn-system" content="host,uptime">
<style>body{font-size:13px;background:#101828;color:#fff}input,textarea{width:220px}</style></head>
<body>
<div id="liveOut">NOT_FETCHED_YET</div>
<input id="live" name="live" hx-get="sys://host" hx-trigger="input" hx-target="#liveOut">

<input id="lim" name="lim" maxlength="4" placeholder="max4">
<div id="cbOut">CB_NOT_FETCHED</div>
<input type="checkbox" id="cbx" hx-get="sys://uptime" hx-trigger="change" hx-target="#cbOut">

<form id="reqForm">
  <input id="reqName" name="reqName" required value="">
  <input id="reqBtn" type="button" hx-get="sys://host" hx-target="#reqResult">
  <div id="reqResult">REQ_NOT_SUBMITTED</div>
</form>
</body></html>''')

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

p = subprocess.Popen([HOST, "--daemon", "--page", HTML, "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "600", "--height", "400", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode("utf-8")); p.stdin.flush()
    line = p.stdout.readline()
    return json.loads(line.decode("utf-8")) if line else None
def text(el):
    return (call({"op": "text", "element": el}) or {}).get("text", "")
def key(kname):
    call({"op": "event", "kind": "keydown", "key_name": kname})
    time.sleep(0.12)

try:
    time.sleep(0.5)
    # 1. input trigger does NOT fire on load, only on user input
    check("hx-trigger=input does not fire on load", "NOT_FETCHED_YET" in text("liveOut"), text("liveOut"))
    call({"op": "event", "kind": "click", "target": "live"})
    call({"op": "event", "kind": "text", "value": "x"})
    time.sleep(0.4)
    check("hx-trigger=input fires hx on user typing and swaps target", "NOT_FETCHED_YET" not in text("liveOut"), text("liveOut"))

    # 2. maxlength=4 with CJK chars counts codepoints
    call({"op": "event", "kind": "click", "target": "lim"})
    call({"op": "event", "kind": "text", "value": "你好世界再见"})
    time.sleep(0.2)
    v = (call({"op": "eval", "js": 'document.getElementById("lim").value'}) or {}).get("value")
    check("maxlength=4 truncates to 4 Unicode codepoints (你好世界)", v == "你好世界", v)

    # 3. change trigger fires on checkbox toggle
    check("hx-trigger=change not fired before toggle", text("cbOut") == "CB_NOT_FETCHED", text("cbOut"))
    call({"op": "event", "kind": "click", "target": "cbx"})
    time.sleep(0.4)
    check("hx-trigger=change fires on checkbox toggle", text("cbOut") != "CB_NOT_FETCHED", text("cbOut"))

    # 4. required validation on Enter: empty -> blocked (reqResult unchanged); filled -> submits form hx carrier
    call({"op": "event", "kind": "click", "target": "reqName"})
    time.sleep(0.15)
    check("reqResult untouched before Enter", text("reqResult") == "REQ_NOT_SUBMITTED", text("reqResult"))
    key("enter")
    check("empty required field blocks form submission on Enter", text("reqResult") == "REQ_NOT_SUBMITTED", text("reqResult"))

    call({"op": "event", "kind": "text", "value": "Bob"})
    time.sleep(0.15)
    key("enter")
    time.sleep(0.3)
    after_val = text("reqResult")
    check("after filling required field Enter submits form hx carrier", after_val != "REQ_NOT_SUBMITTED" and len(after_val) > 0, after_val)

finally:
    try:
        call({"op": "close"})
        p.wait(timeout=5)
    except Exception:
        p.kill()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
