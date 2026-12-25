#!/usr/bin/env bash
# M3 hx-* / sys:// end-to-end (headless, synthetic events)
#
#   spikes/hx/run_e2e.sh [--no-build]
#
# Uses examples/hx-test-*.html (no external network; sys:// local routes).
# Requires host/build/hn-host + engine wasm (builds via host/build.sh + moon build if missing).
set -uo pipefail
cd "$(dirname "$0")/../.."
ROOT="$PWD"
HOST="${HN_HOST:-host/build/hn-host}"
ENGINE="${HN_ENGINE:-engine/_build/wasm/release/build/cmd/engine/engine.wasm}"
OUT="spikes/hx/out"
mkdir -p "$OUT"
PASS=0; FAIL=0

if [ "${1:-}" != "--no-build" ]; then
  host/build.sh >/dev/null 2>&1 || { echo "[hx] host build failed"; exit 1; }
  ( cd engine && moon build --target wasm --release >/dev/null 2>&1 ) || { echo "[hx] engine build failed"; exit 1; }
fi

check() { # name condition
  if eval "$2"; then PASS=$((PASS+1)); echo "  ok   $1"; else FAIL=$((FAIL+1)); echo "  FAIL $1"; fi
}

run() { # name page w h events [app_root] [extra...]
  local name="$1" page="$2" w="$3" h="$4" events="${5:-}" app_root="${6:-examples}"
  local extra=()
  if [ "$#" -gt 6 ]; then shift 6; extra=("$@"); fi
  local args=(--page "$page" --app-root "$app_root" --wasm "$ENGINE" --out "$OUT/$name.png" --width "$w" --height "$h" --timeout-ms 8000)
  if [ "${#extra[@]}" -gt 0 ]; then
    args+=("${extra[@]}")
  fi
  if [ -n "$events" ]; then
    printf '%s\n' "$events" > "$OUT/$name.events"
    args+=(--events "$OUT/$name.events")
  fi
  "$HOST" "${args[@]}" > "$OUT/$name.log" 2>&1
  echo "  rc=$? $name"
}
grepq() { grep -qE "$2" "$OUT/$1.log"; }

echo "== hx-test-get (click hx-get sys://host -> #out) =="
run get examples/hx-test-get.html 360 180 $'move 180 34\ndown 180 34\nup 180 34\nwait 250\nclose'
check "click triggers GET sys://host" "grepq get 'hx: GET sys://host.*ok=true'"
check "out replaced (hostname text, no placeholder)" "grepq get 'hx: GET sys://host.*text=\"[^\"]+\"' && ! grepq get 'placeholder:等待换入'"
check "frame written" "[ -s '$OUT/get.png' ]"

echo "== hx-test-load (auto hx-get sys://uptime on load) =="
run load examples/hx-test-load.html 360 140 ""
check "load triggers GET sys://uptime" "grepq load 'hx: GET sys://uptime.*ok=true'"
check "uptime text present" "grepq load 'hx: GET sys://uptime.*text=\"[0-9]+ s'"
check "frame written" "[ -s '$OUT/load.png' ]"

echo "== hx-test-post (form value -> store/set; store/get) =="
run post examples/hx-test-post.html 380 220 $'move 100 54\ndown 100 54\nup 100 54\nwait 250\nmove 100 144\ndown 100 144\nup 100 144\nwait 250\nclose'
check "post store/set echo hello-hx" "grepq post 'hx: POST sys://store/set.*ok=true.*text=\"hello-hx\"'"
check "get store/get readback hello-hx" "grepq post 'hx: GET sys://store/get.*text=\"hello-hx\"'"

run storeget spikes/hx/store-get.html 360 120 "" .
check "store persisted across processes (note=hello-hx)" "grepq storeget 'hx: GET sys://store/get\\?key=note.*ok=true.*text=\"hello-hx\"'"

echo "== hx-test-swap (innerHTML/append/prepend/outerHTML) =="
run swap examples/hx-test-swap.html 420 320 $'move 200 20\ndown 200 20\nup 200 20\nwait 150\nmove 200 100\ndown 200 100\nup 200 100\nwait 150\nmove 200 196\ndown 200 196\nup 200 196\nwait 150\nmove 200 276\ndown 200 276\nup 200 276\nwait 150\nclose'
check "innerHTML -> swap=0 text=1" "grepq swap 'swap=0 ok=true text=\"1\"'"
check "append -> swap=2 text=append:起点|1" "grepq swap 'swap=2 ok=true text=\"append:起点\|1\"'"
check "prepend -> swap=3 text=1prepend:起点" "grepq swap 'swap=3 ok=true text=\"1prepend:起点\"'"
check "outerHTML ok" "grepq swap 'swap=1 ok=true'"

echo "== hx-test-every (poll every 1s) =="
run every examples/hx-test-every.html 360 140 $'wait 1400\nclose'
check "every triggers uptime after ~1s" "grepq every 'hx: GET sys://uptime.*ok=true'"

echo "== hx-test-external (ftp rejected, placeholder kept) =="
run external examples/hx-test-external.html 360 140 ""
check "ftp scheme rejected" "grepq external 'hx: fetch unsupported scheme: \"ftp://example.com/fragment\"'"
check "placeholder remains (no hx ok)" "! grepq external 'ok=true'"

echo "== manifest hn-system permission (deny / route allowlist) =="
run permdeny spikes/hx/perm-system-deny.html 360 140 ""
check "hn-system=deny rejects sys://host" "grepq permdeny 'sys route not allowed by manifest hn-system: sys://host'"
check "hn-system=deny: no hx ok" "! grepq permdeny 'ok=true'"
run permallow spikes/hx/perm-system-allow.html 360 180 ""
check "hn-system=host allows host" "grepq permallow 'hx: GET sys://host.*ok=true'"
check "hn-system=host rejects uptime" "grepq permallow 'sys route not allowed by manifest hn-system: sys://uptime'"

echo "== host --sys-policy base (guest cannot widen) =="
run hostbase spikes/hx/perm-system-deny.html 360 140 "" . --sys-policy host
check "guest deny narrows host base to deny all" "grepq hostbase 'system policy: deny all'"
run tokenok spikes/hx/perm-system-token.html 360 140 "" . --sys-policy host --sys-policy-token s3cret
check "capability token accepted: guest host,uptime narrowed by base host -> uptime denied by host policy" "grepq tokenok 'denied by host policy: sys://uptime'"
run tokenbad spikes/hx/perm-system-notoken.html 360 140 "" . --sys-policy host,uptime --sys-policy-token s3cret
check "missing token rejected: base host,uptime applies -> uptime allowed" "grepq tokenbad 'hx: GET sys://uptime.*ok=true'"
run hostlocked-get examples/hx-test-get.html 360 180 $'move 180 34\ndown 180 34\nup 180 34\nwait 250\nclose' examples --sys-policy host --sys-policy-locked
check "locked host policy: host route allowed" "grepq hostlocked-get 'hx: GET sys://host.*ok=true'"
run hostlocked-load examples/hx-test-load.html 360 140 "" examples --sys-policy host --sys-policy-locked
check "locked host policy: uptime denied" "grepq hostlocked-load 'denied by host policy: sys://uptime'"
run hostlocked-deny spikes/hx/perm-system-deny.html 360 140 "" . --sys-policy '*' --sys-policy-locked
check "locked host policy: engine manifest deny still enforced (defense in depth)" "grepq hostlocked-deny 'sys route not allowed by manifest hn-system: sys://host' && ! grepq hostlocked-deny 'ok=true'"
run hostbase-load examples/hx-test-load.html 360 140 "" examples --sys-policy host
check "host base denies uptime (guest '*' cannot widen)" "grepq hostbase-load 'system.request: denied by host policy: sys://uptime'"
check "host base deny: no hx ok" "! grepq hostbase-load 'ok=true'"
run hostbase-get examples/hx-test-get.html 360 180 $'move 180 34\ndown 180 34\nup 180 34\nwait 250\nclose' examples --sys-policy host
check "host base allows host route" "grepq hostbase-get 'hx: GET sys://host.*ok=true'"

run kvdeny spikes/hx/perm-kv-deny.html 360 140 ""
check "hn-kv=deny rejects sys://store/count" "grepq kvdeny 'sys route not allowed by manifest hn-kv: sys://store/count'"
check "hn-kv=deny: no hx ok" "! grepq kvdeny 'ok=true'"

echo "== hx http:// local server (allowlist / deny) =="
python3 spikes/hx/server.py 18080 > "$OUT/http_server.log" 2>&1 &
SPID=$!
# HTTPS self-signed test server (--tls-insecure for local test only)
mkdir -p "$OUT/https"
if ! openssl x509 -in "$OUT/https/cert.pem" -checkend 86400 -noout >/dev/null 2>&1; then
  openssl req -x509 -newkey rsa:2048 -nodes -keyout "$OUT/https/key.pem" -out "$OUT/https/cert.pem" \
    -days 3650 -subj "/CN=127.0.0.1" -addext "subjectAltName=IP:127.0.0.1" >/dev/null 2>&1 || true
fi
python3 spikes/hx/server6.py 18081 > "$OUT/http6_server.log" 2>&1 &
S6PID=$!
if [ -f "$OUT/https/cert.pem" ]; then
  python3 spikes/hx/https_server.py 18443 "$OUT/https/cert.pem" "$OUT/https/key.pem" > "$OUT/https_server.log" 2>&1 &
  HSPID=$!
else
  HSPID=""
fi
trap 'kill $SPID ${S6PID:-} ${HSPID:-} 2>/dev/null' EXIT
sleep 0.7
run httpallow spikes/hx/http.html 420 200 "" . --allow-host 127.0.0.1,localhost
check "allow: GET http ok" "grepq httpallow 'hx: GET http://127.0.0.1:18080/get.*ok=true.*hello-get'"
check "allow: POST http ok (form body)" "grepq httpallow 'hx: POST http://127.0.0.1:18080/post.*ok=true.*POST:value=net-ok'"
check "allow: load ran once (2 requests)" "[ \$(grep -c '\[server\]' '$OUT/http_server.log') -eq 2 ]"
run httpclick spikes/hx/http-click.html 420 140 $'move 40 20\ndown 40 20\nup 40 20\nwait 350\nclose' . --allow-host 127.0.0.1,localhost
check "HTTP click async job ok" "grepq httpclick 'hx: GET http://127.0.0.1:18080/get\?click=1.*ok=true'"
run httpkaasync spikes/hx/http-keepalive.html 420 160 $'wait 500\nclose' . --allow-host 127.0.0.1,localhost
check "HTTP interactive async load (2 jobs) ok" "grepq httpkaasync 'ka=1.*ok=true' && grepq httpkaasync 'ka=2.*ok=true'"
run httpevery spikes/hx/http-every.html 420 140 $'wait 1400\nclose' . --allow-host 127.0.0.1,localhost
check "HTTP every async (nonblocking read_nb) ok" "grepq httpevery 'hx: GET http://127.0.0.1:18080/get\?every=1.*ok=true'"
run httpka spikes/hx/http-keepalive.html 420 160 "" . --allow-host 127.0.0.1,localhost
check "keep-alive: second request reuses fd" "grepq httpka 'reuse keep-alive fd='"
check "keep-alive: two requests on one server conn" "[ \$(grep -ac 'ka=' '$OUT/http_server.log') -ge 2 ] && [ \$(grep -a 'ka=' '$OUT/http_server.log' | tail -2 | grep -o 'conn=[0-9]*' | sort -u | wc -l | tr -d ' ') -eq 1 ]"
if kill -0 ${S6PID:-0} 2>/dev/null; then
  run httpipv6 spikes/hx/http-ipv6.html 420 140 "" . --allow-host ::1,localhost
  check "IPv6 literal URL (::1) GET ok" "grepq httpipv6 'hx: GET http://\[::1\]:18081/get.*ok=true.*hello-get'"
else
  echo "  skip IPv6 (server6 failed to start)"
fi
run httpredirect spikes/hx/http-redirect.html 420 160 "" . --allow-host 127.0.0.1,localhost
check "redirect 302 followed" "grepq httpredirect 'hx: redirect 302 http://127.0.0.1:18080/redirect -> http://127.0.0.1:18080/get\\?from=redir'"
check "redirect final body swapped" "grepq httpredirect 'text=\"hello-get path=/get\\?from=redir'"
run httpvals spikes/hx/http-vals.html 420 140 "" . --allow-host 127.0.0.1,localhost
check "hx-vals appended to query" "grepq httpvals 'hx: GET http://127.0.0.1:18080/echo.*v=1.*ok=true'"
check "hx-headers sent (server echo hdr=abc)" "grepq httpvals 'hdr=abc'"
run httpchunked spikes/hx/http-chunked.html 420 140 "" . --allow-host 127.0.0.1,localhost
check "chunked response decoded (keep-alive framed)" "grepq httpchunked 'hx: GET http://127.0.0.1:18080/chunked.*ok=true text=\"chunked-ok\"'"
run httpgzip spikes/hx/http-gzip.html 420 140 "" . --allow-host 127.0.0.1,localhost
check "gzip response decoded" "grepq httpgzip 'hx: GET http://127.0.0.1:18080/gzip.*ok=true text=\"gzip-body-ok\"'" 
if [ -n "${HSPID:-}" ]; then
  run httphttps spikes/hx/http-https.html 420 140 "" . --allow-host 127.0.0.1,localhost --tls-insecure
  check "https GET (TLS) ok" "grepq httphttps 'hx: GET https://127.0.0.1:18443/get.*ok=true.*hello-get'"
  run httphttpska spikes/hx/http-https-ka.html 420 160 "" . --allow-host 127.0.0.1,localhost --tls-insecure
  check "https keep-alive: second request reuses TLS fd" "grepq httphttpska 'reuse keep-alive fd='"
  run httphttpsca spikes/hx/http-https.html 420 140 "" . --allow-host 127.0.0.1,localhost --tls-ca "$OUT/https/cert.pem"
  check "https with --tls-ca verifies self-signed cert (SAN IP) ok" "grepq httphttpsca 'hx: GET https://127.0.0.1:18443/get.*ok=true.*hello-get'"
  run httphttpsverify spikes/hx/http-https.html 420 140 "" . --allow-host 127.0.0.1,localhost
  check "https self-signed rejected without --tls-insecure" "grepq httphttpsverify 'tls.connect.*-> -1' && ! grepq httphttpsverify 'ok=true'"
else
  echo "  skip https (openssl cert generation unavailable)"
fi
run httpdeny spikes/hx/http.html 420 200 "" .
check "deny: connect rejected (-3)" "grepq httpdeny 'net.connect failed rc=-3'"
check "deny: no hx ok" "! grepq httpdeny 'ok=true'"
run httpmanifest spikes/hx/http-manifest.html 420 200 "" . --allow-host 127.0.0.1,localhost
check "manifest hn-net denies non-listed host in engine" "grepq httpmanifest 'host not allowed by manifest hn-net: 127.0.0.1'"
check "manifest deny: no hx ok" "! grepq httpmanifest 'ok=true'"
echo "== input typing (key events -> value attr) =="
run input demos/input.html 420 140 $'down 80 52\nkey down a\nkey down b\nkey down space\nkey down c\nkey down backspace\nwait 80\nclose' demos
check "input: typed ab" "grepq input 'input: value=ab$'"
check "input: space appended (ab c)" "grepq input 'input: value=ab c'"
check "input: backspace removes last char" "grepq input 'input: value=ab $'"
echo "== select keyboard (Down cycles selected option) =="
run select demos/select.html 420 140 $'down 80 58\nkey down down\nkey down down\nwait 80\nclose' demos
check "select: first Down -> index 2" "grepq select 'select: index=2'"
check "select: second Down -> index 0 (wrap)" "grepq select 'select: index=0'"
check "select: frame written" "[ -s '$OUT/select.png' ]"
echo "== @keyframes animation (opacity + transform; clock-driven) =="
run anim demos/animation.html 520 220 $'wait 400\nclose' demos
check "anim: keyframes sampled/applied" "grepq anim 'anim: name=spin'"
check "anim: multiple frames rendered" "grepq anim 'interactive=1 .*frames=([2-9]|[0-9][0-9]+)'"
check "anim: frame written" "[ -s '$OUT/anim.png' ]"
kill $SPID ${S6PID:-} ${HSPID:-} 2>/dev/null
trap - EXIT

echo "== CSS transition (hover opacity 0.3 -> 1 over 300ms) =="
run transition demos/transition.html 520 200 $'move 120 90\nwait 160\nclose' demos
check "transition: start from 0.3 to 1" "grepq transition 'transition: start from=0.3 to=1 dur=300'"
check "transition: multiple frames" "grepq transition 'interactive=1 .*frames=([2-9]|[0-9][0-9]+)'"
check "transition: frame written" "[ -s '$OUT/transition.png' ]"
echo "== independent transform @keyframes (translate-x/scale) =="
run anim2 demos/animation2.html 520 200 $'wait 400\nclose' demos
check "anim2: keyframes sampled" "grepq anim2 'anim: name=move'"
check "anim2: multiple frames" "grepq anim2 'interactive=1 .*frames=([2-9]|[0-9][0-9]+)'"
check "anim2: frame written" "[ -s '$OUT/anim2.png' ]"
echo "== RESULT: $PASS passed, $FAIL failed"
[ "$FAIL" = 0 ]
