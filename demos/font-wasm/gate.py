#!/usr/bin/env python3
"""Pure-wasm text switch/parity gate.

Checks:
  1. default (hn-font only) -> wasm path, fonts loaded, ink present;
  2. hn-text=host with hn-font -> host path (no wasm fonts loaded), ink present;
  3. hn-text=wasm with hn-font -> wasm path;
  4. wasm vs host render differ (rasterization/metrics), both have text ink.
Exit 0 only if all pass.
"""
import hashlib, os, re, subprocess, sys
from PIL import Image
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)
OUT = os.environ.get("FONT_GATE_OUT", "/tmp/hn_font_gate")
os.makedirs(OUT, exist_ok=True)
HOST = os.environ.get("HN_HOST", "host/build/hn-host")
ENGINE = os.environ.get("HN_ENGINE", "engine/_build/wasm/release/build/cmd/engine/engine.wasm")
APP_ROOT = os.environ.get("FONT_FIXTURE_DIR", os.path.join(ROOT, "demos/font-wasm/fixtures"))
base = open("demos/font-wasm/fallback.html", encoding="utf-8").read()
PASS = FAIL = 0
def check(name, cond):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name)
def render(page, out, log, app_root=APP_ROOT):
    r = subprocess.run([HOST, "--page", page, "--app-root", app_root, "--wasm", ENGINE,
                        "--out", out, "--width", "620", "--height", "220", "--timeout-ms", "60000"],
                       capture_output=True, text=True)
    open(log, "w").write(r.stderr + r.stdout)
    return r.returncode == 0, open(log).read()
def ink(path):
    im = Image.open(path).convert("RGB")
    n = 0
    for y in range(0, im.height, 2):
        for x in range(0, im.width, 2):
            r, g, b = im.getpixel((x, y))
            if abs(r - 23) > 40 or abs(g - 28) > 40 or abs(b - 38) > 40:
                n += 1
    return n
os.makedirs("/tmp/fontgate", exist_ok=True)
pages = {
    "auto": base,
    "host": base.replace('<meta name="hn-font" content="Arial.ttf, Arial Unicode.ttf">',
                         '<meta name="hn-font" content="Arial.ttf, Arial Unicode.ttf"><meta name="hn-text" content="host">'),
    "wasm": base.replace('<meta name="hn-font" content="Arial.ttf, Arial Unicode.ttf">',
                         '<meta name="hn-font" content="Arial.ttf, Arial Unicode.ttf"><meta name="hn-text" content="wasm">'),
    "default": base.replace('<meta name="hn-font" content="Arial.ttf, Arial Unicode.ttf">',
                            '<meta name="hn-text" content="wasm">'),
    "auto_default": base.replace('<meta name="hn-font" content="Arial.ttf, Arial Unicode.ttf">', ''),
    "stix": base.replace('Arial.ttf, Arial Unicode.ttf', 'STIXGeneral.otf'),
}
for name, html in pages.items():
    open(f"/tmp/fontgate/{name}.html", "w", encoding="utf-8").write(html)
    ok, log = render(f"/tmp/fontgate/{name}.html", f"{OUT}/gate_{name}.png", f"/tmp/fontgate/{name}.log")
    check(f"{name}: render ok", ok and os.path.getsize(f"{OUT}/gate_{name}.png") > 0)
    if name == "host":
        check("host: no wasm fonts loaded", "wasm fonts loaded" not in log)
    elif name in ("default", "auto_default"):
        check(f"{name}: builtin wasm fonts loaded", "text: wasm fonts loaded: default-400" in log)
    elif name == "stix":
        check("stix: CFF/OTF wasm fonts loaded", "text: wasm fonts loaded: STIXGeneral.otf" in log)
    else:
        check(f"{name}: wasm fonts loaded", "text: wasm fonts loaded:" in log)
    check(f"{name}: text ink present", ink(f"{OUT}/gate_{name}.png") > 200)
h = hashlib.sha256(open(f"{OUT}/gate_host.png", "rb").read()).hexdigest()
w = hashlib.sha256(open(f"{OUT}/gate_wasm.png", "rb").read()).hexdigest()
a = hashlib.sha256(open(f"{OUT}/gate_auto.png", "rb").read()).hexdigest()
check("wasm vs host render differ (expected raster/metrics)", w != h)
check("auto == wasm (hn-font implies wasm)", a == w)
d = hashlib.sha256(open(f"{OUT}/gate_default.png", "rb").read()).hexdigest()
check("default (builtin font) differs from host", d != h)
# rare glyph: Noto subset 缺字（龘 不在 GB2312）→ 宿主单字符回退
ok, log = render("demos/font-wasm/rare.html", f"{OUT}/gate_rare.png", "/tmp/fontgate/rare.log", APP_ROOT)
check("rare: render ok", ok and os.path.getsize(f"{OUT}/gate_rare.png") > 0)
check("rare: builtin wasm fonts loaded", "text: wasm fonts loaded: default-400" in log)
check("rare: glyph ink (host fallback for missing glyph)", ink(f"{OUT}/gate_rare.png") > 200)
sx = hashlib.sha256(open(f"{OUT}/gate_stix.png", "rb").read()).hexdigest()
check("stix: render differs from host", sx != h)
# CFF CID: Noto Sans CJK SC 子集（FDArray/FDSelect）
cid_html = base.replace('Arial.ttf, Arial Unicode.ttf', 'NotoSansCJKsc-sub.otf')
open("/tmp/fontgate/cid.html", "w", encoding="utf-8").write(cid_html)
ok, log = render("/tmp/fontgate/cid.html", f"{OUT}/gate_cid.png", "/tmp/fontgate/cid.log", "demos/font-wasm")
check("cid: render ok", ok and os.path.getsize(f"{OUT}/gate_cid.png") > 0)
check("cid: CFF CID wasm font loaded", "text: wasm fonts loaded: NotoSansCJKsc-sub.otf" in log)
check("cid: glyph ink", ink(f"{OUT}/gate_cid.png") > 200)
# RTL run: default wasm + host fallback glyphs；纯 RTL 文本反向绘制
ok, log = render("demos/rtl.html", f"{OUT}/gate_rtl.png", "/tmp/fontgate/rtl.log", ".")
check("rtl: render ok", ok and os.path.getsize(f"{OUT}/gate_rtl.png") > 0)
check("rtl: glyph ink", ink(f"{OUT}/gate_rtl.png") > 200)
ok, log = render("demos/rtl-mixed.html", f"{OUT}/gate_rtl_mixed.png", "/tmp/fontgate/rtl_mixed.log", ".")
check("rtl-mixed: render ok", ok and os.path.getsize(f"{OUT}/gate_rtl_mixed.png") > 0)
check("rtl-mixed: glyph ink", ink(f"{OUT}/gate_rtl_mixed.png") > 200)
ad = hashlib.sha256(open(f"{OUT}/gate_auto_default.png", "rb").read()).hexdigest()
check("auto_default == default (no hn-font -> builtin wasm)", ad == d)
check("auto_default differs from host (default wasm)", ad != h)
print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
