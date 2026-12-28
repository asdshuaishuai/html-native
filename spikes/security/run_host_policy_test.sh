#!/usr/bin/env bash
# Host-enforced manifest capability unit test (guest set_policy cannot widen manifest).
set -euo pipefail
cd "$(dirname "$0")/../.."
WASMTIME_PREFIX="${WASMTIME_PREFIX:-$(brew --prefix wasmtime 2>/dev/null || echo /opt/homebrew/opt/wasmtime)}"
PNG_PREFIX="${PNG_PREFIX:-$(brew --prefix libpng 2>/dev/null || echo /opt/homebrew/opt/libpng)}"
OPENSSL_PREFIX="${OPENSSL_PREFIX:-$(brew --prefix openssl@3 2>/dev/null || echo /opt/homebrew/opt/openssl@3)}"
OUT="${TMPDIR:-/tmp}/hn_host_policy_test"
TLS_CFLAGS=(); TLS_LIBS=()
if [ -f "$OPENSSL_PREFIX/include/openssl/ssl.h" ]; then
  TLS_CFLAGS=(-DHN_HAVE_TLS -I"$OPENSSL_PREFIX/include")
  TLS_LIBS=(-L"$OPENSSL_PREFIX/lib" -lssl -lcrypto)
fi
FRAMEWORKS=(-lz -lpthread -ldl -lm)
if [ "$(uname -s)" = "Darwin" ]; then
  FRAMEWORKS+=(-framework Cocoa -framework QuartzCore -framework CoreGraphics -framework CoreText -framework CoreFoundation)
  WIN_SRC="host/hn_window_macos.c"; TXT_SRC="host/hn_text_macos.c"; OS_SRC="host/hn_platform_os_macos.c"
else
  WIN_SRC="host/hn_window_stub.c"; TXT_SRC="host/hn_text_stub.c"; OS_SRC="host/hn_platform_os_stub.c"
fi
${CC:-cc} -O2 "${TLS_CFLAGS[@]}" -I"$WASMTIME_PREFIX/include" -I"$PNG_PREFIX/include/libpng16" \
  spikes/security/host_policy_test.c "$WIN_SRC" "$TXT_SRC" "$OS_SRC" \
  "$WASMTIME_PREFIX/lib/libwasmtime.a" -L"$PNG_PREFIX/lib" -lpng16 "${TLS_LIBS[@]}" "${FRAMEWORKS[@]}" -o "$OUT"
"$OUT"
