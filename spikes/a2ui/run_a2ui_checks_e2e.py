#!/usr/bin/env python3
"""A2UI v0.9.1 official Checkable `checks` + catalog `functions` + `openUrl` action e2e.

Schema per official https://a2ui.org/specification/v0_9/common_types.json & basic v0.9.1 catalog.json:
  checks: [{condition: DynamicBoolean (e.g. {call, args}), message: string}]
"""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
sys.path.insert(0, os.path.join(ROOT, "spikes/a2ui"))
from a2ui_adapter import eval_a2ui_function

# 1. Unit checks for official functions (14 function definitions)
M = {"user": {"email": "a@b.co", "name": "Ada"}, "age": 16}
check_fn = eval_a2ui_function
PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

check("fn required: non-empty vs empty", check_fn({"call": "required", "args": {"value": "x"}}, M, {}) is True and check_fn({"call": "required", "args": {"value": ""}}, M, {}) is False)
check("fn regex with DynamicString pattern", check_fn({"call": "regex", "args": {"value": {"path": "/user/email"}, "pattern": "^[^@]+@[^@]+$"}}, M, {}) is True)
check("fn length min/max", check_fn({"call": "length", "args": {"value": "abc", "min": 2, "max": 4}}, M, {}) is True and check_fn({"call": "length", "args": {"value": "abcdef", "min": 2, "max": 4}}, M, {}) is False)
check("fn numeric range", check_fn({"call": "numeric", "args": {"value": {"path": "/age"}, "min": 18}}, M, {}) is False and check_fn({"call": "numeric", "args": {"value": 25, "min": 18, "max": 30}}, M, {}) is True)
check("fn email valid/invalid", check_fn({"call": "email", "args": {"value": {"path": "/user/email"}}}, M, {}) is True and check_fn({"call": "email", "args": {"value": "not-email"}}, M, {}) is False)
check("fn and/or/not nested calls", check_fn({"call": "and", "args": {"values": [True, {"call": "not", "args": {"value": False}}]}}, M, {}) is True and check_fn({"call": "or", "args": {"values": [False, {"call": "required", "args": {"value": "a"}}]}}, M, {}) is True)
check("fn formatCurrency & formatNumber", check_fn({"call": "formatCurrency", "args": {"value": 1234.5, "currency": "USD", "decimals": 2}}, M, {}) == "$1,234.50")
check("fn pluralize", check_fn({"call": "pluralize", "args": {"value": 1, "one": "1 item", "other": "many items"}}, M, {}) == "1 item")
check("fn formatDate & formatString", check_fn({"call": "formatDate", "args": {"value": "2026-12-25T10:30:00Z", "format": "yyyy-MM-dd"}}, M, {}) == "2026-12-25" and "Ada" in check_fn({"call": "formatString", "args": {"value": "Hello ${name}"}}, M, {"name": "Ada"}))
check("unknown function fails closed", check_fn({"call": "noSuchFn", "args": {}}, M, {}) is False)

# 2. End-to-end via daemon socket
TMP = "/tmp/hn_a2ui_checks_e2e"
os.makedirs(TMP, exist_ok=True)
sock = os.path.join(TMP, "d.sock")
try: os.unlink(sock)
except FileNotFoundError: pass
dp = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples"], cwd=ROOT)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
for _ in range(200):
    try:
        s.connect(sock); break
    except OSError:
        time.sleep(0.05)
else:
    raise RuntimeError("daemon socket connect timeout: " + sock)
f = s.makefile("rwb", buffering=0)
def call(o):
    f.write((json.dumps(o) + "\n").encode()); line = f.readline()
    return json.loads(line) if line else None
def a2ui(msgs): return call({"op": "a2ui", "messages": msgs})
def elem_text(eid): return (call({"op": "text", "id": SID, "element": eid}) or {}).get("text", "")

CAT = "https://a2ui.org/specification/v0_9/catalogs/basic/catalog.json"
SID = "chkform"
try:
    a2ui([
        {"version": "v0.9", "createSurface": {"surfaceId": SID, "catalogId": CAT}},
        {"version": "v0.9", "updateComponents": {"surfaceId": SID, "components": [
            {"id": "root", "component": "Column", "children": ["em", "cd", "sub", "age", "openb"]},
            {"id": "em", "component": "TextField", "label": "Email", "value": {"path": "/user/email"}},
            {"id": "cd", "component": "TextField", "label": "Code", "value": {"path": "/user/code"}},
            {"id": "age", "component": "Slider", "label": "Age", "min": 0, "max": 100, "value": {"path": "/user/age"},
             "checks": [{"condition": {"call": "numeric", "args": {"value": {"path": "/user/age"}, "min": 18}}, "message": "Must be >= 18"}]},
            {"id": "sub", "component": "Button", "child": "subl", "checks": [
                {"condition": {"call": "required", "args": {"value": {"path": "/user/email"}}}, "message": "Email is required"},
                {"condition": {"call": "email", "args": {"value": {"path": "/user/email"}}}, "message": "Invalid email format"},
                {"condition": {"call": "length", "args": {"value": {"path": "/user/code"}, "min": 4, "max": 8}}, "message": "Code length must be 4-8"}
            ], "action": {"event": {"name": "submit_profile", "context": {"email": {"path": "/user/email"}, "code": {"path": "/user/code"}}}}},
            {"id": "subl", "component": "Text", "text": "Submit Profile"},
            {"id": "openb", "component": "Button", "child": "openl", "action": {"functionCall": {"call": "openUrl", "args": {"url": "https://example.com"}}}},
            {"id": "openl", "component": "Text", "text": "Open docs"}
        ]}},
        {"version": "v0.9", "updateDataModel": {"surfaceId": SID, "path": "/user", "value": {"email": "", "code": "", "age": 16}}}
    ])
    call({"op": "event", "id": SID, "kind": "click", "target": "a2_sub"})
    time.sleep(0.35)
    p1 = call({"op": "a2ui_poll"})
    check("Button checks block empty email action from reaching agent", p1 and p1.get("count") == 0, p1)
    err1 = elem_text("a2_sub_err")
    check("failed check renders official message in UI", err1 == "Email is required", err1)

    # Enter invalid email format + too-short code
    call({"op": "event", "id": SID, "kind": "input", "target": "a2_em", "value": "bad-email"})
    call({"op": "event", "id": SID, "kind": "input", "target": "a2_cd", "value": "12"})
    time.sleep(0.15)
    call({"op": "event", "id": SID, "kind": "click", "target": "a2_sub"})
    time.sleep(0.35)
    p2 = call({"op": "a2ui_poll"})
    err2 = elem_text("a2_sub_err")
    check("invalid email still blocked & shows email format message", p2 and p2.get("count") == 0 and err2 == "Invalid email format", (p2, err2))

    # Fill valid values -> action flows through, checks clear
    call({"op": "event", "id": SID, "kind": "input", "target": "a2_em", "value": "alice@example.com"})
    call({"op": "event", "id": SID, "kind": "input", "target": "a2_cd", "value": "ABCD123"})
    time.sleep(0.15)
    call({"op": "event", "id": SID, "kind": "click", "target": "a2_sub"})
    time.sleep(0.4)
    p3 = call({"op": "a2ui_poll"})
    check("passing checks forward official v0.9.1 action with live context", p3 and p3.get("count") == 1 and p3["messages"][0]["action"]["name"] == "submit_profile" and p3["messages"][0]["action"]["context"] == {"email": "alice@example.com", "code": "ABCD123"}, p3)
    check("passed check clears previous error message", elem_text("a2_sub_err") == "", elem_text("a2_sub_err"))

    # Input component's own checks via a2ui_validate (age is 16 < 18)
    va = call({"op": "a2ui_validate", "surfaceId": SID})
    check("a2ui_validate flags invalid age checks with message", va and va.get("ok") and va.get("valid") is False and va.get("errors", {}).get("age") == ["Must be >= 18"], va)
    check("a2ui_validate displays input error message in DOM", elem_text("a2_age_err") == "Must be >= 18", elem_text("a2_age_err"))
    call({"op": "event", "id": SID, "kind": "input", "target": "a2_age", "value": "21"})
    time.sleep(0.15)
    va2 = call({"op": "a2ui_validate", "surfaceId": SID})
    check("a2ui_validate passes after age >= 18 and clears message", va2 and va2.get("valid") is True and elem_text("a2_age_err") == "", (va2, elem_text("a2_age_err")))

    # openUrl action compiles to safe sys://open binding (verify via read of html or non-crash click? Check last HTML contains sys://open)
    r_html = call({"op": "eval", "id": SID, "js": 'document.getElementById("a2_openb").value'})
    check("a2ui_validate / openUrl surface healthy after interactions", r_html and r_html.get("ok"), r_html)
finally:
    try: f.close(); s.close()
    except Exception: pass
    dp.terminate()
    try: dp.wait(timeout=3)
    except Exception: dp.kill()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
