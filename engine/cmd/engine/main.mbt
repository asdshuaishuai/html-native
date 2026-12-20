/// M1 入口：解析 → 级联 → 布局 → 绘制 → present；
/// 交互模式（`--window` / `--events`，由 `hn:os/app.interactive` 指示）下运行事件循环，
/// 否则保持 headless 一帧 / `hn-bench` 基准语义。

fn parse_bench_frames(m : @html.Manifest) -> Int {
  match m.get("hn-bench") {
    Some(v) => {
      let mut n = 0
      for ch in v {
        let c = ch.to_int()
        if c >= 48 && c <= 57 {
          n = n * 10 + (c - 48)
        } else {
          break
        }
      }
      if n < 1 { 1 } else { n }
    }
    None => 1
  }
}

fn main {
  let t0 = now_ms()
  let mut w = viewport_width()
  let mut h = viewport_height()
  let page = load_page()
  log_str("engine: page bytes=" + @utf8.encode(page).length().to_string() + " viewport=" + w.to_string() + "x" + h.to_string())
  let t_parse0 = now_ms()
  let parsed = @html.parse_with_loader(page, fn(name : String) -> String? {
    match load_asset(name) {
      Some(b) => Some(@utf8.decode_lossy(b))
      None => None
    }
  })
  let doc = parsed.doc
  let manifest = @html.manifest(doc)
  match manifest.get("hn-render-scale") {
    Some(v) => {
      let mut pct = 0
      for ch in v {
        let c = ch.to_int()
        if c >= 48 && c <= 57 { pct = pct * 10 + (c - 48) } else { break }
      }
      if pct > 0 { set_render_scale(pct) }
    }
    None => ()
  }
  // 外链样式：同名 sidecar `<stem>.css`（C99 约定）→ <link rel="stylesheet"> 文档序；
  // 全部置于内嵌 <style> 之前（与 PARSER.md 一致）。
  let external_css : Array[String] = []
  // C99 口径：hn-theme 的令牌/排版/组件基类插在 UA 之后、作者样式之前。
  match manifest.get("hn-theme") {
    Some(t) => {
      let tcss = theme_css_for(t)
      if tcss != "" {
        external_css.push(tcss)
      }
    }
    None => ()
  }
  match load_sidecar_css() {
    Some(css) => external_css.push(css)
    None => ()
  }
  for link in @html.stylesheet_links(doc) {
    match load_asset(link.href) {
      Some(b) => external_css.push(@utf8.decode_lossy(b))
      None => log_str("engine: missing stylesheet " + link.href)
    }
  }
  let t_parse1 = now_ms()
  match manifest.get("hn-net") {
    Some(v) => set_net_allow(v)
    None => ()
  }
  let sys_spec = match manifest.get("hn-system") { Some(v) => v; None => "*" }
  match manifest.get("hn-system-token") {
    Some(tok) => set_system_allow_token(sys_spec, tok)
    None => set_system_allow(sys_spec)
  }
  match manifest.get("hn-kv") { Some(v) => set_cap_gate("kv", v); None => () }
  match manifest.get("hn-clipboard") { Some(v) => set_cap_gate("clipboard", v); None => () }
  match manifest.get("hn-notify") { Some(v) => set_cap_gate("notify", v); None => () }
  // M4 纯 wasm 文本路径（默认）：
  //   hn-text=host → 宿主；否则 wasm：有 hn-font 用指定字体，否则内置默认 @default-400/700（Noto Sans SC 子集）。
  let text_mode = match manifest.get("hn-text") { Some(v) => v.trim().to_owned().to_lower(); None => "" }
  let font_spec = manifest.get("hn-font")
  let want_wasm = text_mode != "host"
  if want_wasm {
    let fonts : Array[@font.Font] = []
    let weights : Array[Int] = []
    let names : Array[String] = []
    match font_spec {
      Some(spec) => {
        for part in spec.split(",") {
          let name = part.trim().to_owned()
          if name == "" { continue }
          match load_asset(name) {
            Some(fbytes) => {
              match @font.Font::parse(fbytes) {
                Some(f) => {
                  fonts.push(f)
                  weights.push(400)
                  names.push(name + "(" + fbytes.length().to_string() + "B)")
                }
                None => log_str("text: wasm font parse failed: " + name)
              }
            }
            None => log_str("text: wasm font asset missing: " + name)
          }
        }
      }
      None => {
        // 内置默认字体（子集 Noto Sans SC Regular/Bold；host 解析 @default-*）
        match load_asset("@default-400") {
          Some(fbytes) => {
            match @font.Font::parse(fbytes) {
              Some(f) => {
                fonts.push(f)
                weights.push(400)
                names.push("default-400(" + fbytes.length().to_string() + "B)")
              }
              None => log_str("text: default font parse failed")
            }
          }
          None => ()
        }
        match load_asset("@default-700") {
          Some(fbytes) => {
            match @font.Font::parse(fbytes) {
              Some(f) => {
                fonts.push(f)
                weights.push(700)
                names.push("default-700(" + fbytes.length().to_string() + "B)")
              }
              None => ()
            }
          }
          None => ()
        }
      }
    }
    if fonts.length() > 0 {
      set_wasm_fonts(fonts, weights)
      let mut joined = ""
      for n in names {
        if joined != "" { joined = joined + "," }
        joined = joined + n
      }
      log_str("text: wasm fonts loaded: " + joined)
    } else if text_mode == "wasm" {
      log_str("text: hn-text=wasm but no font loaded; falling back to host")
    }
  }
  let interactive = app_interactive() != 0
  set_hx_interactive(interactive)
  let mut in_window = false
  let t_win0 = now_ms()
  if interactive {
    let (title, mw, mh, flags, wx, wy) = window_desc(manifest, w, h)
    let title_bytes = to_byte_array(title)
    let open_rc = window_open(title_bytes, title_bytes.length(), mw, mh, flags, wx, wy)
    if open_rc == 0 {
      in_window = true
      w = viewport_width()
      h = viewport_height()
    } else {
      log_str("engine: window_open rc=" + open_rc.to_string() + " (headless event loop)")
    }
  }
  let win_open_ms = if interactive { now_ms() - t_win0 } else { 0 }
  // hx-trigger="load"：装载即执行（在首次样式/布局/绘制之前；换入的 DOM 会参与首帧）。
  // 发布标题（daemon eval document.title）
  let title_s = match manifest.get("hn-title") { Some(v) => v; None => "" }
  let title_b = to_byte_array(title_s)
  let _ = app_publish_title(title_b, title_b.length())
  let hx_load_changed = hx_run_load(doc)
  if hx_load_changed {
    log_str("hx: load applied")
  }
  publish_dom_text(doc)
  publish_dom_values(doc)
  publish_dom_outline(doc)
  let canvas = @render.Canvas::new(w, h)
  let images : Map[String, @render.Image] = Map([])
  let bench_n = parse_bench_frames(manifest)
  perf_log.val = bench_n > 1
  let mut animated = doc_has_animation(doc)
  let mut frames_presented = 0
  let mut events_handled = 0

  if !interactive {
    // headless 一帧 / bench：不使用组件缓存（保持 raw 口径与 M0 静态图像一致）。
    let t_paint0 = now_ms()
    let (styles, layout) = compute_and_paint(doc, images, canvas, w, h, -1, -1, -1, 0, false, external_css)
    let t_paint1 = now_ms()
    let _ = styles
    let _ = layout
    let mut bench_ms : Int64 = 0
    if bench_n > 1 {
      let tb0 = now_ms()
      for i = 1; i < bench_n; i = i + 1 {
        paint_document(doc, styles, layout, canvas, w, h, images, Int64::from_int(i) * 16, false)
      }
      let tb1 = now_ms()
      bench_ms = tb1 - tb0
      let avg_x100 = if bench_n > 1 { bench_ms * 100 / Int64::from_int(bench_n - 1) } else { 0 }
      log_str("bench: frames=" + (bench_n - 1).to_string() + " total_ms=" + bench_ms.to_string() + " avg_ms_x100=" + avg_x100.to_string())
    }
    let pixels = canvas.pixels
    let prc = frame_present(w, h, pixels, w * h * 4)
    frames_presented += 1
    let t1 = now_ms()
    log_str("engine: elements=" + doc.elements().length().to_string() + " parse_ms=" + (t_parse1 - t_parse0).to_string() + " paint_ms=" + (t_paint1 - t_paint0).to_string() + " bench_frames=" + (bench_n - 1).to_string() + " interactive=0")
    log_str("present rc=" + prc.to_string() + " elapsed_ms=" + (t1 - t0).to_string())
    return
  }

  // ---------------- 交互模式（真窗 / 合成事件 headless）----------------
  let anim_start = now_ms()
  let mut paint_ms_total : Int64 = 0
  let mut paint_frames = 0
  let tp0 = now_ms()
  let (s0, l0) = compute_and_paint(doc, images, canvas, w, h, -1, -1, -1, 0, true, external_css)
  if styles_have_animation(s0) {
    animated = true
  }
  let paint_first_ms = now_ms() - tp0
  paint_ms_total += paint_first_ms
  paint_frames += 1
  let mut steady_total : Int64 = 0
  let mut steady_frames = 0
  let mut last_styles = s0
  let mut last_layout = l0
  let mut hovered = -1
  let mut active = -1
  let mut focused = -1
  let mut dirty = false
  let mut cursor = 0
  let mut quit_requested = false
  let prc0 = frame_present(w, h, canvas.pixels, w * h * 4)
  frames_presented += 1
  let mut last_present_rc = prc0
  let mut running = true
  if prc0 != 0 {
    log_str("present rc=" + prc0.to_string() + " (initial) — stopping")
    running = false
  }
  let evbuf : FixedArray[Byte] = FixedArray::make(512, 0)
  let hx_due : Map[Int, Int64] = Map([])
  let mut next_hx_due : Int64 = 0
  while running {
    let (hx_changed, hx_next) = hx_run_every(doc, now_ms() - anim_start, hx_due)
    if hx_changed {
      dirty = true
      hovered = -1
      active = -1
      focused = -1
      publish_dom_text(doc)
  publish_dom_values(doc)
  publish_dom_outline(doc)
    }
    next_hx_due = hx_next
    if dirty || animated {
      let anim_ms = now_ms() - anim_start
      let tp = now_ms()
      let (s, l) = compute_and_paint(
        doc, images, canvas, w, h, hovered, active, focused, anim_ms, true, external_css,
      )
      let pms = now_ms() - tp
      paint_ms_total += pms
      paint_frames += 1
      if paint_frames > 1 {
        steady_total += pms
        steady_frames += 1
      }
      last_styles = s
      last_layout = l
      last_present_rc = frame_present(w, h, canvas.pixels, w * h * 4)
      frames_presented += 1
      dirty = false
      if last_present_rc != 0 {
        log_str("present rc=" + last_present_rc.to_string() + " (loop) — stopping")
        break
      }
      let ck = cursor_kind_of(last_styles, hovered)
      if ck != cursor {
        cursor = ck
        window_cursor(ck)
      }
    }
    if quit_requested {
      break
    }
    let mut timeout = if animated { 16 } else { 250 }
    if next_hx_due > 0 {
      let rem = (next_hx_due - (now_ms() - anim_start)).to_int()
      let wait = if rem < 0 { 0 } else if rem < timeout { rem } else { timeout }
      timeout = wait
    }
    let mut rc = event_next(evbuf, 512, timeout)
    while rc > 0 {
      match decode_event(evbuf, rc) {
        Some(ev) => {
          events_handled += 1
          if ev.kind == EV_MOVE || ev.kind == EV_DOWN || ev.kind == EV_UP {
            let px = ev.x.to_int()
            let py = ev.y.to_int()
            // daemon event target id（C99 兼容）：非空 ev.text 作为元素 id 命中；否则坐标命中。
            let hit = if ev.text != "" {
              match doc.by_id(ev.text) {
                Some(id) => if doc.is_attached(id) { id } else { -1 }
                None => -1
              }
            } else {
              hit_at(doc, last_layout, last_styles, px, py)
            }
            if ev.kind == EV_MOVE {
              if hit != hovered {
                hovered = hit
                dirty = true
              }
            } else if ev.kind == EV_DOWN {
              if hit != hovered {
                hovered = hit
                dirty = true
              }
              if hit != active {
                active = hit
                dirty = true
              }
              let mut f = if is_focusable(doc, hit) { hit } else { -1 }
              if f < 0 && hit >= 0 {
                let hp = doc.parent(hit)
                if hp >= 0 && is_focusable(doc, hp) { f = hp }
              }
              if f != focused {
                focused = f
                dirty = true
              }
            } else {
              // EV_UP：先做 hx click（若命中 hx 载体），DOM 换入后重排重绘。
              if active != -1 {
                active = -1
                dirty = true
              }
              if hx_click_trigger(doc, hit) {
                dirty = true
                hovered = -1
                active = -1
                focused = -1
                publish_dom_text(doc)
  publish_dom_values(doc)
  publish_dom_outline(doc)
              }
            }
          } else if ev.kind == EV_KEY_DOWN || ev.kind == EV_TEXT {
            // 输入控件键入：可打印键（EV_KEY_DOWN 带 text）/EV_TEXT 追加；Backspace 删末字符。
            if focused >= 0 && doc.is_attached(focused) {
              let tag = doc.tag(focused)
              if tag == "input" || tag == "textarea" {
                let mut val = if tag == "input" {
                  attr_str(doc, focused, "value")
                } else {
                  doc.text_content(focused)
                }
                if ev.kind == EV_TEXT || ev.text != "" {
                  val = val + ev.text
                } else if ev.key == 4 && val.length() > 0 {
                  val = val[0:val.length() - 1].to_string()
                }
                if tag == "input" {
                  doc.set_attr(focused, "value", val)
                } else {
                  for k in doc.children(focused) {
                    doc.remove_subtree(k)
                  }
                  doc.append_text(focused, val)
                }
                log_str("input: value=" + val)
                dirty = true
              } else if tag == "select" && ev.kind == EV_KEY_DOWN && (ev.key == 8 || ev.key == 9) {
                // select：Up(8)/Down(9) 循环切换 option selected。
                let opts : Array[Int] = []
                for k in doc.children(focused) {
                  if doc.is_element(k) && doc.tag(k) == "option" { opts.push(k) }
                }
                if opts.length() > 0 {
                  let mut cur = 0
                  let mut i = 0
                  while i < opts.length() {
                    if doc.has_attr(opts[i], "selected") { cur = i; break }
                    i += 1
                  }
                  let next = if ev.key == 9 { (cur + 1) % opts.length() } else { (cur + opts.length() - 1) % opts.length() }
                  let mut j = 0
                  while j < opts.length() {
                    if j == next {
                      doc.set_attr(opts[j], "selected", "")
                    } else {
                      doc.remove_attr(opts[j], "selected")
                    }
                    j += 1
                  }
                  log_str("select: index=" + next.to_string())
                  dirty = true
                }
              }
            }
          }
        }
        None => ()
      }
      rc = event_next(evbuf, 512, 0)
    }
    if rc < 0 {
      quit_requested = true
    }
  }
  if in_window {
    window_close()
  }
  let t1 = now_ms()
  let paint_avg_x100 = if paint_frames > 0 { paint_ms_total * 100 / Int64::from_int(paint_frames) } else { 0 }
  let steady_avg_x100 = if steady_frames > 0 { steady_total * 100 / Int64::from_int(steady_frames) } else { 0 }
  log_str("engine: interactive=1 window=" + (if in_window { "1" } else { "0" }) + " elements=" + doc.elements().length().to_string() + " parse_ms=" + (t_parse1 - t_parse0).to_string() + " frames=" + frames_presented.to_string() + " events=" + events_handled.to_string() + " win_open_ms=" + win_open_ms.to_string() + " paint_first_ms=" + paint_first_ms.to_string() + " paint_steady_ms_x100=" + steady_avg_x100.to_string() + " cache_hits=" + cache_hits.val.to_string() + " cache_misses=" + cache_misses.val.to_string() + " cache_bypass=" + cache_bypass.val.to_string())
  log_str("present rc=" + last_present_rc.to_string() + " elapsed_ms=" + (t1 - t0).to_string())
}
