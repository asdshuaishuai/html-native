#!/usr/bin/env python3
"""A2UI v0.9.1 adapter end-to-end probe (ADR-002 Phase 3):
- createSurface -> updateComponents (flat adjacency list) -> updateDataModel path binding -> render;
- Button action.event -> engine hx click -> sys://action host queue -> a2ui_poll returns v0.9.1 action;
- action context resolves both data-model path bindings and live TextField values at click time;
- unknown component types degrade to visible placeholder without executing anything;
- malformed envelopes rejected explicitly; deleteSurface closes app.
"""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/a2ui/out"
os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "a2ui.sock")
try: os.unlink(sock)
except FileNotFoundError: pass
daemon = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "examples"], cwd=ROOT)
import atexit as _atexit
def _hn_atexit_guard():
    try:
        if daemon.poll() is None: daemon.kill(); daemon.wait(timeout=2)
    except Exception: pass
_atexit.register(_hn_atexit_guard)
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
def a2ui_msgs(msgs):
    return call({"op": "a2ui", "messages": msgs})

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

CAT = "https://a2ui.org/specification/v0_9/catalogs/basic/catalog.json"
try:
    # 1. Official-style createSurface + updateComponents + updateDataModel
    r1 = a2ui_msgs([
        {"version": "v0.9", "createSurface": {"surfaceId": "flight_search", "catalogId": CAT}},
        {"version": "v0.9", "updateComponents": {
            "surfaceId": "flight_search",
            "components": [
                {"id": "root", "component": "Column", "children": ["header", "card1", "status_t"]},
                {"id": "header", "component": "Text", "variant": "h1", "text": "Outbound Flights"},
                {"id": "card1", "component": "Card", "child": "flight_col"},
                {"id": "flight_col", "component": "Column", "children": ["dest_text", "price_text", "email_in", "btn_row"]},
                {"id": "dest_text", "component": "Text", "text": {"path": "/selectedFlight/destination"}},
                {"id": "price_text", "component": "Text", "text": {"path": "/selectedFlight/price"}},
                {"id": "email_in", "component": "TextField", "label": "Email", "value": {"path": "/form/email"}},
                {"id": "btn_row", "component": "Row", "children": ["btn_sel"]},
                {"id": "btn_sel_label", "component": "Text", "text": "Confirm flight"},
                {"id": "btn_sel", "component": "Button", "child": "btn_sel_label", "action": {
                    "event": {
                        "name": "select_flight",
                        "context": {
                            "flightId": "LH458",
                            "price": {"path": "/selectedFlight/price"},
                            "email": {"path": "/form/email"}
                        }
                    }
                }}
            ]
        }},
        {"version": "v0.9", "updateDataModel": {
            "surfaceId": "flight_search",
            "path": "/selectedFlight",
            "value": {"destination": "Berlin (BER)", "price": 680}
        }},
        {"version": "v0.9", "updateDataModel": {
            "surfaceId": "flight_search",
            "path": "/form",
            "value": {"email": "init@a2ui.org"}
        }}
    ])
    check("A2UI message batch accepted", r1 and r1.get("ok") is True, r1)

    r = call({"op": "text", "id": "flight_search", "element": "a2_dest_text"})
    check("data-bound Text resolves path /selectedFlight/destination", r and r.get("text") == "Berlin (BER)", r)
    r = call({"op": "text", "id": "flight_search", "element": "a2_price_text"})
    check("data-bound Text resolves numeric price 680", r and r.get("text") == "680", r)
    r = call({"op": "eval", "id": "flight_search", "js": 'document.getElementById("a2_email_in").value'})
    check("TextField value bound from /form/email", r and r.get("value") == "init@a2ui.org", r)
    pid_before = next(a["pid"] for a in call({"op": "list"})["apps"] if a["id"] == "flight_search")

    # 2. Incremental updateDataModel changes only text binding; pid preserved (in-place hot reload)
    r2 = a2ui_msgs([
        {"version": "v0.9", "updateDataModel": {"surfaceId": "flight_search", "path": "/selectedFlight/price", "value": 999}}
    ])
    r = call({"op": "text", "id": "flight_search", "element": "a2_price_text"})
    pid_after = next(a["pid"] for a in call({"op": "list"})["apps"] if a["id"] == "flight_search")
    check("updateDataModel single path updates bound text", r and r.get("text") == "999", r)
    check("A2UI surface hot-reloads in same process (pid unchanged)", pid_before == pid_after, (pid_before, pid_after))

    # 3. Type new email into TextField, then click button -> action context should contain NEW live email + price=999
    call({"op": "event", "id": "flight_search", "kind": "click", "target": "a2_email_in"})
    time.sleep(0.15)
    # Clear and type full email via input clear? Simulate via direct text input replacing after backspaces or use fresh field:
    # Click placed cursor at end of "init@a2ui.org"; clear via Home+Delete loop using daemon key_name:
    # Easier: focus input then send 13 backspaces via host script is tedious -> use page starting input with short text "a":
    a2ui_msgs([
        {"version": "v0.9", "updateDataModel": {"surfaceId": "flight_search", "path": "/form/email", "value": ""}}
    ])
    call({"op": "event", "id": "flight_search", "kind": "click", "target": "a2_email_in"})
    call({"op": "event", "id": "flight_search", "kind": "text", "value": "bob@example.com"})
    time.sleep(0.2)

    call({"op": "event", "id": "flight_search", "kind": "click", "target": "a2_btn_sel"})
    time.sleep(0.3)
    ap = call({"op": "a2ui_poll"})
    msgs = (ap or {}).get("messages", [])
    check("a2ui_poll produced one action message", len(msgs) == 1, ap)
    act = msgs[0] if msgs else {}
    check("action envelope version v0.9", act.get("version") == "v0.9", act)
    inner = act.get("action", {})
    check("action name & surfaceId & sourceComponentId match v0.9.1 spec",
          inner.get("name") == "select_flight" and inner.get("surfaceId") == "flight_search" and inner.get("sourceComponentId") == "btn_sel", inner)
    ctx = inner.get("context", {})
    check("action context resolves data binding price=999 and live TextField email=bob@example.com",
          ctx.get("price") == 999 and ctx.get("email") == "bob@example.com" and ctx.get("flightId") == "LH458", ctx)
    check("action has ISO timestamp", "T" in inner.get("timestamp", ""), inner)
    # Drain again -> empty queue
    ap2 = call({"op": "a2ui_poll"})
    check("action queue drains cleanly (no duplicate actions)", ap2 and ap2.get("count") == 0, ap2)

    # 4. Security: XSS payload in Text dataModel is escaped, unknown component renders placeholder
    a2ui_msgs([
        {"version": "v0.9", "updateDataModel": {"surfaceId": "flight_search", "path": "/xss", "value": "<script>alert(1)</script>"}},
        {"version": "v0.9", "updateComponents": {
            "surfaceId": "flight_search",
            "components": [
                {"id": "xss_t", "component": "Text", "text": {"path": "/xss"}},
                {"id": "evil", "component": "ScriptRunner", "code": "rm -rf /"},
                {"id": "root", "component": "Column", "children": ["header", "card1", "status_t", "xss_t", "evil"]}
            ]
        }}
    ])
    r = call({"op": "text", "id": "flight_search", "element": "a2_xss_t"})
    check("script tag payload rendered as literal text, not executed", r and "<script>alert(1)</script>" in r.get("text", ""), r)
    r = call({"op": "dom", "id": "flight_search"})
    dom_json = json.dumps(r)
    check("script tag was not parsed into DOM element", '"tag": "script"' not in dom_json and '"script"' not in dom_json.lower().replace("description", ""), r)
    r = call({"op": "text", "id": "flight_search", "element": "a2_evil"})
    check("unregistered component renders visible placeholder (not silent drop)", r and "unsupported component: ScriptRunner" in r.get("text", ""), r)

    # 5. Invalid envelope -> explicit error, no silent acceptance
    bad = call({"op": "a2ui", "messages": [{"version": "1.0", "createSurface": {"surfaceId": "bad"}}]})
    check("wrong protocol version rejected with explicit error", bad and bad.get("ok") is False and "version" in bad.get("error", ""), bad)
    bad2 = call({"op": "a2ui", "messages": [{"version": "v0.9", "createSurface": {"surfaceId": "x"}, "deleteSurface": {"surfaceId": "x"}}]})
    check("envelope with multiple message keys rejected", bad2 and bad2.get("ok") is False, bad2)

    # 6. deleteSurface closes and removes
    d = a2ui_msgs([{"version": "v0.9", "deleteSurface": {"surfaceId": "flight_search"}}])
    lst = call({"op": "list"})
    check("deleteSurface closes surface app", d and d.get("ok") and all(a["id"] != "flight_search" for a in lst.get("apps", [])), lst)
finally:
    try: f.close(); s.close()
    except Exception: pass
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
