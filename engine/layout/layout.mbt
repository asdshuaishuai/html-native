// engine/layout — 盒布局（v0.5 Phase 0/1 子集）
//
// 支持：block 流、flex（row/column + gap/justify/align）、absolute 定位、
//       padding/margin-top、文本行（由外部 measure_text 提供度量）、
//       替换元素（img / hn-mesh / hn-scene / canvas）。
// 口径：**border-box**（width/height 含 padding）；与 demo CSS 的 box-sizing 约定一致。
// 不含：inline 流、float、grid、table、margin 合并、文本自动换行（单行；超宽不裁，由 paint 负责）。
//
// 与 DOM/style 解耦：调用方提供 `get_style(node) -> StyleView` 与 `measure_text(text, font_size) -> (w,h)`。

pub const AUTO : Int = -1
pub const UNSET : Int = -1000000

/// 布局需要的样式快照（由 @style 的 computed style 适配）。
pub(all) struct StyleView {
  display : String
  position : String
  flex_direction : String
  flex_wrap : String
  justify_content : String
  align_items : String
  gap : Int
  row_gap : Int
  column_gap : Int
  width : Int
  height : Int
  min_width : Int
  min_height : Int
  max_width : Int
  max_height : Int
  padding_left : Int
  padding_top : Int
  padding_right : Int
  padding_bottom : Int
  margin_left : Int
  margin_top : Int
  margin_right : Int
  margin_bottom : Int
  left : Int
  top : Int
  right : Int
  bottom : Int
  overflow_hidden : Bool
  font_size : Int
  inline : Bool
  font_family : String
  font_weight : Int
  font_italic : Bool
  line_height : Double
  text_align : String
  white_space : String
  flex_grow : Double
  flex_shrink : Double
  flex_basis : Int
  inline_block : Bool
  border_box : Bool
}

pub fn StyleView::default() -> StyleView {
  {
    display: "block",
    position: "static",
    flex_direction: "row",
    flex_wrap: "nowrap",
    justify_content: "flex-start",
    align_items: "stretch",
    gap: 0,
    row_gap: 0,
    column_gap: 0,
    width: AUTO,
    height: AUTO,
    min_width: -1,
    min_height: -1,
    max_width: -1,
    max_height: -1,
    padding_left: 0,
    padding_top: 0,
    padding_right: 0,
    padding_bottom: 0,
    margin_left: 0,
    margin_top: 0,
    margin_right: 0,
    margin_bottom: 0,
    left: UNSET,
    top: UNSET,
    right: UNSET,
    bottom: UNSET,
    overflow_hidden: false,
    font_size: 14,
    inline: false,
    font_family: "",
    font_weight: 400,
    font_italic: false,
    line_height: 1.45,
    text_align: "left",
    white_space: "normal",
    flex_grow: 0.0,
    flex_shrink: 1.0,
    flex_basis: AUTO,
    inline_block: false,
    border_box: false,
  }
}

/// 文本度量（由调用方的字体/宿主文本服务提供）。
pub(all) struct TextMetrics {
  width : Int
  height : Int
  ascent : Int
  descent : Int
}

/// 文本行 run（布局输出；paint 用 node 的父元素 computed style 取颜色/字体）。
pub(all) struct TextRun {
  node : Int
  x : Int
  y : Int
  baseline : Int
  width : Int
  height : Int
  text : String
}

/// 内联元素在某行的背景片段（paint 画背景/边框用）。
pub(all) struct InlineBox {
  node : Int
  x : Int
  y : Int
  w : Int
  h : Int
}

struct Ctx {
  boxes : Map[Int, Box]
  runs : Array[TextRun]
  iboxes : Array[InlineBox]
}

pub(all) struct Box {
  node : Int
  x : Int
  y : Int
  w : Int
  h : Int
}

pub(all) struct Layout {
  boxes : Map[Int, Box]
  text_runs : Array[TextRun]
  inline_boxes : Array[InlineBox]
  viewport_w : Int
  viewport_h : Int
}


fn is_html_tex_source(doc : @dom.Document, node : Int) -> Bool {
  if node < 0 || !doc.is_element(node) { return false }
  match doc.get_attr(node, "id") {
    Some(iv) => {
      let want = "#" + iv
      for el in doc.elements_by_attr("hn-tex") {
        if !doc.is_attached(el) { continue }
        match doc.get_attr(el, "hn-tex") {
          Some(tv) => if tv == want || tv == iv { return true }
          None => ()
        }
      }
      false
    }
    None => false
  }
}

fn to_border_axis(st : StyleView, v : Int, horiz : Bool) -> Int {
  if v < 0 { return -1 }
  if st.border_box { v } else if horiz { v + st.padding_left + st.padding_right } else { v + st.padding_top + st.padding_bottom }
}
fn min_box_w(st : StyleView) -> Int { to_border_axis(st, st.min_width, true) }
fn max_box_w(st : StyleView) -> Int { to_border_axis(st, st.max_width, true) }
fn min_box_h(st : StyleView) -> Int { to_border_axis(st, st.min_height, false) }
fn max_box_h(st : StyleView) -> Int { to_border_axis(st, st.max_height, false) }

fn clamp_dim(v : Int, mn : Int, mx : Int) -> Int {
  let mut r = v
  if mn >= 0 && r < mn { r = mn }
  if mx >= 0 && r > mx { r = mx }
  r
}

fn is_replaced(tag : String) -> Bool {
  tag == "img" || tag == "hn-mesh" || tag == "hn-scene" || tag == "canvas" || tag == "video" || tag == "progress" || tag == "meter"
}

fn parse_int_prefix(s : String, fallback : Int) -> Int {
  let mut i = 0
  let n = s.length()
  while i < n && (s[i].to_int() == 32 || s[i].to_int() == 9) {
    i += 1
  }
  let mut neg = false
  if i < n && s[i].to_int() == 45 {
    neg = true
    i += 1
  }
  let mut v = 0
  let mut any = false
  while i < n {
    let c = s[i].to_int()
    if c >= 48 && c <= 57 {
      v = v * 10 + (c - 48)
      any = true
      i += 1
    } else {
      break
    }
  }
  if !any {
    fallback
  } else if neg {
    -v
  } else {
    v
  }
}

fn attr_px(doc : @dom.Document, node : Int, name : String, fallback : Int) -> Int {
  match doc.get_attr(node, name) {
    Some(s) => parse_int_prefix(s, fallback)
    None => fallback
  }
}

/// 替换元素固有尺寸（CSS width/height 优先，其次 HTML width/height 属性）。
fn replaced_size(doc : @dom.Document, node : Int, st : StyleView) -> (Int, Int) {
  let tag = doc.tag(node)
  let (dw, dh) = if tag == "hn-mesh" {
    (480, 320)
  } else if tag == "hn-scene" {
    (480, 320)
  } else if tag == "canvas" {
    (300, 150)
  } else if tag == "video" {
    (320, 180)
  } else if tag == "progress" {
    (160, 16)
  } else if tag == "meter" {
    (80, 16)
  } else {
    (0, 0)
  }
  let w = if st.width >= 0 { st.width } else { attr_px(doc, node, "width", dw) }
  let h = if st.height >= 0 { st.height } else { attr_px(doc, node, "height", dh) }
  (w.max(0), h.max(0))
}

fn content_width(box_w : Int, st : StyleView) -> Int {
  (box_w - st.padding_left - st.padding_right).max(0)
}

fn content_height(box_h : Int, st : StyleView) -> Int {
  (box_h - st.padding_top - st.padding_bottom).max(0)
}

fn is_flex(st : StyleView) -> Bool {
  st.display == "flex"
}

fn is_absolute(st : StyleView) -> Bool {
  st.position == "absolute" || st.position == "fixed"
}

/// border-box 尺寸（CSS box-sizing: content-box 时 width/height 仅内容；border 暂不计入）。
fn box_w_of(st : StyleView) -> Int {
  if st.width < 0 { return -1 }
  let raw = if st.border_box { st.width } else { st.width + st.padding_left + st.padding_right }
  clamp_dim(raw, min_box_w(st), max_box_w(st))
}

fn box_h_of(st : StyleView) -> Int {
  if st.height < 0 { return -1 }
  let raw = if st.border_box { st.height } else { st.height + st.padding_top + st.padding_bottom }
  clamp_dim(raw, min_box_h(st), max_box_h(st))
}

/// 纯空白文本节点（标签间缩进/换行）不参与盒布局与 flex item。
fn is_blank_text(doc : @dom.Document, node : Int) -> Bool {
  if !doc.is_text(node) {
    return false
  }
  for ch in doc.text_content(node) {
    let c = ch.to_int()
    if !(c == 32 || c == 9 || c == 10 || c == 13) {
      return false
    }
  }
  true
}

/// 元素内容（不含自身 padding/边框）的固有尺寸：用于 auto 尺寸 flex item / 文本块。
fn intrinsic_size(
  doc : @dom.Document,
  node : Int,
  st : StyleView,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
) -> (Int, Int) {
  let tag = doc.tag(node)
  if is_replaced(tag) {
    let (w, h) = replaced_size(doc, node, st)
    return (w, h)
  }
  let pl = st.padding_left + st.padding_right
  let pt = st.padding_top + st.padding_bottom
  let kids = doc.children(node)
  let mut has_elem = false
  let mut all_inline = true
  let mut sum_w = 0
  let mut max_w = 0
  let mut sum_h = 0
  let mut max_h = 0
  let mut text_h = 0
  let mut i = 0
  let gap = st.gap
  let mut count = 0
  while i < kids.length() {
    let k = kids[i]
    if doc.is_text(k) {
      if is_blank_text(doc, k) {
        i += 1
        continue
      }
      let txt = doc.text_content(k)
      let m = measure_text(txt, st)
      let tw = natural_inline_width(txt, st, measure_text)
      let th = line_height_px(st).max(m.height)
      sum_w += tw
      if tw > max_w {
        max_w = tw
      }
      if th > text_h {
        text_h = th
      }
      sum_h += th
      count += 1
    } else if doc.is_element(k) {
      has_elem = true
      let cs = get_style(k)
      if cs.display != "none" && !is_absolute(cs) {
        if !cs.inline {
          all_inline = false
        }
        let (cw, ch) = intrinsic_size(doc, k, cs, get_style, measure_text)
        sum_w += cw
        if cw > max_w {
          max_w = cw
        }
        sum_h += ch
        if ch > max_h {
          max_h = ch
        }
        count += 1
      }
    }
    i += 1
  }
  let gaps = if count > 1 { (count - 1) * gap } else { 0 }
  let mut w = 0
  let mut h = 0
  if has_elem && is_flex(st) {
    if st.flex_direction == "column" {
      w = max_w + pl
      h = sum_h + gaps + pt
    } else {
      w = sum_w + gaps + pl
      h = max_h.max(text_h) + pt
    }
  } else if has_elem {
    if all_inline {
      // 纯行内内容：自然宽度 = 子项宽度之和；高度取最高行内项
      w = sum_w + pl
      h = max_h.max(text_h) + pt
    } else {
      // block：子块纵向堆叠；宽度取最宽子项
      w = max_w + pl
      h = sum_h + pt
    }
  } else {
    // 纯文本
    w = max_w + pl
    h = (text_h.max(sum_h)) + pt
  }
  (w, h)
}

fn place(
  ctx : Ctx,
  node : Int,
  x : Int,
  y : Int,
  w : Int,
  h : Int,
) -> Unit {
  ctx.boxes.set(node, { node, x, y, w: w.max(0), h: h.max(0) })
}

/// 布局一个节点；返回该节点 border-box 尺寸。
/// `x,y` 是节点 border-box 左上角（若 absolute 由调用者算好）。
fn layout_flex_wrap_rows(
  doc : @dom.Document,
  flow : Array[Int],
  item_w : Array[Int],
  item_h : Array[Int],
  cx : Int,
  cy : Int,
  cw : Int,
  st : StyleView,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
  ctx : Ctx,
) -> Int {
  let n = flow.length()
  let row_gap = if st.row_gap > 0 { st.row_gap } else { st.gap }
  let col_gap = if st.column_gap > 0 { st.column_gap } else { st.gap }
  let mut lines : Array[Array[Int]] = []
  let mut cur : Array[Int] = []
  let mut cur_w = 0
  let mut wi = 0
  while wi < n {
    let iw = item_w[wi]
    let add = if cur.length() == 0 { iw } else { cur_w + col_gap + iw }
    if cur.length() > 0 && add > cw {
      lines.push(cur)
      cur = []
      cur_w = 0
    }
    if cur.length() > 0 { cur_w += col_gap + iw } else { cur_w = iw }
    cur.push(wi)
    wi += 1
  }
  if cur.length() > 0 { lines.push(cur) }
  if st.flex_wrap == "wrap-reverse" {
    let rev : Array[Array[Int]] = []
    let mut ri = lines.length() - 1
    while ri >= 0 {
      rev.push(lines[ri])
      ri -= 1
    }
    lines = rev
  }
  let mut cur_y = cy
  for line in lines {
    let mut line_w = 0
    for idx in line { line_w += item_w[idx] }
    line_w += col_gap * (line.length() - 1).max(0)
    let free = (cw - line_w).max(0)
    let mut start = 0
    let mut between = col_gap
    if st.justify_content == "center" {
      start = free / 2
    } else if st.justify_content == "flex-end" || st.justify_content == "end" {
      start = free
    } else if st.justify_content == "space-between" && line.length() > 1 {
      between = col_gap + free / (line.length() - 1)
    } else if st.justify_content == "space-around" && line.length() > 0 {
      let extra = free / line.length()
      start = extra / 2
      between = col_gap + extra
    }
    let mut line_cross = 0
    for idx in line {
      if item_h[idx] > line_cross { line_cross = item_h[idx] }
    }
    let mut pos = cx + start
    for idx in line {
      let k = flow[idx]
      let iw = item_w[idx]
      let mut ih = item_h[idx]
      if st.align_items == "stretch" && doc.is_element(k) && get_style(k).height < 0 && !get_style(k).inline_block {
        ih = line_cross
      }
      let mut yy = cur_y
      if st.align_items == "center" {
        yy = cur_y + (line_cross - ih) / 2
      } else if st.align_items == "flex-end" || st.align_items == "end" {
        yy = cur_y + line_cross - ih
      }
      if doc.is_text(k) {
        let _ = layout_node(doc, k, pos, yy, iw, ih, st, get_style, measure_text, ctx)
      } else {
        let _ = lay_constrained(doc, k, pos, yy, iw, ih, get_style, measure_text, ctx)
      }
      pos += iw + between
    }
    cur_y += line_cross + row_gap
  }
  (cur_y - cy - row_gap).max(0)
}

fn layout_flex_wrap_cols(
  doc : @dom.Document,
  flow : Array[Int],
  item_w : Array[Int],
  item_h : Array[Int],
  cx : Int,
  cy : Int,
  main_size : Int,
  st : StyleView,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
  ctx : Ctx,
) -> Int {
  let n = flow.length()
  let row_gap = if st.row_gap > 0 { st.row_gap } else { st.gap }
  let col_gap = if st.column_gap > 0 { st.column_gap } else { st.gap }
  let lines : Array[Array[Int]] = []
  let mut cur : Array[Int] = []
  let mut cur_h = 0
  let mut wi = 0
  while wi < n {
    let ih = item_h[wi]
    let add = if cur.length() == 0 { ih } else { cur_h + row_gap + ih }
    if cur.length() > 0 && add > main_size {
      lines.push(cur)
      cur = []
      cur_h = 0
    }
    if cur.length() > 0 { cur_h += row_gap + ih } else { cur_h = ih }
    cur.push(wi)
    wi += 1
  }
  if cur.length() > 0 { lines.push(cur) }
  let mut cur_x = cx
  for line in lines {
    let mut line_h = 0
    for idx in line { line_h += item_h[idx] }
    line_h += row_gap * (line.length() - 1).max(0)
    let free = (main_size - line_h).max(0)
    let mut start = 0
    let mut between = row_gap
    if st.justify_content == "center" {
      start = free / 2
    } else if st.justify_content == "flex-end" || st.justify_content == "end" {
      start = free
    } else if st.justify_content == "space-between" && line.length() > 1 {
      between = row_gap + free / (line.length() - 1)
    } else if st.justify_content == "space-around" && line.length() > 0 {
      let extra = free / line.length()
      start = extra / 2
      between = row_gap + extra
    }
    let mut line_cross = 0
    for idx in line {
      if item_w[idx] > line_cross { line_cross = item_w[idx] }
    }
    let mut pos = cy + start
    for idx in line {
      let k = flow[idx]
      let mut iw = item_w[idx]
      let ih = item_h[idx]
      if st.align_items == "stretch" && doc.is_element(k) && get_style(k).width < 0 && !get_style(k).inline_block {
        iw = line_cross
      }
      let mut xx = cur_x
      if st.align_items == "center" {
        xx = cur_x + (line_cross - iw) / 2
      } else if st.align_items == "flex-end" || st.align_items == "end" {
        xx = cur_x + line_cross - iw
      }
      if doc.is_text(k) {
        let _ = layout_node(doc, k, xx, pos, iw, ih, st, get_style, measure_text, ctx)
      } else {
        let _ = lay_constrained(doc, k, xx, pos, iw, ih, get_style, measure_text, ctx)
      }
      pos += ih + between
    }
    cur_x += line_cross + col_gap
  }
  (cur_x - cx - col_gap).max(0)
}

fn layout_node(
  doc : @dom.Document,
  node : Int,
  x : Int,
  y : Int,
  avail_w : Int,
  avail_h : Int,
  parent_st : StyleView,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
  ctx : Ctx,
) -> (Int, Int) {
  if doc.is_text(node) {
    let txt = doc.text_content(node)
    let m = measure_text(txt, parent_st)
    let lh = line_height_px(parent_st).max(m.height)
    place(ctx, node, x, y, m.width, lh)
    let baseline = y + (lh - (m.ascent + m.descent)) / 2 + m.ascent
    ctx.runs.push({
      node,
      x,
      y,
      baseline,
      width: m.width,
      height: m.ascent + m.descent,
      text: txt,
    })
    return (m.width, lh)
  }
  if !doc.is_element(node) {
    return (0, 0)
  }
  let st = get_style(node)
  if st.display == "none" || (doc.tag(node) == "dialog" && !doc.has_attr(node, "open")) {
    return (0, 0)
  }
  if doc.has_attr(node, "popover") && !doc.has_attr(node, "open") {
    return (0, 0)
  }
  let tag = doc.tag(node)
  // ---- replaced ----
  if is_replaced(tag) {
    let (w, h) = replaced_size(doc, node, st)
    place(ctx, node, x, y, w, h)
    return (w, h)
  }
  // ---- 决定 border-box 尺寸（content-box → 加上 padding；border 暂不计） ----
  let mut box_w = box_w_of(st)
  let mut box_h = box_h_of(st)
  if box_w < 0 || box_h < 0 {
    let (iw, ih) = intrinsic_size(doc, node, st, get_style, measure_text)
    if box_w < 0 {
      // 流内块级/flex 容器填满可用宽度；flex item / absolute 走 lay_constrained 已有显式宽。
      box_w = if avail_w > 0 { avail_w } else { iw }
    }
    if box_h < 0 {
      box_h = ih
    }
  }
  box_w = clamp_dim(box_w, min_box_w(st), max_box_w(st))
  box_h = clamp_dim(box_h, min_box_h(st), max_box_h(st))
  let cw = content_width(box_w, st)
  let cx = x + st.padding_left
  let cy = y + st.padding_top
  // absolute 子项的包含块 = 当前元素 border-box（简化；无 padding 偏移时等同）
  let abs_cb_x = x
  let abs_cb_y = y
  let abs_cb_w = box_w
  let abs_cb_h = box_h

  // 第一遍：流内子项（或 flex 子项）与绝对定位子项收集
  let kids = doc.children(node)
  let flow : Array[Int] = []
  let abs : Array[Int] = []
  for k in kids {
    if doc.is_element(k) {
      if doc.tag(node) == "details" && !doc.has_attr(node, "open") && doc.tag(k) != "summary" {
        continue
      }
      if is_html_tex_source(doc, k) {
        continue
      }
      if doc.tag(node) == "canvas" && doc.get_attr(node, "content") == Some("drawable") && doc.has_attr(k, "drawable") {
        continue
      }
      let ks = get_style(k)
      if ks.display == "none" {
        continue
      }
      if is_absolute(ks) {
        abs.push(k)
      } else {
        flow.push(k)
      }
    } else if doc.is_text(k) {
      if !is_blank_text(doc, k) || !is_flex(st) {
        flow.push(k)
      }
    }
  }

  let mut content_h = 0
  if is_flex(st) {
    let row = st.flex_direction != "column"
    let n = flow.length()
    // measure 每个 item 的尺寸
    let item_w : Array[Int] = Array::make(n, 0)
    let item_h : Array[Int] = Array::make(n, 0)
    let mut total_main = 0
    let mut max_cross = 0
    let mut i = 0
    while i < n {
      let k = flow[i]
      if doc.is_text(k) {
        let tm = measure_text(doc.text_content(k), st)
        let tw = natural_inline_width(doc.text_content(k), st, measure_text)
        let th = line_height_px(st).max(tm.height)
        item_w[i] = tw
        item_h[i] = th
        total_main += if row { tw } else { th }
        let cross = if row { th } else { tw }
        if cross > max_cross {
          max_cross = cross
        }
      } else {
        let ks = get_style(k)
        let (iw, ih) = intrinsic_size(doc, k, ks, get_style, measure_text)
        let mut kw = if ks.width >= 0 { box_w_of(ks) } else { iw }
        let mut kh = if ks.height >= 0 { box_h_of(ks) } else { ih }
        if row {
          if ks.flex_basis >= 0 {
            kw = if ks.border_box { ks.flex_basis } else { ks.flex_basis + ks.padding_left + ks.padding_right }
          }
        } else {
          if ks.flex_basis >= 0 {
            kh = if ks.border_box { ks.flex_basis } else { ks.flex_basis + ks.padding_top + ks.padding_bottom }
          }
        }
        item_w[i] = kw
        item_h[i] = kh
        total_main += if row { kw } else { kh }
        let cross = if row { kh } else { kw }
        if cross > max_cross {
          max_cross = cross
        }
      }
      i += 1
    }
    if row && st.flex_wrap != "nowrap" && n > 0 {
      content_h = layout_flex_wrap_rows(doc, flow, item_w, item_h, cx, cy, cw, st, get_style, measure_text, ctx)
    } else if !row && st.flex_wrap != "nowrap" && st.height >= 0 && n > 0 {
      content_h = layout_flex_wrap_cols(doc, flow, item_w, item_h, cx, cy, content_height(box_h, st), st, get_style, measure_text, ctx)
    } else {
    let gap_total = if n > 1 { (n - 1) * st.gap } else { 0 }
    let mut main_total = total_main + gap_total
    // 容器主轴/交叉轴尺寸
    let main_size = if row { cw } else {
      if st.height >= 0 { content_height(st.height, st) } else { main_total }
    }
    if !row && st.height < 0 {
      // column：高度 auto = 内容；用 main_total 更新 box_h
      box_h = main_total + st.padding_top + st.padding_bottom
    }
    if row && st.width < 0 && box_w < main_total {
      // row：宽度 auto 时不够则撑开
      box_w = main_total + st.padding_left + st.padding_right
    }
    // 交叉轴：固定 or max_cross
    let cross_size = if row {
      if st.height >= 0 { content_height(st.height, st) } else { max_cross }
    } else {
      cw
    }
    if row && st.height < 0 {
      box_h = cross_size + st.padding_top + st.padding_bottom
    }
    if main_total > main_size && main_size >= 0 {
      main_total = apply_flex_shrink(doc, flow, item_w, item_h, main_size, gap_total, row, get_style)
    }
    let mut main_free = (main_size - main_total).max(0)
    if main_free > 0 {
      let mut total_grow = 0.0
      let mut gi = 0
      while gi < n {
        let gk = flow[gi]
        if doc.is_element(gk) {
          let gs = get_style(gk)
          if gs.flex_grow > 0.0 {
            total_grow += gs.flex_grow
          }
        }
        gi += 1
      }
      if total_grow > 0.0 {
        let used_grow = apply_flex_grow(doc, flow, item_w, item_h, main_free, row, get_style)
        main_total += used_grow
        main_free -= used_grow
      }
    }
    let mut start = 0
    let mut between = st.gap
    if st.justify_content == "center" {
      start = main_free / 2
    } else if st.justify_content == "flex-end" || st.justify_content == "end" {
      start = main_free
    } else if st.justify_content == "space-between" && n > 1 {
      between = st.gap + main_free / (n - 1)
    } else if st.justify_content == "space-around" && n > 0 {
      let extra = main_free / n
      start = extra / 2
      between = st.gap + extra
    }
    let mut pos = if row { cx + start } else { cy + start }
    i = 0
    while i < n {
      let k = flow[i]
      let mut iw = item_w[i]
      let mut ih = item_h[i]
      if row {
        // 交叉轴 stretch（仅无显式高度时）
        if st.align_items == "stretch" && doc.is_element(k) && get_style(k).height < 0 && !get_style(k).inline_block {
          ih = cross_size
          item_h[i] = ih
        }
        let mut yy = cy
        if st.align_items == "center" {
          yy = cy + (cross_size - ih) / 2
        } else if st.align_items == "flex-end" || st.align_items == "end" {
          yy = cy + cross_size - ih
        }
        if doc.is_text(k) {
          let _ = layout_node(doc, k, pos, yy, iw, ih, st, get_style, measure_text, ctx)
        } else {
          // 直接把已确定尺寸传入：临时用 style 覆盖不可行，改走 layout_node_constrained
          let _ = lay_constrained(doc, k, pos, yy, iw, ih, get_style, measure_text, ctx)
        }
        pos += iw + between
      } else {
        if st.align_items == "stretch" && doc.is_element(k) && get_style(k).width < 0 && !get_style(k).inline_block {
          iw = cross_size
          item_w[i] = iw
        }
        let mut xx = cx
        if st.align_items == "center" {
          xx = cx + (cross_size - iw) / 2
        } else if st.align_items == "flex-end" || st.align_items == "end" {
          xx = cx + cross_size - iw
        }
        if doc.is_text(k) {
          let _ = layout_node(doc, k, xx, pos, iw, ih, st, get_style, measure_text, ctx)
        } else {
          let _ = lay_constrained(doc, k, xx, pos, iw, ih, get_style, measure_text, ctx)
        }
        pos += ih + between
      }
      i += 1
    }
    content_h = if row { cross_size } else { main_total }
    }
  } else {
    // 表格优先：含真实 <tr> 行的 <table> 走表格列/行布局（无表格行时返回 -1 回退普通块流）。
    let th = try_layout_table(doc, node, st, cx, cy, cw, get_style, measure_text, ctx)
    if th >= 0 {
      content_h = th
      if st.height < 0 {
        box_h = content_h + st.padding_top + st.padding_bottom
      }
    } else {
    // 普通 block 流：连续行内内容走 IFC；块级子项纵向堆叠。
    let mut cur_y = cy
    let mut i = 0
    while i < flow.length() {
      let k = flow[i]
      if is_inline_start(doc, k, get_style) {
        let group : Array[Int] = []
        let mut j = i
        while j < flow.length() {
          let kk = flow[j]
          if doc.is_text(kk) {
            group.push(kk)
            j += 1
          } else if doc.is_element(kk) && is_inline_level(doc, kk, get_style) {
            group.push(kk)
            j += 1
          } else {
            break
          }
        }
        let ih = layout_inline_group(doc, node, group, cx, cur_y, cw, st, get_style, measure_text, ctx)
        cur_y += ih
        i = j
      } else if doc.is_text(k) {
        i += 1
      } else {
        let ks = get_style(k)
        cur_y += ks.margin_top
        let (kw, kh) = layout_node(doc, k, cx, cur_y, cw, avail_h, st, get_style, measure_text, ctx)
        let _ = kw
        cur_y += kh + ks.margin_bottom
        i += 1
      }
    }
    content_h = (cur_y - cy).max(0)
    if st.height < 0 {
      box_h = content_h + st.padding_top + st.padding_bottom
    }
    }
  }

  // 绝对定位子项（相对当前元素 border-box）
  for k in abs {
    let ks = get_style(k)
    let (iw, ih) = intrinsic_size(doc, k, ks, get_style, measure_text)
    let kw = if ks.width >= 0 { box_w_of(ks) } else { iw }
    let kh = if ks.height >= 0 { box_h_of(ks) } else { ih }
    let mut ax = abs_cb_x
    let mut ay = abs_cb_y
    if ks.left != UNSET {
      ax = abs_cb_x + ks.left
    } else if ks.right != UNSET {
      ax = abs_cb_x + abs_cb_w - ks.right - kw
    }
    if ks.top != UNSET {
      ay = abs_cb_y + ks.top
    } else if ks.bottom != UNSET {
      ay = abs_cb_y + abs_cb_h - ks.bottom - kh
    }
    let _ = lay_constrained(doc, k, ax, ay, kw, kh, get_style, measure_text, ctx)
  }

  place(ctx, node, x, y, box_w, box_h)
  (box_w, box_h)
}

/// 以指定 border-box 尺寸布局一个元素（flex item / absolute child）。
fn lay_constrained(
  doc : @dom.Document,
  node : Int,
  x : Int,
  y : Int,
  w : Int,
  h : Int,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
  ctx : Ctx,
) -> (Int, Int) {
  let st = get_style(node)
  if st.display == "none" {
    return (0, 0)
  }
  let tag = doc.tag(node)
  let w = clamp_dim(w, min_box_w(st), max_box_w(st))
  let h = clamp_dim(h, min_box_h(st), max_box_h(st))
  if is_replaced(tag) {
    place(ctx, node, x, y, w, h)
    return (w, h)
  }
  // 构造一个覆盖了 width/height 的样式视图：布局内部会尊重固定尺寸。
  let st2 = {
    ..st,
    width: w,
    height: h,
  }
  // 不能把 st2 注入 get_style；layout_node 会重新取 st（原 width 可能 auto）。
  // 所以这里用简化：直接按 st2 递归内部（复用 layout_node 的逻辑需传覆盖）。
  // 为避免重复实现，layout_node 改为可接收 override；这里通过临时策略：
  // 先按 st2 计算内容布局（调用 layout_contents），再 place。
  let auto_h = st.height < 0
  let ch = layout_contents(doc, node, x, y, w, h, st2, get_style, measure_text, ctx)
  if auto_h {
    let real_h = (ch + st.padding_top + st.padding_bottom).max(h)
    if real_h != h {
      ctx.boxes.set(node, { node, x, y, w, h: real_h })
    }
    (w, real_h)
  } else {
    (w, h)
  }
}

/// 以固定 border-box 尺寸布局元素内部（供 layout_node 与 lay_constrained 复用）。
fn layout_contents(
  doc : @dom.Document,
  node : Int,
  x : Int,
  y : Int,
  box_w : Int,
  box_h : Int,
  st : StyleView,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
  ctx : Ctx,
) -> Int {
  let cw = content_width(box_w, st)
  let mut content_h = 0
  let cx = x + st.padding_left
  let cy = y + st.padding_top
  let kids = doc.children(node)
  let flow : Array[Int] = []
  let abs : Array[Int] = []
  for k in kids {
    if doc.is_element(k) {
      if doc.tag(node) == "details" && !doc.has_attr(node, "open") && doc.tag(k) != "summary" {
        continue
      }
      if is_html_tex_source(doc, k) {
        continue
      }
      if doc.tag(node) == "canvas" && doc.get_attr(node, "content") == Some("drawable") && doc.has_attr(k, "drawable") {
        continue
      }
      let ks = get_style(k)
      if ks.display == "none" {
        continue
      }
      if is_absolute(ks) {
        abs.push(k)
      } else {
        flow.push(k)
      }
    } else if doc.is_text(k) {
      if !is_blank_text(doc, k) || !is_flex(st) {
        flow.push(k)
      }
    }
  }
  if is_flex(st) {
    let row = st.flex_direction != "column"
    let n = flow.length()
    let item_w : Array[Int] = Array::make(n, 0)
    let item_h : Array[Int] = Array::make(n, 0)
    let mut total_main = 0
    let mut max_cross = 0
    let mut i = 0
    while i < n {
      let k = flow[i]
      if doc.is_text(k) {
        let tm = measure_text(doc.text_content(k), st)
        let tw = natural_inline_width(doc.text_content(k), st, measure_text)
        let th = line_height_px(st).max(tm.height)
        item_w[i] = tw
        item_h[i] = th
        total_main += if row { tw } else { th }
        let cross = if row { th } else { tw }
        if cross > max_cross { max_cross = cross }
      } else {
        let ks = get_style(k)
        let (iw, ih) = intrinsic_size(doc, k, ks, get_style, measure_text)
        let mut kw = if ks.width >= 0 { box_w_of(ks) } else { iw }
        let mut kh = if ks.height >= 0 { box_h_of(ks) } else { ih }
        if row {
          if ks.flex_basis >= 0 {
            kw = if ks.border_box { ks.flex_basis } else { ks.flex_basis + ks.padding_left + ks.padding_right }
          }
        } else {
          if ks.flex_basis >= 0 {
            kh = if ks.border_box { ks.flex_basis } else { ks.flex_basis + ks.padding_top + ks.padding_bottom }
          }
        }
        item_w[i] = kw
        item_h[i] = kh
        total_main += if row { kw } else { kh }
        let cross = if row { kh } else { kw }
        if cross > max_cross { max_cross = cross }
      }
      i += 1
    }
    if row && st.flex_wrap != "nowrap" && n > 0 {
      content_h = layout_flex_wrap_rows(doc, flow, item_w, item_h, cx, cy, cw, st, get_style, measure_text, ctx)
    } else if !row && st.flex_wrap != "nowrap" && st.height >= 0 && n > 0 {
      content_h = layout_flex_wrap_cols(doc, flow, item_w, item_h, cx, cy, content_height(box_h, st), st, get_style, measure_text, ctx)
    } else {
    let gap_total = if n > 1 { (n - 1) * st.gap } else { 0 }
    let mut main_total = total_main + gap_total
    let main_size = if row { cw } else { content_height(box_h, st) }
    let cross_size = if row { content_height(box_h, st) } else { cw }
    if main_total > main_size && main_size >= 0 {
      main_total = apply_flex_shrink(doc, flow, item_w, item_h, main_size, gap_total, row, get_style)
    }
    let mut main_free = (main_size - main_total).max(0)
    if main_free > 0 {
      let mut total_grow = 0.0
      let mut gi = 0
      while gi < n {
        let gk = flow[gi]
        if doc.is_element(gk) {
          let gs = get_style(gk)
          if gs.flex_grow > 0.0 {
            total_grow += gs.flex_grow
          }
        }
        gi += 1
      }
      if total_grow > 0.0 {
        let used_grow = apply_flex_grow(doc, flow, item_w, item_h, main_free, row, get_style)
        main_total += used_grow
        main_free -= used_grow
      }
    }
    let mut start = 0
    let mut between = st.gap
    if st.justify_content == "center" {
      start = main_free / 2
    } else if st.justify_content == "flex-end" || st.justify_content == "end" {
      start = main_free
    } else if st.justify_content == "space-between" && n > 1 {
      between = st.gap + main_free / (n - 1)
    } else if st.justify_content == "space-around" && n > 0 {
      let extra = main_free / n
      start = extra / 2
      between = st.gap + extra
    }
    let mut pos = if row { cx + start } else { cy + start }
    i = 0
    while i < n {
      let k = flow[i]
      let mut iw = item_w[i]
      let mut ih = item_h[i]
      if row {
        if st.align_items == "stretch" && doc.is_element(k) && get_style(k).height < 0 && !get_style(k).inline_block {
          ih = cross_size
        }
        let mut yy = cy
        if st.align_items == "center" {
          yy = cy + (cross_size - ih) / 2
        } else if st.align_items == "flex-end" || st.align_items == "end" {
          yy = cy + cross_size - ih
        }
        if doc.is_text(k) {
          let _ = layout_node(doc, k, pos, yy, iw, ih, st, get_style, measure_text, ctx)
        } else {
          let _ = lay_constrained(doc, k, pos, yy, iw, ih, get_style, measure_text, ctx)
        }
        pos += iw + between
      } else {
        if st.align_items == "stretch" && doc.is_element(k) && get_style(k).width < 0 && !get_style(k).inline_block {
          iw = cross_size
        }
        let mut xx = cx
        if st.align_items == "center" {
          xx = cx + (cross_size - iw) / 2
        } else if st.align_items == "flex-end" || st.align_items == "end" {
          xx = cx + cross_size - iw
        }
        if doc.is_text(k) {
          let _ = layout_node(doc, k, xx, pos, iw, ih, st, get_style, measure_text, ctx)
        } else {
          let _ = lay_constrained(doc, k, xx, pos, iw, ih, get_style, measure_text, ctx)
        }
        pos += ih + between
      }
      i += 1
    }
    content_h = if row { cross_size } else { main_total }
    }
  } else {
    let mut cur_y = cy
    let mut i = 0
    while i < flow.length() {
      let k = flow[i]
      if is_inline_start(doc, k, get_style) {
        let group : Array[Int] = []
        let mut j = i
        while j < flow.length() {
          let kk = flow[j]
          if doc.is_text(kk) {
            group.push(kk)
            j += 1
          } else if doc.is_element(kk) && is_inline_level(doc, kk, get_style) {
            group.push(kk)
            j += 1
          } else {
            break
          }
        }
        let ih = layout_inline_group(doc, node, group, cx, cur_y, cw, st, get_style, measure_text, ctx)
        cur_y += ih
        i = j
      } else if doc.is_text(k) {
        i += 1
      } else {
        let ks = get_style(k)
        cur_y += ks.margin_top
        let (kw, kh) = layout_node(doc, k, cx, cur_y, cw, box_h, st, get_style, measure_text, ctx)
        let _ = kw
        cur_y += kh + ks.margin_bottom
        i += 1
      }
    }
    content_h = (cur_y - cy).max(0)
  }
  // absolute children
  for k in abs {
    let ks = get_style(k)
    let (iw, ih) = intrinsic_size(doc, k, ks, get_style, measure_text)
    let kw = if ks.width >= 0 { box_w_of(ks) } else { iw }
    let kh = if ks.height >= 0 { box_h_of(ks) } else { ih }
    let mut ax = x
    let mut ay = y
    if ks.left != UNSET {
      ax = x + ks.left
    } else if ks.right != UNSET {
      ax = x + box_w - ks.right - kw
    }
    if ks.top != UNSET {
      ay = y + ks.top
    } else if ks.bottom != UNSET {
      ay = y + box_h - ks.bottom - kh
    }
    let _ = lay_constrained(doc, k, ax, ay, kw, kh, get_style, measure_text, ctx)
  }
  place(ctx, node, x, y, box_w, box_h)
  content_h
}


/// flex-shrink：主轴空间不足时，按 (flex_shrink × 当前尺寸) 权重收缩，下界为子项 min-width/min-height（≥0）。
fn apply_flex_shrink(
  doc : @dom.Document,
  flow : Array[Int],
  item_w : Array[Int],
  item_h : Array[Int],
  main_size : Int,
  gap_total : Int,
  row : Bool,
  get_style : (Int) -> StyleView,
) -> Int {
  let n = flow.length()
  let mut main_total = gap_total
  for i = 0; i < n; i = i + 1 { main_total += if row { item_w[i] } else { item_h[i] } }
  let mut deficit = main_total - main_size
  if deficit <= 0 || n == 0 { return main_total }

  let frozen : Array[Bool] = Array::make(n, false)
  let mut guard_round = 0
  while deficit > 0 && guard_round < 8 {
    guard_round += 1
    let mut scaled_sum = 0.0
    for i = 0; i < n; i = i + 1 {
      if frozen[i] { continue }
      if !doc.is_element(flow[i]) { frozen[i] = true; continue }
      let shrink = get_style(flow[i]).flex_shrink
      let sz = if row { item_w[i] } else { item_h[i] }
      if shrink > 0.0 && sz > 0 { scaled_sum += shrink * sz.to_double() } else { frozen[i] = true }
    }
    if scaled_sum <= 0.0001 { break }
    let mut changed = 0
    let target_def = deficit.to_double()
    for i = 0; i < n; i = i + 1 {
      if frozen[i] { continue }
      let ks = get_style(flow[i])
      let shrink = ks.flex_shrink
      let cur_sz = if row { item_w[i] } else { item_h[i] }
      if shrink <= 0.0 { frozen[i] = true; continue }
      let sub = (target_def * (shrink * cur_sz.to_double()) / scaled_sum).to_int()
      let min_sz = (if row { min_box_w(ks) } else { min_box_h(ks) }).max(0)
      let new_sz = (cur_sz - sub).max(min_sz).max(0)
      if new_sz < cur_sz {
        if row { item_w[i] = new_sz } else { item_h[i] = new_sz }
        changed += cur_sz - new_sz
      }
      if new_sz <= min_sz { frozen[i] = true }
    }
    if changed == 0 { break }
    deficit -= changed
  }
  main_total = gap_total
  for i = 0; i < n; i = i + 1 { main_total += if row { item_w[i] } else { item_h[i] } }
  main_total
}

/// flex-grow 分配（尊重 max-width / max-height 上限，达上限项冻结后把剩余空间分给未达上限项）。
fn apply_flex_grow(
  doc : @dom.Document,
  flow : Array[Int],
  item_w : Array[Int],
  item_h : Array[Int],
  main_free : Int,
  row : Bool,
  get_style : (Int) -> StyleView,
) -> Int {
  let n = flow.length()
  let mut rem_free = main_free
  let active_g : Array[Bool] = Array::make(n, false)
  for k = 0; k < n; k = k + 1 { active_g[k] = doc.is_element(flow[k]) && get_style(flow[k]).flex_grow > 0.0 }
  for round = 0; round < 6 && rem_free > 0; round = round + 1 {
    let mut wsum = 0.0
    for k = 0; k < n; k = k + 1 { if active_g[k] { wsum += get_style(flow[k]).flex_grow } }
    if wsum <= 0.0001 { break }
    let mut used = 0
    let cur_free = rem_free
    for k = 0; k < n; k = k + 1 {
      if !active_g[k] { continue }
      let gs = get_style(flow[k])
      let add = (cur_free.to_double() * (gs.flex_grow / wsum)).to_int()
      if add <= 0 { continue }
      let cur = if row { item_w[k] } else { item_h[k] }
      let cap = if row { max_box_w(gs) } else { max_box_h(gs) }
      let capped = clamp_dim(cur + add, -1, cap)
      let real_add = capped - cur
      if row { item_w[k] = cur + real_add } else { item_h[k] = cur + real_add }
      used += real_add
      if cap >= 0 && (cur + real_add) >= cap { active_g[k] = false }
    }
    rem_free -= used
    if used == 0 { break }
  }
  main_free - rem_free
}

/// 布局整个文档：以 body 为根（body 宽度 = viewport 宽；高度 auto）。
pub fn layout_document(
  doc : @dom.Document,
  viewport_w : Int,
  viewport_h : Int,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
) -> Layout {
  let ctx : Ctx = { boxes: Map([]), runs: [], iboxes: [] }
  let bodies = doc.elements_by_tag("body")
  let root = if bodies.length() > 0 {
    bodies[0]
  } else {
    let els = doc.elements()
    if els.length() > 0 { els[0] } else { -1 }
  }
  if root < 0 {
    return { boxes: ctx.boxes, text_runs: [], inline_boxes: [], viewport_w, viewport_h }
  }
  let st = get_style(root)
  // 根 body：margin 参与定位与可用宽（C99 口径：body margin:16 → x=16,w=viewport-32,h=viewport）。
  let ml = st.margin_left.max(0)
  let mt = st.margin_top.max(0)
  let mr = st.margin_right.max(0)
  let root_x = ml
  let root_y = mt
  let root_w = if st.width >= 0 { box_w_of(st) } else { (viewport_w - ml - mr).max(0) }
  let root_h = viewport_h
  let st2 = {
    ..st,
    width: root_w,
    height: root_h,
  }
  let _ = layout_contents(doc, root, root_x, root_y, root_w, root_h, st2, get_style, measure_text, ctx)
  // 让 body 至少覆盖 viewport（背景绘制用）
  match ctx.boxes.get(root) {
    Some(b) =>
      if b.h < viewport_h {
        ctx.boxes.set(root, { ..b, h: viewport_h })
      }
    None => ()
  }
  { boxes: ctx.boxes, text_runs: ctx.runs, inline_boxes: ctx.iboxes, viewport_w, viewport_h }
}

/// 布局指定元素子树（供 HTML-in-Canvas drawable 快照独立排版）：
/// 根盒放在 (0,0)，宽优先取自身 CSS width，否则填满 viewport_w；margin 置 0。
pub fn layout_subtree(
  doc : @dom.Document,
  root : Int,
  viewport_w : Int,
  viewport_h : Int,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
) -> Layout {
  let ctx : Ctx = { boxes: Map([]), runs: [], iboxes: [] }
  if root < 0 || !doc.is_element(root) {
    return { boxes: ctx.boxes, text_runs: [], inline_boxes: [], viewport_w, viewport_h }
  }
  let st = get_style(root)
  let w = if st.width >= 0 { box_w_of(st) } else { viewport_w }
  let st2 = {
    ..st,
    width: w,
    position: "static",
    margin_left: 0,
    margin_top: 0,
    margin_right: 0,
    margin_bottom: 0,
  }
  let ch = layout_contents(doc, root, 0, 0, w, viewport_h, st2, get_style, measure_text, ctx)
  let root_h = if st.height >= 0 { box_h_of(st) } else { ch + st.padding_top + st.padding_bottom }
  ctx.boxes.set(root, { node: root, x: 0, y: 0, w, h: root_h.max(0) })
  { boxes: ctx.boxes, text_runs: ctx.runs, inline_boxes: ctx.iboxes, viewport_w, viewport_h }
}
