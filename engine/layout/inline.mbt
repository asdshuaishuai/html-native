// engine/layout/inline.mbt — 行内格式化上下文（IFC）
//
// 实现：块容器内连续的行内级子项（文本节点 / display:inline 元素 / <br> /
// inline 替换元素）→ token 化（空白折叠、CJK 逐字、拉丁按词）→ 贪心换行 →
// 行高/基线/text-align → TextRun + InlineBox 片段。flex 容器不走 IFC（子项块化）。

struct InlinePiece {
  is_break : Bool
  is_atomic : Bool
  is_space : Bool
  nowrap : Bool
  node : Int
  text : String
  st : StyleView
  w : Int
  asc : Int
  desc : Int
  line_h : Int
  atomic_w : Int
  atomic_h : Int
}

fn line_height_px(st : StyleView) -> Int {
  let fs = if st.font_size < 1 { 1 } else { st.font_size }
  let v = Float::from_int(fs) * Float::from_double(st.line_height)
  let i = v.to_int()
  let lh = if i < 1 { 1 } else { i }
  if v > Float::from_int(lh) { lh + 1 } else { lh }
}

fn is_cjk_char(ch : Char) -> Bool {
  let c = ch.to_int()
  (c >= 0x2E80 && c <= 0x9FFF) || (c >= 0xF900 && c <= 0xFAFF) || (c >= 0xFF00 && c <= 0xFFEF) || (c >= 0x3040 && c <= 0x30FF)
}

// 文本测量缓存（按 text + 影响测量的样式字段）：重复段落/标签在布局期只测一次；
// 真实引擎 measure_text 会走宿主 shape 缓存，这里再省去每次 token 的 Map 查找与键构造。
let measure_cache : Ref[Map[String, TextMetrics]] = { val: Map([]) }

fn cached_measure(
  text : String,
  st : StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
) -> TextMetrics {
  let key = text + "|" + st.font_size.to_string() + "|" + st.font_weight.to_string() + "|" + st.font_italic.to_string() + "|" + st.font_family
  match measure_cache.val.get(key) {
    Some(m) => m
    None => {
      let m = measure_text(text, st)
      if measure_cache.val.length() < 40000 {
        measure_cache.val.set(key, m)
      }
      m
    }
  }
}

fn make_text_piece(
  text : String,
  node : Int,
  st : StyleView,
  is_space : Bool,
  nowrap : Bool,
  measure_text : (String, StyleView) -> TextMetrics,
) -> InlinePiece {
  let m = cached_measure(text, st, measure_text)
  let lh = line_height_px(st).max(m.height)
  {
    is_break: false,
    is_atomic: false,
    is_space,
    nowrap,
    node,
    text,
    st,
    w: m.width,
    asc: m.ascent,
    desc: m.descent,
    line_h: lh,
    atomic_w: 0,
    atomic_h: 0,
  }
}

fn make_break_piece(st : StyleView, node : Int) -> InlinePiece {
  {
    is_break: true,
    is_atomic: false,
    is_space: false,
    nowrap: false,
    node,
    text: "",
    st,
    w: 0,
    asc: 0,
    desc: 0,
    line_h: line_height_px(st),
    atomic_w: 0,
    atomic_h: 0,
  }
}

fn push_pre_pieces(
  text : String,
  node : Int,
  st : StyleView,
  pieces : Array[InlinePiece],
  measure_text : (String, StyleView) -> TextMetrics,
) -> Unit {
  let mut line = StringBuilder()
  let mut has_content = false
  let mut last_cr = false
  for ch in text {
    let c = ch.to_int()
    if c == 10 || c == 13 {
      if c == 10 && last_cr {
        last_cr = false
        continue
      }
      last_cr = c == 13
      if has_content {
        pieces.push(make_text_piece(line.to_string(), node, st, false, true, measure_text))
      }
      pieces.push(make_break_piece(st, node))
      line = StringBuilder()
      has_content = false
    } else {
      last_cr = false
      line.write_char(ch)
      has_content = true
    }
  }
  if has_content {
    pieces.push(make_text_piece(line.to_string(), node, st, false, true, measure_text))
  }
}

fn push_text_pieces(
  text : String,
  node : Int,
  st : StyleView,
  pieces : Array[InlinePiece],
  measure_text : (String, StyleView) -> TextMetrics,
) -> Unit {
  let ws = st.white_space
  if ws == "pre" || ws == "pre-wrap" {
    push_pre_pieces(text, node, st, pieces, measure_text)
    return
  }
  if ws == "nowrap" {
    // 折叠空白但不换行：整段作为一个 token。
    let sb = StringBuilder()
    let mut pending = false
    let mut started = false
    for ch in text {
      let c = ch.to_int()
      if c == 32 || c == 9 || c == 10 || c == 13 {
        if started {
          pending = true
        }
      } else {
        if pending {
          sb.write_char(' ')
          pending = false
        }
        sb.write_char(ch)
        started = true
      }
    }
    let s = sb.to_string()
    if started {
      pieces.push(make_text_piece(s, node, st, false, true, measure_text))
    }
    return
  }
  // normal：空白折叠为单 space；拉丁连续串为词；CJK 逐字。
  let mut word = StringBuilder()
  let mut has_word = false
  let mut pending_space = false
  for ch in text {
    let c = ch.to_int()
    let is_ws = c == 32 || c == 9 || c == 10 || c == 13
    if is_ws {
      if has_word {
        pieces.push(make_text_piece(word.to_string(), node, st, false, false, measure_text))
        word = StringBuilder()
        has_word = false
      }
      pending_space = true
    } else if is_cjk_char(ch) {
      if has_word {
        pieces.push(make_text_piece(word.to_string(), node, st, false, false, measure_text))
        word = StringBuilder()
        has_word = false
      }
      if pending_space {
        pieces.push(make_text_piece(" ", node, st, true, false, measure_text))
        pending_space = false
      }
      pieces.push(make_text_piece(ch.to_string(), node, st, false, false, measure_text))
    } else {
      if pending_space {
        pieces.push(make_text_piece(" ", node, st, true, false, measure_text))
        pending_space = false
      }
      word.write_char(ch)
      has_word = true
    }
  }
  if has_word {
    pieces.push(make_text_piece(word.to_string(), node, st, false, false, measure_text))
  }
  if pending_space {
    pieces.push(make_text_piece(" ", node, st, true, false, measure_text))
  }
}

fn flatten_inline_node(
  doc : @dom.Document,
  node : Int,
  parent_st : StyleView,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
  pieces : Array[InlinePiece],
) -> Unit {
  if doc.is_text(node) {
    push_text_pieces(doc.text_content(node), node, parent_st, pieces, measure_text)
    return
  }
  if !doc.is_element(node) {
    return
  }
  let tag = doc.tag(node)
  if tag == "br" {
    pieces.push(make_break_piece(parent_st, node))
    return
  }
  let st = get_style(node)
  if st.display == "none" {
    return
  }
  if is_replaced(tag) {
    if st.inline {
      let (w, h) = replaced_size(doc, node, st)
      let lh = line_height_px(st).max(h)
      pieces.push({
        is_break: false,
        is_atomic: true,
        is_space: false,
        nowrap: true,
        node,
        text: "",
        st,
        w,
        asc: h,
        desc: 0,
        line_h: lh,
        atomic_w: w,
        atomic_h: h,
      })
    }
    return
  }
  if st.inline && st.inline_block {
    let (iw, ih) = intrinsic_size(doc, node, st, get_style, measure_text)
    let w = if st.width >= 0 { st.width } else { iw }
    let h = if st.height >= 0 { st.height } else { ih }
    let lh = line_height_px(st).max(h)
    pieces.push({
      is_break: false,
      is_atomic: true,
      is_space: false,
      nowrap: true,
      node,
      text: "",
      st,
      w,
      asc: h,
      desc: 0,
      line_h: lh,
      atomic_w: w,
      atomic_h: h,
    })
    return
  }
  if st.inline {
    for k in doc.children(node) {
      flatten_inline_node(doc, k, st, get_style, measure_text, pieces)
    }
  }
}

fn add_inline_fragments(
  doc : @dom.Document,
  block_node : Int,
  node : Int,
  cx : Int,
  width : Int,
  get_style : (Int) -> StyleView,
  frags : Array[(Int, Int, Int)],
) -> Unit {
  let mut anc = doc.parent(node)
  while anc >= 0 && anc != block_node {
    if doc.is_element(anc) {
      let ast = get_style(anc)
      if ast.inline && !ast.inline_block {
        let f0 = cx - ast.padding_left
        let f1 = cx + width + ast.padding_right
        let mut found = false
        let mut k = 0
        while k < frags.length() {
          let (fnode, fa, fb) = frags[k]
          if fnode == anc {
            frags[k] = (fnode, fa.min(f0), fb.max(f1))
            found = true
            break
          }
          k += 1
        }
        if !found {
          frags.push((anc, f0, f1))
        }
      }
    }
    anc = doc.parent(anc)
  }
}

fn place_inline_line(
  doc : @dom.Document,
  block_node : Int,
  line : Array[InlinePiece],
  start_x : Int,
  y : Int,
  cw : Int,
  align : String,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
  ctx : Ctx,
) -> Int {
  let mut n = line.length()
  while n > 0 && line[n - 1].is_space {
    n -= 1
  }
  if n == 0 {
    return 0
  }
  let mut line_w = 0
  let mut max_asc = 0
  let mut max_desc = 0
  let mut line_h = 0
  let mut i = 0
  while i < n {
    let p = line[i]
    line_w += p.w
    if p.asc > max_asc { max_asc = p.asc }
    if p.desc > max_desc { max_desc = p.desc }
    if p.line_h > line_h { line_h = p.line_h }
    i += 1
  }
  if line_h < max_asc + max_desc {
    line_h = max_asc + max_desc
  }
  let baseline = y + (line_h - (max_asc + max_desc)) / 2 + max_asc
  let mut offset = 0
  if align == "center" {
    offset = ((cw - line_w) / 2).max(0)
  } else if align == "right" || align == "end" {
    offset = (cw - line_w).max(0)
  }
  let mut cx = start_x + offset
  let frags : Array[(Int, Int, Int)] = []
  i = 0
  while i < n {
    let p = line[i]
    if p.is_atomic {
      let ay = baseline - p.asc
      let _ = lay_constrained(doc, p.node, cx, ay, p.atomic_w, p.atomic_h, get_style, measure_text, ctx)
      add_inline_fragments(doc, block_node, p.node, cx, p.atomic_w, get_style, frags)
      cx += p.atomic_w
    } else {
      ctx.runs.push({
        node: p.node,
        x: cx,
        y,
        baseline,
        width: p.w,
        height: p.asc + p.desc,
        text: p.text,
      })
      // 内联祖先的背景片段（含 padding 扩展；同元素同行合并）
      add_inline_fragments(doc, block_node, p.node, cx, p.w, get_style, frags)
      cx += p.w
    }
    i += 1
  }
  for f in frags {
    let (fnode, fa, fb) = f
    ctx.iboxes.push({ node: fnode, x: fa, y, w: fb - fa, h: line_h })
  }
  line_h
}

/// 自然单行宽度（按 IFC 同样的 token 切分求和，避免整串 shaping 与逐 token 的 kerning 差导致 flex 自动宽换行）。
fn natural_inline_width(
  text : String,
  st : StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
) -> Int {
  let pieces : Array[InlinePiece] = []
  push_text_pieces(text, 0, st, pieces, measure_text)
  if pieces.length() == 0 {
    return 0
  }
  let pre = st.white_space == "pre" || st.white_space == "pre-wrap"
  if pre {
    let mut maxw = 0
    let mut cur = 0
    for p in pieces {
      if p.is_break {
        if cur > maxw { maxw = cur }
        cur = 0
      } else {
        cur += p.w
      }
    }
    if cur > maxw { maxw = cur }
    return maxw
  }
  let mut start = 0
  let mut end = pieces.length()
  while start < end && pieces[start].is_space {
    start += 1
  }
  while end > start && pieces[end - 1].is_space {
    end -= 1
  }
  let mut w = 0
  let mut i = start
  while i < end {
    w += pieces[i].w
    i += 1
  }
  w
}

/// 判断节点是否开启一段行内内容（非空白文本 / inline 元素 / br）。
fn is_inline_start(doc : @dom.Document, node : Int, get_style : (Int) -> StyleView) -> Bool {
  if doc.is_text(node) {
    return !is_blank_text(doc, node)
  }
  if !doc.is_element(node) {
    return false
  }
  if doc.tag(node) == "br" {
    return true
  }
  let st = get_style(node)
  st.display != "none" && st.inline
}

/// 行内段内可继续收集的节点（文本（含空白）/ inline 元素 / br）。
fn is_inline_level(doc : @dom.Document, node : Int, get_style : (Int) -> StyleView) -> Bool {
  if doc.is_text(node) {
    return true
  }
  if !doc.is_element(node) {
    return false
  }
  if doc.tag(node) == "br" {
    return true
  }
  let st = get_style(node)
  st.display != "none" && st.inline
}

struct CachedRun {
  rx : Int
  ry : Int
  rbase : Int
  w : Int
  h : Int
  text : String
}

struct CachedIfc {
  runs : Array[CachedRun]
  height : Int
}

// 单文本节点 IFC 结果缓存（key=text+相关样式+cw）：重复段落/标签只布局一次。
let ifc_cache : Ref[Map[String, CachedIfc]] = { val: Map([]) }

/// 布局一段连续行内子项；返回 IFC 总高度。
fn layout_inline_group(
  doc : @dom.Document,
  block_node : Int,
  group : Array[Int],
  x : Int,
  y : Int,
  cw : Int,
  block_st : StyleView,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
  ctx : Ctx,
) -> Int {
  let single_text = group.length() == 1 && doc.is_text(group[0])
  let mut ckey = ""
  if single_text {
    ckey = doc.text_content(group[0]) + "|" + block_st.font_size.to_string() + "|" + block_st.font_family + "|" + block_st.font_weight.to_string() + "|" + block_st.font_italic.to_string() + "|" + block_st.line_height.to_string() + "|" + block_st.text_align + "|" + block_st.white_space + "|" + cw.to_string()
    match ifc_cache.val.get(ckey) {
      Some(c) => {
        for r in c.runs {
          ctx.runs.push({
            node: group[0],
            x: x + r.rx,
            y: y + r.ry,
            baseline: y + r.rbase,
            width: r.w,
            height: r.h,
            text: r.text,
          })
        }
        return c.height
      }
      None => ()
    }
  }
  let run_start = ctx.runs.length()
  let pieces : Array[InlinePiece] = []
  for node in group {
    flatten_inline_node(doc, node, block_st, get_style, measure_text, pieces)
  }
  if pieces.length() == 0 {
    return 0
  }
  // 超宽词（非 nowrap/pre）按字符硬断；其他 token 原样。
  let work : Array[InlinePiece] = []
  for p in pieces {
    if !p.is_break && !p.is_atomic && !p.is_space && !p.nowrap && p.w > cw && p.text.length() > 1 {
      for ch in p.text {
        work.push(make_text_piece(ch.to_string(), p.node, p.st, false, false, measure_text))
      }
    } else {
      work.push(p)
    }
  }
  let align = block_st.text_align
  let block_nowrap = block_st.white_space == "nowrap" || block_st.white_space == "pre"
  let mut line : Array[InlinePiece] = []
  let mut line_w = 0
  let mut cur_y = y
  let mut i = 0
  while i < work.length() {
    let p = work[i]
    if p.is_break {
      if line.length() > 0 {
        let h = place_inline_line(doc, block_node, line, x, cur_y, cw, align, get_style, measure_text, ctx)
        cur_y += h
        line = []
        line_w = 0
      } else {
        cur_y += line_height_px(block_st)
      }
      i += 1
      continue
    }
    if p.is_space {
      if line.length() == 0 || line[line.length() - 1].is_space {
        i += 1
        continue
      }
    }
    let fits = line_w + p.w <= cw || line.length() == 0 || block_nowrap
    if line.length() > 0 && !fits {
      let h = place_inline_line(doc, block_node, line, x, cur_y, cw, align, get_style, measure_text, ctx)
      cur_y += h
      line = []
      line_w = 0
      if p.is_space {
        i += 1
        continue
      }
    }
    line.push(p)
    line_w += p.w
    i += 1
  }
  if line.length() > 0 {
    let h = place_inline_line(doc, block_node, line, x, cur_y, cw, align, get_style, measure_text, ctx)
    cur_y += h
  }
  let total_h = cur_y - y
  if single_text && ctx.runs.length() > run_start && ifc_cache.val.length() < 5000 {
    let crs : Array[CachedRun] = []
    let mut i = run_start
    while i < ctx.runs.length() {
      let r = ctx.runs[i]
      crs.push({ rx: r.x - x, ry: r.y - y, rbase: r.baseline - y, w: r.width, h: r.height, text: r.text })
      i += 1
    }
    ifc_cache.val.set(ckey, { runs: crs, height: total_h })
  }
  total_h
}
