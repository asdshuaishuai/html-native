// Phase 0 spike guest: exercises every hn:os Phase 0 import and presents a
// deterministic RGBA8 gradient + rectangle frame.
//
// ABI (see engine/README.md + docs/phase0-host-spike.md):
//   hn:os/app   page(out_ptr, out_cap) -> i32            full length; copies min(cap, len)
//   hn:os/app   asset(name_ptr, name_len, out_ptr, out_cap) -> i32
//   hn:os/app   width() -> i32 / height() -> i32         viewport from host
//   hn:os/diag  log(ptr, len) -> ()                      UTF-8 to host stderr
//   hn:os/frame present(w, h, rgba_ptr, rgba_len) -> i32 0 = ok
//   hn:os/time  now_ms() -> i64                          monotonic ms
//   hn:os/event poll(timeout_ms) -> i32                  0 = none/timeout, 1 = quit

#unsafe_skip_stub_check
#borrow(out_buf)
fn host_page(out_buf : FixedArray[Byte], out_cap : Int32) -> Int32 = "hn:os/app" "page"

#unsafe_skip_stub_check
#borrow(name_buf, out_buf)
fn host_asset(
  name_buf : FixedArray[Byte],
  name_len : Int32,
  out_buf : FixedArray[Byte],
  out_cap : Int32,
) -> Int32 = "hn:os/app" "asset"

#unsafe_skip_stub_check
fn host_width() -> Int32 = "hn:os/app" "width"

#unsafe_skip_stub_check
fn host_height() -> Int32 = "hn:os/app" "height"

#unsafe_skip_stub_check
#borrow(buf)
fn host_log(buf : FixedArray[Byte], len : Int32) -> Unit = "hn:os/diag" "log"

#unsafe_skip_stub_check
#borrow(buf)
fn host_present(
  width : Int32,
  height : Int32,
  buf : FixedArray[Byte],
  len : Int32,
) -> Int32 = "hn:os/frame" "present"

#unsafe_skip_stub_check
fn host_now_ms() -> Int64 = "hn:os/time" "now_ms"

#unsafe_skip_stub_check
fn host_poll(timeout_ms : Int32) -> Int32 = "hn:os/event" "poll"

// ---------------------------------------------------------------------------

/// UTF-8 bytes of a MoonBit string (String is UTF-16; boundary conversion here).
fn utf8_bytes(s : String) -> FixedArray[Byte] {
  let b = @utf8.encode(s)
  let a = FixedArray::make(b.length(), b'\x00')
  a.blit_from_bytes(0, b, 0, b.length())
  a
}

fn log(s : String) -> Unit {
  let a = utf8_bytes(s)
  host_log(a, a.length())
}

fn fnv1a64(buf : FixedArray[Byte], len : Int32) -> UInt64 {
  let mut h : UInt64 = 14695981039346656037UL
  for i = 0; i < len; i = i + 1 {
    h = (h ^ buf[i].to_uint64()) * 1099511628211UL
  }
  h
}

/// Read page bytes with the grow-and-retry contract: first call with a tiny
/// buffer (host copies min(cap, len) and returns the full length), then retry
/// with the exact length. Proves truncation + retry works across the ABI.
fn read_page() -> FixedArray[Byte]? {
  let probe_cap = 16
  let small = FixedArray::make(probe_cap, b'\x00')
  let total = host_page(small, probe_cap)
  if total < 0 {
    log("guest: app.page failed rc=" + total.to_string())
    return None
  }
  log(
    "guest: app.page probe cap=" +
    probe_cap.to_string() +
    " rc=" +
    total.to_string(),
  )
  let buf = FixedArray::make(total, b'\x00')
  let got = host_page(buf, total)
  if got != total {
    log(
      "guest: app.page retry failed rc=" +
      got.to_string() +
      " want=" +
      total.to_string(),
    )
    return None
  }
  Some(buf)
}

fn read_asset(name : String) -> FixedArray[Byte]? {
  let name_bytes = utf8_bytes(name)
  let probe_cap = 4
  let small = FixedArray::make(probe_cap, b'\x00')
  let total = host_asset(name_bytes, name_bytes.length(), small, probe_cap)
  if total < 0 {
    log("guest: app.asset(" + name + ") failed rc=" + total.to_string())
    return None
  }
  let buf = FixedArray::make(total, b'\x00')
  let got = host_asset(name_bytes, name_bytes.length(), buf, total)
  if got != total {
    log(
      "guest: app.asset(" +
      name +
      ") retry failed rc=" +
      got.to_string() +
      " want=" +
      total.to_string(),
    )
    return None
  }
  Some(buf)
}

/// Probe an asset path with a zero-capacity buffer; only the return code matters.
fn asset_rc(name : String) -> Int32 {
  let name_bytes = utf8_bytes(name)
  let empty = FixedArray::make(0, b'\x00')
  host_asset(name_bytes, name_bytes.length(), empty, 0)
}

/// Deterministic frame shared with spikes/phase0/verify_png.py:
///   background: r = x*255/(w-1), g = y*255/(h-1), b = 96, a = 255
///   rect [w/8, w/8 + w/4) x [h/8, h/8 + h/4): r=255, g=200, b=40, a=255
fn render_frame(w : Int32, h : Int32) -> FixedArray[Byte] {
  let buf = FixedArray::make(w * h * 4, b'\x00')
  let rx0 = w / 8
  let ry0 = h / 8
  let rx1 = rx0 + w / 4
  let ry1 = ry0 + h / 4
  for y = 0; y < h; y = y + 1 {
    for x = 0; x < w; x = x + 1 {
      let i = (y * w + x) * 4
      let mut r = 0
      let mut g = 0
      let mut b = 0
      if x >= rx0 && x < rx1 && y >= ry0 && y < ry1 {
        r = 255
        g = 200
        b = 40
      } else {
        r = (x * 255) / (w - 1)
        g = (y * 255) / (h - 1)
        b = 96
      }
      buf[i] = r.to_byte()
      buf[i + 1] = g.to_byte()
      buf[i + 2] = b.to_byte()
      buf[i + 3] = b'\xff'
    }
  }
  buf
}

fn main {
  let t_start = host_now_ms()
  let w = host_width()
  let h = host_height()
  log(
    "guest: hello from MoonBit wasm; now_ms=" +
    t_start.to_string() +
    " viewport=" +
    w.to_string() +
    "x" +
    h.to_string(),
  )

  // 1. page bytes (grow-retry)
  match read_page() {
    Some(page) =>
      log(
        "guest: page bytes=" +
        page.length().to_string() +
        " fnv1a64=" +
        fnv1a64(page, page.length()).to_string(),
      )
    None => ()
  }

  // 2. assets: normal read, nested read, and denied/missing probes
  match read_asset("hello.txt") {
    Some(a) =>
      log(
        "guest: asset hello.txt bytes=" +
        a.length().to_string() +
        " fnv1a64=" +
        fnv1a64(a, a.length()).to_string(),
      )
    None => ()
  }
  match read_asset("sub/nested.txt") {
    Some(a) =>
      log(
        "guest: asset sub/nested.txt bytes=" +
        a.length().to_string() +
        " fnv1a64=" +
        fnv1a64(a, a.length()).to_string(),
      )
    None => ()
  }
  log("guest: asset ../page.html rc=" + asset_rc("../page.html").to_string())
  log("guest: asset /etc/passwd rc=" + asset_rc("/etc/passwd").to_string())
  log("guest: asset sub/../hello.txt rc=" + asset_rc("sub/../hello.txt").to_string())
  log("guest: asset missing.txt rc=" + asset_rc("missing.txt").to_string())
  log("guest: asset evil-link.txt rc=" + asset_rc("evil-link.txt").to_string())

  // 3. event loop: present → poll(quit?) until host says quit
  let mut frame_idx = 0
  while true {
    let f0 = host_now_ms()
    let frame = render_frame(w, h)
    let f1 = host_now_ms()
    let rc = host_present(w, h, frame, frame.length())
    let f2 = host_now_ms()
    if rc != 0 {
      log("guest: frame.present failed rc=" + rc.to_string())
      break
    }
    log(
      "guest: presented frame=" +
      frame_idx.to_string() +
      " bytes=" +
      frame.length().to_string() +
      " fnv1a64=" +
      fnv1a64(frame, frame.length()).to_string() +
      " render_ms=" +
      (f1 - f0).to_string() +
      " present_ms=" +
      (f2 - f1).to_string(),
    )
    frame_idx = frame_idx + 1
    let ev = host_poll(0)
    let t_after = host_now_ms()
    log(
      "guest: event.poll -> " +
      ev.to_string() +
      " at_ms=" +
      (t_after - t_start).to_string(),
    )
    if ev != 0 {
      break
    }
  }
  log(
    "guest: exit frames=" +
    frame_idx.to_string() +
    " elapsed_ms=" +
    (host_now_ms() - t_start).to_string(),
  )
}
