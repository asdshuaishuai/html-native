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
  justify_content : String
  align_items : String
  gap : Int
  width : Int
  height : Int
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
}

pub fn StyleView::default() -> StyleView {
  {
    display: "block",
    position: "static",
    flex_direction: "row",
    justify_content: "flex-start",
    align_items: "stretch",
    gap: 0,
    width: AUTO,
    height: AUTO,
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
  }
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
  viewport_w : Int
  viewport_h : Int
}

fn is_replaced(tag : String) -> Bool {
  tag == "img" || tag == "hn-mesh" || tag == "hn-scene" || tag == "canvas" || tag == "video"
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
  measure_text : (String, Int) -> (Int, Int),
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
      let (tw, th) = measure_text(txt, st.font_size)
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
    // block：子块纵向堆叠；宽度取最宽子项
    w = max_w + pl
    h = sum_h + pt
  } else {
    // 纯文本
    w = max_w + pl
    h = (text_h.max(sum_h)) + pt
  }
  (w, h)
}

fn place(
  boxes : Map[Int, Box],
  node : Int,
  x : Int,
  y : Int,
  w : Int,
  h : Int,
) -> Unit {
  boxes.set(node, { node, x, y, w: w.max(0), h: h.max(0) })
}

/// 布局一个节点；返回该节点 border-box 尺寸。
/// `x,y` 是节点 border-box 左上角（若 absolute 由调用者算好）。
fn layout_node(
  doc : @dom.Document,
  node : Int,
  x : Int,
  y : Int,
  avail_w : Int,
  avail_h : Int,
  parent_st : StyleView,
  get_style : (Int) -> StyleView,
  measure_text : (String, Int) -> (Int, Int),
  boxes : Map[Int, Box],
) -> (Int, Int) {
  if doc.is_text(node) {
    let txt = doc.text_content(node)
    let (tw, th) = measure_text(txt, parent_st.font_size)
    place(boxes, node, x, y, tw, th)
    return (tw, th)
  }
  if !doc.is_element(node) {
    return (0, 0)
  }
  let st = get_style(node)
  if st.display == "none" {
    return (0, 0)
  }
  let tag = doc.tag(node)
  // ---- replaced ----
  if is_replaced(tag) {
    let (w, h) = replaced_size(doc, node, st)
    place(boxes, node, x, y, w, h)
    return (w, h)
  }
  // ---- 决定 border-box 尺寸 ----
  let mut box_w = st.width
  let mut box_h = st.height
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
      if !is_blank_text(doc, k) {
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
        let (tw, th) = measure_text(doc.text_content(k), st.font_size)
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
        let kw = if ks.width >= 0 { ks.width } else { iw }
        let kh = if ks.height >= 0 { ks.height } else { ih }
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
    let gap_total = if n > 1 { (n - 1) * st.gap } else { 0 }
    let main_total = total_main + gap_total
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
    let main_free = (main_size - main_total).max(0)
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
        if st.align_items == "stretch" && doc.is_element(k) && get_style(k).height < 0 {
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
          let _ = layout_node(doc, k, pos, yy, iw, ih, st, get_style, measure_text, boxes)
        } else {
          // 直接把已确定尺寸传入：临时用 style 覆盖不可行，改走 layout_node_constrained
          let _ = lay_constrained(doc, k, pos, yy, iw, ih, get_style, measure_text, boxes)
        }
        pos += iw + between
      } else {
        if st.align_items == "stretch" && doc.is_element(k) && get_style(k).width < 0 {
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
          let _ = layout_node(doc, k, xx, pos, iw, ih, st, get_style, measure_text, boxes)
        } else {
          let _ = lay_constrained(doc, k, xx, pos, iw, ih, get_style, measure_text, boxes)
        }
        pos += ih + between
      }
      i += 1
    }
    content_h = if row { cross_size } else { main_total }
  } else {
    // 普通 block 流：子项纵向堆叠
    let mut cur_y = cy
    let mut prev_margin_bottom = 0
    let mut first = true
    for k in flow {
      if doc.is_text(k) {
        if is_blank_text(doc, k) {
          continue
        }
        let (tw, th) = measure_text(doc.text_content(k), st.font_size)
        place(boxes, k, cx, cur_y, tw, th)
        cur_y += th
        first = false
      } else {
        let ks = get_style(k)
        // 块级子项：宽度 auto 填满内容宽
        let mt = ks.margin_top
        if first {
          // 第一个子项 margin-top 保留（demo 用 margin-top 控制间距）
        }
        let _ = prev_margin_bottom
        cur_y += mt
        let (kw, kh) = layout_node(doc, k, cx, cur_y, cw, avail_h, st, get_style, measure_text, boxes)
        let _ = kw
        cur_y += kh + ks.margin_bottom
        prev_margin_bottom = ks.margin_bottom
        first = false
      }
    }
    content_h = (cur_y - cy).max(0)
    if st.height < 0 {
      box_h = content_h + st.padding_top + st.padding_bottom
    }
  }

  // 绝对定位子项（相对当前元素 border-box）
  for k in abs {
    let ks = get_style(k)
    let (iw, ih) = intrinsic_size(doc, k, ks, get_style, measure_text)
    let kw = if ks.width >= 0 { ks.width } else { iw }
    let kh = if ks.height >= 0 { ks.height } else { ih }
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
    let _ = lay_constrained(doc, k, ax, ay, kw, kh, get_style, measure_text, boxes)
  }

  place(boxes, node, x, y, box_w, box_h)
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
  measure_text : (String, Int) -> (Int, Int),
  boxes : Map[Int, Box],
) -> (Int, Int) {
  let st = get_style(node)
  if st.display == "none" {
    return (0, 0)
  }
  let tag = doc.tag(node)
  if is_replaced(tag) {
    place(boxes, node, x, y, w, h)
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
  layout_contents(doc, node, x, y, w, h, st2, get_style, measure_text, boxes)
  (w, h)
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
  measure_text : (String, Int) -> (Int, Int),
  boxes : Map[Int, Box],
) -> Unit {
  let cw = content_width(box_w, st)
  let cx = x + st.padding_left
  let cy = y + st.padding_top
  let kids = doc.children(node)
  let flow : Array[Int] = []
  let abs : Array[Int] = []
  for k in kids {
    if doc.is_element(k) {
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
      if !is_blank_text(doc, k) {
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
        let (tw, th) = measure_text(doc.text_content(k), st.font_size)
        item_w[i] = tw
        item_h[i] = th
        total_main += if row { tw } else { th }
        let cross = if row { th } else { tw }
        if cross > max_cross { max_cross = cross }
      } else {
        let ks = get_style(k)
        let (iw, ih) = intrinsic_size(doc, k, ks, get_style, measure_text)
        let kw = if ks.width >= 0 { ks.width } else { iw }
        let kh = if ks.height >= 0 { ks.height } else { ih }
        item_w[i] = kw
        item_h[i] = kh
        total_main += if row { kw } else { kh }
        let cross = if row { kh } else { kw }
        if cross > max_cross { max_cross = cross }
      }
      i += 1
    }
    let gap_total = if n > 1 { (n - 1) * st.gap } else { 0 }
    let main_total = total_main + gap_total
    let main_size = if row { cw } else { content_height(box_h, st) }
    let cross_size = if row { content_height(box_h, st) } else { cw }
    let main_free = (main_size - main_total).max(0)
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
        if st.align_items == "stretch" && doc.is_element(k) && get_style(k).height < 0 {
          ih = cross_size
        }
        let mut yy = cy
        if st.align_items == "center" {
          yy = cy + (cross_size - ih) / 2
        } else if st.align_items == "flex-end" || st.align_items == "end" {
          yy = cy + cross_size - ih
        }
        if doc.is_text(k) {
          let _ = layout_node(doc, k, pos, yy, iw, ih, st, get_style, measure_text, boxes)
        } else {
          let _ = lay_constrained(doc, k, pos, yy, iw, ih, get_style, measure_text, boxes)
        }
        pos += iw + between
      } else {
        if st.align_items == "stretch" && doc.is_element(k) && get_style(k).width < 0 {
          iw = cross_size
        }
        let mut xx = cx
        if st.align_items == "center" {
          xx = cx + (cross_size - iw) / 2
        } else if st.align_items == "flex-end" || st.align_items == "end" {
          xx = cx + cross_size - iw
        }
        if doc.is_text(k) {
          let _ = layout_node(doc, k, xx, pos, iw, ih, st, get_style, measure_text, boxes)
        } else {
          let _ = lay_constrained(doc, k, xx, pos, iw, ih, get_style, measure_text, boxes)
        }
        pos += ih + between
      }
      i += 1
    }
  } else {
    let mut cur_y = cy
    for k in flow {
      if doc.is_text(k) {
        if is_blank_text(doc, k) {
          continue
        }
        let (tw, th) = measure_text(doc.text_content(k), st.font_size)
        place(boxes, k, cx, cur_y, tw, th)
        cur_y += th
      } else {
        let ks = get_style(k)
        cur_y += ks.margin_top
        let (kw, kh) = layout_node(doc, k, cx, cur_y, cw, box_h, st, get_style, measure_text, boxes)
        let _ = kw
        cur_y += kh + ks.margin_bottom
      }
    }
  }
  // absolute children
  for k in abs {
    let ks = get_style(k)
    let (iw, ih) = intrinsic_size(doc, k, ks, get_style, measure_text)
    let kw = if ks.width >= 0 { ks.width } else { iw }
    let kh = if ks.height >= 0 { ks.height } else { ih }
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
    let _ = lay_constrained(doc, k, ax, ay, kw, kh, get_style, measure_text, boxes)
  }
  place(boxes, node, x, y, box_w, box_h)
}

/// 布局整个文档：以 body 为根（body 宽度 = viewport 宽；高度 auto）。
pub fn layout_document(
  doc : @dom.Document,
  viewport_w : Int,
  viewport_h : Int,
  get_style : (Int) -> StyleView,
  measure_text : (String, Int) -> (Int, Int),
) -> Layout {
  let boxes : Map[Int, Box] = Map([])
  let bodies = doc.elements_by_tag("body")
  let root = if bodies.length() > 0 {
    bodies[0]
  } else {
    let els = doc.elements()
    if els.length() > 0 { els[0] } else { -1 }
  }
  if root < 0 {
    return { boxes, viewport_w, viewport_h }
  }
  let st = get_style(root)
  let st2 = {
    ..st,
    width: if st.width >= 0 { st.width } else { viewport_w },
    height: if st.height >= 0 { st.height } else { viewport_h },
  }
  layout_contents(doc, root, 0, 0, st2.width, st2.height, st2, get_style, measure_text, boxes)
  // 让 body 至少覆盖 viewport（背景绘制用）
  match boxes.get(root) {
    Some(b) =>
      if b.h < viewport_h {
        boxes.set(root, { ..b, h: viewport_h })
      }
    None => ()
  }
  { boxes, viewport_w, viewport_h }
}
