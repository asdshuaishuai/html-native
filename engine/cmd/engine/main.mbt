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

const GLASS_DEFAULT_CSS : String = "body { color: #f4f7ff; } button, select, textarea, input:not([type=checkbox]):not([type=radio]) { background: rgba(255, 255, 255, 0.13); border: 1px solid rgba(255, 255, 255, 0.24); color: #f4f7ff; border-radius: 10px; padding: 6px 12px; } button { background: rgba(255, 255, 255, 0.17); cursor: pointer; } button:hover { background: rgba(255, 255, 255, 0.26); border-color: rgba(255, 255, 255, 0.36); } button:active { background: rgba(130, 180, 255, 0.38); } .card, dialog { background: rgba(255, 255, 255, 0.10); border: 1px solid rgba(255, 255, 255, 0.20); border-radius: 16px; }\n"

fn collect_external_css(doc : @dom.Document, manifest : @html.Manifest) -> Array[String] {
  let external_css : Array[String] = []
  match manifest.get("hn-theme") {
    Some(t) => {
      let tcss = theme_css_for(t)
      if tcss != "" { external_css.push(tcss) }
    }
    None => ()
  }
  if truthy_default(mget(manifest, "hn-glass"), false) {
    external_css.push(GLASS_DEFAULT_CSS)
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
  external_css
}

fn apply_manifest_policy_and_theme(_doc : @dom.Document, manifest : @html.Manifest) -> Unit {
  let _ = manifest.get("hn-theme")
  match manifest.get("hn-net") { Some(v) => set_net_allow(v); None => set_net_allow("") }
  let sys_spec = match manifest.get("hn-system") { Some(v) => v; None => "deny" }
  match manifest.get("hn-system-token") {
    Some(tok) => set_system_allow_token(sys_spec, tok)
    None => set_system_allow(sys_spec)
  }
  set_cap_gate("kv", manifest.get("hn-kv").unwrap_or(""))
  set_cap_gate("clipboard", manifest.get("hn-clipboard").unwrap_or(""))
  set_cap_gate("notify", manifest.get("hn-notify").unwrap_or(""))
  set_hx_interactive(true)
}

fn window_set_title_from_manifest(m : @html.Manifest) -> Unit {
  match m.get("hn-title") {
    Some(t) => {
      let tb = to_byte_array(t)
      window_set_title(tb, tb.length())
    }
    None => ()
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
  let mut doc = parsed.doc
  let manifest = @html.manifest(doc)
  glass_bg_mode.val = truthy_default(mget(manifest, "hn-glass"), false)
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
  let mut external_css : Array[String] = collect_external_css(doc, manifest)
  let t_parse1 = now_ms()
  match manifest.get("hn-net") {
    Some(v) => set_net_allow(v)
    None => ()
  }
  let sys_spec = match manifest.get("hn-system") { Some(v) => v; None => "deny" }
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
  capture_form_initial_defaults(doc)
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
  log_frame_timing.val = manifest.get("hn-frame-log") == Some("1")
  pipe_cache_enabled_ref.val = manifest.get("hn-pipe-cache") != Some("off")
  let full_frame_samples : Array[Int] = []
  let mut has_indet_prog = false
  for _pid in doc.elements() {
    if doc.tag(_pid) == "progress" && !doc.has_attr(_pid, "value") { has_indet_prog = true; break }
  }
  let mut animated = doc_has_animation(doc) || has_indet_prog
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
    log_str(drawable_stats_log() + " html3d_tex_renders=" + html3d_tex_renders.val.to_string() + " panels=" + html3d_panels.length().to_string() + " multi_meshes=" + scene3d_multi_entries.val.length().to_string())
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
  update_ime_caret_anchor(doc, s0, l0, focused, w, h)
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
    let tt_due = should_redraw_for_tooltip(doc, hovered)
    if tt_due { dirty = true }
    if dirty || animated {
      let tf0 = now_ms()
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
      full_frame_samples.push(now_ms().to_int() - tf0.to_int())
      update_ime_caret_anchor(doc, last_styles, last_layout, focused, w, h)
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
    let mut stop_drain = false
    while rc > 0 {
      match decode_event(evbuf, rc) {
        Some(ev) => {
          events_handled += 1
          if ev.kind == EV_RELOAD {
            // 同进程/同窗口真热更：不 window_open，不退出；保留同名表单控件值并清空旧快照/动画缓存。
            let saved_fields = capture_form_values(doc)
            let new_page = load_page()
            let new_parsed = @html.parse_with_loader(new_page, fn(name : String) -> String? {
              match load_asset(name) {
                Some(b) => Some(@utf8.decode_lossy(b))
                None => None
              }
            })
            let ok = new_parsed.doc.elements().length() > 0
            if ok {
              doc = new_parsed.doc
              capture_form_initial_defaults(doc)
              let new_manifest = @html.manifest(doc)
              glass_bg_mode.val = truthy_default(mget(new_manifest, "hn-glass"), false)
              reset_for_reload()
              apply_manifest_policy_and_theme(doc, new_manifest)
              external_css = collect_external_css(doc, new_manifest)
              if ev.key != 0 { apply_saved_fields(doc, saved_fields) }
              let hx_load_ok = hx_run_load(doc)
              if hx_load_ok { log_str("hx: load applied (after reload)") }
              trans_states.clear()
              scroll_offsets.clear()
              clear_select_popup()
              clear_text_selection()
              invalid_nodes.clear()
              invalid_msgs.clear()
              drawable_invalidate_all()
              hx_due.clear()
              hovered = -1
              active = -1
              focused = -1
              publish_dom_text(doc)
              publish_dom_values(doc)
              publish_dom_outline(doc)
              let title_s = match new_manifest.get("hn-title") { Some(v) => v; None => "" }
              let title_b = to_byte_array(title_s)
              let _ = app_publish_title(title_b, title_b.length())
              if title_s != "" {
                window_set_title(title_b, title_b.length())
              }
              let tp = now_ms()
              let (s2, l2) = compute_and_paint(doc, images, canvas, w, h, -1, -1, -1, now_ms() - anim_start, false, external_css)
              let _ = l2
              last_styles = s2
              last_layout = l2
              paint_frames += 1
              paint_ms_total += now_ms() - tp
              last_present_rc = frame_present(w, h, canvas.pixels, w * h * 4)
              frames_presented += 1
              log_str("reload: applied in-place elements=" + doc.elements().length().to_string() + " present_rc=" + last_present_rc.to_string())
              let _ = app_reload_ack(if last_present_rc == 0 { 1 } else { 0 })
            } else {
              log_str("reload: parse produced empty document; keeping previous DOM")
              let _ = app_reload_ack(0)
            }
          } else if ev.kind == EV_MOVE || ev.kind == EV_DOWN || ev.kind == EV_UP {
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
              if select_popup_mouse_move(py) { dirty = true }
              if in_sel_dragging.val && focused >= 0 && doc.is_attached(focused) {
                let (in_tag_ok) = (doc.tag(focused) == "input" || doc.tag(focused) == "textarea")
                if in_tag_ok {
                  let cp2 = input_index_for_px(doc, focused, ev.x.to_int(), last_layout)
                  let a = in_sel_anchor.val.min(cp2)
                  let b = in_sel_anchor.val.max(cp2)
                  if a != b {
                    select_input_range(focused, a, b)
                    text_cursor_pos.val = cp2
                    dirty = true
                  }
                }
              }
              if sel_dragging.val {
                let (dpx, dpy) = sel_down_px.val
                if (ev.x.to_int() - dpx).abs() > 3 || (py - dpy).abs() > 3 { sel_drag_moved.val = true }
                let tp = pixel_to_text_pos(last_layout, ev.x.to_int(), py)
                if tp.0 >= 0 && (tp != sel_end_pos.val || sel_drag_moved.val) {
                  sel_end_pos.val = tp
                  update_selection_text(last_layout)
                  dirty = true
                }
              }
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
              if f < 0 && ev.kind == EV_DOWN && handle_text_mousedown_selection(last_layout, ev.x.to_int(), ev.y.to_int()) {
                dirty = true
              } else if f < 0 && ev.kind == EV_DOWN {
                let tp = pixel_to_text_pos(last_layout, ev.x.to_int(), ev.y.to_int())
                if tp.0 >= 0 {
                  sel_dragging.val = true
                  sel_drag_moved.val = false
                  sel_down_px.val = (ev.x.to_int(), ev.y.to_int())
                  sel_start_pos.val = tp
                  sel_end_pos.val = tp
                  selected_text_cache.val = ""
                  dirty = true
                }
              } else if f >= 0 {
                clear_text_selection()
              }
              if f < 0 && hit >= 0 {
                let hp = doc.parent(hit)
                if hp >= 0 && is_focusable(doc, hp) { f = hp }
              }
              if f != focused || f >= 0 {
                if f >= 0 && doc.is_attached(f) && (doc.tag(f) == "input" || doc.tag(f) == "textarea") {
                  let cur_txt = field_text_of(doc, f)
                  // compute local x relative to text origin: convert screen px to layout coords of f
                  let fx = match last_layout.boxes.get(f) { Some(b) => b.x; None => 0 }
                  let sv = match last_styles.get(f) { Some(cs) => to_layout_style(cs, w, h); None => @layout.StyleView::default() }
                  text_cursor_pos.val = if ev.text != "" { @text.text_char_count(cur_txt) } else { cursor_pos_for_x(cur_txt, px - fx - 6, sv) }
                  text_cursor_node.val = f
                } else {
                  text_cursor_node.val = -1
                }
                if f != focused {
                  focused = f
                  dirty = true
                }
                if focused >= 0 {
                  let ftag0 = doc.tag(focused)
                  if ftag0 == "input" || ftag0 == "textarea" {
                    let is_dw = handle_input_mousedown_select(doc, focused, ev.x.to_int(), last_layout)
                    if !is_dw {
                      in_sel_dragging.val = true
                      in_sel_anchor.val = input_index_for_px(doc, focused, ev.x.to_int(), last_layout)
                    } else {
                      in_sel_dragging.val = false
                    }
                  }
                } else {
                  clear_input_selection()
                }
              }
            } else {
              // EV_UP：先做 hx click（若命中 hx 载体），DOM 换入后重排重绘。
              if active != -1 {
                active = -1
                dirty = true
              }
              in_sel_dragging.val = false
              if sel_dragging.val {
                sel_dragging.val = false
                if !sel_drag_moved.val { clear_text_selection(); dirty = true }
              }
              let (pop_handled, pop_chg) = handle_popover_click(doc, hit)
              if pop_chg {
                dirty = true
                publish_dom_values(doc)
                publish_dom_text(doc)
              }
              let dis_click = disabled_interactive_ancestor(doc, hit)
              let pr = if dis_click { { handled: true, changed_sel: -1 } } else { handle_select_popup_click(doc, hit, ev.x.to_int(), ev.y.to_int()) }
              if pr.handled {
                dirty = true
                if pr.changed_sel >= 0 {
                  focused = pr.changed_sel
                  let ch = hx_event_trigger(doc, pr.changed_sel, "change")
                  if ch { dirty = true }
                  publish_dom_values(doc)
                  publish_dom_text(doc)
                }
              } else {
                let lbl_t = if !dis_click && doc.is_attached(hit) { label_target_for_click(doc, hit) } else { -1 }
                let eff_hit = if lbl_t >= 0 { lbl_t } else { hit }
                if lbl_t >= 0 { focused = lbl_t }
                let rst_ok = if !dis_click && !pop_handled && doc.is_attached(eff_hit) { handle_form_reset(doc, eff_hit) } else { false }
                let hx_ok = if !dis_click && !pop_handled && !rst_ok { hx_click_trigger(doc, eff_hit) } else { false }
                let def_ok = if !dis_click && !pop_handled && doc.is_attached(eff_hit) { apply_click_defaults(doc, eff_hit) } else { false }
                let dlg_ok = if !dis_click && !pop_handled && doc.is_attached(eff_hit) { handle_dialog_action(doc, eff_hit) } else { false }
                let chg_hx = if def_ok && doc.is_attached(eff_hit) { hx_event_trigger(doc, eff_hit, "change") } else { false }
                if hx_ok || def_ok || chg_hx || dlg_ok || lbl_t >= 0 || pop_chg || rst_ok {
                  dirty = true
                  if hx_ok {
                    hovered = -1
                    active = -1
                    focused = -1
                  }
                  publish_dom_text(doc)
                  publish_dom_values(doc)
                  publish_dom_outline(doc)
                }
              }
              }
                      } else if ev.kind == EV_SCROLL {
            if scroll_wheel_at(doc, last_styles, last_layout, ev.x.to_int(), ev.y.to_int(), ev.dy) {
              dirty = true
              // Scroll changes the layout→hit-test mapping (scroll offsets): stop draining the rest
              // of the event queue so the outer loop re-layouts BEFORE the next pointer event is
              // hit-tested (otherwise a scroll + click arriving in the same batch would use stale
              // pre-scroll layout; reproduced as a CI-only flake in interaction e2e).
              stop_drain = true
              log_str("scroll: wheel dy=" + ev.dy.to_int().to_string())
            }
          } else if ev.kind == EV_INPUT_SET {
            if handle_input_set_event(doc, ev.text) {
              dirty = true
              publish_dom_text(doc)
              publish_dom_values(doc)
              publish_dom_outline(doc)
            }
          } else if ev.kind == EV_IME {
            let mode = ev.key
            if ime_handle_event(doc, focused, mode, ev.text) {
              dirty = true
              publish_dom_text(doc)
              publish_dom_values(doc)
            } else {
              dirty = true
            }
          } else if ev.kind == EV_KEY_DOWN || ev.kind == EV_TEXT {
            let pop_changed : Ref[Int] = { val: -1 }
            if ev.kind == EV_KEY_DOWN && ev.key == 1 && handle_popover_escape(doc) {
              dirty = true
              publish_dom_values(doc)
              publish_dom_text(doc)
            }
            if ev.kind == EV_KEY_DOWN && handle_select_popup_key(doc, ev.key, pop_changed) {
              if pop_changed.val >= 0 {
                focused = pop_changed.val
                let _ = hx_event_trigger(doc, pop_changed.val, "change")
              }
              dirty = true
              publish_dom_values(doc)
              publish_dom_text(doc)
            } else if ev.kind == EV_KEY_DOWN && ((ev.mods & 8) != 0 || (ev.mods & 2) != 0) && ev.text.to_lower() == "x" {
              let ftag_cx = if focused >= 0 && doc.is_attached(focused) { doc.tag(focused) } else { "" }
              if ftag_cx == "input" || ftag_cx == "textarea" {
                let (nv, np, cut_ok) = cut_input_selection(doc, focused)
                if cut_ok {
                  if ftag_cx == "input" { doc.set_attr(focused, "value", nv) } else { for k in doc.children(focused) { doc.remove_subtree(k) }; doc.append_text(focused, nv) }
                  text_cursor_pos.val = np
                  text_cursor_node.val = focused
                  dirty = true
                  publish_dom_values(doc)
                }
              }
            } else if ev.kind == EV_KEY_DOWN && ((ev.mods & 8) != 0 || (ev.mods & 2) != 0) && ev.text.to_lower() == "c" {
              if input_sel_active_for(focused) && focused >= 0 && doc.is_attached(focused) {
                let v = field_text_of(doc, focused)
                selected_text_cache.val = slice_codepoints(v, in_sel_a.val, in_sel_b.val)
              }
              let _ = try_copy_selection_to_clipboard()
            } else if ev.kind == EV_KEY_DOWN && ((ev.mods & 8) != 0 || (ev.mods & 2) != 0) && ev.text.to_lower() == "v" {
              let ftag_pv = if focused >= 0 && doc.is_attached(focused) { doc.tag(focused) } else { "" }
              if ftag_pv == "input" || ftag_pv == "textarea" {
                let clip_txt = get_clipboard_text()
                if clip_txt != "" {
                  let cur_v = field_text_of(doc, focused)
                  let (nv0, np0) = input_insert_with_sel(doc, focused, cur_v, text_cursor_pos.val, clip_txt)
                  let nv = apply_maxlength(doc, focused, nv0)
                  if ftag_pv == "input" { doc.set_attr(focused, "value", nv) } else { for k in doc.children(focused) { doc.remove_subtree(k) }; doc.append_text(focused, nv) }
                  text_cursor_pos.val = np0.min(@text.text_char_count(nv))
                  text_cursor_node.val = focused
                  dirty = true
                  publish_dom_values(doc)
                }
              }
            } else if ev.kind == EV_KEY_DOWN && ((ev.mods & 8) != 0 || (ev.mods & 2) != 0) && ev.text.to_lower() == "a" {
              let ftag_ca = if focused >= 0 && doc.is_attached(focused) { doc.tag(focused) } else { "" }
              if ftag_ca == "input" || ftag_ca == "textarea" {
                select_input_range(focused, 0, @text.text_char_count(field_text_of(doc, focused)))
              } else {
                clear_input_selection()
                select_all_document_text(last_layout)
              }
              dirty = true
            } else if ev.kind == EV_KEY_DOWN && ev.key == KEY_TAB {
              focused = focus_next(doc, last_styles, focused, (ev.mods & 1) != 0)
              dirty = true
              log_str("focus: tab -> " + (if focused >= 0 { attr_str(doc, focused, "id") } else { "none" }))
            } else if ev.kind == EV_KEY_DOWN && ev.key == KEY_RETURN && focused >= 0 && doc.is_attached(focused) && !is_disabled_control(doc, focused) {
              let ftag = doc.tag(focused)
              if ftag == "input" || ftag == "select" || ftag == "button" {
                let bad = first_invalid_required(doc, focused)
                if bad >= 0 {
                  focused = bad
                  dirty = true
                  log_str("form: validation failed required id=" + attr_str(doc, bad, "id"))
                  rc = event_next(evbuf, 512, 0)
                  continue
                }
                let sub_carrier = find_form_submit_carrier(doc, focused)
                let s_ok = if sub_carrier >= 0 { hx_perform_submit(doc, sub_carrier, from_node=focused) } else { false }
                if s_ok {
                  publish_dom_text(doc)
                  publish_dom_values(doc)
                  publish_dom_outline(doc)
                }
                dirty = true
                log_str("form: enter submit focused=" + attr_str(doc, focused, "id") + " hx=" + s_ok.to_string())
              }
            } else if ev.kind == EV_KEY_DOWN && ev.key == KEY_SPACE && focused >= 0 && doc.is_attached(focused) && !is_disabled_control(doc, focused) {
              if apply_click_defaults(doc, focused) { dirty = true; publish_dom_text(doc); publish_dom_values(doc) }
            }
            // 输入控件键入：可打印键（EV_KEY_DOWN 带 text）/EV_TEXT 追加；Backspace 删末字符。
            if focused >= 0 && doc.is_attached(focused) {
              let tag = doc.tag(focused)
              if tag == "input" || tag == "textarea" {
                let val = field_text_of(doc, focused)
                if text_cursor_node.val != focused {
                  text_cursor_node.val = focused
                  text_cursor_pos.val = @text.text_char_count(val)
                }
                if ime_marked_text.val != "" { ime_marked_text.val = "" }
                let mut new_val = val
                let n_chars = @text.text_char_count(val)
                if (ev.kind == EV_TEXT || ev.text != "") && (ev.mods & 10) == 0 {
                  let (nv, np) = input_insert_with_sel(doc, focused, val, text_cursor_pos.val, ev.text)
                  new_val = apply_maxlength(doc, focused, nv)
                  text_cursor_pos.val = (np.min(@text.text_char_count(new_val))).max(0)
                } else if ev.key == 4 {
                  let (sv, sp, del_s) = input_delete_with_sel(focused, val)
                  let (nv, np) = if del_s { (sv, sp) } else { @text.edit_backspace(val, text_cursor_pos.val) }
                  new_val = nv
                  text_cursor_pos.val = np
                } else if ev.key == 5 {
                  let (sv, sp, del_s) = input_delete_with_sel(focused, val)
                  let (nv, np) = if del_s { (sv, sp) } else { @text.edit_delete(val, text_cursor_pos.val) }
                  new_val = nv
                  text_cursor_pos.val = np
                } else if ev.key == 6 || ev.key == 7 || ev.key == 10 || ev.key == 11 {
                  let shift_on = (ev.mods & 1) != 0
                  if shift_on {
                    if !input_sel_active_for(focused) { in_sel_anchor.val = text_cursor_pos.val }
                    text_cursor_pos.val = if ev.key == 6 { @text.edit_left(text_cursor_pos.val) } else if ev.key == 7 { @text.edit_right(text_cursor_pos.val, n_chars) } else if ev.key == 10 { 0 } else { n_chars }
                    let aa = in_sel_anchor.val.min(text_cursor_pos.val)
                    let bb = in_sel_anchor.val.max(text_cursor_pos.val)
                    if bb > aa { select_input_range(focused, aa, bb) } else { clear_input_selection() }
                  } else {
                    clear_input_selection()
                    text_cursor_pos.val = if ev.key == 6 { @text.edit_left(text_cursor_pos.val) } else if ev.key == 7 { @text.edit_right(text_cursor_pos.val, n_chars) } else if ev.key == 10 { 0 } else { n_chars }
                  }
                }
                if new_val != val { dirty = true; invalid_nodes.remove(focused); invalid_msgs.remove(focused); clear_select_popup() } else if ev.kind == EV_KEY_DOWN && (ev.key >= 6 && ev.key <= 11) { dirty = true }
                if tag == "input" {
                  doc.set_attr(focused, "value", new_val)
                } else {
                  for k in doc.children(focused) {
                    doc.remove_subtree(k)
                  }
                  doc.append_text(focused, new_val)
                }
                log_str("input: value=" + new_val)
                log_str("input-cursor: pos=" + text_cursor_pos.val.to_string())
                publish_dom_values(doc)
                dirty = true
                if new_val != val && hx_event_trigger(doc, focused, "input") {
                  dirty = true
                  publish_dom_text(doc)
                  publish_dom_values(doc)
                }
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
                  if hx_event_trigger(doc, focused, "change") {
                    publish_dom_text(doc)
                    publish_dom_values(doc)
                  }
                  dirty = true
                }
              }
            }
          }
        }
        None => ()
      }
      if stop_drain { break }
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
  if full_frame_samples.length() > 0 {
    full_frame_samples.sort()
    let p50 = full_frame_samples[full_frame_samples.length() / 2]
    let p95_idx = (full_frame_samples.length() * 95 / 100).min(full_frame_samples.length() - 1)
    log_str("fullframe: samples=" + full_frame_samples.length().to_string() + " p50_ms=" + p50.to_string() + " p95_ms=" + full_frame_samples[p95_idx].to_string() + " style_reuses=" + pipe_cache.val.hits_style.to_string() + " layout_reuses=" + pipe_cache.val.hits_layout.to_string())
  }
  log_str(drawable_stats_log() + " html3d_tex_renders=" + html3d_tex_renders.val.to_string() + " panels=" + html3d_panels.length().to_string() + " multi_meshes=" + scene3d_multi_entries.val.length().to_string())
  log_str("present rc=" + last_present_rc.to_string() + " elapsed_ms=" + (t1 - t0).to_string())
}
