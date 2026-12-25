// select_popup.mbt — <select> 原生下拉弹层（无 JS，纯引擎内绘制与命中）。

let sel_open_node : Ref[Int] = { val: -1 }
let sel_open_hl : Ref[Int] = { val: 0 }
/// 最近一帧绘制出的下拉列表矩形 (x, y, w, h)；关闭时为 (0,0,0,0)。
let sel_popup_rect : Ref[(Int, Int, Int, Int)] = { val: (0, 0, 0, 0) }
const SEL_POPUP_ROW_H : Int = 26

fn sel_options_of(doc : @dom.Document, sel : Int) -> Array[Int] {
  let opts : Array[Int] = []
  if sel < 0 { return opts }
  for k in doc.element_children(sel) {
    if doc.tag(k) == "option" { opts.push(k) }
  }
  opts
}

fn closest_select_node(doc : @dom.Document, hit : Int) -> Int {
  let mut cur = hit
  while cur >= 0 && doc.is_element(cur) {
    if doc.tag(cur) == "select" { return cur }
    cur = doc.parent(cur)
  }
  -1
}

fn selected_idx_of(doc : @dom.Document, opts : Array[Int]) -> Int {
  for i, o in opts {
    if doc.has_attr(o, "selected") { return i }
  }
  0
}

fn set_selected_option(doc : @dom.Document, sel : Int, opts : Array[Int], idx : Int) -> Unit {
  if opts.length() == 0 { return }
  let i = idx.max(0).min(opts.length() - 1)
  for j, o in opts {
    if j == i { doc.set_attr(o, "selected", "") } else { doc.remove_attr(o, "selected") }
  }
  log_str("select: selected index=" + i.to_string())
}

/// 绘制下拉弹层（在 paint_document 末尾、所有普通内容之上调用，形成层叠浮层）。
fn paint_select_popup(doc : @dom.Document, styles : @style.ComputedStyles, layout : @layout.Layout, canvas : @render.Canvas, vw : Int, vh : Int) -> Unit {
  let sel = sel_open_node.val
  if sel < 0 || !doc.is_attached(sel) {
    sel_popup_rect.val = (0, 0, 0, 0)
    return
  }
  let opts = sel_options_of(doc, sel)
  if opts.length() == 0 {
    sel_open_node.val = -1
    sel_popup_rect.val = (0, 0, 0, 0)
    return
  }
  let b = match layout.boxes.get(sel) {
    Some(v) => v
    None => { sel_popup_rect.val = (0, 0, 0, 0); return }
  }
  let nshow = opts.length().min(8)
  let pw = b.w.max(140)
  let ph = nshow * SEL_POPUP_ROW_H
  // Default below the select; flip above when overflowing viewport bottom.
  let mut py0 = b.y + b.h
  if py0 + ph > vh && b.y - ph >= 0 { py0 = b.y - ph }
  let px0 = b.x.min((vw - pw).max(0))
  sel_popup_rect.val = (px0, py0, pw, ph)

  let fxf = Float::from_int(px0)
  let fyf = Float::from_int(py0)
  canvas.fill_round_rect(fxf + 2.0, fyf + 3.0, Float::from_int(pw), Float::from_int(ph), 6.0, @render.rgba(0, 0, 0, 90))
  canvas.fill_round_rect(fxf, fyf, Float::from_int(pw), Float::from_int(ph), 6.0, @render.rgba(28, 36, 56, 250))
  canvas.stroke_round_rect(fxf, fyf, Float::from_int(pw), Float::from_int(ph), 6.0, 1.0, @render.rgba(92, 124, 250, 255))

  let cs = match styles.get(sel) { Some(c) => c; None => return }
  let sel_idx = selected_idx_of(doc, opts)
  canvas.push_clip(px0, py0, pw, ph)
  for i in 0..<nshow {
    let ry = py0 + i * SEL_POPUP_ROW_H
    if i == sel_open_hl.val {
      canvas.fill_rect(px0 + 2, ry + 1, pw - 4, SEL_POPUP_ROW_H - 2, @render.rgba(59, 91, 253, 180))
    }
    let label = doc.text_content(opts[i]).trim().to_owned()
    draw_text_run(canvas, label, px0 + 10, ry + 18, cs)
    if i == sel_idx {
      draw_text(canvas, px0 + pw - 20, ry + 16, "✓", @render.rgba(124, 245, 181, 255), 1)
    }
  }
  canvas.pop_clip()
}

fn clear_select_popup() -> Unit {
  sel_open_node.val = -1
  sel_popup_rect.val = (0, 0, 0, 0)
}

/// 鼠标移动时更新弹层悬停高亮；返回是否引起变化。
fn select_popup_mouse_move(py : Int) -> Bool {
  if sel_open_node.val < 0 { return false }
  let (_, ry, _, _) = sel_popup_rect.val
  if ry == 0 && sel_popup_rect.val.3 == 0 { return false }
  let idx = (py - ry) / SEL_POPUP_ROW_H
  if idx >= 0 && idx < 8 && idx != sel_open_hl.val {
    sel_open_hl.val = idx
    return true
  }
  false
}

/// 点击路由结果：
/// handled=true 表示本次鼠标抬起已被弹层/select 消费（不触发底层普通 hx_click）。
/// changed_sel >= 0 表示已改变选中项，需触发 change hx。
struct PopupClickResult {
  handled : Bool
  changed_sel : Int
}

fn handle_select_popup_click(doc : @dom.Document, hit : Int, px : Int, py : Int) -> PopupClickResult {
  let open_sel = sel_open_node.val
  if open_sel >= 0 {
    let (rx, ry, rw, rh) = sel_popup_rect.val
    if rw > 0 && px >= rx && px < rx + rw && py >= ry && py < ry + rh {
      let opts = sel_options_of(doc, open_sel)
      let idx = (py - ry) / SEL_POPUP_ROW_H
      clear_select_popup()
      if idx >= 0 && idx < opts.length() {
        set_selected_option(doc, open_sel, opts, idx)
        return { handled: true, changed_sel: open_sel }
      }
      return { handled: true, changed_sel: -1 }
    }
  }
  let clicked_sel = closest_select_node(doc, hit)
  if clicked_sel >= 0 {
    if clicked_sel == open_sel {
      clear_select_popup()
    } else {
      sel_open_node.val = clicked_sel
      sel_open_hl.val = selected_idx_of(doc, sel_options_of(doc, clicked_sel))
      sel_popup_rect.val = (1, 0, 0, 0) // non-zero marker until paint computes real rect
    }
    return { handled: true, changed_sel: -1 }
  }
  if open_sel >= 0 {
    clear_select_popup()
    return { handled: true, changed_sel: -1 }
  }
  { handled: false, changed_sel: -1 }
}

/// 下拉键盘控制：返回 true 表示已消费按键。
/// 返回后若有选中变更通过 out_changed 输出 select 节点 id。
fn handle_select_popup_key(doc : @dom.Document, key : Int, out_changed : Ref[Int]) -> Bool {
  if sel_open_node.val < 0 { return false }
  if key == 1 { // Escape
    clear_select_popup()
    return true
  }
  if key == 8 || key == 9 { // Up / Down
    let opts = sel_options_of(doc, sel_open_node.val)
    let n = opts.length()
    if n > 0 {
      sel_open_hl.val = if key == 9 { (sel_open_hl.val + 1) % n } else { (sel_open_hl.val + n - 1) % n }
    }
    return true
  }
  if key == 2 { // Enter -> confirm highlight
    let sel = sel_open_node.val
    let opts = sel_options_of(doc, sel)
    clear_select_popup()
    if opts.length() > 0 {
      set_selected_option(doc, sel, opts, sel_open_hl.val)
      out_changed.val = sel
    }
    return true
  }
  false
}
