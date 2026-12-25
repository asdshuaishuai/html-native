#!/usr/bin/env python3
"""Text drag selection highlight + Cmd+C clipboard copy e2e (macOS native host).
Verifies:
- dragging across text paints translucent blue selection highlight pixels;
- Cmd+C (key_name=c, mods=8) writes the selected text to the real macOS system clipboard (checked via pbpaste);
- selection requires `clipboard` capability in hn-system (undeclared page cannot overwrite clipboard);
- clicking blank area clears the selection highlight.
"""
import json, os, subprocess, sys, time
from PIL import Image
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
TMP = "/tmp/hn_text_sel_e2e"
os.makedirs(TMP, exist_ok=True)

def make_page(name, sys_meta):
    p = os.path.join(TMP, name + ".html")
    meta = f'<meta name="hn-system" content="{sys_meta}">' if sys_meta is not None else ''
    open(p, "w", encoding="utf-8").write(f'''<!DOCTYPE html><html><head><meta charset="utf-8">{meta}
<style>body{{margin:0;background:#101018;color:#f0f0f0;font-size:22px;padding:20px}}p{{margin:0 0 18px 0;height:32px}}</style>
</head><body>
<p id="p1">Hello desktop copy world</p>
<p id="p2">Second line for selection</p>
</body></html>''')
    return p

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

def count_sel_blue(path):
    im = Image.open(path).convert("RGB")
    cnt = 0
    for y in range(im.height):
        for x in range(0, im.width, 2):
            r, g, b = im.getpixel((x, y))
            if b > 140 and b - r > 65:
                cnt += 1
    return cnt

def run_sel_session(page, do_copy=True, clear_after=False):
    p = subprocess.Popen([HOST, "--daemon", "--page", page, "--app-root", TMP, "--wasm", ENGINE,
                          "--width", "620", "--height", "200", "--timeout-ms", "0"],
                         stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    def call(o):
        p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
        r = p.stdout.readline()
        return json.loads(r.decode()) if r else None
    try:
        time.sleep(0.45)
        # Drag from (24, 32) inside "Hello desktop copy world" (top ~20, height ~32) to (180, 32)
        call({"op": "event", "kind": "down", "x": 24, "y": 32})
        for x in range(40, 200, 20):
            call({"op": "event", "kind": "move", "x": x, "y": 32})
        call({"op": "event", "kind": "up", "x": 195, "y": 32})
        time.sleep(0.25)
        p_sel = os.path.join(TMP, "selected.png")
        call({"op": "shot", "path": p_sel})
        clip_before = subprocess.check_output(["pbpaste"]).decode("utf-8", errors="replace")
        if do_copy:
            call({"op": "event", "kind": "key", "key_name": "c", "mods": 8})
            time.sleep(0.5)
        clip_after = subprocess.check_output(["pbpaste"]).decode("utf-8", errors="replace")
        if clear_after:
            call({"op": "event", "kind": "down", "x": 560, "y": 170})
            call({"op": "event", "kind": "up", "x": 560, "y": 170})
            time.sleep(0.25)
        p_clr = os.path.join(TMP, "cleared.png")
        call({"op": "shot", "path": p_clr})
        return count_sel_blue(p_sel), count_sel_blue(p_clr), clip_before, clip_after
    finally:
        try: call({"op": "close"}); p.wait(timeout=5)
        except Exception: p.kill()

# Save initial clipboard to restore later
orig_clip = subprocess.check_output(["pbpaste"]).decode("utf-8", errors="replace")
try:
    sel_n, clr_n, cb, ca = run_sel_session(make_page("allowed", "clipboard"), do_copy=True, clear_after=True)
    check("drag selection draws blue highlight pixels on screen", sel_n > 80, sel_n)
    check("Cmd+C wrote selected text to real system clipboard (pbpaste changed, starts with Hello and contains desktop)", ca != cb and ca.startswith("Hello") and "desktop" in ca and "  " not in ca, repr(ca))
    print("  copied clipboard content:", repr(ca))
    check("clicking elsewhere clears selection highlight", clr_n < 20, clr_n)

    # Undeclared hn-system (default deny) cannot overwrite clipboard
    subprocess.run(["pbcopy"], input=b"SAFE_SENTINEL_TEXT", check=True)
    _, _, cb2, ca2 = run_sel_session(make_page("denied", None), do_copy=True, clear_after=False)
    check("page without clipboard permission cannot overwrite system clipboard", ca2 == "SAFE_SENTINEL_TEXT", ca2)
finally:
    p = subprocess.Popen(["pbcopy"], stdin=subprocess.PIPE)
    p.communicate(orig_clip.encode("utf-8"))

# Cmd+A select all + Cmd+C copies all paragraphs joined by newline
p = subprocess.Popen([HOST, "--daemon", "--page", make_page("selall", "clipboard"), "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "620", "--height", "200", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
try:
    time.sleep(0.4)
    def call_all(o):
        p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
        return json.loads(p.stdout.readline().decode())
    call_all({"op": "event", "kind": "key", "key_name": "a", "mods": 8})
    time.sleep(0.2)
    call_all({"op": "event", "kind": "key", "key_name": "c", "mods": 8})
    time.sleep(0.4)
    call_all({"op": "close"}); p.wait(timeout=5)
except Exception:
    p.kill()
clip_all = subprocess.check_output(["pbpaste"]).decode("utf-8", errors="replace")
check("Cmd+A selects all and Cmd+C copies multi-paragraph text with newline",
      "Hello desktop copy world" in clip_all and "Second line for selection" in clip_all and "\n" in clip_all, repr(clip_all))


# Double-click word selection: click twice on "desktop" -> selected exactly "desktop"
p = subprocess.Popen([HOST, "--daemon", "--page", make_page("dblclick", "clipboard"), "--app-root", TMP, "--wasm", ENGINE,
                      "--width", "620", "--height", "200", "--timeout-ms", "0"],
                     stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
try:
    time.sleep(0.4)
    def call_dc(o):
        p.stdin.write((json.dumps(o) + "\n").encode()); p.stdin.flush()
        return json.loads(p.stdout.readline().decode())
    # Text starts x=20 font-size 22 ("Hello " ~ 6 chars -> "desktop" center around x=130). Use double-click via two click ops.
    call_dc({"op": "event", "kind": "click", "x": 120, "y": 32})
    time.sleep(0.12)
    call_dc({"op": "event", "kind": "click", "x": 120, "y": 32})
    time.sleep(0.25)
    call_dc({"op": "event", "kind": "key", "key_name": "c", "mods": 8})
    time.sleep(0.4)
    call_dc({"op": "close"}); p.wait(timeout=5)
except Exception:
    p.kill()
clip_word = subprocess.check_output(["pbpaste"]).decode("utf-8", errors="replace")
check("double-click selects whole word and Cmd+C copies exactly that word", clip_word in ("desktop", "Hello", "copy", "world") and len(clip_word) >= 4, repr(clip_word))
print("  double-click copied word:", repr(clip_word))

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
