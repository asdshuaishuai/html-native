#!/usr/bin/env python3
"""A2UI Basic Catalog component coverage & two-way dataModel binding e2e (v0.9.1)."""
import json, os, socket, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = "spikes/a2ui/out"
os.makedirs(OUT, exist_ok=True)
sock = os.path.join(OUT, "a2ui_cat.sock")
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
SID = "prefs"
try:
    r = a2ui_msgs([
        {"version": "v0.9", "createSurface": {"surfaceId": SID, "catalogId": CAT}},
        {"version": "v0.9", "updateComponents": {
            "surfaceId": SID,
            "components": [
                {"id": "root", "component": "Column", "children": ["tabs", "opts", "chk", "sld", "pw", "modal", "submit_b"]},
                {"id": "tabs", "component": "Tabs", "tabs": [
                    {"title": "Account", "child": "acc_col"},
                    {"title": "Privacy", "child": "priv_col"}
                ]},
                {"id": "acc_col", "component": "Column", "children": ["nick_in"]},
                {"id": "nick_in", "component": "TextField", "variant": "shortText", "label": "Nickname", "value": {"path": "/user/nick"}},
                {"id": "priv_col", "component": "Column", "children": ["bio_in"]},
                {"id": "bio_in", "component": "TextField", "variant": "longText", "label": "Bio", "value": {"path": "/user/bio"}},
                {"id": "opts", "component": "ChoicePicker", "variant": "mutuallyExclusive", "displayStyle": "chips", "label": "Theme",
                 "options": [{"label": "Dark", "value": "dark"}, {"label": "Light", "value": "light"}], "value": {"path": "/prefs/theme"}},
                {"id": "chk", "component": "CheckBox", "label": "Enable notifications", "value": {"path": "/prefs/notify"}},
                {"id": "sld", "component": "Slider", "label": "Volume", "min": 0, "max": 100, "value": {"path": "/prefs/vol"}},
                {"id": "pw", "component": "TextField", "variant": "obscured", "label": "PIN", "value": {"path": "/user/pin"}},
                {"id": "modal", "component": "Modal", "trigger": "open_m_t", "content": "modal_txt"},
                {"id": "open_m_t", "component": "Text", "text": "Open help modal"},
                {"id": "modal_txt", "component": "Text", "text": "HELP_MODAL_CONTENT"},
                {"id": "lsub", "component": "Text", "text": "Save preferences"},
                {"id": "submit_b", "component": "Button", "child": "lsub", "action": {
                    "event": {"name": "save_prefs", "context": {
                        "theme": {"path": "/prefs/theme"},
                        "notify": {"path": "/prefs/notify"},
                        "vol": {"path": "/prefs/vol"},
                        "nick": {"path": "/user/nick"},
                        "pin": {"path": "/user/pin"}
                    }}
                }}
            ]
        }},
        {"version": "v0.9", "updateDataModel": {"surfaceId": SID, "path": "/", "value": {
            "user": {"nick": "Alice", "bio": "hello", "pin": "1234"},
            "prefs": {"theme": ["light"], "notify": True, "vol": 30}
        }}}
    ])
    # Note: / form of updateDataModel in spec: path omitted or "/" replaces root
    check("createSurface + 18-component batch applied", r and r.get("ok"), r)

    # Initial bound states
    r = call({"op": "eval", "id": SID, "js": 'document.getElementById("a2_nick_in").value'})
    check("TextField nick initial = Alice", r.get("value") == "Alice", r)
    r = call({"op": "eval", "id": SID, "js": 'document.getElementById("a2_chk").checked'})
    check("CheckBox official `value` boolean bound -> checked=true", r.get("value") == "true", r)
    r = call({"op": "eval", "id": SID, "js": 'document.getElementById("a2_sld").value'})
    check("Slider value bound -> 30", r.get("value") == "30", r)
    r = call({"op": "eval", "id": SID, "js": 'document.getElementById("a2_pw").value'})
    check("Password (obscured) TextField value = 1234", r.get("value") == "1234", r)

    # TextField obscured rendered as input type=password? Verify via form encode or attrs not exposed; check .value exists ok.
    # Tabs: switch to Privacy tab by clicking its label via radio id -> label activation sets radio checked & hides account panel
    # Radio id is tabs_tabs_tab1 (uid = "tabs_" + cid where cid="tabs" -> "tabs_tabs_tab1")
    r_lbl = call({"op": "dom", "id": SID})
    dom_list = (r_lbl or {}).get("dom", [])
    radio_ids = [x.split("#", 1)[1] for x in dom_list if x.startswith("input#tabs_tabs_tab")]
    check("Tabs renders radio buttons for tabs", len(radio_ids) == 2, radio_ids)
    call({"op": "event", "id": SID, "kind": "click", "target": radio_ids[1]})
    time.sleep(0.2)
    # After radio switch, bio_in (inside tab 2) becomes visible and accepts value set
    r = call({"op": "event", "id": SID, "kind": "input", "target": "a2_bio_in", "value": "updated bio text"})
    time.sleep(0.2)
    r = call({"op": "eval", "id": SID, "js": 'document.getElementById("a2_bio_in").value'})
    check("TextField longText (textarea) input value set via input event", r.get("value") == "updated bio text", r)

    # ChoicePicker: click "Dark" radio opt0
    call({"op": "event", "id": SID, "kind": "click", "target": "a2_opts_opt0"})
    time.sleep(0.15)
    # CheckBox toggle off (initial true -> false)
    call({"op": "event", "id": SID, "kind": "click", "target": "a2_chk"})
    time.sleep(0.15)
    # Slider set to 85 via input event
    call({"op": "event", "id": SID, "kind": "input", "target": "a2_sld", "value": "85"})
    time.sleep(0.15)
    # Modal open/close toggle via its open checkbox
    open_m = "modal_prefs_open" if "input#modal_prefs_open" in dom_list else "modal_" + SID + "_open"
    # Find actual modal checkbox id from dom list
    m_ids = [x.split("#", 1)[1] for x in dom_list if "modal_" in x and x.startswith("input#")]
    if m_ids:
        call({"op": "event", "id": SID, "kind": "click", "target": m_ids[0]})
        time.sleep(0.2)
    r = r_shot = call({"op": "shot", "id": SID, "path": f"{OUT}/catalog_modal.png"})
    check("screenshot with Tabs + Modal + ChoicePicker + Slider written", r_shot and r_shot.get("ok"), r_shot)

    # Click Save preferences button -> action context must reflect updated live bindings!
    call({"op": "event", "id": SID, "kind": "click", "target": "a2_submit_b"})
    time.sleep(0.3)
    ap = call({"op": "a2ui_poll"})
    acts = (ap or {}).get("messages", [])
    check("save button emitted action", len(acts) == 1, ap)
    ctx = acts[0]["action"]["context"] if acts else {}
    print("  context:", ctx)
    check("ChoicePicker change updated dataModel bound array to ['dark']", ctx.get("theme") == ["dark"], ctx)
    check("CheckBox toggle updated bound value to False", ctx.get("notify") is False, ctx)
    check("Slider change updated bound numeric value to 85", ctx.get("vol") == 85, ctx)
    check("Nick preserved from initial model", ctx.get("nick") == "Alice", ctx)

    # Verify a2ui_sync persists live model into st.data_model and sync op returns it
    sy = call({"op": "a2ui_sync", "surfaceId": SID})
    check("a2ui_sync returns updated dataModel with live input values", sy and sy.get("ok") and sy.get("dataModel", {}).get("prefs", {}).get("vol") == 85 and sy.get("dataModel", {}).get("user", {}).get("bio") == "updated bio text", sy)

    call({"op": "a2ui", "messages": [{"version": "v0.9", "deleteSurface": {"surfaceId": SID}}]})
finally:
    try: f.close(); s.close()
    except Exception: pass
    daemon.terminate()
    try: daemon.wait(timeout=3)
    except Exception: daemon.kill()

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
