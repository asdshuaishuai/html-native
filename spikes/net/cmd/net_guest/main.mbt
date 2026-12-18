// M3 net/system spike guest (hn:os ABI v0.4).
//
// Exercises:
//   hn:os/system request(url, body, out, cap) -> i32   (sys:// local bridge)
//   hn:os/net    connect/read/write/close             (raw TCP; allowlist is host-side)
//
// The page served through hn:os/app.page is a tiny `key=value` config:
//   mode=sys|sysbad|httpget|post|lowlevel|netdeny|netfail|fdlimit
//   host=127.0.0.1      (connect target)
//   port=<n>            (server / closed port)
//   dns=<name>          (DNS-failure probe for mode=netfail)
//
// Every observation is emitted via hn:os/diag.log (`[guest] ...` in host
// stderr); spikes/net/verify.py parses those lines and asserts. Log payloads
// are escaped: `\n`, `\r`, `\\` (so each observation stays on one line).

// ---------------------------------------------------------------------------
// hn:os imports (ABI v0.4; app.page / diag.log are the Phase 0 observation ABI)

#unsafe_skip_stub_check
#borrow(out)
fn host_page(out : FixedArray[Byte], out_cap : Int32) -> Int32 = "hn:os/app" "page"

#unsafe_skip_stub_check
#borrow(buf)
fn host_log(buf : FixedArray[Byte], len : Int32) -> Unit = "hn:os/diag" "log"

#unsafe_skip_stub_check
#borrow(url, body, out)
fn host_system_request(
  url : FixedArray[Byte],
  url_len : Int32,
  body : FixedArray[Byte],
  body_len : Int32,
  out : FixedArray[Byte],
  out_cap : Int32,
) -> Int32 = "hn:os/system" "request"

#unsafe_skip_stub_check
#borrow(spec)
fn host_system_set_policy(spec : FixedArray[Byte], spec_len : Int32) -> Int32 = "hn:os/system" "set_policy"

// Raw all-Int32 variant of the same import: lets the guest pass deliberately
// invalid pointers (negative / out-of-range) to exercise host validation.
#unsafe_skip_stub_check
fn host_system_request_raw(
  url_ptr : Int32,
  url_len : Int32,
  body_ptr : Int32,
  body_len : Int32,
  out_ptr : Int32,
  out_cap : Int32,
) -> Int32 = "hn:os/system" "request"

#unsafe_skip_stub_check
#borrow(host)
fn host_net_connect(host : FixedArray[Byte], host_len : Int32, port : Int32) -> Int32 = "hn:os/net" "connect"

#unsafe_skip_stub_check
#borrow(out)
fn host_net_read(fd : Int32, out : FixedArray[Byte], cap : Int32) -> Int32 = "hn:os/net" "read"

#unsafe_skip_stub_check
#borrow(data)
fn host_net_write(fd : Int32, data : FixedArray[Byte], len : Int32) -> Int32 = "hn:os/net" "write"

#unsafe_skip_stub_check
fn host_net_close(fd : Int32) -> Unit = "hn:os/net" "close"

// ---------------------------------------------------------------------------
// helpers

fn utf8_bytes(s : String) -> FixedArray[Byte] {
  let b = @utf8.encode(s)
  let a = FixedArray::make(b.length(), b'\x00')
  for i = 0; i < b.length(); i = i + 1 {
    a[i] = b[i]
  }
  a
}

fn log(s : String) -> Unit {
  let a = utf8_bytes(s)
  host_log(a, a.length())
}

fn rd_u8(buf : FixedArray[Byte], o : Int) -> Int {
  buf[o].to_int() & 0xFF
}

fn sub_str(page : FixedArray[Byte], s : Int, e : Int) -> String {
  let a = FixedArray::make(e - s, b'\x00')
  for i = 0; i < e - s; i = i + 1 {
    a[i] = page[s + i]
  }
  @utf8.decode_lossy(Bytes::from_array(a))
}

/// Escape a byte range for single-line logging (`\n`, `\r`, `\\`).
fn esc_bytes(buf : FixedArray[Byte], s : Int, e : Int) -> String {
  let out : Array[Byte] = []
  for i = s; i < e; i = i + 1 {
    let c = rd_u8(buf, i)
    if c == 10 {
      out.push(b'\x5c')
      out.push(b'n')
    } else if c == 13 {
      out.push(b'\x5c')
      out.push(b'r')
    } else if c == 92 {
      out.push(b'\x5c')
      out.push(b'\x5c')
    } else {
      out.push(buf[i])
    }
  }
  let fa = FixedArray::make(out.length(), b'\x00')
  for i = 0; i < out.length(); i = i + 1 {
    fa[i] = out[i]
  }
  @utf8.decode_lossy(Bytes::from_array(fa))
}

// ---------------------------------------------------------------------------
// page config (`key=value` lines; same shape as spikes/window/event_guest)

fn find_cfg(page : FixedArray[Byte], key : String) -> (Int, Int)? {
  let kb = @utf8.encode(key)
  let klen = kb.length()
  let n = page.length()
  let mut i = 0
  while i < n {
    let ls = i
    while i < n && rd_u8(page, i) != 10 {
      i = i + 1
    }
    let le = i
    if i < n {
      i = i + 1
    }
    let mut e = le
    while e > ls && (rd_u8(page, e - 1) == 13 || rd_u8(page, e - 1) == 32) {
      e = e - 1
    }
    if e - ls > klen {
      let mut hit = true
      for j = 0; j < klen; j = j + 1 {
        if rd_u8(page, ls + j) != (kb[j].to_int() & 0xFF) {
          hit = false
        }
      }
      if hit && rd_u8(page, ls + klen) == 61 {
        let mut vs = ls + klen + 1
        while vs < e && rd_u8(page, vs) == 32 {
          vs = vs + 1
        }
        return Some((vs, e))
      }
    }
  }
  None
}

fn page_int(page : FixedArray[Byte], key : String, def : Int) -> Int {
  match find_cfg(page, key) {
    Some((s, e)) => {
      let mut i = s
      let mut neg = false
      if i < e && rd_u8(page, i) == 45 {
        neg = true
        i = i + 1
      }
      let mut v = 0
      let mut any = false
      while i < e {
        let c = rd_u8(page, i)
        if c >= 48 && c <= 57 {
          v = v * 10 + (c - 48)
          any = true
          i = i + 1
        } else {
          break
        }
      }
      if !any {
        def
      } else if neg {
        -v
      } else {
        v
      }
    }
    None => def
  }
}

fn page_str(page : FixedArray[Byte], key : String, def : String) -> String {
  match find_cfg(page, key) {
    Some((s, e)) => sub_str(page, s, e)
    None => def
  }
}

fn read_page() -> FixedArray[Byte]? {
  let probe_cap = 16
  let small = FixedArray::make(probe_cap, b'\x00')
  let total = host_page(small, probe_cap)
  if total < 0 {
    log("guest: app.page failed rc=" + total.to_string())
    return None
  }
  let buf = FixedArray::make(total, b'\x00')
  let got = host_page(buf, total)
  if got != total {
    log("guest: app.page retry failed rc=" + got.to_string() + " want=" + total.to_string())
    return None
  }
  Some(buf)
}

// ---------------------------------------------------------------------------
// mode=sys: hn:os/system request routes

fn do_sys(tag : String, url : String, body : String, cap : Int) -> Unit {
  let ub = utf8_bytes(url)
  let bb = utf8_bytes(body)
  let size = if cap > 0 { cap } else { 1 }
  let out = FixedArray::make(size, b'\x00')
  let n = host_system_request(ub, ub.length(), bb, bb.length(), out, cap)
  if n >= 0 {
    let copy = if n < cap { n } else { cap }
    log("SYS " + tag + " rc=" + n.to_string() + " body=" + esc_bytes(out, 0, copy))
  } else {
    log("SYS " + tag + " rc=" + n.to_string())
  }
}

fn run_sys() -> Unit {
  // system info routes
  do_sys("host", "sys://host", "", 4096)
  do_sys("host-query", "sys://host?x=1", "", 4096)
  do_sys("uptime", "sys://uptime", "", 4096)
  do_sys("cpu", "sys://cpu", "", 4096)
  do_sys("memory", "sys://memory", "", 4096)
  do_sys("mem", "sys://mem", "", 4096)
  do_sys("disk", "sys://disk", "", 4096)
  do_sys("battery", "sys://battery", "", 4096)
  do_sys("power", "sys://power", "", 4096)
  do_sys("info", "sys://info", "", 16384)
  do_sys("count", "sys://store/count", "", 4096)
  // store via query string (URL-decoded)
  do_sys("set", "sys://store/set?key=greeting&value=hello%20world", "", 4096)
  do_sys("get", "sys://store/get?key=greeting", "", 4096)
  do_sys("get-unset", "sys://store/get?key=never-set", "", 4096)
  do_sys("get-nokey", "sys://store/get", "", 4096)
  do_sys("set-noval", "sys://store/set?key=onlykey", "", 4096)
  // store via application/x-www-form-urlencoded body (%2B -> '+', '+' -> ' ')
  do_sys("form-set", "sys://store/set", "key=formk&value=a%2Bb+c", 4096)
  do_sys("form-get", "sys://store/get", "key=formk", 4096)
  do_sys("form-get-missing", "sys://store/get", "other=1", 4096)
  // query parameter wins over body parameter
  do_sys("prec-get", "sys://store/get?key=greeting", "key=formk", 4096)
  // HTML escaping in rendered store values
  do_sys("set-html", "sys://store/set?key=html&value=%3Cb%3E%26%22x%22", "", 4096)
  do_sys("get-html", "sys://store/get?key=html", "", 4096)
  // empty value + overwrite
  do_sys("empty-set", "sys://store/set?key=empty&value=", "", 4096)
  do_sys("empty-get", "sys://store/get?key=empty", "", 4096)
  do_sys("overwrite-set", "sys://store/set?key=greeting&value=updated%20value", "", 4096)
  do_sys("overwrite-get", "sys://store/get?key=greeting", "", 4096)
  // clipboard (pbcopy/pbpaste; round-trip only asserted when host reports copied)
  do_sys("clip-set", "sys://clipboard/set?value=hn-clip-%E4%B8%AD%E6%96%87", "", 4096)
  do_sys("clip-get", "sys://clipboard/get", "", 4096)
  // open/notify: side-effect stubs (stderr only), empty span fragment
  do_sys("open", "sys://open?url=https%3A%2F%2Fexample.com%2F", "", 4096)
  do_sys("notify", "sys://notify?text=hello%20hn", "", 4096)
  // unsupported / unknown routes -> -1
  do_sys("unknown", "sys://nope", "", 4096)
  do_sys("unknown-sub", "sys://host/extra", "", 4096)
  do_sys("empty-route", "sys://", "", 4096)
  do_sys("http-unsupported", "http://127.0.0.1:1/", "", 4096)
  do_sys("https-unsupported", "https://example.com/", "", 4096)
  // page semantics: full length returned, min(cap, len) copied
  do_sys("cap0", "sys://host", "", 0)
  do_sys("cap4", "sys://host", "", 4)
}

// ---------------------------------------------------------------------------
// mode=sysbad: invalid parameters and buffers -> -2 / -4

fn run_sysbad() -> Unit {
  let ub = utf8_bytes("sys://host")
  let bb = utf8_bytes("key=v")
  let out = FixedArray::make(64, b'\x00')
  // invalid url: negative, zero, too long (limit 8192), embedded NUL
  log("SYSBAD url-neg rc=" + host_system_request(ub, -1, bb, 0, out, 64).to_string())
  log("SYSBAD url-zero rc=" + host_system_request(ub, 0, bb, 0, out, 64).to_string())
  log("SYSBAD url-too-long rc=" + host_system_request(ub, 1000000, bb, 0, out, 64).to_string())
  let nul_url = FixedArray::make(11, b'\x00')
  for i = 0; i < 10; i = i + 1 {
    nul_url[i] = ub[i]
  }
  log("SYSBAD url-nul rc=" + host_system_request(nul_url, 11, bb, 0, out, 64).to_string())
  // invalid body: negative, too long (> 64 KiB), embedded NUL
  log("SYSBAD body-neg rc=" + host_system_request(ub, ub.length(), bb, -1, out, 64).to_string())
  log("SYSBAD body-too-long rc=" + host_system_request(ub, ub.length(), bb, 100000, out, 64).to_string())
  let nul_body = FixedArray::make(3, b'k')
  nul_body[1] = b'\x00'
  log("SYSBAD body-nul rc=" + host_system_request(ub, ub.length(), nul_body, 3, out, 64).to_string())
  // invalid out buffer: negative cap, cap far beyond guest memory
  log("SYSBAD out-neg rc=" + host_system_request(ub, ub.length(), bb, 0, out, -1).to_string())
  log("SYSBAD out-too-large rc=" + host_system_request(ub, ub.length(), bb, 0, out, 100000000).to_string())
  // raw pointer checks: negative / out-of-range url pointer
  log("SYSBAD raw-url-neg rc=" + host_system_request_raw(-1, 10, 0, 0, 0, 0).to_string())
  log("SYSBAD raw-url-oob rc=" + host_system_request_raw(0x7FFF0000, 10, 0, 0, 0, 0).to_string())
}

// ---------------------------------------------------------------------------
// net helpers

/// Write all bytes of `s` to `fd` (loops over partial writes). Returns bytes
/// written, or -1 on error.
fn copy_range(b : FixedArray[Byte], off : Int, len : Int) -> FixedArray[Byte] {
  let out = FixedArray::make(len, b'\x00')
  for i = 0; i < len; i = i + 1 {
    out[i] = b[off + i]
  }
  out
}

fn write_all(fd : Int32, s : String) -> Int {
  let b = utf8_bytes(s)
  let mut off = 0
  let mut ok = true
  while off < b.length() {
    let rem = b.length() - off
    let chunk = copy_range(b, off, rem)
    let n = host_net_write(fd, chunk, rem)
    if n <= 0 {
      ok = false
      break
    }
    off += n
  }
  if ok {
    off
  } else {
    -1
  }
}

/// Minimal HTTP/1.1 client: connect, write request, read until EOF (or 8 KiB
/// read error), close. Logs `HTTP <tag> connect=.. write=.. bytes=.. eof=..
/// err=.. body=<escaped raw response>`.
fn http_exchange(
  host : String,
  port : Int,
  path : String,
  verb : String,
  body : String,
  tag : String,
) -> Unit {
  let hb = utf8_bytes(host)
  let fd = host_net_connect(hb, hb.length(), port)
  if fd <= 0 {
    log("HTTP " + tag + " connect=" + fd.to_string() + " failed=1")
    return
  }
  let body_bytes = utf8_bytes(body)
  let req = if verb == "POST" {
    "POST " +
    path +
    " HTTP/1.1\r\nHost: " +
    host +
    ":" +
    port.to_string() +
    "\r\nContent-Type: application/x-www-form-urlencoded\r\nContent-Length: " +
    body_bytes.length().to_string() +
    "\r\nConnection: close\r\n\r\n" +
    body
  } else {
    "GET " +
    path +
    " HTTP/1.1\r\nHost: " +
    host +
    ":" +
    port.to_string() +
    "\r\nConnection: close\r\n\r\n"
  }
  let wrote = write_all(fd, req)
  let cap = 512 * 1024
  let acc = FixedArray::make(cap, b'\x00')
  let rbuf = FixedArray::make(8192, b'\x00')
  let mut total = 0
  let mut eof = 0
  let mut err = 0
  let mut running = true
  while running {
    let n = host_net_read(fd, rbuf, 8192)
    if n > 0 {
      if total + n > cap {
        err = 1
        running = false
      } else {
        for i = 0; i < n; i = i + 1 {
          acc[total + i] = rbuf[i]
        }
        total += n
      }
    } else if n == 0 {
      eof = 1
      running = false
    } else {
      err = 1
      running = false
    }
  }
  host_net_close(fd)
  log(
    "HTTP " +
    tag +
    " connect=" +
    fd.to_string() +
    " write=" +
    wrote.to_string() +
    " bytes=" +
    total.to_string() +
    " eof=" +
    eof.to_string() +
    " err=" +
    err.to_string() +
    " body=" +
    esc_bytes(acc, 0, total),
  )
}

fn probe_open(tag : String, host : String, port : Int) -> Unit {
  let hb = utf8_bytes(host)
  let fd = host_net_connect(hb, hb.length(), port)
  log("NET probe " + tag + " rc=" + fd.to_string())
  if fd > 0 {
    host_net_close(fd)
  }
}

// ---------------------------------------------------------------------------
// modes: raw TCP

fn run_httpget(host : String, port : Int) -> Unit {
  http_exchange(host, port, "/hello", "GET", "", "hello")
  http_exchange(host, port, "/big", "GET", "", "big")
  http_exchange(host, port, "/empty", "GET", "", "empty")
}

fn run_post(host : String, port : Int) -> Unit {
  http_exchange(host, port, "/echo", "POST", "name=hn&msg=hello%20world", "echo")
}

fn run_lowlevel(host : String, port : Int) -> Unit {
  let hb = utf8_bytes(host)
  let fd = host_net_connect(hb, hb.length(), port)
  log("NET lowlevel connect=" + fd.to_string())
  if fd <= 0 {
    return
  }
  // Partial writes: request split into two writes (header line / rest).
  let req1 = "GET /hello HTTP/1.1\r\n"
  let req2 = "Host: " + host + ":" + port.to_string() + "\r\nConnection: close\r\n\r\n"
  let b1 = utf8_bytes(req1)
  let w1 = host_net_write(fd, b1, b1.length())
  let b2 = utf8_bytes(req2)
  let w2 = host_net_write(fd, b2, b2.length())
  log("NET lowlevel write1=" + w1.to_string() + " write2=" + w2.to_string())
  // Chunked reads with a tiny 7-byte buffer: expect many >0 reads then 0 EOF.
  let rbuf = FixedArray::make(7, b'\x00')
  let total = FixedArray::make(4096, b'\x00')
  let mut n_total = 0
  let mut chunks = 0
  let mut eof = 0
  let mut err = 0
  let mut running = true
  while running {
    let n = host_net_read(fd, rbuf, 7)
    if n > 0 {
      chunks += 1
      if n_total + n > 4096 {
        err = 1
        running = false
      } else {
        for i = 0; i < n; i = i + 1 {
          total[n_total + i] = rbuf[i]
        }
        n_total += n
      }
    } else if n == 0 {
      eof = 1
      running = false
    } else {
      err = 1
      running = false
    }
  }
  log(
    "NET lowlevel chunks=" +
    chunks.to_string() +
    " eof=" +
    eof.to_string() +
    " err=" +
    err.to_string() +
    " total=" +
    n_total.to_string() +
    " body=" +
    esc_bytes(total, 0, n_total),
  )
  host_net_close(fd)
  log("NET lowlevel close1")
  host_net_close(fd)
  log("NET lowlevel close2")
  // closed fd -> -1; close is idempotent; invalid fds -> -1 / ignored.
  let rbuf2 = FixedArray::make(16, b'\x00')
  let wb = utf8_bytes("x")
  log("NET lowlevel read-closed=" + host_net_read(fd, rbuf2, 16).to_string())
  log("NET lowlevel write-closed=" + host_net_write(fd, wb, 1).to_string())
  log("NET lowlevel read-fd0=" + host_net_read(0, rbuf2, 16).to_string())
  log("NET lowlevel write-fd0=" + host_net_write(0, wb, 1).to_string())
  log("NET lowlevel read-fd99=" + host_net_read(99, rbuf2, 16).to_string())
  log("NET lowlevel write-fd99=" + host_net_write(99, wb, 1).to_string())
  host_net_close(99)
  log("NET lowlevel close-fd99")
  // Reconnect reuses the lowest free slot (slot 1 was just closed).
  let fd2 = host_net_connect(hb, hb.length(), port)
  log(
    "NET lowlevel reconnect=" +
    fd2.to_string() +
    " same=" +
    (if fd2 == fd { 1 } else { 0 }).to_string(),
  )
  if fd2 > 0 {
    host_net_close(fd2)
  }
}

fn run_netdeny(port : Int) -> Unit {
  probe_open("evil", "evil.example", 80)
  probe_open("localhost", "localhost", port)
  probe_open("loopback", "127.0.0.1", port)
  probe_open("evil-upper", "EVIL.EXAMPLE", 80)
}

fn run_netfail(host : String, port : Int, dns : String) -> Unit {
  let hb = utf8_bytes(host)
  // connection failure (closed port) -> -1
  log("NET fail refused=" + host_net_connect(hb, hb.length(), port).to_string())
  // invalid parameters -> -2 (checked before allowlist / DNS)
  log("NET fail port0=" + host_net_connect(hb, hb.length(), 0).to_string())
  log("NET fail port-neg=" + host_net_connect(hb, hb.length(), -1).to_string())
  log("NET fail port-high=" + host_net_connect(hb, hb.length(), 70000).to_string())
  let empty = FixedArray::make(0, b'\x00')
  log("NET fail host-empty=" + host_net_connect(empty, 0, 80).to_string())
  log("NET fail host-len-neg=" + host_net_connect(hb, -1, 80).to_string())
  log("NET fail host-len-high=" + host_net_connect(hb, 100000, 80).to_string())
  // DNS failure (host must be allowlisted to reach getaddrinfo) -> -1
  let db = utf8_bytes(dns)
  log("NET fail dns=" + host_net_connect(db, db.length(), 80).to_string())
  // invalid fd -> -1; close invalid fd is ignored
  let rbuf = FixedArray::make(16, b'\x00')
  let wb = utf8_bytes("x")
  log("NET fail read-fd99=" + host_net_read(99, rbuf, 16).to_string())
  log("NET fail write-fd99=" + host_net_write(99, wb, 1).to_string())
  log("NET fail read-fd-neg=" + host_net_read(-1, rbuf, 16).to_string())
  host_net_close(-1)
  log("NET fail close-fd-neg")
}

fn run_fdlimit(host : String, port : Int) -> Unit {
  let hb = utf8_bytes(host)
  let fds = FixedArray::make(16, 0)
  for i = 0; i < 16; i = i + 1 {
    let fd = host_net_connect(hb, hb.length(), port)
    fds[i] = fd
    log("NET fdlimit i=" + i.to_string() + " rc=" + fd.to_string())
  }
  let extra = host_net_connect(hb, hb.length(), port)
  log("NET fdlimit i=16 rc=" + extra.to_string())
  for i = 0; i < 16; i = i + 1 {
    if fds[i] > 0 {
      host_net_close(fds[i])
    }
  }
  let reopened = host_net_connect(hb, hb.length(), port)
  log("NET fdlimit reopen rc=" + reopened.to_string())
  if reopened > 0 {
    host_net_close(reopened)
  }
}

// ---------------------------------------------------------------------------

fn main {
  // Host default policy is deny-all until set; this privileged test guest opts in to all sys:// routes.
  let pbytes : FixedArray[Byte] = FixedArray::make(1, b'*')
  let _ = host_system_set_policy(pbytes, 1)
  let page = match read_page() {
    Some(p) => p
    None => FixedArray::make(0, b'\x00')
  }
  let mode = page_str(page, "mode", "")
  let host = page_str(page, "host", "127.0.0.1")
  let port = page_int(page, "port", 0)
  let dns = page_str(page, "dns", "nonexistent.invalid")
  log("MODE " + mode)
  match mode {
    "sys" => run_sys()
    "sysbad" => run_sysbad()
    "httpget" => run_httpget(host, port)
    "post" => run_post(host, port)
    "lowlevel" => run_lowlevel(host, port)
    "netdeny" => run_netdeny(port)
    "netfail" => run_netfail(host, port, dns)
    "fdlimit" => run_fdlimit(host, port)
    _ => log("ERR unknown mode: " + mode)
  }
  log("DONE " + mode)
}
