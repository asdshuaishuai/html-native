#!/usr/bin/env python3
"""Native form type=reset e2e: restores initial declared values/checked without firing form hx."""
import json, os, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_form_reset_e2e"
os.makedirs(TMP, exist_ok=True)
PAGE = os.path.join(TMP, "reset.html")
open(PAGE, "w", encoding="utf-8").write('''<!DOCTYPE html><html><head><meta charset="utf-8">
<meta name="hn-system" content="host">
<style>body{background:#101828;color:#eee;font-size:14px;padding:12px}</style></head><body>
<div id="hx_out">HX_NOT_FIRED</div>
<form id="f">
  <input id="name" name="name" value="初始名字">
  <input type="checkbox" id="cb" name="cb" checked><input type="checkbox" id="cb2" name="cb2">
  <button type="reset" id="rst_b">Reset Fields</button>
  <input type="reset" id="rst_i">
  <button type="button" id="sub_btn" hx-get="sys://host" hx-target="#hx_out">Submit via hx</button>
</form>
</body></html>''')

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

p = subprocess.Popen([HOST, "--daemon", "--page", PAGE, "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "520", "--height", "200", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
def call(o):
    p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
    r = p.stdout.readline()
    return json.loads(r.decode()) if r else None
def val(eid):
    return (call({"op": "eval", "js": f'document.getElementById("{eid}").value'}) or {}).get("value")
def chk(eid):
    return str((call({"op": "eval", "js": f'document.getElementById("{eid}").checked'}) or {}).get("value")) == "true"
def out_text():
    return (call({"op": "text", "element": "hx_out"}) or {}).get("text", "")

try:
    time.sleep(0.45)
    check("initial form values loaded", val("name") == "初始名字" and chk("cb") and not chk("cb2"))

    # Mutate controls
    call({"op": "event", "kind": "input", "target": "name", "value": "改过的新名字"})
    call({"op": "event", "kind": "click", "target": "cb"})   # checked -> false
    call({"op": "event", "kind": "click", "target": "cb2"})  # unchecked -> true
    time.sleep(0.25)
    check("user mutations applied before reset", val("name") == "改过的新名字" and not chk("cb") and chk("cb2"))

    # Click <button type="reset">
    call({"op": "event", "kind": "click", "target": "rst_b"})
    time.sleep(0.25)
    check("<button type=reset> restores initial value and checked states", val("name") == "初始名字" and chk("cb") and not chk("cb2"), (val("name"), chk("cb"), chk("cb2")))
    check("reset button does NOT submit form hx-get", out_text() == "HX_NOT_FIRED", out_text())

    # Mutate again and reset via <input type="reset">
    call({"op": "event", "kind": "input", "target": "name", "value": "second mutation"})
    call({"op": "event", "kind": "click", "target": "cb"})
    time.sleep(0.2)
    call({"op": "event", "kind": "click", "target": "rst_i"})
    time.sleep(0.2)
    check("<input type=reset> also restores initial defaults", val("name") == "初始名字" and chk("cb"), (val("name"), chk("cb")))
    call({"op": "event", "kind": "click", "target": "sub_btn"})
    time.sleep(0.3)
    check("control: normal hx submit button still fires hx (hx_out updated)", out_text() != "HX_NOT_FIRED", out_text())
finally:
    try: call({"op": "close"}); p.wait(timeout=5)
    except Exception: p.kill()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
