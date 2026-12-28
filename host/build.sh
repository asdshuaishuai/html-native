#!/usr/bin/env bash
# Build the Phase 0 hn host.
#
#   host/build/hn-host      standalone C host (Wasmtime C API + WASI + hn:os + libpng)
#   host/build/hn-host-mb   MoonBit native executable (main.mbt -> C shim -> same host)
#
# Usage: host/build.sh [--no-mb]
# Env:   WASMTIME_PREFIX, PNG_PREFIX, CC, HN_FORCE_STUB=1 (force non-macOS stub
#        window/text backends even on Darwin; validates the portable host path)
#
# Dependencies (macOS / Homebrew): wasmtime 48.x (headers + libwasmtime.a), libpng.
set -euo pipefail
cd "$(dirname "$0")"

DO_MB=1
for arg in "$@"; do
  case "$arg" in
    --no-mb) DO_MB=0 ;;
    -h|--help)
      sed -n '2,12p' "$0"
      exit 0
      ;;
    *) echo "unknown arg: $arg" >&2; exit 2 ;;
  esac
done

WASMTIME_PREFIX="${WASMTIME_PREFIX:-$(brew --prefix wasmtime 2>/dev/null || true)}"
[ -n "$WASMTIME_PREFIX" ] || WASMTIME_PREFIX=/opt/homebrew/opt/wasmtime
PNG_PREFIX="${PNG_PREFIX:-$(brew --prefix libpng 2>/dev/null || true)}"
[ -n "$PNG_PREFIX" ] || PNG_PREFIX=/opt/homebrew/opt/libpng
OPENSSL_PREFIX="${OPENSSL_PREFIX:-$(brew --prefix openssl@3 2>/dev/null || true)}"
[ -n "$OPENSSL_PREFIX" ] || OPENSSL_PREFIX=/opt/homebrew/opt/openssl@3
TLS_CFLAGS=""
TLS_LIBS=""
if [ -f "$OPENSSL_PREFIX/include/openssl/ssl.h" ]; then
  TLS_CFLAGS="-DHN_HAVE_TLS -I$OPENSSL_PREFIX/include"
  TLS_LIBS="-L$OPENSSL_PREFIX/lib -lssl -lcrypto -Wl,-rpath,$OPENSSL_PREFIX/lib"
fi

if [ ! -f "$WASMTIME_PREFIX/include/wasmtime.h" ] || [ ! -f "$WASMTIME_PREFIX/lib/libwasmtime.a" ]; then
  echo "[build] wasmtime headers/libwasmtime.a not found under $WASMTIME_PREFIX" >&2
  echo "[build] install with: brew install wasmtime libpng" >&2
  exit 1
fi
if [ ! -f "$PNG_PREFIX/include/png.h" ] && [ ! -f "$PNG_PREFIX/include/libpng16/png.h" ]; then
  echo "[build] libpng headers not found under $PNG_PREFIX (brew install libpng)" >&2
  exit 1
fi

CC="${CC:-cc}"
CFLAGS="-O2 -Wall -Wextra -I$WASMTIME_PREFIX/include -I$PNG_PREFIX/include/libpng16 $TLS_CFLAGS"
LIBS="$WASMTIME_PREFIX/lib/libwasmtime.a -L$PNG_PREFIX/lib -lpng16 -lz -lpthread -ldl -lm $TLS_LIBS"

mkdir -p build
OUT_EXE="${HN_HOST_OUT:-build/hn-host}"

# M1 native window backend: Cocoa/QuartzCore/CoreGraphics on macOS; stub elsewhere.
WINDOW_SRC="hn_window_stub.c"
WINDOW_LIBS=""
TEXT_SRC="hn_text_stub.c"
TEXT_LIBS=""
# Platform OS services (memory/battery/clipboard/open/notify): macOS impl or portable stub.
PLATFORM_OS_SRC="hn_platform_os_stub.c"
FORCE_STUB="${HN_FORCE_STUB:-0}"
case "$(uname -s)" in
  Darwin)
    if [ "$FORCE_STUB" != "1" ]; then
      WINDOW_SRC="hn_window_macos.c"
      WINDOW_LIBS="-framework Cocoa -framework QuartzCore -framework CoreGraphics -framework CoreFoundation"
      TEXT_SRC="hn_text_macos.c"
      TEXT_LIBS="-framework CoreText -framework CoreFoundation"
      PLATFORM_OS_SRC="hn_platform_os_macos.c"
    fi
    ;;
esac

echo "[build] C host -> build/hn-host (wasmtime=$WASMTIME_PREFIX libpng=$PNG_PREFIX; window=$WINDOW_SRC text=$TEXT_SRC platform_os=$PLATFORM_OS_SRC)"
$CC $CFLAGS hn_host.c $WINDOW_SRC $TEXT_SRC $PLATFORM_OS_SRC $LIBS $WINDOW_LIBS $TEXT_LIBS -o "$OUT_EXE"

if [ "$FORCE_STUB" = "1" ]; then
  echo "[build] HN_FORCE_STUB=1: stub window/text backends; skipping MoonBit native host (hardcodes macOS frameworks)"
  DO_MB=0
fi

if [ "$DO_MB" = 1 ]; then
  # host/moonbit/moon.pkg hardcodes Homebrew's stable opt/ symlinks for the
  # native-stub include/link flags. Skip with a note when a custom prefix is used.
  if [ "$WASMTIME_PREFIX" != "/opt/homebrew/opt/wasmtime" ] || [ "$PNG_PREFIX" != "/opt/homebrew/opt/libpng" ]; then
    echo "[build] note: custom prefix != /opt/homebrew/opt; adjust host/moonbit/moon.pkg to build the MoonBit native host (skipping --no-mb for this run)" >&2
    DO_MB=0
  fi
fi

if [ "$DO_MB" = 1 ]; then
  echo "[build] MoonBit native host -> build/hn-host-mb (moon build --target native --release)"
  # shim.c 以 #include 引入 ../hn_host.c / hn_window*.c / hn_text*.c；MoonBit 只跟踪
  # shim.c 本身，touch 一下确保 C 侧改动（M1/M2）一定被重新编译。
  touch moonbit/shim.c
  ( cd moonbit && moon build --target native --release >/dev/null )
  MB_EXE="moonbit/_build/native/release/build/host.exe"
  if [ ! -f "$MB_EXE" ]; then
    MB_EXE="$(find moonbit/_build/native/release/build -maxdepth 1 -name '*.exe' | head -1)"
  fi
  [ -f "$MB_EXE" ] || { echo "[build] MoonBit native artifact not found" >&2; exit 1; }
  cp "$MB_EXE" build/hn-host-mb
fi

echo "[build] artifacts:"
ls -l "$OUT_EXE" build/hn-host-mb 2>/dev/null || ls -l "$OUT_EXE"
