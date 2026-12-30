#!/usr/bin/env python3
"""Release bundle e2e (self-contained layout, run from an isolated /tmp dir):
- builds bundle via scripts/build-release-bundle.sh (skips rebuild if HN_BUNDLE_SKIP_BUILD=1);
- copies bundle to isolated temp dir;
- runs ONLY the bundle's `bin/hn` binary from cwd=tmp (unsets HN_HOST / HN_ENGINE / HN_ASSET_ROOT, isolates HOME);
- exercises daemon lifecycle, window open, event/click -> hx, text, shot, in-place update (same pid),
  A2UI createSurface/updateComponents/deleteSurface via CLI, and daemon stop.
"""
import json, os, shutil, subprocess, sys, tempfile, time
ROOT = os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__))))
os.chdir(ROOT)

bundle_env = os.environ.get("HN_BUNDLE_DIR")
if bundle_env:
    # Test an explicit bundle directory (e.g. a downloaded CI artifact); don't rebuild.
    src_pkg = os.path.abspath(bundle_env)
    assert os.path.isdir(src_pkg), f"HN_BUNDLE_DIR not found: {src_pkg}"
else:
    if os.environ.get("HN_BUNDLE_SKIP_BUILD") != "1":
        subprocess.run(["bash", "scripts/build-release-bundle.sh"], check=True, stdout=subprocess.DEVNULL)
    dist_dir = os.path.join(ROOT, "dist")
    cands = [d for d in os.listdir(dist_dir) if d.startswith("hn-wasm-")] if os.path.isdir(dist_dir) else []
    assert cands, "no hn-wasm bundle built under dist/"
    # Newest bundle by mtime, matching verify_all.sh's selection.
    src_pkg = os.path.join(dist_dir, max(cands, key=lambda d: os.path.getmtime(os.path.join(dist_dir, d))))

tmp = tempfile.mkdtemp(prefix="hn_release_e2e_")
pkg = os.path.join(tmp, "pkg")
shutil.copytree(src_pkg, pkg, symlinks=True)
sock = os.path.join(tmp, "hn.sock")
hn = os.path.join(pkg, "bin", "hn")

env = {k: v for k, v in os.environ.items() if k not in ("HN_HOST", "HN_ENGINE", "HN_ASSET_ROOT")}
env["HN_SOCKET"] = sock
fake_home = os.path.join(tmp, "home")
os.makedirs(fake_home, exist_ok=True)
env["HOME"] = fake_home

PASS = FAIL = 0
def check(name, cond, got=None):
    global PASS, FAIL
    if cond: PASS += 1; print("  ok  ", name)
    else: FAIL += 1; print("  FAIL", name, "got=", got)

def run_hn(*args, expect_ok=True):
    p = subprocess.run([hn, *args], cwd=tmp, env=env, capture_output=True, text=True, timeout=40)
    out = p.stdout.strip()
    try: j = json.loads(out)
    except Exception: j = None
    if expect_ok:
        check(f"hn {' '.join(args[:2])} exit 0", p.returncode == 0, (p.returncode, out, p.stderr[-200:]))
    return p.returncode, out, j

try:
    rc, out, j = run_hn("daemon", "start", "--socket", sock)
    check("daemon start responded with ok:true", '"ok":true' in out or (j and j.get("ok")), out)

    if sys.platform == "darwin":
        otool = subprocess.check_output(["otool", "-L", os.path.join(pkg, "bin", "hn-host")]).decode()
        check("bundled hn-host has no Homebrew absolute dylib paths", "/opt/homebrew" not in otool, otool)
        otool_l = subprocess.check_output(["otool", "-l", os.path.join(pkg, "bin", "hn-host")]).decode()
        check("bundled hn-host has no Homebrew rpaths", "/opt/homebrew" not in otool_l, otool_l[-600:])
        bad_libs = []
        for lib in sorted(os.listdir(os.path.join(pkg, "lib"))):
            if lib.endswith(".dylib"):
                lo = subprocess.check_output(["otool", "-L", os.path.join(pkg, "lib", lib)]).decode()
                lo += subprocess.check_output(["otool", "-l", os.path.join(pkg, "lib", lib)]).decode()
                if "/opt/homebrew" in lo:
                    bad_libs.append(lib)
        check("bundled dylibs have no Homebrew references (deps + rpaths)", not bad_libs, bad_libs)

    demo_html = os.path.join(pkg, "share", "hn", "examples", "hx-test-get.html")
    rc, out, j = run_hn("open", "win", demo_html, "--window", "--w", "360", "--h", "180", "--socket", sock)
    pid1 = j.get("pid") if j else None
    run_hn("event", "win", "--kind", "click", "--target", "go", "--socket", sock)
    time.sleep(0.4)
    rc, out, j = run_hn("text", "win", "--element", "out", "--socket", sock)
    check("window hx click updated text via bundled daemon", j and j.get("text") and "placeholder" not in j["text"], j)
    shot_p = os.path.join(tmp, "shot.png")
    run_hn("shot", "win", shot_p, "--socket", sock)
    check("shot PNG exists and non-empty", os.path.getsize(shot_p) > 1000)

    up = os.path.join(tmp, "up.html")
    with open(up, "w") as f: f.write('<div id="updated">BUNDLE_HOT_RELOAD_OK</div>')
    rc, out, j = run_hn("update", "win", up, "--socket", sock)
    check("in-place update keeps pid", j and j.get("in_place") is True and j.get("pid") == pid1, j)
    rc, out, j = run_hn("text", "win", "--element", "updated", "--socket", sock)
    check("text after bundle update shows new content", j and j.get("text") == "BUNDLE_HOT_RELOAD_OK", j)
    run_hn("close", "win", "--socket", sock)

    cat = "https://a2ui.org/specification/v0_9/catalogs/basic/catalog.json"
    msgs = [
        {"version": "v0.9", "createSurface": {"surfaceId": "a2cli", "catalogId": cat}},
        {"version": "v0.9", "updateComponents": {"surfaceId": "a2cli", "components": [
            {"id": "root", "component": "Column", "children": ["t"]},
            {"id": "t", "component": "Text", "text": "CLI_A2UI_OK"}
        ]}}
    ]
    mf = os.path.join(tmp, "msgs.json")
    with open(mf, "w") as f: json.dump(msgs, f)
    run_hn("a2ui", mf, "--socket", sock)
    rc, out, j = run_hn("text", "a2cli", "--element", "a2_t", "--socket", sock)
    check("A2UI array via bundled hn CLI renders text", j and j.get("text") == "CLI_A2UI_OK", j)
    run_hn("a2ui-poll", "--socket", sock)
    df = os.path.join(tmp, "del.json")
    with open(df, "w") as f: json.dump({"version": "v0.9", "deleteSurface": {"surfaceId": "a2cli"}}, f)
    run_hn("a2ui", df, "--socket", sock)
    # a2ui from stdin ("hn a2ui -").
    p = subprocess.run([hn, "a2ui", "-", "--socket", sock], cwd=tmp, env=env,
                       input=json.dumps([{"version": "v0.9", "createSurface": {"surfaceId": "a2stdin", "catalogId": cat}}]),
                       capture_output=True, text=True, timeout=40)
    try:
        j = json.loads(p.stdout.strip())
    except Exception:
        j = None
    check("hn a2ui - reads messages from stdin",
          p.returncode == 0 and j and j.get("ok") is True and j.get("surfaces") == 1,
          (p.returncode, p.stdout[-200:], p.stderr[-200:]))
    p = subprocess.run([hn, "--help"], cwd=tmp, env=env, capture_output=True, text=True, timeout=40)
    check("hn --help prints usage and exits 0",
          p.returncode == 0 and "hn — html-native" in (p.stdout + p.stderr), (p.returncode, p.stderr[-200:]))
    # A2UI message files are commonly pretty-printed / newline-terminated; the daemon protocol is
    # one JSON object per line, so the CLI must compact them before embedding.
    pretty = os.path.join(tmp, "pretty.json")
    with open(pretty, "w") as f:
        f.write(json.dumps([
            {"version": "v0.9", "createSurface": {"surfaceId": "a2pretty", "catalogId": cat}},
            {"version": "v0.9", "updateComponents": {"surfaceId": "a2pretty", "components": [
                {"id": "root", "component": "Column", "children": ["t"]},
                {"id": "t", "component": "Text", "text": "PRETTY_A2UI_OK"}
            ]}}
        ], indent=2) + "\n")
    run_hn("a2ui", pretty, "--socket", sock)
    rc, out, j = run_hn("text", "a2pretty", "--element", "a2_t", "--socket", sock)
    check("pretty-printed A2UI JSON (newlines) renders text", j and j.get("text") == "PRETTY_A2UI_OK", j)
    dfl = os.path.join(tmp, "del_pretty.json")
    with open(dfl, "w") as f:
        json.dump({"version": "v0.9", "deleteSurface": {"surfaceId": "a2pretty"}}, f)
    run_hn("a2ui", dfl, "--socket", sock)
    single = os.path.join(tmp, "single.json")
    with open(single, "w") as f:
        f.write(json.dumps({"version": "v0.9", "createSurface": {"surfaceId": "a2single", "catalogId": cat}}) + "\n")
    rc, out, j = run_hn("a2ui", single, "--socket", sock)
    check("single-object A2UI JSON (trailing newline) accepted", j and j.get("ok") is True, j)
    dfl2 = os.path.join(tmp, "del_single.json")
    with open(dfl2, "w") as f:
        json.dump({"version": "v0.9", "deleteSurface": {"surfaceId": "a2single"}}, f)
    run_hn("a2ui", dfl2, "--socket", sock)
    bomf = os.path.join(tmp, "bom.json")
    with open(bomf, "wb") as f:
        f.write(b"\xef\xbb\xbf" + json.dumps(
            {"version": "v0.9", "createSurface": {"surfaceId": "a2bom", "catalogId": cat}}).encode() + b"\n")
    rc, out, j = run_hn("a2ui", bomf, "--socket", sock)
    check("A2UI JSON with UTF-8 BOM accepted", j and j.get("ok") is True, j)
    dfl3 = os.path.join(tmp, "del_bom.json")
    with open(dfl3, "w") as f:
        json.dump({"version": "v0.9", "deleteSurface": {"surfaceId": "a2bom"}}, f)
    run_hn("a2ui", dfl3, "--socket", sock)
    # App ids become file names under STATE_DIR/apps: reject separators / traversal clearly.
    rc, out, j = run_hn("open", "a/b", demo_html, "--socket", sock, expect_ok=False)
    check("invalid app id with '/' rejected clearly",
          j and j.get("ok") is False and "invalid app id" in (j.get("error") or ""), j)
    rc, out, j = run_hn("open", "../evil", demo_html, "--socket", sock, expect_ok=False)
    check("path-traversal app id rejected",
          j and j.get("ok") is False and "invalid app id" in (j.get("error") or ""), j)
    check("no file escaped STATE_DIR/apps",
          not os.path.exists(os.path.join(fake_home, ".html-native", "state", "evil.html")))

    # Bundled demos ship under share/hn/examples/: glass.html and interaction.html open and render.
    glass_html = os.path.join(pkg, "share", "hn", "examples", "glass.html")
    inter_html = os.path.join(pkg, "share", "hn", "examples", "interaction.html")
    run_hn("open", "glassapp", glass_html, "--socket", sock)
    rc, out, j = run_hn("text", "glassapp", "--element", "host_txt", "--socket", sock)
    check("bundled glass demo renders (host_txt placeholder)", j and j.get("text") == "点击按钮获取", j)
    run_hn("close", "glassapp", "--socket", sock)
    run_hn("open", "interapp", inter_html, "--socket", sock)
    rc, out, j = run_hn("text", "interapp", "--element", "scrollOut", "--socket", sock)
    check("bundled interaction demo renders (scrollOut placeholder)", j and j.get("text") == "未点击", j)
    run_hn("close", "interapp", "--socket", sock)
    # Bundled glass demo in real-window mode: the nonactivating NSPanel opens and hx click works.
    run_hn("open", "glasswin", glass_html, "--window", "--socket", sock)
    time.sleep(0.8)
    rc, out, j = run_hn("text", "glasswin", "--element", "host_txt", "--socket", sock)
    check("bundled glass demo window opens (host_txt placeholder)", j and j.get("text") == "点击按钮获取", j)
    run_hn("event", "glasswin", "--kind", "click", "--target", "glass_btn", "--socket", sock)
    time.sleep(0.5)
    rc, out, j = run_hn("text", "glasswin", "--element", "host_txt", "--socket", sock)
    check("bundled glass demo click updates host_txt via hx",
          j and j.get("text") and "点击按钮获取" not in j["text"], j)
    run_hn("close", "glasswin", "--socket", sock)

    # Large page (>256KB escaped) with JSON control characters: the CLI request must not be
    # truncated by a fixed buffer nor rejected for unescaped control bytes.
    big = os.path.join(tmp, "big.html")
    parts = ['<!DOCTYPE html><html><head><meta charset="utf-8"></head><body>']
    parts += ['<div class="row">item %d "q" \\ back\nline\x0c</div>\n' % i for i in range(7000)]
    parts.append('<div id="end">BIG_PAGE_END</div></body></html>')
    with open(big, "w") as f:
        f.write(''.join(parts))
    rc, out, j = run_hn("open", "big", big, "--socket", sock)
    check("large page (~450KB, control chars) opens without truncation", j and j.get("ok") is True, j)
    rc, out, j = run_hn("text", "big", "--element", "end", "--socket", sock)
    check("large page renders final element", j and j.get("text") == "BIG_PAGE_END", j)
    rc, out, j = run_hn("update", "big", big, "--socket", sock)
    check("large page update accepted", j and j.get("ok") is True, j)
    run_hn("close", "big", "--socket", sock)

    # Scroll via bundle CLI: --dx/--dy must reach the host (scroll then click a scrolled button).
    scroll_html = os.path.join(tmp, "scroll.html")
    with open(scroll_html, "w") as f:
        f.write("""<!DOCTYPE html><html><head><meta charset="utf-8">
<meta name="hn-system" content="host,uptime">
<style>
html, body { margin: 0; font-size: 13; }
.wrap { padding: 12; display: flex; flex-direction: column; gap: 10; }
.panel { padding: 10; background: #18223a; border-radius: 8; }
#scroller { width: 280px; height: 120px; overflow: scroll; padding: 6; }
.row { height: 40px; margin: 0 0 4; padding: 8; background: #25355c; border-radius: 4; }
#deepBtn { background: #3b5bfd; color: #fff; padding: 8; border-radius: 4; }
</style></head><body><div class="wrap"><div class="panel" id="scroller">
<div class="row">item 1</div><div class="row">item 2</div><div class="row">item 3</div>
<div class="row">item 4</div><div class="row">item 5</div><div class="row">item 6</div>
<div id="deepBtn" hx-get="sys://uptime" hx-target="#scrollOut">click</div>
<div id="scrollOut">NOPE</div>
</div></div></body></html>""")
    run_hn("open", "sc", scroll_html, "--socket", sock)
    run_hn("event", "sc", "--kind", "scroll", "--dx", "0", "--dy", "300", "--x", "80", "--y", "60", "--socket", sock)
    run_hn("event", "sc", "--kind", "click", "--x", "120", "--y", "112", "--socket", sock)
    time.sleep(0.5)
    rc, out, j = run_hn("text", "sc", "--element", "scrollOut", "--socket", sock)
    check("bundle CLI scroll (--dx/--dy) + click hits scrolled button",
          j and j.get("text") and "suptime" in j["text"], j)
    run_hn("close", "sc", "--socket", sock)

    # Documented stdin form `hn open - --id <id> < page.html` must work (--id is a flag, not a file).
    p = subprocess.run([hn, "open", "-", "--id", "stdinapp"], cwd=tmp, env=env,
                       input='<div id="o">STDIN_OK</div>', capture_output=True, text=True, timeout=40)
    try:
        j = json.loads(p.stdout.strip())
    except Exception:
        j = None
    check("hn open - --id <id> (stdin) opens", p.returncode == 0 and j and j.get("ok") is True,
          (p.returncode, p.stdout, p.stderr[-200:]))
    rc, out, j = run_hn("text", "stdinapp", "--element", "o", "--socket", sock)
    check("stdin app text matches", j and j.get("text") == "STDIN_OK", j)
    p = subprocess.run([hn, "update", "stdinapp", "-", "--socket", sock], cwd=tmp, env=env,
                       input='<div id="o">STDIN_UPDATED</div>', capture_output=True, text=True, timeout=40)
    try:
        j = json.loads(p.stdout.strip())
    except Exception:
        j = None
    check("hn update <id> - (stdin) reloads in place",
          p.returncode == 0 and j and j.get("ok") is True and j.get("in_place") is True,
          (p.returncode, p.stdout, p.stderr[-200:]))
    rc, out, j = run_hn("text", "stdinapp", "--element", "o", "--socket", sock)
    check("stdin update text applied", j and j.get("text") == "STDIN_UPDATED", j)
    run_hn("close", "stdinapp", "--socket", sock)

    rc, out, j = run_hn("open", demo_html, "--id", "altid", "--socket", sock)
    check("hn open <page> --id <id> works", j and j.get("ok") is True and j.get("id") == "altid", j)
    run_hn("close", "altid", "--socket", sock)

    # Opening a directory (not a file) is rejected by the CLI instead of opening an empty page.
    rc, out, j = run_hn("open", "dir", tmp, "--socket", sock, expect_ok=False)
    check("opening a directory rejected by CLI (exit 1)", rc == 1 and not j, (rc, out))

    # Numeric CLI flags are validated before being spliced into JSON.
    rc, out, j = run_hn("open", "inj", scroll_html, "--w", '300,"app_root":"examples"', "--socket", sock, expect_ok=False)
    check("numeric --w rejects JSON injection (exit 2)", rc == 2 and not j, (rc, out))
    rc, out, j = run_hn("event", "sc", "--kind", "scroll", "--dy", "abc", "--socket", sock, expect_ok=False)
    check("non-numeric --dy rejected (exit 2)", rc == 2 and not j, (rc, out))
    # Numeric values are canonicalized before splicing: +300 / 0300 / .5 are valid to strtol/strtod
    # but invalid JSON numbers unless normalized.
    rc, out, j = run_hn("open", "numok", scroll_html, "--w", "+300", "--socket", sock, expect_ok=False)
    check("canonical numeric --w (+300) accepted as 300", j and j.get("ok") is True and j.get("w") == 300, j)
    rc, out, j = run_hn("event", "numok", "--kind", "click", "--x", ".5", "--socket", sock, expect_ok=False)
    check("canonical numeric --x (.5) accepted", j and j.get("ok") is True, j)
    run_hn("close", "numok", "--socket", sock)

    # --css: extra CSS is appended after sidecar CSS in the external group; body background applies.
    cssf = os.path.join(tmp, "red.css")
    with open(cssf, "w") as f:
        f.write("body { background: #ff0000; }")
    run_hn("open", "cssapp", scroll_html, "--css", cssf, "--socket", sock)
    css_png = os.path.join(tmp, "css.png")
    run_hn("shot", "cssapp", css_png, "--socket", sock)
    try:
        from PIL import Image
        px = Image.open(css_png).convert("RGB").getpixel((350, 170))
        check("bundle --css applies extra CSS (body background red)",
              px[0] > 200 and px[1] < 60 and px[2] < 60, px)
    except ImportError:
        print("  info pillow not installed; skipping --css pixel check")
    run_hn("close", "cssapp", "--socket", sock)

    # Relative assets: a page opened from a file uses its own directory as app_root by default,
    # and --app-root overrides it (relative values are absolutized by the CLI).
    adir = os.path.join(tmp, "assetdir")
    sdir = os.path.join(tmp, "sharedassets")
    os.makedirs(adir, exist_ok=True)
    os.makedirs(sdir, exist_ok=True)
    with open(os.path.join(adir, "local.css"), "w") as f:
        f.write("#box { background: #ff0000; }")
    with open(os.path.join(sdir, "theme.css"), "w") as f:
        f.write("#box { background: #00ff00; }")
    with open(os.path.join(adir, "page.html"), "w") as f:
        f.write('<!DOCTYPE html><html><head><meta charset="utf-8">'
                '<link rel="stylesheet" href="local.css"></head>'
                '<body style="margin:0"><div id="box" style="width:60px;height:60px"></div></body></html>')
    with open(os.path.join(adir, "page2.html"), "w") as f:
        f.write('<!DOCTYPE html><html><head><meta charset="utf-8">'
                '<link rel="stylesheet" href="theme.css"></head>'
                '<body style="margin:0"><div id="box" style="width:60px;height:60px"></div></body></html>')
    run_hn("open", "asset1", os.path.join(adir, "page.html"), "--socket", sock)
    a1 = os.path.join(tmp, "asset1.png")
    run_hn("shot", "asset1", a1, "--socket", sock)
    run_hn("close", "asset1", "--socket", sock)
    run_hn("open", "asset2", os.path.join(adir, "page2.html"), "--app-root", "sharedassets", "--socket", sock)
    a2 = os.path.join(tmp, "asset2.png")
    run_hn("shot", "asset2", a2, "--socket", sock)
    run_hn("close", "asset2", "--socket", sock)
    try:
        from PIL import Image
        p1 = Image.open(a1).convert("RGB").getpixel((20, 20))
        p2 = Image.open(a2).convert("RGB").getpixel((20, 20))
        check("relative <link href=local.css> resolves against page directory",
              p1[0] > 200 and p1[1] < 60 and p1[2] < 60, p1)
        check("--app-root overrides asset base (relative path absolutized)",
              p2[1] > 200 and p2[0] < 60 and p2[2] < 60, p2)
    except ImportError:
        print("  info pillow not installed; skipping asset resolution pixel checks")

    run_hn("daemon", "stop", "--socket", sock)
    check("daemon socket removed after stop", not os.path.exists(sock))
    # Runtime state must live under HOME (~/.html-native/state), never the install tree
    # (bundles may be installed read-only).
    check("bundle install tree untouched: no runtime out/ dir",
          not os.path.exists(os.path.join(pkg, "libexec/hn/spikes/daemon/out")))
    check("bundle install tree untouched: no __pycache__",
          not os.path.exists(os.path.join(pkg, "libexec/hn/spikes/a2ui/__pycache__")))
    check("runtime state written under isolated HOME state dir",
          os.path.isdir(os.path.join(fake_home, ".html-native", "state")))

    # Read-only install: bundles may live in a read-only location (e.g. /Applications);
    # runtime state must go under HOME, never the install tree.
    ro_home = os.path.join(tmp, "ro_home")
    os.makedirs(ro_home, exist_ok=True)
    ro_sock = os.path.join(tmp, "ro.sock")
    ro_env = dict(env, HOME=ro_home, HN_SOCKET=ro_sock)
    for root, dirs, files in os.walk(pkg):
        for f in files:
            os.chmod(os.path.join(root, f), 0o555)
        for d in dirs:
            os.chmod(os.path.join(root, d), 0o555)
    os.chmod(pkg, 0o555)
    try:
        p = subprocess.run([hn, "daemon", "start"], cwd=tmp, env=ro_env,
                           capture_output=True, text=True, timeout=40)
        check("read-only bundle: daemon start ok", p.returncode == 0 and '"ok":true' in p.stdout,
              (p.returncode, p.stdout, p.stderr[-300:]))
        p = subprocess.run([hn, "open", "ro", demo_html], cwd=tmp, env=ro_env,
                           capture_output=True, text=True, timeout=40)
        check("read-only bundle: open headless app ok", p.returncode == 0 and '"ok":true' in p.stdout,
              (p.returncode, p.stdout, p.stderr[-300:]))
        p = subprocess.run([hn, "text", "ro", "--element", "out"], cwd=tmp, env=ro_env,
                           capture_output=True, text=True, timeout=40)
        check("read-only bundle: text query ok", p.returncode == 0 and '"text"' in p.stdout,
              (p.returncode, p.stdout, p.stderr[-300:]))
        p = subprocess.run([hn, "daemon", "stop"], cwd=tmp, env=ro_env,
                           capture_output=True, text=True, timeout=40)
        check("read-only bundle: daemon stop ok", p.returncode == 0, (p.returncode, p.stdout, p.stderr[-300:]))
        check("read-only bundle: state under HOME", os.path.isdir(os.path.join(ro_home, ".html-native", "state")))
        check("read-only bundle: install tree has no out/ or __pycache__",
              not os.path.exists(os.path.join(pkg, "libexec/hn/spikes/daemon/out")) and
              not os.path.exists(os.path.join(pkg, "libexec/hn/spikes/a2ui/__pycache__")))
    finally:
        for root, dirs, files in os.walk(pkg):
            os.chmod(root, 0o755)
            for f in files:
                os.chmod(os.path.join(root, f), 0o755)

    # Relative --socket (no slash) and CLI-over-env precedence.
    rel_home = os.path.join(tmp, "rel_home")
    os.makedirs(rel_home, exist_ok=True)
    rel_sock = "rel.sock"
    rel_env = dict(env, HOME=rel_home, HN_SOCKET=os.path.join(tmp, "ignored.sock"))
    p = subprocess.run([hn, "daemon", "start", "--socket", rel_sock], cwd=tmp, env=rel_env,
                       capture_output=True, text=True, timeout=40)
    check("relative --socket (CLI over env): daemon start ok", p.returncode == 0 and '"ok":true' in p.stdout,
          (p.returncode, p.stdout, p.stderr[-300:]))
    p = subprocess.run([hn, "open", "r", demo_html, "--socket", rel_sock], cwd=tmp, env=rel_env,
                       capture_output=True, text=True, timeout=40)
    check("relative --socket: open ok", p.returncode == 0 and '"ok":true' in p.stdout,
          (p.returncode, p.stdout, p.stderr[-300:]))
    p = subprocess.run([hn, "daemon", "stop", "--socket", rel_sock], cwd=tmp, env=rel_env,
                       capture_output=True, text=True, timeout=40)
    check("relative --socket: daemon stop ok", p.returncode == 0, (p.returncode, p.stdout, p.stderr[-300:]))
    check("relative --socket: ignored HN_SOCKET not created", not os.path.exists(os.path.join(tmp, "ignored.sock")))
finally:
    subprocess.run([hn, "daemon", "stop", "--socket", sock], cwd=tmp, env=env, capture_output=True, timeout=10)
    shutil.rmtree(tmp, ignore_errors=True)

print(f"== RESULT: {PASS} passed, {FAIL} failed")
sys.exit(0 if FAIL == 0 else 1)
