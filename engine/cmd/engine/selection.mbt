// selection.mbt — 普通文本拖拽选区、半透明高亮绘制与 Cmd/Ctrl+C 复制到剪贴板。

let sel_dragging : Ref[Bool] = { val: false }
let sel_drag_moved : Ref[Bool] = { val: false }
let sel_down_px : Ref[(Int, Int)] = { val: (0, 0) }
/// 选区逻辑位置：(text_run 数组下标, 码点偏移)。
let sel_start_pos : Ref[(Int, Int)] = { val: (-1, 0) }
let sel_end_pos : Ref[(Int, Int)] = { val: (-1, 0) }
let selected_text_cache : Ref[String] = { val: "" }

fn clear_text_selection() -> Unit {
  sel_start_pos.val = (-1, 0)
  sel_end_pos.val = (-1, 0)
  selected_text_cache.val = ""
  sel_dragging.val = false
  sel_drag_moved.val = false
}

fn pos_leq(a : (Int, Int), b : (Int, Int)) -> Bool {
  if a.0 != b.0 { return a.0 < b.0 }
  a.1 <= b.1
}

fn slice_codepoints(s : String, start : Int, end : Int) -> String {
  let chars = s.to_array()
  let a = start.max(0).min(chars.length())
  let b = end.max(a).min(chars.length())
  let sb = StringBuilder()
  for i in a..<b { sb.write_char(chars[i]) }
  sb.to_string()
}

/// 计算 run 文本前 char_idx 个码点对应的像素宽度。
fn run_prefix_width(text : String, char_idx : Int) -> Int {
  if char_idx <= 0 { return 0 }
  let sub = slice_codepoints(text, 0, char_idx)
  let st = @layout.StyleView::default()
  // Use shared text measure pipeline (measure_text_styled uses default style or active styles)
  let m = measure_text_styled(sub, st)
  m.width
}

fn run_char_count(s : String) -> Int {
  s.to_array().length()
}

/// 由屏幕像素坐标找最近的文本位置 (run_idx, char_offset)。
fn pixel_to_text_pos(layout : @layout.Layout, px : Int, py : Int) -> (Int, Int) {
  let mut best_run = -1
  let mut best_dist = 2147483647
  let mut best_x_pen = 0
  for i, r in layout.text_runs {
    if r.text == "" { continue }
    let top = r.y
    let bot = r.y + r.height
    let dy = if py < top { top - py } else if py > bot { py - bot } else { 0 }
    // Prefer runs on the same vertical line, then nearest horizontally.
    let dx = if px < r.x { r.x - px } else if px > r.x + r.width { px - (r.x + r.width) } else { 0 }
    let dist = dy * 100 + dx
    if dist < best_dist {
      best_dist = dist
      best_run = i
      best_x_pen = px - r.x
    }
  }
  if best_run < 0 { return (-1, 0) }
  let r = layout.text_runs[best_run]
  let chars = r.text.to_array()
  // Binary-like linear scan over prefix widths (runs are short; O(n) simple & exact).
  let st = @layout.StyleView::default()
  let mut best_off = chars.length()
  let mut min_diff = 2147483647
  for k in 0..<=chars.length() {
    let sb = StringBuilder()
    for j in 0..<k { sb.write_char(chars[j]) }
    let m = measure_text_styled(sb.to_string(), st)
    let diff = (m.width - best_x_pen).abs()
    if diff < min_diff { min_diff = diff; best_off = k }
  }
  (best_run, best_off)
}

fn update_selection_text(layout : @layout.Layout) -> Unit {
  let a = sel_start_pos.val
  let b = sel_end_pos.val
  if a.0 < 0 || b.0 < 0 || (a == b) {
    selected_text_cache.val = ""
    return
  }
  let (lo, hi) = if pos_leq(a, b) { (a, b) } else { (b, a) }
  let sb = StringBuilder()
  let mut prev_idx = -1
  for i in 0..<layout.text_runs.length() {
    if i < lo.0 || i > hi.0 { continue }
    let r = layout.text_runs[i]
    let chars = r.text.to_array()
    let s_off = if i == lo.0 { lo.1.max(0).min(chars.length()) } else { 0 }
    let e_off = if i == hi.0 { hi.1.max(0).min(chars.length()) } else { chars.length() }
    if s_off >= e_off { continue }
    if prev_idx >= 0 {
      let pr = layout.text_runs[prev_idx]
      if pr.y != r.y { sb.write_char('\n') }
    }
    for k in s_off..<e_off { sb.write_char(chars[k]) }
    prev_idx = i
  }
  selected_text_cache.val = sb.to_string()
}

/// 在 paint_document 最后、文本绘制之后叠画半透明选区高亮矩形（文字透过 alpha 仍清晰可读）。
fn draw_selection_overlay(doc : @dom.Document, layout : @layout.Layout, canvas : @render.Canvas) -> Unit {
  let _ = doc
  let a = sel_start_pos.val
  let b = sel_end_pos.val
  if a.0 < 0 || b.0 < 0 || a == b { return }
  let (lo, hi) = if pos_leq(a, b) { (a, b) } else { (b, a) }
  let st = @layout.StyleView::default()
  let col = @render.rgba(55, 125, 255, 115)
  for i in lo.0..<=hi.0.min(layout.text_runs.length() - 1) {
    if i < 0 { continue }
    let r = layout.text_runs[i]
    let chars = r.text.to_array()
    let n = chars.length()
    let s_off = if i == lo.0 { lo.1.max(0).min(n) } else { 0 }
    let e_off = if i == hi.0 { hi.1.max(0).min(n) } else { n }
    if e_off <= s_off { continue }
    let x0 = r.x + run_width_with_st(slice_codepoints(r.text, 0, s_off), st)
    let x1 = r.x + run_width_with_st(slice_codepoints(r.text, 0, e_off), st)
    if x1 > x0 {
      canvas.fill_rect(x0, r.y, x1 - x0, r.height, col)
    }
  }
}

fn run_width_with_st(s : String, st : @layout.StyleView) -> Int {
  if s == "" { return 0 }
  measure_text_styled(s, st).width
}

/// 尝试通过 Cmd+C / Ctrl+C 复制当前选中文本到剪贴板（返回 true 表示已发送剪贴板写入请求）。
fn try_copy_selection_to_clipboard() -> Bool {
  let txt = selected_text_cache.val
  if txt == "" { return false }
  let body = "value=" + @hx.url_encode(txt)
  let ub = to_byte_array("sys://clipboard/set")
  let bb = to_byte_array(body)
  let out : FixedArray[Byte] = FixedArray::make(2048, 0)
  let rc = system_request(ub, ub.length(), bb, bb.length(), out, out.length())
  log_str("clipboard: Cmd+C copy bytes=" + bb.length().to_string() + " rc=" + rc.to_string())
  rc >= 0
}

/// Cmd+A 全选主文档可见文本。
fn select_all_document_text(layout : @layout.Layout) -> Unit {
  if layout.text_runs.is_empty() { return }
  sel_start_pos.val = (0, 0)
  let last = layout.text_runs.length() - 1
  sel_end_pos.val = (last, run_char_count(layout.text_runs[last].text))
  update_selection_text(layout)
  log_str("selection: select-all chars=" + selected_text_cache.val.to_array().length().to_string())
}

let last_plain_click_ms : Ref[Int64] = { val: -100000 }
let last_plain_click_pos : Ref[(Int, Int)] = { val: (-10000, -10000) }

fn is_word_char(ch : Char) -> Bool {
  let c = ch.to_int()
  // Letters, digits, underscore, or non-ASCII (CJK etc.) are word constituents; whitespace/punctuation delimit words.
  if c >= 0x2e80 { return true } // CJK ideographs & fullwidth ranges treated as contiguous word chars
  if c >= 48 && c <= 57 { return true }
  if c >= 65 && c <= 90 { return true }
  if c >= 97 && c <= 122 { return true }
  c == 95
}

/// 处理普通文本区域按下：若为 450ms / 8px 内的第二次点击（双击），选中整词并返回 true。
fn handle_text_mousedown_selection(layout : @layout.Layout, px : Int, py : Int) -> Bool {
  let now = now_ms()
  let (lx, ly) = last_plain_click_pos.val
  let is_double = now - last_plain_click_ms.val >= 0 && now - last_plain_click_ms.val <= 450 &&
    (px - lx).abs() <= 8 && (py - ly).abs() <= 8
  last_plain_click_ms.val = now
  last_plain_click_pos.val = (px, py)
  if is_double {
    let tp = pixel_to_text_pos(layout, px, py)
    if tp.0 >= 0 {
      let r = layout.text_runs[tp.0]
      let chars = r.text.to_array()
      let n = chars.length()
      let center = tp.1.max(0).min(n)
      let mut a = center
      while a > 0 && is_word_char(chars[a - 1]) { a -= 1 }
      let mut b = center
      while b < n && is_word_char(chars[b]) { b += 1 }
      if b > a {
        sel_start_pos.val = (tp.0, a)
        sel_end_pos.val = (tp.0, b)
        sel_dragging.val = false
        sel_drag_moved.val = true // prevent following mouse-up from clearing selection
        update_selection_text(layout)
        last_plain_click_ms.val = -100000 // reset chain after double-click handled
        log_str("selection: double-click word selected")
        return true
      }
    }
  }
  false
}

// ---- 输入框内选区（双击选词、选中替换/删除、Cmd+A 全选输入框） ----

let in_sel_node : Ref[Int] = { val: -1 }
let in_sel_a : Ref[Int] = { val: 0 }
let in_sel_b : Ref[Int] = { val: 0 }
let in_click_ms : Ref[Int64] = { val: -100000 }
let in_click_x : Ref[Int] = { val: -10000 }

fn clear_input_selection() -> Unit {
  in_sel_node.val = -1
  in_sel_a.val = 0
  in_sel_b.val = 0
}

fn input_sel_active_for(node : Int) -> Bool {
  in_sel_node.val == node && node >= 0 && in_sel_b.val > in_sel_a.val
}

fn select_input_range(node : Int, a : Int, b : Int) -> Unit {
  in_sel_node.val = node
  in_sel_a.val = a.max(0)
  in_sel_b.val = b.max(a)
}

/// 处理输入框鼠标按下；返回是否为双击已选词。
fn handle_input_mousedown_select(doc : @dom.Document, node : Int, px : Int, layout : @layout.Layout) -> Bool {
  let now = now_ms()
  let is_double = now - in_click_ms.val >= 0 && now - in_click_ms.val <= 450 && (px - in_click_x.val).abs() <= 8
  in_click_ms.val = now
  in_click_x.val = px
  if !is_double {
    clear_input_selection()
    return false
  }
  in_click_ms.val = -100000
  let val = field_text_of(doc, node)
  let chars = val.to_array()
  let n = chars.length()
  if n == 0 { return false }
  let b_x = match layout.boxes.get(node) { Some(b) => b.x; None => 0 }
  let rel = px - b_x - 6
  let sv = @layout.StyleView::default()
  let cp = cursor_pos_for_x(val, rel, sv)
  let mut a = cp
  while a > 0 && is_word_char(chars[a - 1]) { a -= 1 }
  let mut b = cp
  while b < n && is_word_char(chars[b]) { b += 1 }
  if b > a {
    select_input_range(node, a, b)
    text_cursor_pos.val = b
    log_str("input: double-click selected range [" + a.to_string() + "," + b.to_string() + ")")
    return true
  }
  false
}

/// 替换当前输入框选区并返回 (新文本, 新光标码点位置)；无选区时走普通光标插入。
fn input_insert_with_sel(doc : @dom.Document, node : Int, val : String, cursor_pos : Int, ins : String) -> (String, Int) {
  if input_sel_active_for(node) {
    let n = @text.text_char_count(val)
    let a = in_sel_a.val.max(0).min(n)
    let b = in_sel_b.val.max(a).min(n)
    let pre = slice_codepoints(val, 0, a)
    let suf = slice_codepoints(val, b, n)
    let nv = pre + ins + suf
    clear_input_selection()
    return (nv, a + @text.text_char_count(ins))
  }
  @text.edit_insert(val, cursor_pos, ins)
}

/// Backspace/Delete 删除选区；返回 (新文本, 新光标位置, 是否删除了选区)。
fn input_delete_with_sel(node : Int, val : String) -> (String, Int, Bool) {
  if input_sel_active_for(node) {
    let n = @text.text_char_count(val)
    let a = in_sel_a.val.max(0).min(n)
    let b = in_sel_b.val.max(a).min(n)
    let nv = slice_codepoints(val, 0, a) + slice_codepoints(val, b, n)
    clear_input_selection()
    return (nv, a, true)
  }
  (val, 0, false)
}

// ---- 剪切/粘贴与拖拽/Shift 选区 ----

let in_sel_dragging : Ref[Bool] = { val: false }
let in_sel_anchor : Ref[Int] = { val: 0 }

fn unescape_clip_html(s : String) -> String {
  let sb = StringBuilder()
  let arr = s.to_array()
  let mut i = 0
  while i < arr.length() {
    if arr[i] == '&' {
      if i + 3 < arr.length() && arr[i+1] == 'l' && arr[i+2] == 't' && arr[i+3] == ';' {
        sb.write_char('<'); i += 4; continue
      }
      if i + 3 < arr.length() && arr[i+1] == 'g' && arr[i+2] == 't' && arr[i+3] == ';' {
        sb.write_char('>'); i += 4; continue
      }
      if i + 4 < arr.length() && arr[i+1] == 'a' && arr[i+2] == 'm' && arr[i+3] == 'p' && arr[i+4] == ';' {
        sb.write_char('&'); i += 5; continue
      }
    }
    sb.write_char(arr[i])
    i += 1
  }
  sb.to_string()
}

/// 通过 sys://clipboard/get 读取当前剪贴板纯文本（失败或无权限返回空串）。
fn get_clipboard_text() -> String {
  let ub = to_byte_array("sys://clipboard/get")
  let bb : FixedArray[Byte] = FixedArray::make(1, 0)
  let out : FixedArray[Byte] = FixedArray::make(16384, 0)
  let rc = system_request(ub, ub.length(), bb, 0, out, out.length())
  if rc <= 0 { return "" }
  let full = bytes_to_string(Bytes::from_array(out[0:rc]))
  let open_tag = "<div id=\"clip\">"
  match full.find(open_tag) {
    Some(idx) => {
      let inner = full[idx + open_tag.length():]
      let end_idx = inner.find("</div>")
      let raw = match end_idx { Some(e) => inner[0:e].to_string(); None => inner.to_string() }
      unescape_clip_html(raw)
    }
    None => ""
  }
}

fn write_clipboard_text(txt : String) -> Bool {
  let body = "value=" + @hx.url_encode(txt)
  let ub = to_byte_array("sys://clipboard/set")
  let bb = to_byte_array(body)
  let out : FixedArray[Byte] = FixedArray::make(1024, 0)
  system_request(ub, ub.length(), bb, bb.length(), out, out.length()) >= 0
}

/// 剪切：仅对输入框有效（选中内容写入剪贴板并删除选区）；返回新值与新光标位置（无选区返回 false）。
fn cut_input_selection(doc : @dom.Document, node : Int) -> (String, Int, Bool) {
  if !input_sel_active_for(node) { return ("", 0, false) }
  let val = field_text_of(doc, node)
  let n = @text.text_char_count(val)
  let a = in_sel_a.val.max(0).min(n)
  let b = in_sel_b.val.max(a).min(n)
  let sub = slice_codepoints(val, a, b)
  if !write_clipboard_text(sub) { return ("", 0, false) }
  let (nv, np, _) = input_delete_with_sel(node, val)
  (nv, np, true)
}

fn input_index_for_px(doc : @dom.Document, node : Int, px : Int, layout : @layout.Layout) -> Int {
  let val = field_text_of(doc, node)
  let b_x = match layout.boxes.get(node) { Some(b) => b.x; None => 0 }
  let sv = @layout.StyleView::default()
  cursor_pos_for_x(val, px - b_x - 6, sv).max(0).min(@text.text_char_count(val))
}
