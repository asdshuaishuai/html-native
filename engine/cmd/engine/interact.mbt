// interact.mbt — Phase 1 交互默认动作与滚动容器偏移。
//
// 浏览器同序精神（无 JS）：点击先走既有 hx_click_trigger（在 main.mbt 中按需编排），
// 未被 hx 消费的原生动作在这里实现：checkbox/radio 切换、summary/details 折叠；
// 键盘支持 Tab/Shift+Tab 焦点环、Enter 提交最近 hx/form 载体、Space 切换聚焦的 checkbox。

const KEY_RETURN : Int = 2
const KEY_TAB : Int = 3
const KEY_BACKSPACE : Int = 4
const KEY_SPACE : Int = 33

let scroll_offsets : Map[Int, (Int, Int)] = Map([])

/// 元素是否是可滚动容器（overflow: scroll | auto | hidden；hidden 允许程序/聚焦滚动，鼠标滚轮只滚 scroll/auto）。
fn scroll_kind(cs : @style.ComputedStyle) -> Int {
  let o = cs.overflow.to_string()
  if o == "scroll" || o == "auto" { return 2 }
  if o == "hidden" || o == "clip" { return 1 }
  0
}

/// 沿命中节点向上找到最近的可滚轮容器（含 scroll/auto，或内容实际超出盒子的 hidden），并滚动它。
/// 返回是否消费了该次滚轮事件。
fn scroll_wheel_at(
  doc : @dom.Document,
  styles : @style.ComputedStyles,
  layout : @layout.Layout,
  px : Int,
  py : Int,
  dy : Double,
) -> Bool {
  let hit = hit_at(doc, layout, styles, px, py)
  // 若命中在 drawable 子树内，改用该快照的布局做容器盒/子高估算，并局部累加滚动偏移。
  let droot = drawable_root_of_node(doc, hit)
  if droot >= 0 {
    match drawable_cache.get(droot) {
      Some(snap) => {
        let mut cur = hit
        while cur >= 0 && subtree_has_ancestor(doc, cur, droot) || cur == droot {
          let cs = match styles.get(cur) { Some(c) => c; None => { cur = doc.parent(cur); continue } }
          if scroll_kind(cs) == 2 {
            match snap.layout.boxes.get(cur) {
              Some(b) => {
                let (_, sy) = match scroll_offsets.get(cur) { Some(v) => v; None => (0, 0) }
                let mut max_bottom = b.y
                for ck in doc.element_children(cur) {
                  match snap.layout.boxes.get(ck) {
                    Some(cb) => if cb.y + cb.h + sy > max_bottom { max_bottom = cb.y + cb.h + sy }
                    None => ()
                  }
                }
                let max_scroll = ((max_bottom - b.y) - b.h).max(0)
                let mut ny = (sy + dy.to_int()).max(0)
                if ny > max_scroll { ny = max_scroll }
                scroll_offsets.set(cur, (0, ny))
                return true
              }
              None => ()
            }
          }
          cur = doc.parent(cur)
        }
      }
      None => ()
    }
  }
  let mut cur = hit
  while cur >= 0 {
    if doc.is_element(cur) {
      let cs = match styles.get(cur) { Some(c) => c; None => { cur = doc.parent(cur); continue } }
      let k = scroll_kind(cs)
      match layout.boxes.get(cur) {
        Some(b) => {
          if k == 2 {
            let (_, sy) = match scroll_offsets.get(cur) { Some(v) => v; None => (0, 0) }
            let mut max_bottom = b.y
            for ck in doc.element_children(cur) {
              match layout.boxes.get(ck) {
                Some(cb) => if cb.y + cb.h + sy > max_bottom { max_bottom = cb.y + cb.h + sy }
                None => ()
              }
            }
            let max_scroll = ((max_bottom - b.y) - b.h).max(0)
            let mut ny = (sy + dy.to_int()).max(0)
            if ny > max_scroll { ny = max_scroll }
            scroll_offsets.set(cur, (0, ny))
            return true
          }
        }
        None => ()
      }
    }
    cur = doc.parent(cur)
  }
  false
}

fn drawable_root_of_node(doc : @dom.Document, node : Int) -> Int {
  if node < 0 { return -1 }
  let mut cur = node
  while cur >= 0 && doc.is_element(cur) {
    let p = doc.parent(cur)
    if p < 0 { return -1 }
    if doc.tag(p) == "canvas" && doc.get_attr(p, "content") == Some("drawable") {
      if doc.has_attr(cur, "drawable") { return cur }
      return -1
    }
    cur = p
  }
  -1
}

/// 在每次新 layout 生成后应用滚动偏移：滚动容器自身不动，其后代盒/文本 run/内联片段减去 (sx, sy)。
/// 注意：若同一 layout 多次调用（例如绘制后还要用 last_layout 命中），必须先 revert。
fn apply_scroll_offsets(doc : @dom.Document, layout : @layout.Layout, delta_sign : Int) -> Unit {
  if scroll_offsets.is_empty() { return }
  for container, (sx, sy) in scroll_offsets {
    if !doc.is_attached(container) { continue }
    if sx == 0 && sy == 0 { continue }
    let ox = sx * delta_sign
    let oy = sy * delta_sign
    // 收集后代（不含自身；不进入嵌套 canvas drawable 快照根，因为后者由快照独立 layout 偏移）。
    let stack : Array[Int] = []
    for k in doc.children(container) { stack.push(k) }
    while stack.length() > 0 {
      let id = stack.pop().unwrap()
      if doc.tag(id) == "canvas" && doc.get_attr(id, "content") == Some("drawable") { continue }
      match layout.boxes.get(id) {
        Some(b) => layout.boxes.set(id, { ..b, x: b.x - ox, y: b.y - oy })
        None => ()
      }
      for k in doc.children(id) { stack.push(k) }
    }
    // text_runs 与 inline_boxes：通过祖先链判断是否属于 container（且不跨其它同被偏移容器重复减）。
    for i, r in layout.text_runs {
      if belongs_to_scroll_child(doc, r.node, container) {
        layout.text_runs[i] = { ..r, x: r.x - ox, y: r.y - oy, baseline: r.baseline - oy }
      }
    }
    for i, ib in layout.inline_boxes {
      if belongs_to_scroll_child(doc, ib.node, container) {
        layout.inline_boxes[i] = { ..ib, x: ib.x - ox, y: ib.y - oy }
      }
    }
  }
}

fn belongs_to_scroll_child(doc : @dom.Document, node : Int, container : Int) -> Bool {
  let mut cur = doc.parent(node)
  while cur >= 0 {
    if cur == container { return true }
    if doc.tag(cur) == "canvas" { return false }
    cur = doc.parent(cur)
  }
  false
}

fn draw_scrollbars(doc : @dom.Document, layout : @layout.Layout, styles : @style.ComputedStyles, canvas : @render.Canvas) -> Unit {
  for container, (sx, sy) in scroll_offsets {
    let _ = sx
    if !doc.is_attached(container) { continue }
    match styles.get(container) {
      Some(cs) => {
        if cs.overflow.to_string() != "scroll" { continue }
        match layout.boxes.get(container) {
          Some(b) => {
            let mut max_bottom = b.y
            for ck in doc.element_children(container) {
              match layout.boxes.get(ck) { Some(cb) => if cb.y + cb.h > max_bottom { max_bottom = cb.y + cb.h }; None => () }
            }
            let span = (max_bottom - b.y).max(b.h)
            let max_off = (span - b.h).max(1)
            let thumb_h = (b.h * b.h / span).max(12).min(b.h)
            let sy_clamp = sy.max(0).min(max_off)
            let thumb_y = b.y + sy_clamp * (b.h - thumb_h) / max_off
            if span > b.h {
              canvas.push_clip(b.x, b.y, b.w, b.h)
              canvas.fill_round_rect(Float::from_int(b.x + b.w - 6), Float::from_int(thumb_y), 3.0, Float::from_int(thumb_h), 1.0, @render.rgba(160, 170, 190, 160))
              canvas.pop_clip()
            }
          }
          None => ()
        }
      }
      None => ()
    }
  }
}

/// 计算元素是否处于展开可见状态（details 未 open 时非 summary 分支不可见/不可聚焦）。
fn details_hidden(doc : @dom.Document, node : Int) -> Bool {
  let mut cur = node
  let mut child_side = node
  while cur >= 0 && doc.is_element(cur) {
    let p = doc.parent(cur)
    if p >= 0 && doc.is_element(p) && doc.tag(p) == "details" && !doc.has_attr(p, "open") {
      if doc.tag(child_side) != "summary" { return true }
    }
    child_side = cur
    cur = p
  }
  false
}

fn is_effectively_focusable(doc : @dom.Document, styles : @style.ComputedStyles, id : Int) -> Bool {
  if !is_focusable(doc, id) || !doc.is_attached(id) || details_hidden(doc, id) { return false }
  match styles.get(id) {
    Some(cs) => cs.display.to_string() != "none" && cs.visibility.to_string() != "hidden"
    None => true
  }
}

fn focus_next(doc : @dom.Document, styles : @style.ComputedStyles, current : Int, backward : Bool) -> Int {
  let list : Array[Int] = []
  for id in doc.elements() {
    if is_effectively_focusable(doc, styles, id) { list.push(id) }
  }
  if list.length() == 0 { return -1 }
  let mut idx = -1
  for i, id in list { if id == current { idx = i; break } }
  if idx < 0 {
    return if backward { list[list.length() - 1] } else { list[0] }
  }
  let n = list.length()
  let next = if backward { (idx + n - 1) % n } else { (idx + 1) % n }
  list[next]
}

/// 点击原生默认动作：返回是否有状态改变。不拦截 hx 已触发的请求（浏览器同序为 click 冒泡无 preventDefault 后执行默认动作）。
fn apply_click_defaults(doc : @dom.Document, hit : Int) -> Bool {
  if is_disabled_control(doc, hit) { return false }
  if hit < 0 { return false }
  // 找点击命中的元素或最近祖先表单控件/summary
  let mut target = hit
  let mut cur = hit
  let mut found = false
  while cur >= 0 && doc.is_element(cur) {
    let t = doc.tag(cur)
    if t == "input" || t == "summary" {
      target = cur
      found = true
      break
    }
    cur = doc.parent(cur)
  }
  if !found { return false }
  let tag = doc.tag(target)
  if tag == "input" {
    let ty = attr_str(doc, target, "type").to_lower()
    if ty == "checkbox" {
      if doc.has_attr(target, "checked") { doc.remove_attr(target, "checked") } else { doc.set_attr(target, "checked", "") }
      log_str("form: checkbox #" + attr_str(doc, target, "id") + " checked=" + doc.has_attr(target, "checked").to_string())
      return true
    } else if ty == "radio" {
      let name = attr_str(doc, target, "name")
      for id in doc.elements() {
        if id != target && doc.tag(id) == "input" && attr_str(doc, id, "type").to_lower() == "radio" {
          if (name != "" && attr_str(doc, id, "name") == name) {
            doc.remove_attr(id, "checked")
          }
        }
      }
      doc.set_attr(target, "checked", "")
      log_str("form: radio #" + attr_str(doc, target, "id") + " checked=true")
      return true
    }
  } else if tag == "summary" {
    let p = doc.parent(target)
    if p >= 0 && doc.tag(p) == "details" {
      if doc.has_attr(p, "open") { doc.remove_attr(p, "open") } else { doc.set_attr(p, "open", "") }
      log_str("form: details open=" + doc.has_attr(p, "open").to_string())
      return true
    }
  }
  false
}

let text_cursor_pos : Ref[Int] = { val: 0 }
let text_cursor_node : Ref[Int] = { val: -1 }

fn field_text_of(doc : @dom.Document, id : Int) -> String {
  if doc.tag(id) == "textarea" { return doc.text_content(id) }
  attr_str(doc, id, "value")
}

/// 鼠标点击输入框时根据点击的局部 x（相对文本起点 b.x+6）估算光标码点位置。
fn cursor_pos_for_x(text : String, local_x : Int, st : @layout.StyleView) -> Int {
  if local_x <= 0 { return 0 }
  let n = @text.text_char_count(text)
  let mut i = 0
  while i < n {
    let left_w = measure_text_styled(@text.text_prefix_chars(text, i), st).width
    let right_w = measure_text_styled(@text.text_prefix_chars(text, i + 1), st).width
    if local_x < (left_w + right_w) / 2 { return i }
    i += 1
  }
  n
}

/// 点击 <label for="id"> 时转发默认点击动作到关联表单控件（浏览器 label 语义）。
/// 返回被激活的控件节点 id（无 label 关联返回 -1）。
fn label_target_for_click(doc : @dom.Document, hit : Int) -> Int {
  let mut cur = hit
  while cur >= 0 && doc.is_element(cur) {
    if doc.tag(cur) == "label" {
      match doc.get_attr(cur, "for") {
        Some(fid) => {
          match doc.by_id(fid) {
            Some(tid) => if doc.is_attached(tid) && !is_disabled_control(doc, tid) { return tid }
            None => return -1
          }
        }
        None => return -1
      }
    }
    cur = doc.parent(cur)
  }
  -1
}

/// 处理 agent 注入的 input/change 值设置事件（text 格式 `id\tvalue`）。
fn handle_input_set_event(doc : @dom.Document, payload : String) -> Bool {
  let mut idx = 0
  for ch in payload {
    if ch.to_int() == 9 { break }
    idx += 1
  }
  if idx <= 0 { return false }
  let tid = payload[0:idx].to_owned()
  let val = if idx + 1 <= payload.length() { payload[idx + 1:].to_owned() } else { "" }
  match doc.by_id(tid) {
    Some(node) => {
      if !doc.is_attached(node) { return false }
      let tag = doc.tag(node)
      if tag == "input" {
        let ty = attr_str(doc, node, "type").to_lower()
        if ty == "checkbox" || ty == "radio" {
          // value "true"/"1"/"on" -> checked, else unchecked
          let v = val.to_lower()
          if v == "true" || v == "1" || v == "on" { doc.set_attr(node, "checked", "") } else { doc.remove_attr(node, "checked") }
          if ty == "radio" && (v == "true" || v == "1" || v == "on") { let _ = apply_click_defaults(doc, node) }
        } else {
          doc.set_attr(node, "value", apply_maxlength(doc, node, val))
          if field_text_of(doc, node).trim() != "" && field_pattern_valid(doc, node) { invalid_nodes.remove(node); invalid_msgs.remove(node) }
        }
      } else if tag == "textarea" {
        for k in doc.children(node) { doc.remove_subtree(k) }
        doc.append_text(node, val)
      } else if tag == "select" {
        let opts : Array[Int] = []
        for k in doc.children(node) { if doc.is_element(k) && doc.tag(k) == "option" { opts.push(k) } }
        for j, o in opts {
          if attr_str(doc, o, "value") == val || doc.text_content(o) == val {
            doc.set_attr(o, "selected", "")
          } else {
            doc.remove_attr(o, "selected")
          }
        }
      } else {
        return false
      }
      log_str("input-set: id=" + tid + " value=" + field_text_of(doc, node))
      publish_dom_values(doc)
      publish_dom_text(doc)
      return true
    }
    None => false
  }
}

/// 应用 maxlength 码点上限截断（若元素声明了合法的 maxlength 属性且非负整数）。
fn apply_maxlength(doc : @dom.Document, node : Int, s : String) -> String {
  let raw = attr_str(doc, node, "maxlength")
  if raw == "" { return s }
  let lim = parse_int_simple(raw)
  if lim < 0 { return s }
  @text.text_prefix_chars(s, lim)
}

fn parse_int_simple(s : String) -> Int {
  let mut n = 0
  let mut any = false
  for ch in s.trim() {
    let c = ch.to_int()
    if c >= 48 && c <= 57 { n = n * 10 + (c - 48); any = true } else { break }
  }
  if any { n } else { -1 }
}

/// 原生 required 校验：查找候选根（form 祖先或 body）内所有 required 的 input/textarea/select，
/// 返回第一个值为空的节点 id（全部有效返回 -1）。
let invalid_nodes : Map[Int, Bool] = Map([])
let invalid_msgs : Map[Int, String] = Map([])

fn first_invalid_required(doc : @dom.Document, anchor : Int) -> Int {
  let mut root = anchor
  let mut cur = anchor
  while cur >= 0 && doc.is_element(cur) {
    if doc.tag(cur) == "form" { root = cur; break }
    cur = doc.parent(cur)
  }
  if anchor < 0 || root == anchor && doc.tag(anchor) != "form" {
    // No form ancestor: validate required fields inside the carrier itself if it's a form-ish container, or whole document when anchor is body.
    root = if anchor >= 0 && doc.tag(anchor) == "form" { anchor } else { doc.body }
  }
  // Collect nodes in subtree of root
  let stack : Array[Int] = [root]
  let nodes : Array[Int] = []
  while stack.length() > 0 {
    let id = stack.pop().unwrap()
    if doc.is_element(id) && (doc.has_attr(id, "required") || doc.has_attr(id, "pattern")) { nodes.push(id) }
    for k in doc.children(id) { stack.push(k) }
  }
  nodes.sort()
  let mut first_bad = -1
  for id in nodes {
    if !doc.is_attached(id) { continue }
    let tag = doc.tag(id)
    let mut bad = false
    if tag == "input" {
      let ty = attr_str(doc, id, "type").to_lower()
      if doc.has_attr(id, "required") {
        if ty == "checkbox" || ty == "radio" { bad = !doc.has_attr(id, "checked") } else { bad = field_text_of(doc, id).trim() == "" }
      }
      if !field_pattern_valid(doc, id) { bad = true }
    } else if tag == "textarea" {
      if doc.has_attr(id, "required") { bad = field_text_of(doc, id).trim() == "" }
      if !field_pattern_valid(doc, id) { bad = true }
    }
    if bad {
      invalid_nodes.set(id, true)
      let custom = attr_str(doc, id, "data-error")
      let msg = if custom != "" { custom } else if !field_pattern_valid(doc, id) { "输入格式不正确" } else { "此字段为必填项" }
      invalid_msgs.set(id, msg)
      if first_bad < 0 { first_bad = id }
    } else {
      invalid_nodes.remove(id)
      invalid_msgs.remove(id)
    }
  }
  first_bad
}

/// Enter 表单提交载体：优先聚焦元素自身及其祖先 hx 载体；若在 <form> 内且无载体，
/// 找 form 内第一个带 hx-get/hx-post 的提交型元素（原生 Enter 提交表单语义）。
fn find_form_submit_carrier(doc : @dom.Document, node : Int) -> Int {
  let c0 = @hx.find_carrier(doc, node)
  if c0 >= 0 { return c0 }
  let mut form = doc.parent(node)
  while form >= 0 && doc.is_element(form) && doc.tag(form) != "form" {
    form = doc.parent(form)
  }
  if form < 0 || !doc.is_element(form) || doc.tag(form) != "form" { return -1 }
  let stack : Array[Int] = []
  let kids = doc.children(form)
  let mut i = kids.length() - 1
  while i >= 0 { stack.push(kids[i]); i -= 1 }
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    if doc.is_element(cur) {
      if attr_str(doc, cur, "hx-get") != "" || attr_str(doc, cur, "hx-post") != "" { return cur }
      let ck = doc.children(cur)
      let mut j = ck.length() - 1
      while j >= 0 { stack.push(ck[j]); j -= 1 }
    }
  }
  -1
}

fn field_pattern_valid(doc : @dom.Document, id : Int) -> Bool {
  let pat = attr_str(doc, id, "pattern")
  if pat == "" { return true }
  let pb = to_byte_array(pat)
  let val = field_text_of(doc, id)
  let vb = to_byte_array(val)
  regex_match(pb, pb.length(), vb, vb.length()) == 1
}

/// 原生 <dialog> 无 JS 控制：按钮 commandfor/command 切换指定 dialog，或 form method="dialog" 提交关闭所属 dialog。
fn handle_dialog_action(doc : @dom.Document, hit : Int) -> Bool {
  if hit < 0 || !doc.is_attached(hit) { return false }
  let mut cur = hit
  let mut btn = -1
  while cur >= 0 && doc.is_element(cur) {
    let t = doc.tag(cur)
    if t == "button" || (t == "input" && (attr_str(doc, cur, "type").to_lower() == "button" || attr_str(doc, cur, "type").to_lower() == "submit")) {
      btn = cur; break
    }
    cur = doc.parent(cur)
  }
  if btn < 0 { return false }
  let cmd_for = attr_str(doc, btn, "commandfor")
  if cmd_for != "" {
    let target_opt = doc.by_id(cmd_for)
    if target_opt is Some(_) {
      let target = target_opt.unwrap()
      if doc.tag(target) == "dialog" {
        let cmd = attr_str(doc, btn, "command").trim().to_lower()
        let cur_open = doc.has_attr(target, "open")
        let next_open = if cmd == "close" { false } else if cmd == "open" || cmd == "show-modal" { true } else { !cur_open }
        if next_open { doc.set_attr(target, "open", "") } else { doc.remove_attr(target, "open") }
        log_str("dialog: commandfor=" + cmd_for + " cmd=" + (if cmd == "" { "toggle" } else { cmd.to_owned() }) + " open=" + next_open.to_string())
        return true
      }
    }
  }
  // form method="dialog" 或 button formmethod="dialog"
  let bfm = attr_str(doc, btn, "formmethod").trim().to_lower()
  let mut p = doc.parent(btn)
  while p >= 0 && doc.is_element(p) {
    if doc.tag(p) == "form" {
      let m = attr_str(doc, p, "method").trim().to_lower()
      if m == "dialog" || bfm == "dialog" {
        let mut dp = doc.parent(p)
        while dp >= 0 && doc.is_element(dp) {
          if doc.tag(dp) == "dialog" {
            if doc.has_attr(dp, "open") {
              doc.remove_attr(dp, "open")
              log_str("dialog: closed via form method=dialog")
              return true
            }
          }
          dp = doc.parent(dp)
        }
      }
      break
    }
    p = doc.parent(p)
  }
  false
}

// ---- 原生 type="reset" 表单重置（恢复 HTML 声明的初始默认值） ----

/// 在初始页面加载/热更后捕获各表单控件的初始默认值到节点自身内部属性（不覆盖已捕获过的节点）。
fn capture_form_initial_defaults(doc : @dom.Document) -> Unit {
  for id in doc.elements() {
    let t = doc.tag(id)
    if t == "input" {
      if !doc.has_attr(id, "data-hn-iv") {
        doc.set_attr(id, "data-hn-iv", attr_str(doc, id, "value"))
        doc.set_attr(id, "data-hn-ic", if doc.has_attr(id, "checked") { "1" } else { "0" })
      }
    } else if t == "textarea" {
      if !doc.has_attr(id, "data-hn-it") {
        doc.set_attr(id, "data-hn-it", doc.text_content(id))
      }
    } else if t == "option" {
      if !doc.has_attr(id, "data-hn-isel") {
        doc.set_attr(id, "data-hn-isel", if doc.has_attr(id, "selected") { "1" } else { "0" })
      }
    }
  }
}

fn handle_form_reset(doc : @dom.Document, hit : Int) -> Bool {
  if hit < 0 || !doc.is_attached(hit) { return false }
  let mut cur = hit
  let mut btn = -1
  while cur >= 0 && doc.is_element(cur) {
    let t = doc.tag(cur)
    if t == "input" && attr_str(doc, cur, "type").to_lower() == "reset" { btn = cur; break }
    if t == "button" {
      let bt = attr_str(doc, cur, "type").trim().to_lower()
      if bt == "reset" { btn = cur }
      break
    }
    cur = doc.parent(cur)
  }
  if btn < 0 { return false }
  // Find owning <form>
  let mut form = doc.parent(btn)
  while form >= 0 && doc.is_element(form) && doc.tag(form) != "form" { form = doc.parent(form) }
  if form < 0 || !doc.is_element(form) || doc.tag(form) != "form" { return false }

  // Restore all form controls inside form subtree
  let stack : Array[Int] = []
  for k in doc.children(form) { stack.push(k) }
  while stack.length() > 0 {
    let id = stack.pop().unwrap()
    if doc.is_element(id) {
      let t = doc.tag(id)
      if t == "input" {
        let iv = attr_str(doc, id, "data-hn-iv")
        doc.set_attr(id, "value", iv)
        if attr_str(doc, id, "data-hn-ic") == "1" { doc.set_attr(id, "checked", "") } else { doc.remove_attr(id, "checked") }
        invalid_nodes.remove(id)
      } else if t == "textarea" {
        let it = attr_str(doc, id, "data-hn-it")
        for k in doc.children(id) { doc.remove_subtree(k) }
        doc.append_text(id, it)
        invalid_nodes.remove(id)
      } else if t == "option" {
        if attr_str(doc, id, "data-hn-isel") == "1" { doc.set_attr(id, "selected", "") } else { doc.remove_attr(id, "selected") }
      }
      for k in doc.children(id) { stack.push(k) }
    }
  }
  text_cursor_node.val = -1
  log_str("form: reset to initial defaults")
  true
}
