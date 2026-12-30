#!/usr/bin/env bash
# Build a self-contained release bundle of the MoonBit/wasm html-native engine.
#
# Usage:
#   bash scripts/build-release-bundle.sh [output-dir]
# Default output: dist/hn-wasm-<platform>-<arch>/
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
PLATFORM="$(uname -s | tr '[:upper:]' '[:lower:]')"
ARCH="$(uname -m)"
PKG_NAME="hn-wasm-${PLATFORM}-${ARCH}"
OUT_DIR="${1:-dist/${PKG_NAME}}"

echo "== [1/5] Build host and wasm engine =="
bash host/build.sh >/tmp/hn_bundle_host_build.log 2>&1 || { tail -20 /tmp/hn_bundle_host_build.log; exit 1; }
(cd engine && moon build --target wasm --release >/tmp/hn_bundle_wasm_build.log 2>&1) || { tail -20 /tmp/hn_bundle_wasm_build.log; exit 1; }

echo "== [2/5] Assemble bundle at ${OUT_DIR} =="
rm -rf "$OUT_DIR"
mkdir -p "$OUT_DIR/bin" "$OUT_DIR/lib" "$OUT_DIR/share/hn/assets/fonts" "$OUT_DIR/libexec/hn/spikes/daemon" "$OUT_DIR/libexec/hn/spikes/a2ui"

cc -O2 -Wall -Wextra tools/hn_next.c -o "$OUT_DIR/bin/hn"
cp host/build/hn-host "$OUT_DIR/bin/hn-host"
cp engine/_build/wasm/release/build/cmd/engine/engine.wasm "$OUT_DIR/share/hn/engine.wasm"
cp assets/fonts/NotoSansSC-Regular.ttf assets/fonts/NotoSansSC-Bold.ttf assets/fonts/OFL.txt "$OUT_DIR/share/hn/assets/fonts/"
cp spikes/daemon/daemon.py "$OUT_DIR/libexec/hn/spikes/daemon/daemon.py"
cp spikes/a2ui/a2ui_adapter.py "$OUT_DIR/libexec/hn/spikes/a2ui/a2ui_adapter.py"

echo "== [3/5] Bundle non-system dylibs with @rpath =="
if [ "$(uname -s)" = "Darwin" ]; then
  python3 - "$OUT_DIR" <<'PY'
import os, subprocess, sys

root = sys.argv[1]
libdir = os.path.join(root, "lib")
exe = os.path.join(root, "bin", "hn-host")
homebrew_libs = [
    "/opt/homebrew/opt/libpng/lib/libpng16.16.dylib",
    "/opt/homebrew/opt/openssl@3/lib/libssl.3.dylib",
    "/opt/homebrew/opt/openssl@3/lib/libcrypto.3.dylib",
]
# Also resolve opt/ symlink targets to get exact Cellar paths referenced inside libssl.
import glob
for p in glob.glob("/opt/homebrew/Cellar/openssl@3/*/lib/libcrypto.3.dylib"):
    if p not in homebrew_libs: homebrew_libs.append(p)

for p in homebrew_libs:
    base = os.path.basename(p)
    dst = os.path.join(libdir, base)
    if not os.path.exists(dst) and os.path.exists(p):
        import shutil; shutil.copy2(p, dst); os.chmod(dst, 0o644)

def run(*args):
    subprocess.run(args, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

def links(f):
    out = subprocess.check_output(["otool", "-L", f]).decode().splitlines()[1:]
    return [l.strip().split(" ")[0] for l in out]

for f in os.listdir(libdir):
    if not f.endswith(".dylib"): continue
    fp = os.path.join(libdir, f)
    run("install_name_tool", "-id", f"@rpath/{f}", fp)
    for ref in links(fp):
        base = os.path.basename(ref)
        if os.path.exists(os.path.join(libdir, base)):
            run("install_name_tool", "-change", ref, f"@rpath/{base}", fp)
    run("install_name_tool", "-add_rpath", "@executable_path/../lib", fp)
    run("install_name_tool", "-add_rpath", "@loader_path", fp)

for ref in links(exe):
    base = os.path.basename(ref)
    if os.path.exists(os.path.join(libdir, base)):
        run("install_name_tool", "-change", ref, f"@rpath/{base}", exe)
run("install_name_tool", "-add_rpath", "@executable_path/../lib", exe)

# Strip any Homebrew rpath left by the link step (e.g. openssl@3): the bundle resolves
# its dylibs via @executable_path/../lib only and must not reference Homebrew.
import re
def rpaths(f):
    out = subprocess.check_output(["otool", "-l", f]).decode()
    return re.findall(r"^\s*path (.+?) \(offset", out, re.M)
for f in [exe] + [os.path.join(libdir, x) for x in os.listdir(libdir) if x.endswith(".dylib")]:
    for rp in rpaths(f):
        if "/opt/homebrew" in rp:
            run("install_name_tool", "-delete_rpath", rp, f)

for f in os.listdir(libdir):
    if f.endswith(".dylib"): run("codesign", "--force", "--sign", "-", os.path.join(libdir, f))
run("codesign", "--force", "--sign", "-", exe)
PY
fi

chmod 755 "$OUT_DIR/bin/hn" "$OUT_DIR/bin/hn-host"

cat > "$OUT_DIR/README.md" <<'MD'
# html-native (MoonBit / wasm engine) — self-contained CLI bundle

Requires only `python3` on `PATH` (used by the local socket supervisor `daemon.py`).
No browser, WebView, Homebrew libraries, or repository checkout is needed.

## Quickstart

```bash
./bin/hn daemon start
./bin/hn open hello share/hn/examples/hx-test-get.html --w 640 --h 480   # add --window for a real desktop window
./bin/hn text hello --element out                        # placeholder:等待换入
./bin/hn event hello --kind click --target go            # hx-get sys://host
./bin/hn text hello --element out                        # -> hostname
./bin/hn shot hello /tmp/hello.png
./bin/hn update hello share/hn/examples/inline-flow.html # in-place hot reload: same pid
./bin/hn close hello
./bin/hn daemon stop
```

Pages opened from a file use that file's directory as the asset base (`app_root`), so relative
`<link href="local.css">` / images resolve next to the page; override with `--app-root DIR`.

Bundled demos under `share/hn/examples/`:

```bash
./bin/hn open glass share/hn/examples/glass.html --window      # hn-glass frosted NSPanel
./bin/hn open inter share/hn/examples/interaction.html          # forms, scroll, hx
```

A2UI v0.9.1 streaming (JSON array or single message object; stdin with `-`):

```bash
cat > /tmp/msgs.json <<'JSON'
[{"version":"v0.9","createSurface":{"surfaceId":"s1","catalogId":"https://a2ui.org/specification/v0_9/catalogs/basic/catalog.json"}},
 {"version":"v0.9","updateComponents":{"surfaceId":"s1","components":[{"id":"root","component":"Text","text":"hello A2UI"}]}}]
JSON
./bin/hn a2ui /tmp/msgs.json
./bin/hn text s1 --element a2_root
./bin/hn a2ui-poll
```

Environment variables:
- `HN_SOCKET`: Unix socket path (default `~/.html-native/hn.sock`); an explicit `--socket` overrides it.
- `HN_STATE_DIR`: runtime state directory (default `~/.html-native/state`) for the resident
  registry and per-app extra CSS / restored pages. The install tree is never written to.
MD
# Include sample HTML inside share/hn/examples for out-of-the-box testing:
mkdir -p "$OUT_DIR/share/hn/examples"
cp examples/hx-test-get.html examples/inline-flow.html "$OUT_DIR/share/hn/examples/" 2>/dev/null || true
cp demos/glass.html demos/interaction.html "$OUT_DIR/share/hn/examples/" 2>/dev/null || true

echo "== [4/5] Bundle size =="
du -sh "$OUT_DIR"
if [ "$(uname -s)" = "Darwin" ]; then
  echo "== [5/5] Dynamic link check (no /opt/homebrew references expected) =="
  otool -L "$OUT_DIR/bin/hn-host"
  otool -L "$OUT_DIR/lib/libssl.3.dylib" 2>/dev/null || true
fi
case "$OUT_DIR" in
  /*) echo "DONE: $OUT_DIR" ;;
  *) echo "DONE: $ROOT/$OUT_DIR" ;;
esac
