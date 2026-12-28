#!/usr/bin/env python3
"""M3 host/guest end-to-end for hn:os/system (sys://) + hn:os/net (raw TCP).

Runs spikes/net/cmd/net_guest (a MoonBit wasm guest that drives the new ABI and
logs every observation through hn:os/diag.log) against the C host and the
MoonBit native host, with a local Python HTTP/1.1 server (server.py) for the
network cases.

Coverage:
  * sys:// routes: host/uptime/cpu/memory|mem/disk/battery|power/info/
    store get/set/count (query + form body + precedence + escaping + empty/
    overwrite)/clipboard get/set/open/notify; unknown route / non-sys URL -> -1
  * page semantics: full length returned, min(cap, len) copied (cap 0 / cap 4)
  * invalid params/buffers -> -2 / -4 (negative/zero/oversized lengths, NUL,
    out_cap=-1, out_cap beyond guest memory, raw negative / OOB pointer)
  * net: allowlist deny / allow (case-insensitive, env, flag precedence, "*",
    empty = deny all), HTTP GET small / 128 KiB / empty, POST echo, partial
    writes + small-read chunking + EOF, idempotent close, invalid fd -> -1,
    connection refused -> -1, invalid port/host -> -2, DNS failure -> -1,
    fd table limit 16 + slot reuse
"""
import argparse
import json
import os
import re
import shutil
import socket
import subprocess
import sys
import time
from pathlib import Path

NET_DIR = Path(__file__).resolve().parent
ROOT = NET_DIR.parents[1]
OUT_DIR = NET_DIR / "out"
LOG_DIR = OUT_DIR / "logs"
DEFAULT_GUEST = NET_DIR / "_build/wasm/release/build/cmd/net_guest/net_guest.wasm"
DEFAULT_HOST = ROOT / "host/build/hn-host"
DEFAULT_MB_HOST = ROOT / "host/build/hn-host-mb"
SERVER_LOG = OUT_DIR / "server.jsonl"

sys.path.insert(0, str(NET_DIR))
import server as srvmod  # noqa: E402

SYS_RE = re.compile(r"^SYS (\S+) rc=(-?\d+)(?: body=(.*))?$")
SYSBAD_RE = re.compile(r"^SYSBAD (\S+) rc=(-?\d+)$")
HTTP_RE = re.compile(r"^HTTP (\S+) ")
PROBE_RE = re.compile(r"^NET probe (\S+) rc=(-?\d+)$")


# ---------------------------------------------------------------------------
# small helpers


def esc_html(s):
    return s.replace("&", "&amp;").replace("<", "&lt;").replace(">", "&gt;")


def unescape(s):
    """Reverse the guest's log escaping (`\\n`, `\\r`, `\\\\`)."""
    out = []
    i = 0
    while i < len(s):
        if s[i] == "\\" and i + 1 < len(s):
            n = s[i + 1]
            if n == "n":
                out.append("\n")
                i += 2
                continue
            if n == "r":
                out.append("\r")
                i += 2
                continue
            if n == "\\":
                out.append("\\")
                i += 2
                continue
        out.append(s[i])
        i += 1
    return "".join(out)


def parse_pairs(rest):
    """Parse `k=v k=v ... body=<rest>` guest log fields (`body` last)."""
    res = {}
    idx = rest.find(" body=")
    body = None
    if idx >= 0:
        body = unescape(rest[idx + len(" body=") :])
        rest = rest[:idx]
    for tok in rest.split():
        if "=" in tok:
            k, v = tok.split("=", 1)
            try:
                res[k] = int(v)
            except ValueError:
                res[k] = v
        else:
            res[tok] = True
    if body is not None:
        res["body"] = body
    return res


def split_response(raw):
    """Split an HTTP/1.1 response into (status line, headers dict, payload)."""
    head, sep, payload = raw.partition("\r\n\r\n")
    if not sep:
        return "", {}, raw
    lines = head.split("\r\n")
    headers = {}
    for ln in lines[1:]:
        if ":" in ln:
            k, v = ln.split(":", 1)
            headers[k.strip().lower()] = v.strip()
    return (lines[0] if lines else ""), headers, payload


def read_jsonl(path):
    if not path.exists():
        return []
    return [json.loads(l) for l in path.read_text(encoding="utf-8").splitlines() if l.strip()]


def clear_server_log():
    if SERVER_LOG.exists():
        SERVER_LOG.unlink()


def closed_port():
    s = socket.socket()
    s.bind(("127.0.0.1", 0))
    p = s.getsockname()[1]
    s.close()
    return p


class Run:
    def __init__(self, rc, stdout, stderr, elapsed):
        self.rc = rc
        self.stdout = stdout
        self.stderr = stderr
        self.elapsed = elapsed
        self.lines = [l[len("[guest] ") :] for l in stderr.splitlines() if l.startswith("[guest] ")]
        self.sys = {}
        self.sysbad = {}
        self.http = {}
        self.probes = {}
        self.fail = {}
        self.low = {}
        self.fdlimit = []
        self.fdlimit_reopen = None
        for l in self.lines:
            m = SYS_RE.match(l)
            if m:
                body = m.group(3)
                self.sys[m.group(1)] = (int(m.group(2)), unescape(body) if body is not None else None)
                continue
            m = SYSBAD_RE.match(l)
            if m:
                self.sysbad[m.group(1)] = int(m.group(2))
                continue
            m = PROBE_RE.match(l)
            if m:
                self.probes[m.group(1)] = int(m.group(2))
                continue
            if l.startswith("HTTP "):
                parts = l.split(None, 2)
                if len(parts) >= 2:
                    self.http[parts[1]] = parse_pairs(parts[2] if len(parts) > 2 else "")
            elif l.startswith("NET fail "):
                self.fail.update(parse_pairs(l[len("NET fail ") :]))
            elif l.startswith("NET lowlevel "):
                self.low.update(parse_pairs(l[len("NET lowlevel ") :]))
            elif l.startswith("NET fdlimit "):
                d = parse_pairs(l[len("NET fdlimit ") :])
                if "i" in d:
                    self.fdlimit.append((d["i"], d.get("rc")))
                if "reopen" in d:
                    self.fdlimit_reopen = d["reopen"]


class Suite:
    def __init__(self, label, host_bin, guest_wasm, port, cport):
        self.label = label
        self.host = str(host_bin)
        self.guest = str(guest_wasm)
        self.port = port
        self.cport = cport
        self.passed = 0
        self.failed = 0
        self.failures = []
        self.run_idx = 0
        LOG_DIR.mkdir(parents=True, exist_ok=True)

    def check(self, name, cond, detail=""):
        if cond:
            self.passed += 1
            print("  ok   %s" % name)
        else:
            self.failed += 1
            d = "" if detail == "" else "  [%s]" % (str(detail)[:260],)
            self.failures.append(name + d)
            print("  FAIL %s%s" % (name, d))

    def run(self, mode, hostname="127.0.0.1", port=None, dns="nonexistent.invalid",
            extra=(), env=None, timeout=40):
        if port is None:
            port = self.port
        cfg = "mode=%s\nhost=%s\nport=%d\ndns=%s\n" % (mode, hostname, port, dns)
        cmd = [self.host, "--wasm", self.guest, "--html", cfg, "--timeout-ms", "0"] + list(extra)
        e = os.environ.copy()
        e.pop("HN_ALLOW_HOST", None)
        if env:
            e.update(env)
        self.run_idx += 1
        t0 = time.time()
        try:
            p = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, env=e)
            rc, out, err = p.returncode, p.stdout, p.stderr
        except subprocess.TimeoutExpired as ex:
            rc, out, err = -999, (ex.stdout or ""), (ex.stderr or "") + "\n[verify] TIMEOUT after %ss" % timeout
        elapsed = time.time() - t0
        (LOG_DIR / ("%s-%02d-%s.log" % (self.label, self.run_idx, mode))).write_text(
            "".join(["# cmd: ", " ".join(cmd), "\n# rc=", str(rc), " elapsed=%.3fs\n" % elapsed,
                     "# ---- stderr ----\n", err, "\n# ---- stdout ----\n", out]),
            encoding="utf-8",
        )
        return Run(rc, out, err, elapsed)


# ---------------------------------------------------------------------------
# sys:// suite


def check_sys(S):
    r = S.run("sys")
    S.check("sys: host exits 0", r.rc == 0, "rc=%s" % r.rc)
    S.check("sys: guest MODE/DONE markers", "MODE sys" in r.lines and "DONE sys" in r.lines)
    S.check("sys: startup allowlist log (deny all)", "[hn:os] net allowlist: (deny all)" in r.stderr)
    s = r.sys
    # page/ABI invariant: rc is the full byte length of the fragment
    bad = [(t, rc, None if b is None else len(b.encode("utf-8"))) for t, (rc, b) in s.items()
           if rc >= 0 and t not in ("cap0", "cap4") and rc != len(b.encode("utf-8"))]
    S.check("sys: rc == full UTF-8 byte length for every fragment", not bad, bad)

    hostname = socket.gethostname()
    host_frag = '<div style="font-size:16;font-weight:600;color:#e8eaf0">%s</div>' % esc_html(hostname)
    S.check("sys: host fragment", s.get("host", (None, None))[1] == host_frag, s.get("host"))
    S.check("sys: host?x=1 ignores query", s.get("host-query", (None, None))[1] == host_frag, s.get("host-query"))

    up = s.get("uptime", (None, None))[1] or ""
    m = re.match(r'^<div style="font-size:20;font-weight:700;color:#7fdbca">(\d+) s</div>'
                 r'<div style="font-size:11;color:#6b7386">uptime</div>$', up)
    S.check("sys: uptime fragment (N s + label)", bool(m) and int(m.group(1)) >= 1, up)
    up_secs = int(m.group(1)) if m else 0
    up_frag = up

    cpu = s.get("cpu", (None, None))[1] or ""
    m = re.match(r'^<div style="font-size:20;font-weight:700;color:#7fdbca">(\d+)%</div>'
                 r'<div style="font-size:11;color:#6b7386">CPU load average</div>$', cpu)
    S.check("sys: cpu fragment (N% + CPU load average)", bool(m), cpu)

    mem = s.get("memory", (None, None))[1] or ""
    m = re.match(r'^<div style="font-size:20;font-weight:700;color:#7fdbca">(\d+) MB</div>'
                 r'<div style="font-size:11;color:#6b7386">(\d+) MB total \((\d+)%\)</div>$', mem)
    S.check("sys: memory fragment (used/total/%)", bool(m), mem)
    if m:
        used, total, pct = int(m.group(1)), int(m.group(2)), int(m.group(3))
        if sys.platform == "darwin":
            S.check("sys: memory total>0 and used<=total", total > 0 and 0 <= used <= total, (used, total))
        else:
            S.check("sys: memory pct consistent", total == 0 or pct == used * 100 // total, (used, total, pct))
    mem_alias = s.get("mem", (None, None))[1] or ""
    m_alias = re.match(r'^<div style="font-size:20;font-weight:700;color:#7fdbca">(\d+) MB</div>'
                       r'<div style="font-size:11;color:#6b7386">(\d+) MB total \((\d+)%\)</div>$', mem_alias)
    # Two consecutive samples of live OS memory can differ slightly under memory pressure; compare structure & values within tolerance.
    mem_ok = bool(m and m_alias and int(m.group(2)) == int(m_alias.group(2)) and
                  abs(int(m.group(1)) - int(m_alias.group(1))) <= max(512, int(m.group(2)) // 10))
    S.check("sys: mem alias matches memory (format & value within sampling tolerance)", mem_ok, (mem, mem_alias))

    disk = s.get("disk", (None, None))[1] or ""
    m = re.match(r'^<div style="font-size:20;font-weight:700;color:#7fdbca">(\d+) GB</div>'
                 r'<div style="font-size:11;color:#6b7386">disk free</div>$', disk)
    S.check("sys: disk fragment (N GB + disk free)", bool(m) and int(m.group(1)) >= 1, disk)

    bat = s.get("battery", (None, None))[1] or ""
    bat_ok = bat == "<span>battery unavailable</span>" or bool(
        re.match(r"^<div>(\d+)%</div><div>battery</div>$", bat))
    S.check("sys: battery fragment (unavailable or N%)", bat_ok, bat)
    S.check("sys: power alias == battery", s.get("power", (None, None))[1] == bat, s.get("power"))

    info = s.get("info", (None, None))[1] or ""
    # uptime ticks between the separate sys:// requests, so compare the trailing uptime
    # fragment by shape and ">= earlier sample" instead of exact string equality.
    info_up = re.search(r'<div style="font-size:20;font-weight:700;color:#7fdbca">(\d+) s</div>'
                        r'<div style="font-size:11;color:#6b7386">uptime</div>$', info)
    S.check("sys: info starts with host + ends with uptime (N s >= earlier sample)",
            info.startswith(host_frag) and info_up is not None and int(info_up.group(1)) >= up_secs,
            info[:120])
    S.check("sys: info concatenates cpu/memory/disk/battery",
            all(x in info for x in ["CPU load average", "MB total (", "disk free", "battery"]), info)
    S.check("sys: info has 4 #7fdbca metric cards", info.count("color:#7fdbca") == 4, info.count("color:#7fdbca"))

    S.check("sys: store/count == <span>1</span>", s.get("count", (None, None))[1] == "<span>1</span>", s.get("count"))
    for tag, want in [
        ("set", '<span id="store-value">hello world</span>'),
        ("get", '<span id="store-value">hello world</span>'),
        ("get-unset", '<span id="store-value"></span>'),
        ("get-nokey", "<span>missing key</span>"),
        ("set-noval", "<span>missing key/value</span>"),
        ("form-set", '<span id="store-value">a+b c</span>'),
        ("form-get", '<span id="store-value">a+b c</span>'),
        ("form-get-missing", "<span>missing key</span>"),
        ("prec-get", '<span id="store-value">hello world</span>'),
        ("set-html", '<span id="store-value">&lt;b&gt;&amp;"x"</span>'),
        ("get-html", '<span id="store-value">&lt;b&gt;&amp;"x"</span>'),
        ("empty-set", '<span id="store-value"></span>'),
        ("empty-get", '<span id="store-value"></span>'),
        ("overwrite-set", '<span id="store-value">updated value</span>'),
        ("overwrite-get", '<span id="store-value">updated value</span>'),
    ]:
        S.check("sys: %s -> %s" % (tag, want), s.get(tag, (None, None))[1] == want, s.get(tag))

    clip_set = s.get("clip-set", (None, None))[1]
    clip_get = s.get("clip-get", (None, None))[1] or ""
    S.check("sys: clipboard/set -> copied or unavailable",
            clip_set in ("<span>copied</span>", "<span>clip unavailable</span>"), clip_set)
    if clip_set == "<span>copied</span>":
        S.check("sys: clipboard round-trip (URL-decoded UTF-8)",
                clip_get == '<div id="clip">hn-clip-中文</div>', clip_get)
    else:
        S.check("sys: clipboard/get shape", clip_get.startswith('<div id="clip">') and clip_get.endswith("</div>"),
                clip_get)

    S.check("sys: open (safe https) -> opened", s.get("open", (None, None))[1] == "<span>opened</span>", s.get("open"))
    S.check("sys: notify (non-empty text) -> notified", s.get("notify", (None, None))[1] == "<span>notified</span>", s.get("notify"))
    S.check("sys: open dry-run launched URL logged", "system.open: (dry-run) would launch https://example.com/" in r.stderr)
    S.check("sys: notify dry-run text logged", "system.notify: (dry-run) would notify hello hn" in r.stderr)

    for tag, what in [
        ("unknown", "sys://nope"),
        ("unknown-sub", "sys://host/extra"),
        ("empty-route", "sys://"),
    ]:
        S.check("sys: %s -> -1" % what, s.get(tag, (None, None))[0] == -1, s.get(tag))
    S.check("sys: unknown route logged", "[hn:os] system.request: unknown sys:// route: sys://nope" in r.stderr)
    for tag, what in [
        ("http-unsupported", "http://127.0.0.1:1/"),
        ("https-unsupported", "https://example.com/"),
    ]:
        S.check("sys: %s -> -1 (only sys://)" % what, s.get(tag, (None, None))[0] == -1, s.get(tag))
    S.check("sys: unsupported scheme logged", '[hn:os] system.request: unsupported url "https://example.com/"' in r.stderr)

    # page semantics: full length vs min(cap, len) copy
    cap0_rc, cap0_body = s.get("cap0", (None, None))
    cap4_rc, cap4_body = s.get("cap4", (None, None))
    host_len = len(host_frag.encode("utf-8"))
    S.check("sys: cap=0 returns full length, copies nothing", cap0_rc == host_len and cap0_body == "", (cap0_rc, cap0_body))
    S.check("sys: cap=4 returns full length, copies first 4 bytes",
            cap4_rc == host_len and cap4_body == host_frag[:4], (cap4_rc, cap4_body))


def check_sysbad(S):
    r = S.run("sysbad")
    S.check("sysbad: host exits 0", r.rc == 0, "rc=%s" % r.rc)
    expected = {
        "url-neg": -2,
        "url-zero": -2,
        "url-too-long": -2,
        "url-nul": -2,
        "body-neg": -2,
        "body-too-long": -2,
        "body-nul": -2,
        "out-neg": -4,
        "out-too-large": -4,
        "raw-url-neg": -2,
        "raw-url-oob": -2,
    }
    for k, want in expected.items():
        got = r.sysbad.get(k)
        S.check("sysbad: %s -> %d" % (k, want), got == want, got)
    S.check("sysbad: host logged bad url/body/out + NUL diagnostics",
            all(x in r.stderr for x in ["system.request: bad url ptr=", "url contains NUL",
                                        "system.request: bad body ptr=", "body contains NUL",
                                        "system.request: bad out ptr="]))


# ---------------------------------------------------------------------------
# net suite


def check_httpget(S):
    clear_server_log()
    r = S.run("httpget", extra=["--allow-host", "127.0.0.1"])
    S.check("httpget: host exits 0", r.rc == 0, "rc=%s" % r.rc)
    port = S.port

    # /hello (small response)
    hd = r.http.get("hello", {})
    st, hdrs, payload = split_response(hd.get("body", ""))
    req_hello = "GET /hello HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nConnection: close\r\n\r\n" % port
    S.check("httpget hello: 200 + exact body", st == "HTTP/1.1 200 OK" and payload == "hello, hn\n", (st, payload[:80]))
    S.check("httpget hello: connect fd=1, write full request, EOF, no read error",
            hd.get("connect") == 1 and hd.get("write") == len(req_hello) and hd.get("eof") == 1 and hd.get("err") == 0, hd)
    S.check("httpget hello: Content-Length header honoured",
            hdrs.get("content-length") == str(len(srvmod.HELLO_BODY)), hdrs)

    # /big (128 KiB)
    hd = r.http.get("big", {})
    st, hdrs, payload = split_response(hd.get("body", ""))
    S.check("httpget big: 200 + 131072-byte body exact",
            st == "HTTP/1.1 200 OK" and len(payload.encode("utf-8")) == srvmod.BIG_SIZE
            and payload.encode("utf-8") == srvmod.BIG_BODY, (st, len(payload)))
    S.check("httpget big: EOF, no read error, slot 1 reused",
            hd.get("eof") == 1 and hd.get("err") == 0 and hd.get("connect") == 1, hd)
    S.check("httpget big: bytes == raw response length", hd.get("bytes") == len(hd.get("body", "").encode("utf-8")), hd.get("bytes"))

    # /empty (zero-length body)
    hd = r.http.get("empty", {})
    st, hdrs, payload = split_response(hd.get("body", ""))
    S.check("httpget empty: 200 + zero-length body, EOF, slot 1 reused",
            st == "HTTP/1.1 200 OK" and payload == "" and hd.get("eof") == 1 and hd.get("err") == 0
            and hd.get("connect") == 1 and hdrs.get("content-length") == "0", (st, payload, hd))

    # server-side request log
    recs = read_jsonl(SERVER_LOG)
    S.check("httpget: server saw GET /hello,/big,/empty",
            [(x["method"], x["path"]) for x in recs] == [("GET", "/hello"), ("GET", "/big"), ("GET", "/empty")], recs)
    S.check("httpget: Host header = 127.0.0.1:<port>",
            all(x["host"] == "127.0.0.1:%d" % port for x in recs), [x["host"] for x in recs])
    S.check("httpget: Connection: close", all(x["connection"] == "close" for x in recs),
            [x["connection"] for x in recs])
    S.check("httpget: host logs 3 connects + closes (slot 1 reused each time)",
            r.stderr.count('net.connect host="127.0.0.1" port=%d -> fd=1' % port) == 3
            and r.stderr.count("[hn:os] net.close fd=1") == 3)


def check_post(S):
    clear_server_log()
    body = "name=hn&msg=hello%20world"
    r = S.run("post", extra=["--allow-host", "127.0.0.1"])
    S.check("post: host exits 0", r.rc == 0, "rc=%s" % r.rc)
    hd = r.http.get("echo", {})
    st, hdrs, payload = split_response(hd.get("body", ""))
    S.check("post: echo 200 + exact body echoed", st == "HTTP/1.1 200 OK" and payload == body, (st, payload[:80]))
    S.check("post: EOF, no read error",
            hd.get("eof") == 1 and hd.get("err") == 0 and hd.get("connect") == 1, hd)
    recs = read_jsonl(SERVER_LOG)
    S.check("post: server saw one POST /echo", len(recs) == 1 and recs[0]["method"] == "POST"
            and recs[0]["path"] == "/echo", recs)
    if len(recs) == 1:
        rec = recs[0]
        S.check("post: Content-Length = %d bytes" % len(body), rec["content_length"] == str(len(body)), rec)
        S.check("post: Content-Type form-urlencoded", rec["content_type"].startswith("application/x-www-form-urlencoded"), rec)
        S.check("post: server received exact body", rec["body"] == body, rec["body"])
        S.check("post: Host + Connection headers", rec["host"] == "127.0.0.1:%d" % S.port and rec["connection"] == "close", rec)


def check_lowlevel(S):
    clear_server_log()
    r = S.run("lowlevel", extra=["--allow-host", "127.0.0.1"])
    S.check("lowlevel: host exits 0", r.rc == 0, "rc=%s" % r.rc)
    l = r.low
    req1 = "GET /hello HTTP/1.1\r\n"
    req2 = "Host: 127.0.0.1:%d\r\nConnection: close\r\n\r\n" % S.port
    S.check("lowlevel: connect fd=1", l.get("connect") == 1, l.get("connect"))
    S.check("lowlevel: two partial writes cover the request",
            l.get("write1") == len(req1) and l.get("write2") == len(req2), (l.get("write1"), l.get("write2")))
    raw = l.get("body", "")
    st, hdrs, payload = split_response(raw)
    S.check("lowlevel: many small reads reassembled (chunks>=2) + EOF",
            l.get("chunks", 0) >= 2 and l.get("eof") == 1 and l.get("err") == 0
            and st == "HTTP/1.1 200 OK" and payload == "hello, hn\n", (l.get("chunks"), l.get("eof"), st, payload[:40]))
    S.check("lowlevel: total == response bytes", l.get("total") == len(raw.encode("utf-8")), (l.get("total"), len(raw)))
    S.check("lowlevel: close idempotent (close1+close2 logged)", "close1" in l and "close2" in l)
    S.check("lowlevel: read/write on closed fd -> -1",
            l.get("read-closed") == -1 and l.get("write-closed") == -1, l)
    S.check("lowlevel: fd 0 / 99 invalid -> -1",
            l.get("read-fd0") == -1 and l.get("write-fd0") == -1
            and l.get("read-fd99") == -1 and l.get("write-fd99") == -1, l)
    S.check("lowlevel: close invalid fd ignored + logged",
            "close-fd99" in l and "[hn:os] net.close: invalid fd 99 (ignored)" in r.stderr)
    S.check("lowlevel: lowest free slot reused on reconnect",
            l.get("reconnect") == 1 and l.get("same") == 1, (l.get("reconnect"), l.get("same")))
    recs = read_jsonl(SERVER_LOG)
    S.check("lowlevel: server saw one GET /hello",
            [(x["method"], x["path"]) for x in recs] == [("GET", "/hello")], recs)


def check_netdeny(S):
    port = S.port
    # A: no --allow-host, no env -> deny all; rejected before DNS (fast, -3).
    r = S.run("netdeny")
    p = r.probes
    S.check("deny(default): all probes -3 (empty allowlist denies all)",
            len(p) == 4 and all(v == -3 for v in p.values()), p)
    S.check("deny(default): rejection is fast (<2s; no DNS/connect attempted)", r.elapsed < 2.0, "%.3fs" % r.elapsed)
    S.check("deny(default): startup log + stderr show empty allowlist",
            "[hn:os] net allowlist: (deny all)" in r.stderr
            and 'denied by allowlist "(empty)"' in r.stderr)

    # B: --allow-host 127.0.0.1 -> only loopback IP allowed; localhost NOT auto-allowed.
    r = S.run("netdeny", extra=["--allow-host", "127.0.0.1"])
    p = r.probes
    S.check("allow(127.0.0.1): evil.example -3", p.get("evil") == -3, p)
    S.check("allow(127.0.0.1): localhost NOT auto-allowed (-3)", p.get("localhost") == -3, p)
    S.check("allow(127.0.0.1): 127.0.0.1 connects (fd=1)", p.get("loopback") == 1, p)
    S.check("allow(127.0.0.1): EVIL.EXAMPLE -3 (case-insensitive deny)", p.get("evil-upper") == -3, p)
    S.check("allow(127.0.0.1): stderr logs connect fd + deny",
            'net.connect host="127.0.0.1" port=%d -> fd=1' % port in r.stderr
            and 'net.connect host="localhost" port=%d -> -3 (denied by allowlist "127.0.0.1")' % port in r.stderr)

    # C: mixed-case allowlist + whitespace trimming; "localhost" resolves (::1 fallback -> 127.0.0.1).
    r = S.run("netdeny", extra=["--allow-host", " LocalHost , 127.0.0.1 "])
    p = r.probes
    S.check("allow(mixed-case+spaces): localhost allowed (case-insensitive + trim)", p.get("localhost", 0) > 0, p)
    S.check("allow(mixed-case+spaces): 127.0.0.1 allowed", p.get("loopback", 0) > 0, p)
    S.check("allow(mixed-case+spaces): evil.example / EVIL.EXAMPLE still -3",
            p.get("evil") == -3 and p.get("evil-upper") == -3, p)
    S.check("allow(mixed-case+spaces): startup log shows raw list",
            "[hn:os] net allowlist:  LocalHost , 127.0.0.1 " in r.stderr)

    # D: env HN_ALLOW_HOST (no flag) is honoured.
    r = S.run("netdeny", env={"HN_ALLOW_HOST": "127.0.0.1"})
    p = r.probes
    S.check("env(HN_ALLOW_HOST=127.0.0.1): loopback allowed, localhost -3, evil -3",
            p.get("loopback") == 1 and p.get("localhost") == -3 and p.get("evil") == -3, p)
    S.check("env: startup log shows env allowlist", "[hn:os] net allowlist: 127.0.0.1" in r.stderr)

    # E: --allow-host overrides env HN_ALLOW_HOST=*.
    r = S.run("netdeny", extra=["--allow-host", "127.0.0.1"], env={"HN_ALLOW_HOST": "*"})
    p = r.probes
    S.check("flag overrides env(*): loopback allowed, localhost/evil -3",
            p.get("loopback") == 1 and p.get("localhost") == -3 and p.get("evil") == -3, p)
    S.check("flag overrides env(*): startup log shows flag list",
            "[hn:os] net allowlist: 127.0.0.1" in r.stderr)

    # F: --allow-host '*' permits all (reaches DNS for evil.example, connects localhost).
    r = S.run("netdeny", extra=["--allow-host", "*"])
    p = r.probes
    S.check("allow(*): evil.example reaches DNS -> -1 (not -3)", p.get("evil") == -1 and p.get("evil-upper") == -1, p)
    S.check("allow(*): localhost + 127.0.0.1 connect", p.get("localhost", 0) > 0 and p.get("loopback", 0) > 0, p)
    S.check("allow(*): stderr shows connect attempt + getaddrinfo failure",
            'net.connect host="evil.example" port=80 -> -1 (getaddrinfo:' in r.stderr
            and "[hn:os] net allowlist: *" in r.stderr)

    # G: explicit empty --allow-host "" overrides env HN_ALLOW_HOST=127.0.0.1 -> deny all.
    r = S.run("netdeny", extra=["--allow-host", ""], env={"HN_ALLOW_HOST": "127.0.0.1"})
    p = r.probes
    S.check("flag empty overrides env: deny all (-3)", len(p) == 4 and all(v == -3 for v in p.values()), p)
    S.check("flag empty: startup log says deny all", "[hn:os] net allowlist: (deny all)" in r.stderr)


def check_netfail(S):
    r = S.run("netfail", port=S.cport, dns="nonexistent.invalid",
              extra=["--allow-host", "127.0.0.1,nonexistent.invalid"])
    S.check("netfail: host exits 0", r.rc == 0, "rc=%s" % r.rc)
    f = r.fail
    S.check("fail: connection refused -> -1", f.get("refused") == -1, f.get("refused"))
    S.check("fail: port 0 / -1 / 70000 -> -2",
            f.get("port0") == -2 and f.get("port-neg") == -2 and f.get("port-high") == -2, f)
    S.check("fail: empty host / host_len -1 / host_len 100000 -> -2",
            f.get("host-empty") == -2 and f.get("host-len-neg") == -2 and f.get("host-len-high") == -2, f)
    S.check("fail: DNS failure -> -1", f.get("dns") == -1, f.get("dns"))
    S.check("fail: read/write invalid fd (99, -1) -> -1",
            f.get("read-fd99") == -1 and f.get("write-fd99") == -1 and f.get("read-fd-neg") == -1, f)
    S.check("fail: close(-1) ignored + logged",
            "close-fd-neg" in f and "[hn:os] net.close: invalid fd -1 (ignored)" in r.stderr)
    S.check("fail: host logs refused + getaddrinfo",
            'net.connect host="127.0.0.1" port=%d -> -1 (Connection refused)' % S.cport in r.stderr
            and 'net.connect host="nonexistent.invalid" port=80 -> -1 (getaddrinfo:' in r.stderr)


def check_fdlimit(S):
    r = S.run("fdlimit", extra=["--allow-host", "127.0.0.1"])
    S.check("fdlimit: host exits 0", r.rc == 0, "rc=%s" % r.rc)
    seq = [rc for _, rc in r.fdlimit]
    S.check("fdlimit: 16 slots allocated as fd 1..16", seq[:16] == list(range(1, 17)), seq)
    S.check("fdlimit: 17th connect -> -1 (table full)", seq[16:] == [-1], seq)
    S.check("fdlimit: host logs table full", "fd table full, max 16" in r.stderr)
    S.check("fdlimit: slot reusable after close (reopen -> fd 1)", r.fdlimit_reopen == 1, r.fdlimit_reopen)


# ---------------------------------------------------------------------------
# orchestration


def start_server():
    OUT_DIR.mkdir(parents=True, exist_ok=True)
    if SERVER_LOG.exists():
        SERVER_LOG.unlink()
    proc = subprocess.Popen(
        [sys.executable, str(NET_DIR / "server.py"), "--port", "0", "--log", str(SERVER_LOG)],
        stdout=subprocess.PIPE, stderr=subprocess.PIPE, text=True,
    )
    line = proc.stdout.readline().strip()
    if not line.startswith("PORT="):
        proc.kill()
        raise RuntimeError("server failed to start: %r (%s)" % (line, proc.stderr.read()))
    return proc, int(line[len("PORT=") :])


def save_clipboard():
    if not shutil.which("pbpaste") or not shutil.which("pbcopy"):
        return None
    try:
        p = subprocess.run(["pbpaste"], capture_output=True, timeout=3)
        return p.stdout if p.returncode == 0 else None
    except Exception:
        return None


def restore_clipboard(saved):
    if saved is None or not shutil.which("pbcopy"):
        return
    try:
        subprocess.run(["pbcopy"], input=saved, timeout=3)
    except Exception:
        pass


def main():
    ap = argparse.ArgumentParser(description="spikes/net M3 host/guest e2e")
    ap.add_argument("--host", default=str(DEFAULT_HOST), help="C host binary")
    ap.add_argument("--mb-host", default=str(DEFAULT_MB_HOST), help="MoonBit native host binary")
    ap.add_argument("--guest", default=str(DEFAULT_GUEST), help="net_guest wasm")
    ap.add_argument("--no-mb", action="store_true", help="skip the MoonBit native host")
    ap.add_argument("--only", default="", help="comma-separated check groups: sys,sysbad,net")
    args = ap.parse_args()

    guest = Path(args.guest)
    if not guest.exists():
        print("[verify] missing guest wasm: %s (build with: cd spikes/net && moon build --target wasm --release)" % guest)
        return 2
    hosts = [("c", Path(args.host))]
    if not args.no_mb:
        mb = Path(args.mb_host)
        if mb.exists():
            hosts.append(("mb", mb))
        else:
            print("[verify] note: MoonBit host missing (%s); C host only" % mb)

    groups = ["sys", "sysbad", "net"]
    if args.only:
        groups = [g.strip() for g in args.only.split(",") if g.strip()]

    OUT_DIR.mkdir(parents=True, exist_ok=True)
    srv, port = start_server()
    cport = closed_port()
    print("[verify] server on 127.0.0.1:%d, closed port probe=%d" % (port, cport))
    saved_clip = save_clipboard()
    passed = failed = 0
    failures = []
    try:
        for label, hbin in hosts:
            if not hbin.exists():
                print("[verify] missing host binary: %s" % hbin)
                return 2
            S = Suite(label, hbin, guest, port, cport)
            print("== %s host: %s" % ("C" if label == "c" else "MoonBit", hbin))
            if "sys" in groups:
                check_sys(S)
            if "sysbad" in groups:
                check_sysbad(S)
            if "net" in groups:
                check_httpget(S)
                check_post(S)
                check_lowlevel(S)
                check_netdeny(S)
                check_netfail(S)
                check_fdlimit(S)
            print("-- %s host: %d passed, %d failed" % (S.label, S.passed, S.failed))
            passed += S.passed
            failed += S.failed
            failures.extend("[%s] %s" % (S.label, f) for f in S.failures)
    finally:
        restore_clipboard(saved_clip)
        srv.terminate()
        try:
            srv.wait(timeout=3)
        except Exception:
            srv.kill()

    print("== RESULT: %d passed, %d failed, %d skipped" % (passed, failed, 0))
    if failures:
        print("-- failures:")
        for f in failures:
            print("   " + f)
        print("-- per-run logs: %s" % LOG_DIR)
    return 1 if failed else 0


if __name__ == "__main__":
    sys.exit(main())
