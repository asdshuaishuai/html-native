// M1 window/event spike guest (hn:os ABI v0.2).
//
// Exercises:
//   app.page / app.width / app.height / app.interactive
//   window.open / set_title / set_click_through / cursor / close
//   event.next (32B header + UTF-8 text) and frame.present
//
// Page file is a tiny key=value config (this is a spike guest, not the HTML
// engine): lines `title=...`, `flags=<int>`, `x=<int>`, `y=<int>`,
// `alpha=<0|1>` (alpha=1 -> transparent background, for transparent windows).
//
// Frame design (deterministic, verified by spikes/window/verify_e2e.py):
//   background  = (16, 24, 40, 255)   [or alpha 0 when alpha=1]
//   counter box = 40x40 at (8,8), RGB = (40+37*ev, 80+17*ev, 160+7*ev) mod 256
//   marker      = 24x24 around the last pointer event position:
//                 move=(255,220,64) down=(255,64,64) up=(64,255,64)
//                 scroll=(64,220,255)
// Every received event bumps ev_count and repaints; --out therefore captures a
// frame that proves which events were delivered.

// ---------------------------------------------------------------------------
// hn:os imports (ABI v0.2; old event.poll intentionally not used by this guest)

#unsafe_skip_stub_check
#borrow(out_buf)
fn host_page(out_buf : FixedArray[Byte], out_cap : Int32) -> Int32 = "hn:os/app" "page"

#unsafe_skip_stub_check
fn host_width() -> Int32 = "hn:os/app" "width"

#unsafe_skip_stub_check
fn host_height() -> Int32 = "hn:os/app" "height"

#unsafe_skip_stub_check
fn host_interactive() -> Int32 = "hn:os/app" "interactive"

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
#borrow(title)
fn host_window_open(
  title : FixedArray[Byte],
  title_len : Int32,
  width : Int32,
  height : Int32,
  flags : Int32,
  x : Int32,
  y : Int32,
) -> Int32 = "hn:os/window" "open"

#unsafe_skip_stub_check
#borrow(title)
fn host_window_set_title(title : FixedArray[Byte], title_len : Int32) -> Unit = "hn:os/window" "set_title"

#unsafe_skip_stub_check
fn host_window_set_click_through(on : Int32) -> Unit = "hn:os/window" "set_click_through"

#unsafe_skip_stub_check
fn host_window_cursor(kind : Int32) -> Unit = "hn:os/window" "cursor"

#unsafe_skip_stub_check
fn host_window_close() -> Unit = "hn:os/window" "close"

#unsafe_skip_stub_check
#borrow(out_buf)
fn host_event_next(out_buf : FixedArray[Byte], out_cap : Int32, timeout_ms : Int32) -> Int32 = "hn:os/event" "next"

// ---------------------------------------------------------------------------
// helpers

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

fn rd_u8(buf : FixedArray[Byte], o : Int) -> Int {
  buf[o].to_int() & 0xFF
}

fn rd_i32(buf : FixedArray[Byte], o : Int) -> Int {
  rd_u8(buf, o) | (rd_u8(buf, o + 1) << 8) | (rd_u8(buf, o + 2) << 16) | (rd_u8(buf, o + 3) << 24)
}

fn rd_f32(buf : FixedArray[Byte], o : Int) -> Double {
  Float::reinterpret_from_int(rd_i32(buf, o)).to_double()
}

fn clamp_i(v : Int, lo : Int, hi : Int) -> Int {
  if v < lo { lo } else if v > hi { hi } else { v }
}

// Find `key=` in the page config; returns the value byte range [start, end).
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
    Some((s, e)) => {
      let arr = FixedArray::make(e - s, b'\x00')
      for j = 0; j < e - s; j = j + 1 {
        arr[j] = page[s + j]
      }
      @utf8.decode_lossy(Bytes::from_array(arr))
    }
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

/// Deterministic frame (see file header). `mk` is the last pointer event kind
/// (1=move 2=down 3=up 4=scroll; 0 = no marker yet).
fn render_frame(
  w : Int,
  h : Int,
  ev_count : Int,
  mk : Int,
  mx : Int,
  my : Int,
  alpha_bg : Int,
) -> FixedArray[Byte] {
  let buf = FixedArray::make(w * h * 4, b'\x00')
  let bg_a = if alpha_bg != 0 { 0 } else { 255 }
  let cr = if ev_count == 0 { 40 } else { (40 + ev_count * 37) % 256 }
  let cg = if ev_count == 0 { 80 } else { (80 + ev_count * 17) % 256 }
  let cb = if ev_count == 0 { 160 } else { (160 + ev_count * 7) % 256 }
  let mut mr = 220
  let mut mg = 220
  let mut mb = 220
  if mk == 1 {
    mr = 255; mg = 220; mb = 64
  } else if mk == 2 {
    mr = 255; mg = 64; mb = 64
  } else if mk == 3 {
    mr = 64; mg = 255; mb = 64
  } else if mk == 4 {
    mr = 64; mg = 220; mb = 255
  }
  let cx = clamp_i(mx, 0, w - 1)
  let cy = clamp_i(my, 0, h - 1)
  for y = 0; y < h; y = y + 1 {
    for x = 0; x < w; x = x + 1 {
      let i = (y * w + x) * 4
      let mut r = 16
      let mut g = 24
      let mut b = 40
      let mut a = bg_a
      if x >= 8 && x < 48 && y >= 8 && y < 48 {
        r = cr
        g = cg
        b = cb
        a = 255
      }
      if mk != 0 && x >= cx - 12 && x < cx + 12 && y >= cy - 12 && y < cy + 12 {
        r = mr
        g = mg
        b = mb
        a = 255
      }
      buf[i] = r.to_byte()
      buf[i + 1] = g.to_byte()
      buf[i + 2] = b.to_byte()
      buf[i + 3] = a.to_byte()
    }
  }
  buf
}

fn present_frame(
  w : Int,
  h : Int,
  ev_count : Int,
  mk : Int,
  mx : Int,
  my : Int,
  alpha_bg : Int,
) -> Int32 {
  let f = render_frame(w, h, ev_count, mk, mx, my, alpha_bg)
  host_present(w, h, f, f.length())
}

fn main {
  let t_start = host_now_ms()
  let page = match read_page() {
    Some(p) => p
    None => FixedArray::make(0, b'\x00')
  }
  log("guest: page bytes=" + page.length().to_string())

  let title_cfg = page_str(page, "title", "hn event guest")
  let flags = page_int(page, "flags", 0)
  let cfg_x = page_int(page, "x", -32768)
  let cfg_y = page_int(page, "y", -32768)
  let alpha_bg = page_int(page, "alpha", 0)
  let interactive = host_interactive() != 0
  let mut w = host_width()
  let mut h = host_height()
  log(
    "guest: interactive=" +
    (if interactive { 1 } else { 0 }).to_string() +
    " viewport=" +
    w.to_string() +
    "x" +
    h.to_string() +
    " flags=" +
    flags.to_string() +
    " alpha=" +
    alpha_bg.to_string(),
  )

  let title_bytes = utf8_bytes(title_cfg)
  let mut open_rc = -1
  if interactive {
    open_rc = host_window_open(
      title_bytes,
      title_bytes.length(),
      w,
      h,
      flags,
      cfg_x,
      cfg_y,
    )
    if open_rc == 0 {
      w = host_width()
      h = host_height()
    }
    log(
      "guest: window.open rc=" +
      open_rc.to_string() +
      " viewport=" +
      w.to_string() +
      "x" +
      h.to_string(),
    )
    // Exercise the remaining window imports (no-ops when open failed).
    host_window_set_title(title_bytes, title_bytes.length())
    host_window_set_click_through(0)
    host_window_cursor(0)
  } else {
    log("guest: window.open skipped (interactive=0, one-shot)")
  }

  let mut frames = 0
  let mut ev_count = 0
  let mut marker_kind = 0
  let mut mx = 0
  let mut my = 0
  let mut next_rc = 0
  let mut running = true

  let prc = present_frame(w, h, ev_count, marker_kind, mx, my, alpha_bg)
  if prc != 0 {
    log("guest: frame.present failed rc=" + prc.to_string() + " (initial)")
    running = false
  } else {
    frames = 1
    log(
      "guest: frame #1 ev_count=0 at_ms=" +
      (host_now_ms() - t_start).to_string(),
    )
  }

  if interactive {
    let evbuf = FixedArray::make(512, b'\x00')
    while running {
      let rc = host_event_next(evbuf, 512, 200)
      if rc > 0 {
        let kind = rd_i32(evbuf, 0)
        let x = rd_f32(evbuf, 4)
        let y = rd_f32(evbuf, 8)
        let dx = rd_f32(evbuf, 12)
        let dy = rd_f32(evbuf, 16)
        let key = rd_i32(evbuf, 20)
        let mods = rd_i32(evbuf, 24)
        let mut tl = rd_i32(evbuf, 28)
        if tl < 0 {
          tl = 0
        }
        if 32 + tl > rc {
          tl = rc - 32
        }
        let text = if tl > 0 {
          @utf8.decode_lossy(Bytes::from_array(evbuf[32:32 + tl]))
        } else {
          ""
        }
        ev_count = ev_count + 1
        if kind == 1 || kind == 2 || kind == 3 || kind == 4 {
          marker_kind = kind
          mx = x.to_int()
          my = y.to_int()
        }
        let mut line = "guest: event #" +
          ev_count.to_string() +
          " kind=" +
          kind.to_string() +
          " x=" +
          x.to_string() +
          " y=" +
          y.to_string() +
          " dx=" +
          dx.to_string() +
          " dy=" +
          dy.to_string() +
          " key=" +
          key.to_string() +
          " mods=" +
          mods.to_string() +
          " text_len=" +
          tl.to_string()
        if tl > 0 {
          line = line + " text=\"" + text + "\""
        }
        line = line + " at_ms=" + (host_now_ms() - t_start).to_string()
        log(line)
        let prc2 = present_frame(w, h, ev_count, marker_kind, mx, my, alpha_bg)
        if prc2 != 0 {
          log("guest: frame.present failed rc=" + prc2.to_string() + " (event)")
          next_rc = prc2
          running = false
        } else {
          frames = frames + 1
          log(
            "guest: frame #" +
            frames.to_string() +
            " ev_count=" +
            ev_count.to_string() +
            " at_ms=" +
            (host_now_ms() - t_start).to_string(),
          )
        }
      } else if rc == 0 {
        // timeout: keep waiting
        ()
      } else {
        next_rc = rc
        log(
          "guest: event.next -> " +
          rc.to_string() +
          " at_ms=" +
          (host_now_ms() - t_start).to_string(),
        )
        running = false
      }
    }
  }

  // Guest-initiated close: closes the native window (if any) and tells the host
  // the event loop is finished (next event.next would return -1).
  host_window_close()
  log(
    "guest: summary interactive=" +
    (if interactive { 1 } else { 0 }).to_string() +
    " open_rc=" +
    open_rc.to_string() +
    " frames=" +
    frames.to_string() +
    " events=" +
    ev_count.to_string() +
    " next_rc=" +
    next_rc.to_string() +
    " width=" +
    w.to_string() +
    " height=" +
    h.to_string() +
    " elapsed_ms=" +
    (host_now_ms() - t_start).to_string(),
  )
}
