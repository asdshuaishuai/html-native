// runtime.mbt — M1 运行时辅助：manifest → 窗口、命中、样式/布局/绘制、光标、动画检测。

fn mget(m : @html.Manifest, name : String) -> String {
  match m.get(name) {
    Some(v) => v
    None => ""
  }
}

fn to_byte_array(s : String) -> FixedArray[Byte] {
  let b = @utf8.encode(s)
  let arr : FixedArray[Byte] = FixedArray::make(b.length(), 0)
  for i = 0; i < b.length(); i = i + 1 {
    arr[i] = b[i]
  }
  arr
}

fn truthy_default(s : String, fallback : Bool) -> Bool {
  if s == "" {
    fallback
  } else {
    s != "false" && s != "0"
  }
}

// 读取 s[i..] 的十进制整数（可带负号），返回 (值, 下一位置)。失败返回 (fallback, i)。
fn parse_i_at(s : String, i : Int, fallback : Int) -> (Int, Int) {
  let n = s.length()
  let mut j = i
  while j < n && (s[j].to_int() == 32 || s[j].to_int() == 9) {
    j += 1
  }
  let mut neg = false
  if j < n && s[j].to_int() == 45 {
    neg = true
    j += 1
  }
  let mut val = 0
  let mut any = false
  while j < n {
    let c = s[j].to_int()
    if c >= 48 && c <= 57 {
      val = val * 10 + (c - 48)
      any = true
      j += 1
    } else {
      break
    }
  }
  if !any {
    (fallback, i)
  } else if neg {
    (-val, j)
  } else {
    (val, j)
  }
}

// 解析 manifest 的窗口描述：`WxH` 或 `WxH@x,y`；缺省用 def_w/def_h、自动居中。
fn parse_window_size(s : String, def_w : Int, def_h : Int) -> (Int, Int, Int, Int) {
  let mut w = def_w
  let mut h = def_h
  let mut x = -32768
  let mut y = -32768
  let n = s.length()
  let mut i = 0
  let (wv, j1) = parse_i_at(s, i, def_w)
  w = wv
  i = j1
  if i < n && (s[i].to_int() == 120 || s[i].to_int() == 88) {
    i += 1
    let (hv, j2) = parse_i_at(s, i, def_h)
    h = hv
    i = j2
  }
  if i < n && s[i].to_int() == 64 {
    i += 1
    let (xv, j3) = parse_i_at(s, i, -32768)
    x = xv
    i = j3
    if i < n && s[i].to_int() == 44 {
      i += 1
      let (yv, _j4) = parse_i_at(s, i, -32768)
      y = yv
    }
  }
  (w, h, x, y)
}

// 从 manifest 得到 (title, w, h, flags, x, y)。flags 位见 engine/README.md。
fn window_desc(m : @html.Manifest, def_w : Int, def_h : Int) -> (String, Int, Int, Int, Int, Int) {
  let title0 = mget(m, "hn-title")
  let title = if title0 == "" { "hn" } else { title0 }
  let (w, h, x, y) = parse_window_size(mget(m, "hn-window"), def_w, def_h)
  let frameless = truthy_default(mget(m, "hn-frameless"), true)
  let transparent = truthy_default(mget(m, "hn-transparent"), false)
  let click = truthy_default(mget(m, "hn-click-through"), false)
  let draggable = truthy_default(mget(m, "hn-draggable"), true)
  let shadow = truthy_default(mget(m, "hn-shadow"), true)
  let level = mget(m, "hn-level")
  let always_top = level == "floating" || level == "desktop"
  let mut flags = 0
  if frameless { flags = flags | 0x1 }
  if transparent { flags = flags | 0x2 }
  if click { flags = flags | 0x4 }
  if always_top { flags = flags | 0x8 }
  if !shadow { flags = flags | 0x10 }
  if draggable { flags = flags | 0x20 }
  let surf = mget(m, "hn-surface")
  if surf == "popup" || surf == "layer" { flags = flags | 0x40 }
  let pres = mget(m, "hn-presence")
  if pres == "app" || (surf == "window" && pres != "ghost") { flags = flags | 0x80 }
  let activate_meta = mget(m, "hn-activate")
  if truthy_default(mget(m, "hn-glass"), false) {
    flags = flags | 0x200 | 0x2 | 0x1
    let gm = mget(m, "hn-glass-material")
    let mi = if gm == "sidebar" { 1 } else if gm == "hud" { 2 } else if gm == "under-window" { 3 } else { 0 }
    flags = flags | (mi << 12)
    // 无感出现：玻璃窗默认 NSPanel 非激活形态——不激活 App、不抢键盘焦点、不动鼠标指针，
    // 只 orderFrontRegardless 浮在桌面上；需要交互输入焦点时显式声明 hn-activate="1"。
    if !truthy_default(activate_meta, false) { flags = flags | 0x40 }
  }
  if activate_meta == "0" { flags = flags | 0x40 }
  if mget(m, "hn-reveal") == "none" { flags = flags | 0x100 }
  (title, w, h, flags, x, y)
}

fn style_has_animation(doc : @dom.Document, id : Int) -> Bool? {
  let _ = doc
  let _ = id
  None
}

fn styles_have_animation(styles : @style.ComputedStyles) -> Bool {
  let mut i = 0
  while i < styles.node_count {
    match styles.get(i) {
      Some(cs) => if cs.animations.length() > 0 || cs.transitions.length() > 0 { return true }
      None => ()
    }
    i += 1
  }
  false
}

fn doc_has_animation(doc : @dom.Document) -> Bool {
  for id in doc.elements() {
    if doc.has_attr(id, "hn-spin") || doc.has_attr(id, "hn-spin-x") || doc.has_attr(id, "hn-wave-speed") {
      return true
    }
    match style_has_animation(doc, id) {
      Some(true) => return true
      _ => ()
    }
    if doc.tag(id) == "img" {
      if doc.has_attr(id, "hn-gif") {
        return true
      }
      match doc.get_attr(id, "src") {
        Some(v) => if v.to_lower().ends_with(".gif") { return true }
        None => ()
      }
    }
  }
  false
}

fn node_overflow_hidden(styles : @style.ComputedStyles, id : Int) -> Bool {
  match styles.get(id) {
    Some(cs) => {
      let o = cs.overflow.to_string()
      o == "hidden" || o == "clip" || o == "scroll" || o == "auto"
    }
    None => false
  }
}

fn hit_at(
  doc : @dom.Document,
  layout : @layout.Layout,
  styles : @style.ComputedStyles,
  x : Int,
  y : Int,
) -> Int {
  // M4：带 CSS transform 的元素按变换后的四边形优先命中（逆 DOM 序 = 后绘制在上）。
  let els = doc.elements()
  let mut i = els.length() - 1
  while i >= 0 {
    let id = els[i]
    match styles.get(id) {
      Some(cs) =>
        if cs.transform.length() > 0 {
          let tag = doc.tag(id)
          if tag != "hn-mesh" && tag != "hn-scene" {
            match layout.boxes.get(id) {
              Some(b) =>
                if b.w > 0 && b.h > 0 {
                  let vw = layout.viewport_w
                  let vh = layout.viewport_h
                  let (tf, own_persp) = transform_matrix_of(cs, vw, vh)
                  let mut persp = own_persp
                  let mut pox = Float::from_int(b.x + b.w / 2)
                  let mut poy = Float::from_int(b.y + b.h / 2)
                  if persp <= 0.0 {
                    let pid = doc.parent(id)
                    match styles.get(pid) {
                      Some(pcs) =>
                        if pcs.perspective > 0.5 {
                          persp = Float::from_double(pcs.perspective)
                          match layout.boxes.get(pid) {
                            Some(pb) => {
                              pox = Float::from_int(pb.x + pb.w / 2)
                              poy = Float::from_int(pb.y + pb.h / 2)
                            }
                            None => ()
                          }
                        }
                      None => ()
                    }
                  }
                  let (ox, oy) = transform_origin_px(cs, b.w, b.h, vw, vh)
                  let oz = transform_origin_z_px(cs, b.w, b.h)
                  let m = @scene.css_layer_matrix_z(
                    Float::from_int(b.x),
                    Float::from_int(b.y),
                    Float::from_int(b.w),
                    Float::from_int(b.h),
                    tf,
                    persp,
                    pox,
                    poy,
                    ox,
                    oy,
                    oz,
                  )
                  if @scene.css_hit_test(m, Float::from_int(b.w), Float::from_int(b.h), Float::from_int(x), Float::from_int(y)) {
                    return id
                  }
                }
              None => ()
            }
          }
        }
      None => ()
    }
    i -= 1
  }
  if scene3d_multi_entries.val.length() > 0 {
    let hm = hit_test_scene3d_multi(doc, styles, x, y)
    if hm >= 0 { return hm }
  }
  if html3d_panels.length() > 0 {
    let h3 = hit_test_html3d(doc, styles, x, y)
    if h3 >= 0 { return h3 }
  }
  let base_hit = @layout.hit_test(doc, layout, x, y, fn(id : Int) -> Bool { node_overflow_hidden(styles, id) })
  if drawable_placed.length() > 0 {
    drawable_route_hit(doc, x, y, base_hit)
  } else {
    base_hit
  }
}

/// 原生 disabled：控件自身带 disabled 属性，或位于带 disabled 属性的 <fieldset> 内。
fn is_disabled_control(doc : @dom.Document, id : Int) -> Bool {
  let mut cur = id
  while cur >= 0 && doc.is_element(cur) {
    if doc.has_attr(cur, "disabled") { return true }
    if cur != id && doc.tag(cur) != "fieldset" { return false }
    cur = doc.parent(cur)
  }
  false
}

/// 命中元素（含其子元素）所属的可交互表单祖先是否 disabled（用于拦截点击/弹层）。
fn disabled_interactive_ancestor(doc : @dom.Document, hit : Int) -> Bool {
  let mut cur = hit
  while cur >= 0 && doc.is_element(cur) {
    let t = doc.tag(cur)
    if t == "button" || t == "input" || t == "select" || t == "textarea" || t == "label" {
      return is_disabled_control(doc, cur)
    }
    cur = doc.parent(cur)
  }
  false
}

fn is_focusable(doc : @dom.Document, id : Int) -> Bool {
  if id < 0 || !doc.is_element(id) || is_disabled_control(doc, id) {
    return false
  }
  let t = doc.tag(id)
  if t == "input" || t == "textarea" || t == "select" || t == "button" || t == "a" || t == "summary" {
    return true
  }
  doc.has_attr(id, "tabindex")
}

fn cursor_kind_of(styles : @style.ComputedStyles, id : Int) -> Int {
  if id < 0 {
    return 0
  }
  match styles.get(id) {
    Some(cs) => {
      if cs.cursor == "pointer" {
        1
      } else if cs.cursor == "text" {
        2
      } else {
        0
      }
    }
    None => 0
  }
}

// 计算样式 → 布局 → 绘制；返回 (styles, layout) 供命中/光标使用。
let perf_log : Ref[Bool] = { val: false }

fn compute_and_paint(
  doc : @dom.Document,
  images : Map[String, @render.Image],
  canvas : @render.Canvas,
  w : Int,
  h : Int,
  hovered : Int,
  active : Int,
  focused : Int,
  anim_ms : Int64,
  use_cache : Bool,
  external_css : Array[String],
) -> (@style.ComputedStyles, @layout.Layout) {
  compute_and_paint_cached(doc, images, canvas, w, h, hovered, active, focused, anim_ms, use_cache, external_css)
}
