#!/usr/bin/env python3
"""Glass frosted window (hn-glass) e2e:
- creates NSVisualEffectView background + rounded outer corners on real Cocoa window;
- engine frame buffer has transparent corners (alpha=0) and translucent card pixels;
- UI inside frosted view still receives clicks (hx-get updates DOM text);
- real desktop screencapture shows rounded transparent corners differing from glass interior.
"""
import json, os, re, socket, subprocess, sys, time
from PIL import Image
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
TMP = "/tmp/hn_glass_e2e"
os.makedirs(TMP, exist_ok=True)
sock = os.path.join(TMP, "d.sock")
try: os.unlink(sock)
except FileNotFoundError: pass

dp = subprocess.Popen([sys.executable, "spikes/daemon/daemon.py", "--socket", sock, "--app-root", "demos"], cwd=ROOT)
for _ in range(60):
    if os.path.exists(sock): break
    time.sleep(0.1)
s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM); s.connect(sock)
f = s.makefile("rwb", buffering=0)
def call(o):
    f.write((json.dumps(o) + "\n").encode()); line = f.readline()
    return json.loads(line) if line else None

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

try:
    # Deterministic backdrop: a full-screen solid-green window behind the glass window, so rounded
    # corner cut-out and frosted blur can be verified regardless of wallpaper or other windows.
    try:
        from AppKit import NSScreen as _NS
        _fr = _NS.mainScreen().frame()
        scr_w, scr_h = int(_fr.size.width), int(_fr.size.height)
    except Exception:
        try:
            import Quartz as _Q
            _did = _Q.CGMainDisplayID()
            scr_w, scr_h = int(_Q.CGDisplayPixelsWide(_did)), int(_Q.CGDisplayPixelsHigh(_did))
        except Exception:
            scr_w, scr_h = 3440, 1440
    bg_html = os.path.join(TMP, "backdrop.html")
    open(bg_html, "w").write(
        '<!DOCTYPE html><html><head><meta charset="utf-8"><meta name="hn-window" content="%dx%d@0,0">'
        '</head><body style="margin:0;width:100%%;height:100%%;background:#00e000"></body></html>' % (scr_w, scr_h))
    call({"op": "open", "id": "bg", "path": bg_html, "w": scr_w, "h": scr_h, "window": 1})
    time.sleep(0.8)

    r = call({"op": "open", "id": "g", "path": "demos/glass.html", "w": 640, "h": 400, "window": 1})
    check("glass window opens via daemon", r and r.get("ok") and r.get("pid"), r)
    pid = r.get("pid") if r else 0
    time.sleep(1.2)
    st = call({"op": "stats", "id": "g"})
    check("glass window alpha settled to opaque window level (100)", st and st.get("win_alpha") == 100, st)

    # Engine frame buffer: corners alpha=0, card area has translucent pixels
    eng_png = os.path.join(TMP, "engine.png")
    call({"op": "shot", "id": "g", "path": eng_png})
    time.sleep(0.2)
    im_e = Image.open(eng_png).convert("RGBA")
    w, h = im_e.size
    corners_a = [im_e.getpixel((1, 1))[3], im_e.getpixel((w - 2, 1))[3], im_e.getpixel((1, h - 2))[3], im_e.getpixel((w - 2, h - 2))[3]]
    check("engine glass buffer has fully transparent corners (alpha=0)", all(a == 0 for a in corners_a), corners_a)
    semi_px = sum(1 for y in range(0, h, 2) for x in range(0, w, 2) if 10 <= im_e.getpixel((x, y))[3] <= 120 and im_e.getpixel((x, y))[0] > 200)
    check("glass card layers are semi-transparent while bare glass area stays alpha=0", semi_px > 2000 and im_e.getpixel((w - 30, h - 10))[3] == 0, (semi_px, im_e.getpixel((w - 30, h - 10))[3]))

    # Click button inside frosted glass view: verifies HnView child view handles mouse events & redraws
    call({"op": "event", "id": "g", "kind": "click", "target": "glass_btn"})
    time.sleep(0.4)
    tx = call({"op": "text", "id": "g", "element": "host_txt"})
    check("button inside glass window receives click and hx updates text", tx and tx.get("text") and "点击按钮获取" not in tx["text"], tx)

    # Deterministic desktop capture: the glass window sits over the full-screen green backdrop.
    # Rounded corners must cut through to the green background; the frosted interior must be glass-tinted.
    wx, wy = st.get("win_x", -1), st.get("win_y", -1)
    margin = 8 if wx >= 8 and wy >= 8 else 0
    x0, y0 = wx - margin, wy - margin
    cw, chs = 640 + 2 * margin, 400 + 2 * margin
    scr = os.path.join(TMP, "desktop.png")
    captured = False
    try:
        subprocess.run(["screencapture", "-x", f"-R{x0},{y0},{cw},{chs}", scr],
                       check=True, capture_output=True, text=True)
        captured = True
    except Exception as e:
        # Locked/asleep desktop session: screencapture may return "could not create image from rect".
        print("  info desktop capture checks skipped: screencapture unavailable (%s)" % str(e)[:120])
    if captured:
        im_d = Image.open(scr).convert("RGB")
        cpts = [(margin + 1, margin + 1), (margin + 640 - 2, margin + 1),
                (margin + 1, margin + 400 - 2), (margin + 640 - 2, margin + 400 - 2)]
        corners_rgb = [im_d.getpixel(p) for p in cpts]
        center_rgb = im_d.getpixel((margin + 640 // 2, margin + 400 // 2))
        def is_green(c): return c[1] > 150 and c[1] - c[0] > 80 and c[1] - c[2] > 80
        check("desktop capture: rounded corner pixels cut through to green backdrop behind (corners rounded)",
              all(is_green(c) for c in corners_rgb), corners_rgb)
        check("desktop capture: frosted glass interior is glass-tinted (not raw green backdrop)",
              not is_green(center_rgb), center_rgb)
finally:
    try:
        call({"op": "close", "id": "g"})
        try: call({"op": "close", "id": "bg"})
        except Exception: pass
        f.close(); s.close()
        dp.terminate(); dp.wait(timeout=3)
    except Exception:
        dp.kill()

# Verify host stderr log for NSVisualEffectView creation via direct host run
ev_file = os.path.join(TMP, "q.events")
open(ev_file, "w").write("wait 600\nclose\n")
p = subprocess.run(["host/build/hn-host", "--page", "demos/glass.html", "--app-root", "demos",
                    "--wasm", "engine/_build/wasm/release/build/cmd/engine/engine.wasm", "--window",
                    "--events", ev_file, "--out", os.path.join(TMP, "direct.png"), "--width", "640", "--height", "400"],
                   capture_output=True, text=True, timeout=30)
check("host log confirms NSVisualEffectView glass surface with cornerRadius created",
      "glass surface enabled (NSVisualEffectView material=" in p.stderr, p.stderr[-400:])

# ---- Non-intrusive (无感) appearance: glass window must not steal focus/keyboard ----
check("glass window opens as nonactivating NSPanel surface (no app activation)",
      "created nonactivating NSPanel surface" in p.stderr, p.stderr[-400:])
check("glass window open state: visible=1, key=0, active=0 (did not become key or activate app)",
      "visible=1 key=0 active=0" in p.stderr,
      [l for l in p.stderr.splitlines() if "[hn_window] open" in l][:2])


def front_app_name():
    try:
        front = subprocess.check_output(["lsappinfo", "front"], text=True).strip().splitlines()[0].strip()
        info = subprocess.check_output(["lsappinfo", "info", "-only", "name", front], text=True)
        mm = re.search(r'"([^"]+)"', info)
        return mm.group(1) if mm else None
    except Exception:
        return None


ev_ni = os.path.join(TMP, "ni.events")
open(ev_ni, "w").write("wait 800\nclose\n")
before_front = front_app_name()
pn = subprocess.Popen(["host/build/hn-host", "--page", "demos/glass.html", "--app-root", "demos",
                       "--wasm", "engine/_build/wasm/release/build/cmd/engine/engine.wasm", "--window",
                       "--events", ev_ni, "--out", os.path.join(TMP, "ni.png"), "--width", "640", "--height", "400"],
                      stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True)
time.sleep(0.45)
during_front = front_app_name()
_, err_ni = pn.communicate(timeout=25)
after_front = front_app_name()
check("frontmost app stays unchanged while glass window appears (before == during == after)",
      before_front is not None and before_front == during_front == after_front,
      (before_front, during_front, after_front))

# ---- Cursor-avoid placement: an auto-positioned nonactivating window must not appear under the pointer ----
try:
    import Quartz
except Exception:
    Quartz = None
if Quartz is not None and sys.platform == "darwin":
    prev_mouse = Quartz.NSEvent.mouseLocation()
    av_html = os.path.join(TMP, "glass_avoid.html")
    open(av_html, "w").write('<html><head><meta charset="utf-8"><meta name="hn-glass" content="1">'
                             '<meta name="hn-window" content="640x400@100,100"></head><body style="padding:20px">avoid cursor</body></html>')
    try:
        # CG coords (top-left origin): point (420,300) lies inside the 640x400 window placed at (100,100).
        Quartz.CGWarpMouseCursorPosition((420, 300))
        time.sleep(0.15)
        p_av = subprocess.run(["host/build/hn-host", "--page", av_html, "--app-root", TMP,
                               "--wasm", "engine/_build/wasm/release/build/cmd/engine/engine.wasm", "--window",
                               "--events", ev_file, "--out", os.path.join(TMP, "avoid.png"),
                               "--width", "640", "--height", "400"],
                              capture_output=True, text=True, timeout=30)
        check("glass window repositions away when it would appear under the mouse cursor",
              "repositioned to avoid covering mouse cursor" in p_av.stderr, p_av.stderr[-500:])
    finally:
        try:
            Quartz.CGWarpMouseCursorPosition((prev_mouse.x, prev_mouse.y))
        except Exception:
            pass

# Explicit opt-out: hn-activate="1" restores the normal activating glass window path.
act_html = os.path.join(TMP, "glass_activate.html")
open(act_html, "w").write('<html><head><meta charset="utf-8"><meta name="hn-glass" content="1"><meta name="hn-activate" content="1"></head><body style="padding:20px"><button>Act</button></body></html>')
p_act = subprocess.run(["host/build/hn-host", "--page", act_html, "--app-root", TMP,
                        "--wasm", "engine/_build/wasm/release/build/cmd/engine/engine.wasm", "--window",
                        "--events", ev_file, "--out", os.path.join(TMP, "act.png"), "--width", "320", "--height", "160"],
                       capture_output=True, text=True, timeout=30)
check("hn-activate=1 opts glass window back into normal activating path (no NSPanel)",
      "nonactivating NSPanel surface" not in p_act.stderr and "glass surface enabled" in p_act.stderr,
      p_act.stderr[-400:])
# Verify UA default button corner radius is softer (button box corner shows non-button background)
ua_html = os.path.join(TMP, "ua_btn.html")
ua_png = os.path.join(TMP, "ua_btn.png")
open(ua_html, "w").write('<html><head><style>body{margin:0;background:#000000}button{display:block;width:120px;height:40px;margin:0;background:#ff0000;color:#fff;border:none;font-size:14px}</style></head><body><button id="b">OK</button></body></html>')
subprocess.run(["host/build/hn-host", "--page", ua_html, "--app-root", TMP, "--wasm", "engine/_build/wasm/release/build/cmd/engine/engine.wasm", "--out", ua_png, "--width", "200", "--height", "100"], capture_output=True, timeout=30, check=True)
im_b = Image.open(ua_png).convert("RGB")
row_widths = []
for y in range(25):
    xs = [x for x in range(im_b.width) if im_b.getpixel((x, y))[0] > 200 and im_b.getpixel((x, y))[1] < 60]
    row_widths.append(len(xs))
max_w = max(row_widths) if row_widths else 0
check("default UA button (no custom radius) has rounded corners (top row narrower by >8px than full width)", max_w >= 120 and row_widths[0] < max_w - 8, (row_widths[:10], max_w))


# Pure default glass component styling (no author CSS needed): default button gets glass background & 10px radius
gd_html = os.path.join(TMP, "gd.html")
open(gd_html, "w").write('<html><head><meta name="hn-glass" content="1"></head><body style="padding:20px"><button id="db" style="width:140px;height:36px">Default</button></body></html>')
gd_png = os.path.join(TMP, "gd.png")
subprocess.run(["host/build/hn-host", "--page", gd_html, "--app-root", TMP, "--wasm", "engine/_build/wasm/release/build/cmd/engine/engine.wasm", "--out", gd_png, "--width", "300", "--height", "120"], capture_output=True, timeout=30, check=True)
im_gd = Image.open(gd_png).convert("RGBA")
# Button content+padding fills around (20..184, 20..56); center pixel should have translucent white-ish alpha (not opaque black body bg)
c_gd = im_gd.getpixel((90, 36))
check("glass default button has semi-transparent glass background (not opaque body bg)", 20 <= c_gd[3] <= 90 and c_gd[0] > 180, c_gd)


# Glass button hover & active visual feedback (alpha average increases on hover and active)
gh_dir = TMP
gh_html = os.path.join(gh_dir, "ghov.html")
open(gh_html, "w").write('<html><head><meta name="hn-glass" content="1"></head><body><button id="b" style="width:140px;height:36px;margin:20px;display:block">GlassBtn</button></body></html>')
# Compare non-hovered engine render vs hovered render via daemon shots
pg = subprocess.Popen(["host/build/hn-host", "--daemon", "--page", gh_html, "--app-root", TMP, "--wasm", "engine/_build/wasm/release/build/cmd/engine/engine.wasm", "--width", "300", "--height", "120", "--timeout-ms", "0"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)
def gcall(o):
    import json as _j
    pg.stdin.write((_j.dumps(o) + "\n").encode()); pg.stdin.flush()
    return _j.loads(pg.stdout.readline().decode())
try:
    import time as _t
    _t.sleep(0.4)
    s_n = os.path.join(gh_dir, "gh_n.png"); gcall({"op": "shot", "path": s_n}); _t.sleep(0.12)
    gcall({"op": "event", "kind": "move", "x": 90, "y": 36}); _t.sleep(0.25)
    s_h = os.path.join(gh_dir, "gh_h.png"); gcall({"op": "shot", "path": s_h}); _t.sleep(0.12)
    gcall({"op": "event", "kind": "down", "x": 90, "y": 36}); _t.sleep(0.25)
    s_a = os.path.join(gh_dir, "gh_a.png"); gcall({"op": "shot", "path": s_a}); _t.sleep(0.12)
    gcall({"op": "close"})
    pg.wait(timeout=5)
finally:
    try: pg.kill()
    except Exception: pass
def avg_alpha(fp):
    im = Image.open(fp).convert("RGBA")
    vals = [im.getpixel((x, y))[3] for y in range(22, 52) for x in range(40, 160)]
    return sum(vals) / len(vals)
an, ah, aa = avg_alpha(s_n), avg_alpha(s_h), avg_alpha(s_a)
check("glass button hover brightens (alpha rises) and active press gives stronger tint", an + 8 < ah < aa, (round(an, 1), round(ah, 1), round(aa, 1)))

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
