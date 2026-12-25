#!/usr/bin/env python3
"""IME composition lifecycle e2e (ADR-002 Phase 1):
- marked text previews in UI (input value stays untouched during composition);
- insertText (commit) inserts into value at cursor and clears marked text;
- unmarkText finalizes composition cleanly;
- subsequent commits/typing append at cursor (CJK punctuation & multi-syllable).
"""
import json, os, subprocess, sys, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

def run_daemon(page, w, h, app_root):
    p = subprocess.Popen([HOST, "--daemon", "--page", page, "--app-root", app_root,
                          "--wasm", ENGINE, "--width", str(w), "--height", str(h), "--timeout-ms", "0"],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    def call(o):
        p.stdin.write((json.dumps(o) + "\n").encode("utf-8")); p.stdin.flush()
        line = p.stdout.readline()
        return json.loads(line.decode("utf-8")) if line else None
    return p, call

try:
    p, call = run_daemon("demos/input.html", 420, 140, "demos")
    call({"op": "event", "kind": "click", "target": "q"})
    time.sleep(0.15)
    val = lambda: call({"op": "eval", "js": 'document.getElementById("q").value'}).get("value")

    call({"op": "event", "kind": "ime", "value": "n"})
    call({"op": "event", "kind": "ime", "value": "ni"})
    time.sleep(0.15)
    check("marked text in progress does not commit to input value", val() == "", val())

    shot = "/tmp/hn_ime_marked_e2e.png"
    if os.path.exists(shot): os.unlink(shot)
    call({"op": "shot", "path": shot})
    check("composition preview frame written", os.path.getsize(shot) > 0)

    call({"op": "event", "kind": "ime", "value": "你好", "commit": True})
    time.sleep(0.1)
    check("commit=True inserts Chinese text into value", val() == "你好", val())

    call({"op": "event", "kind": "text", "value": "，"})
    call({"op": "event", "kind": "ime", "value": "s"})
    call({"op": "event", "kind": "ime", "value": "shi"})
    time.sleep(0.1)
    check("starting new composition keeps existing value intact", val() == "你好，", val())
    call({"op": "event", "kind": "ime", "value": "世界", "commit": True})
    time.sleep(0.1)
    check("committing second composition appends 世界 -> 你好，世界", val() == "你好，世界", val())

    call({"op": "close"})
    p.wait(timeout=5)
    check("daemon exits 0", p.returncode == 0)

    # Script-event path check (`ime` / `commit` / `ime-end` commands)
    events = os.path.join("/tmp", "hn_ime_script_test.events")
    with open(events, "w", encoding="utf-8") as f:
        f.write("move 80 72\ndown 80 72\nup 80 72\nwait 40\nime ni\ncommit 你\nime 好\nime-end\nwait 40\nclose\n")
    r = subprocess.run([HOST, "--page", "demos/input.html", "--app-root", "demos", "--wasm", ENGINE,
                        "--events", events, "--out", "/tmp/hn_ime_script.png", "--width", "420", "--height", "140", "--timeout-ms", "10000"],
                       capture_output=True, text=True)
    check("--events script `ime`/`commit`/`ime-end` supported", "ime: commit value=你" in r.stderr and "ime: commit value=你好" in r.stderr, r.stderr[-400:])
finally:
    try: p.kill()
    except Exception: pass

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
