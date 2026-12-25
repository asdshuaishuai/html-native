// layout_wbtest.mbt — M2 布局 / IFC 白盒测试
//
// fake measure（见 w_measure）：
//   普通文本：每字符宽 8，ascent=10，descent=3，height=13；
//   粗体（font_weight>=700）：每字符宽 12，ascent=14，descent=4，height=18。
// 默认 font_size=14、line-height=1.45 → ceil(14*1.45)=21。
//
// 被测口径（数值由公式手算，不调用实现内部函数）：
//   line_h  = max over runs of max(ceil(font_size*line_height), metrics.height)
//   baseline = line_top + (line_h - (max_ascent + max_descent))/2 + max_ascent
//   max_ascent / max_descent 取行内各 run 的 metrics 最大值（可来自不同 run）。
//   TextRun.height = metrics.ascent + metrics.descent；TextRun.y = 行顶。
//   InlineBox.y = 行顶，h = 行高。
//
// 说明：用手写 get_style 属性（w/h/pl/pr/mt/mb/align/ws/fs/weight/lh/display/
// items/justify/dir/gap/inline 等）驱动布局，不依赖 @style；HTML 用 @html.parse。
// 空白字符（normal）：连续空白折叠为单空格；行首/行尾空格不占宽、不产出 run。

fn w_doc(html : String) -> @dom.Document {
  @html.parse(html)
}

/// 解析十进制整数前缀（忽略前导空白/符号以外的内容）。
fn w_int_prefix(s : String, fallback : Int) -> Int {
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

/// fake measure：普通 8px/字 asc10 desc3；粗体 12px/字 asc14 desc4。
fn w_measure(text : String, st : StyleView) -> TextMetrics {
  let mut n = 0
  for _ch in text {
    n += 1
  }
  let bold = st.font_weight >= 700
  let per = if bold { 12 } else { 8 }
  let asc = if bold { 14 } else { 10 }
  let desc = if bold { 4 } else { 3 }
  { width: n * per, height: asc + desc, ascent: asc, descent: desc }
}

/// 手写 StyleView：默认 block；span/b/i/em/a/strong/br 默认 inline；b/strong 粗体。
/// 属性：display=block|inline|inline-block|flex|none、inline=1|0、w/h、pl/pr/pt/pb、mt/mb、
///       gap、items、justify、dir、fs、weight、lh、align、ws。
fn w_style(doc : @dom.Document, id : Int) -> StyleView {
  let d = StyleView::default()
  if !doc.is_element(id) {
    return d
  }
  let tag = doc.tag(id)
  let mut inline = false
  let mut inline_block = false
  let mut display = "block"
  let mut font_size = d.font_size
  let mut font_weight = d.font_weight
  let mut line_height = d.line_height
  let mut text_align = d.text_align
  let mut white_space = d.white_space
  let mut width = d.width
  let mut height = d.height
  let mut padding_left = 0
  let mut padding_top = 0
  let mut padding_right = 0
  let mut padding_bottom = 0
  let mut margin_top = 0
  let mut margin_bottom = 0
  let mut gap = 0
  let mut flex_wrap = "nowrap"
  let mut flex_direction = "row"
  let mut justify_content = "flex-start"
  let mut align_items = "stretch"
  if tag == "span" || tag == "b" || tag == "i" || tag == "em" || tag == "a" || tag == "strong" || tag == "br" {
    inline = true
  }
  if tag == "b" || tag == "strong" {
    font_weight = 700
  }
  let v_display = doc.attr(id, "display")
  if v_display == "flex" {
    display = "flex"
    inline = false
  }
  if v_display == "none" {
    display = "none"
    inline = false
  }
  if v_display == "inline" {
    inline = true
  }
  if v_display == "inline-block" {
    inline = true
    inline_block = true
  }
  if v_display == "block" {
    inline = false
  }
  let v_inline = doc.attr(id, "inline")
  if v_inline == "1" || v_inline == "true" {
    inline = true
  }
  if v_inline == "0" {
    inline = false
    inline_block = false
  }
  let s_w = doc.attr(id, "w")
  if s_w != "" {
    width = w_int_prefix(s_w, width)
  }
  let s_h = doc.attr(id, "h")
  if s_h != "" {
    height = w_int_prefix(s_h, height)
  }
  let s_pl = doc.attr(id, "pl")
  if s_pl != "" {
    padding_left = w_int_prefix(s_pl, 0)
  }
  let s_pr = doc.attr(id, "pr")
  if s_pr != "" {
    padding_right = w_int_prefix(s_pr, 0)
  }
  let s_pt = doc.attr(id, "pt")
  if s_pt != "" {
    padding_top = w_int_prefix(s_pt, 0)
  }
  let s_pb = doc.attr(id, "pb")
  if s_pb != "" {
    padding_bottom = w_int_prefix(s_pb, 0)
  }
  let s_mt = doc.attr(id, "mt")
  if s_mt != "" {
    margin_top = w_int_prefix(s_mt, 0)
  }
  let s_mb = doc.attr(id, "mb")
  if s_mb != "" {
    margin_bottom = w_int_prefix(s_mb, 0)
  }
  let s_gap = doc.attr(id, "gap")
  if s_gap != "" {
    gap = w_int_prefix(s_gap, 0)
  }
  let s_items = doc.attr(id, "items")
  if s_items != "" {
    align_items = s_items
  }
  let s_justify = doc.attr(id, "justify")
  if s_justify != "" {
    justify_content = s_justify
  }
  let s_dir = doc.attr(id, "dir")
  if s_dir != "" {
    flex_direction = s_dir
  }
  let s_wrap = doc.attr(id, "wrap")
  if s_wrap != "" {
    flex_wrap = s_wrap
  }
  let s_fs = doc.attr(id, "fs")
  if s_fs != "" {
    font_size = w_int_prefix(s_fs, font_size)
  }
  let s_weight = doc.attr(id, "weight")
  if s_weight != "" {
    font_weight = w_int_prefix(s_weight, font_weight)
  }
  let s_lh = doc.attr(id, "lh")
  if s_lh != "" {
    line_height = w_int_prefix(s_lh, 1).to_double()
  }
  let s_align = doc.attr(id, "align")
  if s_align != "" {
    text_align = s_align
  }
  let s_ws = doc.attr(id, "ws")
  if s_ws != "" {
    white_space = s_ws
  }
  let out : StyleView = {
    display,
    position: "static",
    flex_direction,
    flex_wrap,
    justify_content,
    align_items,
    gap,
    row_gap: 0,
    column_gap: 0,
    width,
    height,
    min_width: -1,
    min_height: -1,
    max_width: -1,
    max_height: -1,
    padding_left,
    padding_top,
    padding_right,
    padding_bottom,
    margin_left: 0,
    margin_top,
    margin_right: 0,
    margin_bottom,
    left: UNSET,
    top: UNSET,
    right: UNSET,
    bottom: UNSET,
    overflow_hidden: false,
    font_size,
    inline,
    font_family: "",
    font_weight,
    font_italic: false,
    line_height,
    text_align,
    white_space,
    flex_grow: 0.0,
    flex_shrink: 1.0,
    flex_basis: AUTO,
    inline_block,
    border_box: false,
  }
  out
}

/// 用 fake measure + 手写 style 跑一次完整布局。
fn w_layout(doc : @dom.Document, w : Int, h : Int) -> Layout {
  layout_document(doc, w, h, fn(id : Int) -> StyleView { w_style(doc, id) }, w_measure)
}

fn w_id(doc : @dom.Document, id : String) -> Int {
  doc.by_id(id).unwrap()
}

/// 在 parent_id 的直接子节点中找文本内容恰为 content 的文本节点。
fn w_text(doc : @dom.Document, parent_id : String, content : String) -> Int {
  let p = w_id(doc, parent_id)
  for k in doc.children(p) {
    if doc.is_text(k) && doc.text_content(k) == content {
      return k
    }
  }
  -1
}

fn w_box(layout : Layout, id : Int) -> Box {
  match layout.boxes.get(id) {
    Some(b) => b
    None => { node: -1, x: 0, y: 0, w: 0, h: 0 }
  }
}

fn w_has_box(layout : Layout, id : Int) -> Bool {
  match layout.boxes.get(id) {
    Some(_) => true
    None => false
  }
}

fn w_runs_of(layout : Layout, node : Int) -> Array[TextRun] {
  let out : Array[TextRun] = []
  for r in layout.text_runs {
    if r.node == node {
      out.push(r)
    }
  }
  out
}

fn w_iboxes_of(layout : Layout, node : Int) -> Array[InlineBox] {
  let out : Array[InlineBox] = []
  for b in layout.inline_boxes {
    if b.node == node {
      out.push(b)
    }
  }
  out
}

fn w_assert_run(
  r : TextRun,
  node : Int,
  x : Int,
  y : Int,
  baseline : Int,
  width : Int,
  height : Int,
  text : String,
) -> Unit raise {
  assert_eq(r.node, node)
  assert_eq(r.x, x)
  assert_eq(r.y, y)
  assert_eq(r.baseline, baseline)
  assert_eq(r.width, width)
  assert_eq(r.height, height)
  assert_eq(r.text, text)
}

fn w_assert_box(b : Box, x : Int, y : Int, w : Int, h : Int) -> Unit raise {
  assert_eq(b.x, x)
  assert_eq(b.y, y)
  assert_eq(b.w, w)
  assert_eq(b.h, h)
}

fn w_assert_ibox(b : InlineBox, node : Int, x : Int, y : Int, w : Int, h : Int) -> Unit raise {
  assert_eq(b.node, node)
  assert_eq(b.x, x)
  assert_eq(b.y, y)
  assert_eq(b.w, w)
  assert_eq(b.h, h)
}

///|
test "layout ifc: wrap / line height / baseline (default 14px * 1.45)" {
  let doc = w_doc("<body><div id=\"p\">abc abc abc</div></body>")
  let layout = w_layout(doc, 76, 100)
  let p = w_id(doc, "p")
  let t = w_text(doc, "p", "abc abc abc")
  // 词 24px、空格 8px；内容宽 76 → 行1 "abc abc"(56)，行2 "abc"(24)；第三词前 64+24=88 > 76。
  // （边界行为另见 "line-break uses exact content width" 测试：cw=80 时 88px 也换行。）
  // line_h = max(ceil(14*1.45)=21, 13) = 21；baseline = 0 + (21-13)/2 + 10 = 14。
  assert_eq(layout.text_runs.length(), 4)
  assert_eq(w_runs_of(layout, t).length(), 4)
  w_assert_run(layout.text_runs[0], t, 0, 0, 14, 24, 13, "abc")
  w_assert_run(layout.text_runs[1], t, 24, 0, 14, 8, 13, " ")
  w_assert_run(layout.text_runs[2], t, 32, 0, 14, 24, 13, "abc")
  w_assert_run(layout.text_runs[3], t, 0, 21, 35, 24, 13, "abc")
  // 块级 auto 宽填满 avail_w=76；auto 高 = IFC 实际内容高 42（不是 intrinsic 单行 13）。
  w_assert_box(w_box(layout, p), 0, 0, 76, 42)
  w_assert_box(w_box(layout, doc.body), 0, 0, 76, 100)
  assert_eq(layout.inline_boxes.length(), 0)
}

///|
test "layout ifc: text-align center/right per line" {
  let doc = w_doc("<body><div id=\"c\" w=\"50\" align=\"center\">ab cd ef</div><div id=\"r\" w=\"50\" align=\"right\">ab cd ef</div></body>")
  let layout = w_layout(doc, 100, 100)
  let tc = w_text(doc, "c", "ab cd ef")
  let tr = w_text(doc, "r", "ab cd ef")
  // 内容宽 50：line1 "ab cd"=40 → line2 "ef"=16（各 21 高）。
  // center 偏移 (50-40)/2=5、(50-16)/2=17；right 偏移 50-40=10、50-16=34。
  assert_eq(layout.text_runs.length(), 8)
  w_assert_run(layout.text_runs[0], tc, 5, 0, 14, 16, 13, "ab")
  w_assert_run(layout.text_runs[1], tc, 21, 0, 14, 8, 13, " ")
  w_assert_run(layout.text_runs[2], tc, 29, 0, 14, 16, 13, "cd")
  w_assert_run(layout.text_runs[3], tc, 17, 21, 35, 16, 13, "ef")
  w_assert_run(layout.text_runs[4], tr, 10, 42, 56, 16, 13, "ab")
  w_assert_run(layout.text_runs[5], tr, 26, 42, 56, 8, 13, " ")
  w_assert_run(layout.text_runs[6], tr, 34, 42, 56, 16, 13, "cd")
  w_assert_run(layout.text_runs[7], tr, 34, 63, 77, 16, 13, "ef")
  w_assert_box(w_box(layout, w_id(doc, "c")), 0, 0, 50, 42)
  w_assert_box(w_box(layout, w_id(doc, "r")), 0, 42, 50, 42)
}

///|
test "layout ifc: inline span/bold styles + nested InlineBox merge + padding expansion" {
  let doc = w_doc("<body><div id=\"p\" w=\"120\">x<span id=\"tag\" pl=\"4\" pr=\"6\">ab <b id=\"bb\">cd</b> ef</span>y</div></body>")
  let layout = w_layout(doc, 120, 100)
  let p = w_id(doc, "p")
  let tag = w_id(doc, "tag")
  let bb = w_id(doc, "bb")
  let tx = w_text(doc, "p", "x")
  let tab = w_text(doc, "tag", "ab ")
  let tcd = w_text(doc, "bb", "cd")
  let tef = w_text(doc, "tag", " ef")
  let ty = w_text(doc, "p", "y")
  // 单行：x(8) ab(16) sp(8) cd(24 粗体) sp(8) ef(16) y(8) = 88 ≤ 120。
  // 粗体度量被用于文本 "cd"：12px/字、asc=14、desc=4、h=18（证明传入的是 <b> 的 style）。
  // line_h = max(21, 21, 18...) = 21；max_asc=14、max_desc=4
  // → baseline = 0 + (21-18)/2 + 14 = 1 + 14 = 15。
  assert_eq(layout.text_runs.length(), 7)
  w_assert_run(layout.text_runs[0], tx, 0, 0, 15, 8, 13, "x")
  w_assert_run(layout.text_runs[1], tab, 8, 0, 15, 16, 13, "ab")
  w_assert_run(layout.text_runs[2], tab, 24, 0, 15, 8, 13, " ")
  w_assert_run(layout.text_runs[3], tcd, 32, 0, 15, 24, 18, "cd")
  w_assert_run(layout.text_runs[4], tef, 56, 0, 15, 8, 13, " ")
  w_assert_run(layout.text_runs[5], tef, 64, 0, 15, 16, 13, "ef")
  w_assert_run(layout.text_runs[6], ty, 80, 0, 15, 8, 13, "y")
  // inline 元素自身不产生块盒；文本节点不产生盒（paint 用 text_runs / inline_boxes）。
  assert_true(!w_has_box(layout, tag))
  assert_true(!w_has_box(layout, bb))
  assert_true(!w_has_box(layout, tab))
  assert_true(!w_has_box(layout, tcd))
  w_assert_box(w_box(layout, p), 0, 0, 120, 21)
  // 嵌套 InlineBox：span 合并覆盖其整段文本（含子 <b> 区域），b 单独片段。
  // 近似（M2）：padding_left/right 只扩展背景片段、不推进行内文本：
  //   span 片段 = 首文本 x-4 .. 末文本右缘+6 = 4 .. 86 → w=82；b 片段 = 32 .. 56 → w=24。
  assert_eq(layout.inline_boxes.length(), 2)
  w_assert_ibox(layout.inline_boxes[0], tag, 4, 0, 82, 21)
  w_assert_ibox(layout.inline_boxes[1], bb, 32, 0, 24, 21)
}

///|
test "layout ifc: inline span wraps; InlineBox per-line fragments merged" {
  let doc = w_doc("<body><div id=\"p\" w=\"60\"><span id=\"tag\" pl=\"2\" pr=\"3\">aa <b id=\"bb\">bb</b> cc</span></div></body>")
  let layout = w_layout(doc, 60, 100)
  let tag = w_id(doc, "tag")
  let bb = w_id(doc, "bb")
  let taa = w_text(doc, "tag", "aa ")
  let tbb = w_text(doc, "bb", "bb")
  let tcc = w_text(doc, "tag", " cc")
  // 内容宽 60：line1 aa(16) sp(8) bb(24 粗体)=48；+sp(8)+cc(16)=72 > 60 → 换行；line2 cc(16)。
  assert_eq(layout.text_runs.length(), 4)
  w_assert_run(layout.text_runs[0], taa, 0, 0, 15, 16, 13, "aa")
  w_assert_run(layout.text_runs[1], taa, 16, 0, 15, 8, 13, " ")
  w_assert_run(layout.text_runs[2], tbb, 24, 0, 15, 24, 18, "bb")
  w_assert_run(layout.text_runs[3], tcc, 0, 21, 35, 16, 13, "cc")
  w_assert_box(w_box(layout, w_id(doc, "p")), 0, 0, 60, 42)
  // 每行各合并一个 span 片段（M2 近似：padding 每行都向外扩展，不推进文本）。
  // line1: aa x=0 → 0-2=-2 .. bb 右缘 48+3=51 → x=-2,w=53；line2: cc 0 → -2..16+3=19 → x=-2,w=21。
  assert_eq(layout.inline_boxes.length(), 3)
  assert_eq(w_iboxes_of(layout, tag).length(), 2)
  assert_eq(w_iboxes_of(layout, bb).length(), 1)
  w_assert_ibox(layout.inline_boxes[0], tag, -2, 0, 53, 21)
  w_assert_ibox(layout.inline_boxes[1], bb, 24, 0, 24, 21)
  w_assert_ibox(layout.inline_boxes[2], tag, -2, 21, 21, 21)
}

///|
test "layout ifc: CJK breaks per char, Latin per word" {
  let doc = w_doc("<body><div id=\"mix\" w=\"36\">ab中文cd</div></body>")
  let layout = w_layout(doc, 40, 100)
  let t = w_text(doc, "mix", "ab中文cd")
  // 宽 36：ab(16)+中(8)+文(8)=32；cd(16) 放不下（48 > 36）→ 换行；CJK 逐字成 token/run。
  assert_eq(layout.text_runs.length(), 4)
  w_assert_run(layout.text_runs[0], t, 0, 0, 14, 16, 13, "ab")
  w_assert_run(layout.text_runs[1], t, 16, 0, 14, 8, 13, "中")
  w_assert_run(layout.text_runs[2], t, 24, 0, 14, 8, 13, "文")
  w_assert_run(layout.text_runs[3], t, 0, 21, 35, 16, 13, "cd")
  w_assert_box(w_box(layout, w_id(doc, "mix")), 0, 0, 36, 42)
}

///|
test "layout ifc: overlong word hard-breaks by char" {
  let doc = w_doc("<body><div id=\"lw\" w=\"40\">abcdefghij x</div></body>")
  let layout = w_layout(doc, 40, 100)
  let t = w_text(doc, "lw", "abcdefghij x")
  // 80px 单词 > 40px → 按字符硬断：5+5 字符两行（各 40px），空格丢在行尾，x 第三行。
  assert_eq(layout.text_runs.length(), 11)
  w_assert_run(layout.text_runs[0], t, 0, 0, 14, 8, 13, "a")
  w_assert_run(layout.text_runs[4], t, 32, 0, 14, 8, 13, "e")
  w_assert_run(layout.text_runs[5], t, 0, 21, 35, 8, 13, "f")
  w_assert_run(layout.text_runs[9], t, 32, 21, 35, 8, 13, "j")
  w_assert_run(layout.text_runs[10], t, 0, 42, 56, 8, 13, "x")
  w_assert_box(w_box(layout, w_id(doc, "lw")), 0, 0, 40, 63)
}

///|
test "layout ifc: line-break uses exact content width (no kerning slack)" {
  let doc = w_doc("<body><div id=\"p\">abc abc abc</div></body>")
  let layout = w_layout(doc, 80, 100)
  let t = w_text(doc, "p", "abc abc abc")
  // cw=80：line1 "abc abc"(56)，line2 "abc"(24)；放不下的行尾空格被丢弃。
  assert_eq(layout.text_runs.length(), 4)
  w_assert_run(layout.text_runs[0], t, 0, 0, 14, 24, 13, "abc")
  w_assert_run(layout.text_runs[1], t, 24, 0, 14, 8, 13, " ")
  w_assert_run(layout.text_runs[2], t, 32, 0, 14, 24, 13, "abc")
  w_assert_run(layout.text_runs[3], t, 0, 21, 35, 24, 13, "abc")
  w_assert_box(w_box(layout, w_id(doc, "p")), 0, 0, 80, 42)
}

///|
test "layout ifc: nowrap keeps single line; inline nowrap span quirk" {
  let doc = w_doc("<body><div id=\"nw\" w=\"40\" ws=\"nowrap\">aa bb cc</div><div id=\"nws\" w=\"40\">aa <span id=\"nsp\" ws=\"nowrap\">bb cc</span></div></body>")
  let layout = w_layout(doc, 100, 100)
  let t1 = w_text(doc, "nw", "aa bb cc")
  // 顶层 nowrap：空白折叠为单空格但整段不换行 → 单 run 64px 溢出 40px（按设计）。
  assert_eq(layout.text_runs.length(), 3)
  w_assert_run(layout.text_runs[0], t1, 0, 0, 14, 64, 13, "aa bb cc")
  w_assert_box(w_box(layout, w_id(doc, "nw")), 0, 0, 40, 21)
  // 内联 nowrap span：整体作为 > 行余量的 token → 先于它换行；line1 "aa"，line2 "bb cc"(40)。
  let taa = w_text(doc, "nws", "aa ")
  let tsp = w_text(doc, "nsp", "bb cc")
  w_assert_run(layout.text_runs[1], taa, 0, 21, 35, 16, 13, "aa")
  w_assert_run(layout.text_runs[2], tsp, 0, 42, 56, 40, 13, "bb cc")
  w_assert_box(w_box(layout, w_id(doc, "nws")), 0, 21, 40, 42)
  assert_eq(layout.inline_boxes.length(), 1)
  w_assert_ibox(layout.inline_boxes[0], w_id(doc, "nsp"), 0, 42, 40, 21)
}

///|
test "layout ifc: white-space pre preserves spaces and newlines" {
  let doc = w_doc("<body><div id=\"pre\" w=\"60\" ws=\"pre\">aa  bb\ncc</div></body>")
  let layout = w_layout(doc, 60, 100)
  let t = w_text(doc, "pre", "aa  bb\ncc")
  // pre：保留两个空格和换行，不自动换行；"aa  bb" 6 字符=48 宽 ≤60；换行后 "cc"=16。
  assert_eq(layout.text_runs.length(), 2)
  w_assert_run(layout.text_runs[0], t, 0, 0, 14, 48, 13, "aa  bb")
  w_assert_run(layout.text_runs[1], t, 0, 21, 35, 16, 13, "cc")
  w_assert_box(w_box(layout, w_id(doc, "pre")), 0, 0, 60, 42)
}

///|
test "layout ifc: pre-wrap currently behaves like pre (no auto wrap; known limitation)" {
  let doc = w_doc("<body><div id=\"pw\" w=\"48\" ws=\"pre-wrap\">aa  bb cc</div></body>")
  let layout = w_layout(doc, 48, 100)
  let t = w_text(doc, "pw", "aa  bb cc")
  // 现状记录（P2）：pre-wrap 整行作为单个 nowrap token，不在空格处自动换行 → 72px 溢出 48px。
  // CSS pre-wrap 期望保留空格且可在空格/CJK 处换行（如 "aa  bb" 仍 >48 时的处理另议）。
  assert_eq(layout.text_runs.length(), 1)
  w_assert_run(layout.text_runs[0], t, 0, 0, 14, 72, 13, "aa  bb cc")
  w_assert_box(w_box(layout, w_id(doc, "pw")), 0, 0, 48, 21)
}

///|
test "layout ifc: br forced breaks (trailing / consecutive / empty)" {
  let doc = w_doc("<body><div id=\"b1\" w=\"100\">aa<br>bb</div><div id=\"b2\" w=\"100\">a<br></div><div id=\"b3\" w=\"100\"><br></div><div id=\"b4\" w=\"100\">a<br><br>b</div></body>")
  let layout = w_layout(doc, 100, 100)
  let t1aa = w_text(doc, "b1", "aa")
  let t1bb = w_text(doc, "b1", "bb")
  let t2a = w_text(doc, "b2", "a")
  let t4a = w_text(doc, "b4", "a")
  let t4b = w_text(doc, "b4", "b")
  assert_eq(layout.text_runs.length(), 5)
  // b1: "aa" y=0 / "bb" y=21（各 21 高）
  w_assert_run(layout.text_runs[0], t1aa, 0, 0, 14, 16, 13, "aa")
  w_assert_run(layout.text_runs[1], t1bb, 0, 21, 35, 16, 13, "bb")
  // b2: "a<br>" → 只有 1 行，不产生尾部空行
  w_assert_run(layout.text_runs[2], t2a, 0, 42, 56, 8, 13, "a")
  // b3: "<br>" → 1 个空行（无 run，仅高度 21）
  // b4: "a<br><br>b" → line1 "a" y=84；line2 空行（y=105，高 21）；line3 "b" y=126
  w_assert_run(layout.text_runs[3], t4a, 0, 84, 98, 8, 13, "a")
  w_assert_run(layout.text_runs[4], t4b, 0, 126, 140, 8, 13, "b")
  w_assert_box(w_box(layout, w_id(doc, "b1")), 0, 0, 100, 42)
  w_assert_box(w_box(layout, w_id(doc, "b2")), 0, 42, 100, 21)
  w_assert_box(w_box(layout, w_id(doc, "b3")), 0, 63, 100, 21)
  w_assert_box(w_box(layout, w_id(doc, "b4")), 0, 84, 100, 63)
  assert_eq(layout.inline_boxes.length(), 0)
}

///|
test "layout ifc: whitespace collapse + leading/trailing line spaces" {
  let doc = w_doc("<body><div id=\"sp\" w=\"100\">  a   b  </div><div id=\"sp2\" w=\"8\">a b c</div></body>")
  let layout = w_layout(doc, 100, 100)
  let t1 = w_text(doc, "sp", "  a   b  ")
  let t2 = w_text(doc, "sp2", "a b c")
  // "  a   b  "：首尾空白丢弃、中间 3 空格折叠为 1 → a(8) sp(8) b(8)。
  assert_eq(layout.text_runs.length(), 6)
  w_assert_run(layout.text_runs[0], t1, 0, 0, 14, 8, 13, "a")
  w_assert_run(layout.text_runs[1], t1, 8, 0, 14, 8, 13, " ")
  w_assert_run(layout.text_runs[2], t1, 16, 0, 14, 8, 13, "b")
  w_assert_box(w_box(layout, w_id(doc, "sp")), 0, 0, 100, 21)
  // 宽 8（避开 +8 余量）："a b c" 每行仅容 1 字；行尾空格不占宽/不产出 run → 3 行，每行 x=0。
  w_assert_run(layout.text_runs[3], t2, 0, 21, 35, 8, 13, "a")
  w_assert_run(layout.text_runs[4], t2, 0, 42, 56, 8, 13, "b")
  w_assert_run(layout.text_runs[5], t2, 0, 63, 77, 8, 13, "c")
  w_assert_box(w_box(layout, w_id(doc, "sp2")), 0, 21, 8, 63)
}

///|
test "layout ifc: whitespace collapses across inline boundary" {
  let doc = w_doc("<body><div id=\"p\" w=\"100\">a <b id=\"bb\"> b</b></div></body>")
  let layout = w_layout(doc, 100, 100)
  let ta = w_text(doc, "p", "a ")
  let tb = w_text(doc, "bb", " b")
  // "a " + <b>" b"</b>：跨文本节点/内联边界的连续空白折叠为一个空格；粗体 b 从 x=16 开始。
  // 行高 max(ceil(14*1.45)=21, 粗体 18)=21；baseline=(21-18)/2+14=15。
  assert_eq(layout.text_runs.length(), 3)
  w_assert_run(layout.text_runs[0], ta, 0, 0, 15, 8, 13, "a")
  w_assert_run(layout.text_runs[1], ta, 8, 0, 15, 8, 13, " ")
  w_assert_run(layout.text_runs[2], tb, 16, 0, 15, 12, 18, "b")
  w_assert_box(w_box(layout, w_id(doc, "p")), 0, 0, 100, 21)
}

///|
test "layout block: IFC mixed with blocks, margins and height accumulation" {
  let doc = w_doc("<body><div id=\"mix\" w=\"100\" mt=\"5\"><div id=\"k1\" h=\"10\" mb=\"4\"></div>aa bb<div id=\"k2\" h=\"20\" mt=\"6\"></div>cc</div></body>")
  let layout = w_layout(doc, 100, 100)
  let t_aa = w_text(doc, "mix", "aa bb")
  let t_cc = w_text(doc, "mix", "cc")
  // 顺序/高度：mix mt=5 → k1(10) + mb4 → IFC "aa bb"(21) → k2 mt6 + 20 → IFC "cc"(21)。
  // y：k1=5、aa bb=19、k2=46、cc=66；mix 内容高 = 10+4+21+6+20+21 = 82。
  assert_eq(layout.text_runs.length(), 4)
  w_assert_run(layout.text_runs[0], t_aa, 0, 19, 33, 16, 13, "aa")
  w_assert_run(layout.text_runs[1], t_aa, 16, 19, 33, 8, 13, " ")
  w_assert_run(layout.text_runs[2], t_aa, 24, 19, 33, 16, 13, "bb")
  w_assert_run(layout.text_runs[3], t_cc, 0, 66, 80, 16, 13, "cc")
  w_assert_box(w_box(layout, w_id(doc, "k1")), 0, 5, 100, 10)
  w_assert_box(w_box(layout, w_id(doc, "k2")), 0, 46, 100, 20)
  w_assert_box(w_box(layout, w_id(doc, "mix")), 0, 5, 100, 82)
  w_assert_box(w_box(layout, doc.body), 0, 0, 100, 100)
}

///|
test "layout flex: inline spans blockified (no IFC/InlineBox); flex direct text gets a run" {
  let doc = w_doc("<body><div id=\"row\" display=\"flex\" w=\"200\" h=\"40\" items=\"flex-start\" gap=\"10\"><span id=\"s1\">ab</span><span id=\"s2\">cd ef</span></div><div id=\"ftext\" display=\"flex\" w=\"200\" h=\"30\" items=\"flex-start\" gap=\"10\"><span id=\"s3\">xx</span>yy</div></body>")
  let layout = w_layout(doc, 200, 100)
  let s1 = w_id(doc, "s1")
  let s2 = w_id(doc, "s2")
  let s3 = w_id(doc, "s3")
  let t1 = w_text(doc, "s1", "ab")
  let t2 = w_text(doc, "s2", "cd ef")
  let t3 = w_text(doc, "s3", "xx")
  let tyy = w_text(doc, "ftext", "yy")
  // flex 容器内 span 子项按块化盒处理：有 box（宽=文本自然宽 16/40），不产生 InlineBox；
  // 但不是“块级堆叠”——在两个 span 之间以 flex item 身份横向排列（gap=10）。
  // auto 高：intrinsic 高 13，lay_constrained 按 IFC 重算为 21。
  assert_eq(layout.inline_boxes.length(), 0)
  assert_eq(layout.text_runs.length(), 6)
  w_assert_box(w_box(layout, w_id(doc, "row")), 0, 0, 200, 40)
  w_assert_box(w_box(layout, s1), 0, 0, 16, 21)
  w_assert_box(w_box(layout, s2), 26, 0, 40, 21)
  w_assert_run(layout.text_runs[0], t1, 0, 0, 14, 16, 13, "ab")
  w_assert_run(layout.text_runs[1], t2, 26, 0, 14, 16, 13, "cd")
  w_assert_run(layout.text_runs[2], t2, 42, 0, 14, 8, 13, " ")
  w_assert_run(layout.text_runs[3], t2, 50, 0, 14, 16, 13, "ef")
  // flex 直接文本子项 "yy"：按父容器 style 度量，产出单行 run（x=26）+ 兼容 box（高=行高 21）。
  w_assert_box(w_box(layout, w_id(doc, "ftext")), 0, 40, 200, 30)
  w_assert_box(w_box(layout, s3), 0, 40, 16, 21)
  w_assert_box(w_box(layout, tyy), 26, 40, 16, 21)
  w_assert_run(layout.text_runs[4], t3, 0, 40, 54, 16, 13, "xx")
  w_assert_run(layout.text_runs[5], tyy, 26, 40, 54, 16, 13, "yy")
}

///|
test "layout flex: item text wraps at constrained width and auto height grows" {
  let doc = w_doc("<body><div id=\"row2\" display=\"flex\" w=\"200\" h=\"60\" items=\"flex-start\" gap=\"10\"><div id=\"item\" w=\"48\">ab cd ef gh</div><div id=\"after\" w=\"20\" h=\"10\"></div></div></body>")
  let layout = w_layout(doc, 200, 100)
  let t = w_text(doc, "item", "ab cd ef gh")
  // item 宽 48（覆盖 intrinsic 88）：line1 "ab cd"(40)，line2 "ef gh"(40)；
  // intrinsic 高 21 → lay_constrained 按固定宽重算 auto 高仍为 42。
  assert_eq(layout.text_runs.length(), 6)
  w_assert_box(w_box(layout, w_id(doc, "row2")), 0, 0, 200, 60)
  w_assert_box(w_box(layout, w_id(doc, "item")), 0, 0, 48, 42)
  w_assert_box(w_box(layout, w_id(doc, "after")), 58, 0, 20, 10)
  w_assert_run(layout.text_runs[0], t, 0, 0, 14, 16, 13, "ab")
  w_assert_run(layout.text_runs[1], t, 16, 0, 14, 8, 13, " ")
  w_assert_run(layout.text_runs[2], t, 24, 0, 14, 16, 13, "cd")
  w_assert_run(layout.text_runs[3], t, 0, 21, 35, 16, 13, "ef")
  w_assert_run(layout.text_runs[4], t, 16, 21, 35, 8, 13, " ")
  w_assert_run(layout.text_runs[5], t, 24, 21, 35, 16, 13, "gh")
  assert_eq(layout.inline_boxes.length(), 0)
}

///|
test "layout flex: align-items center uses line-height-based intrinsic height" {
  let doc = w_doc("<body><div id=\"rowc\" display=\"flex\" w=\"200\" h=\"40\" items=\"center\" gap=\"10\"><span id=\"sc\">ab</span></div></body>")
  let layout = w_layout(doc, 200, 100)
  let sc = w_id(doc, "sc")
  let t = w_text(doc, "sc", "ab")
  // intrinsic 高 = max(line_height 21, metrics 13) = 21 → 居中偏移 (40-21)/2 = 9；
  // run y=9、baseline=9+14=23；auto 高 21，盒 9..30（中心 19.5≈容器中心 20，差 1px 取整）。
  assert_eq(layout.text_runs.length(), 1)
  w_assert_run(layout.text_runs[0], t, 0, 9, 23, 16, 13, "ab")
  w_assert_box(w_box(layout, sc), 0, 9, 16, 21)
  w_assert_box(w_box(layout, w_id(doc, "rowc")), 0, 0, 200, 40)
}

///|
test "layout ifc: inline replaced (img) atomic box; block img keeps block box" {
  let doc = w_doc("<body><div id=\"p\" w=\"100\">x<img id=\"ic\" inline=\"1\" width=\"24\" height=\"16\">y</div><div id=\"p2\" w=\"100\"><img id=\"bc\" width=\"40\" height=\"20\"></div></body>")
  let layout = w_layout(doc, 100, 100)
  let ic = w_id(doc, "ic")
  let bc = w_id(doc, "bc")
  let tx = w_text(doc, "p", "x")
  let ty = w_text(doc, "p", "y")
  // 行内 img（style.inline=true）：作为原子内联项参与行盒。
  // max_asc = max(文本 10, 图片 16) = 16；max_desc = 3；line_h = max(21, 21, 13) = 21。
  // baseline = 0 + (21-19)/2 + 16 = 17；图片顶 y = baseline - 16 = 1；
  // x：x(0..8) → img(8..32) → y(32..40)。
  assert_eq(layout.text_runs.length(), 2)
  w_assert_run(layout.text_runs[0], tx, 0, 0, 17, 8, 13, "x")
  w_assert_run(layout.text_runs[1], ty, 32, 0, 17, 8, 13, "y")
  w_assert_box(w_box(layout, ic), 8, 1, 24, 16)
  w_assert_box(w_box(layout, w_id(doc, "p")), 0, 0, 100, 21)
  // 块级 img（inline 未置位）：作为块子项按自身尺寸占位，块高 = 图片高 20。
  w_assert_box(w_box(layout, bc), 0, 21, 40, 20)
  w_assert_box(w_box(layout, w_id(doc, "p2")), 0, 21, 100, 20)
  assert_eq(layout.inline_boxes.length(), 0)
}

///|
test "layout ifc: inline-block is atomic inline box; inner text laid out; auto height" {
  let doc = w_doc("<body><div id=\"p\" w=\"100\">a<span id=\"ib\" display=\"inline-block\" w=\"30\" h=\"20\">bb</span>c</div><div id=\"p2\" w=\"100\">x<span id=\"ib2\" display=\"inline-block\">yz</span></div></body>")
  let layout = w_layout(doc, 100, 100)
  let ib = w_id(doc, "ib")
  let ib2 = w_id(doc, "ib2")
  let ta = w_text(doc, "p", "a")
  let tbb = w_text(doc, "ib", "bb")
  let tc = w_text(doc, "p", "c")
  let tx = w_text(doc, "p2", "x")
  let tyz = w_text(doc, "ib2", "yz")
  // p：a(8) + inline-block(30x20) + c(8) 同行。
  // max_asc=20（原子盒）、max_desc=3（文本）→ line_h=max(21, 20+3)=23；
  // baseline = 0 + (23-23)/2 + 20 = 20；ib 顶 = baseline-20 = 0。
  // inline-block 作为原子内联盒：自身有 box（8,0,30,20）；内部另起块布局，
  // 文本 "bb" 的 run 在 ib 内 (x=8,y=0,baseline=14)。
  assert_eq(layout.text_runs.length(), 5)
  w_assert_run(layout.text_runs[0], ta, 0, 0, 20, 8, 13, "a")
  w_assert_run(layout.text_runs[1], tbb, 8, 0, 14, 16, 13, "bb")
  w_assert_run(layout.text_runs[2], tc, 38, 0, 20, 8, 13, "c")
  w_assert_box(w_box(layout, ib), 8, 0, 30, 20)
  w_assert_box(w_box(layout, w_id(doc, "p")), 0, 0, 100, 23)
  // p2：inline-block 无显式宽高 → 自然宽 16 / 行高 21；
  // 行盒 max_asc=21 → line_h=max(21, 21+3)=24、baseline=0+21=21（相对 p2 顶 y=23 → 44）。
  w_assert_run(layout.text_runs[3], tx, 0, 23, 44, 8, 13, "x")
  w_assert_run(layout.text_runs[4], tyz, 8, 23, 37, 16, 13, "yz")
  w_assert_box(w_box(layout, ib2), 8, 23, 16, 21)
  w_assert_box(w_box(layout, w_id(doc, "p2")), 0, 23, 100, 24)
  assert_eq(layout.inline_boxes.length(), 0)
}

///|
test "layout ifc: line-height formula (mixed font sizes + explicit line-height)" {
  let doc = w_doc("<body><div id=\"lh\" w=\"200\">x<b id=\"bb\" fs=\"16\">AB</b>y</div><div id=\"lh2\" w=\"100\" lh=\"2\">ab</div><div id=\"lh1\" w=\"100\" lh=\"1\">ab</div></body>")
  let layout = w_layout(doc, 100, 100)
  let tx = w_text(doc, "lh", "x")
  let tAB = w_text(doc, "bb", "AB")
  let ty = w_text(doc, "lh", "y")
  let t2 = w_text(doc, "lh2", "ab")
  let t1 = w_text(doc, "lh1", "ab")
  // lh：x(21) / AB(ceil(16*1.45)=24，粗体 h=18) / y(21) → line_h=max=24；
  //     max_asc=14、max_desc=4 → baseline = 0 + (24-18)/2 + 14 = 3+14 = 17。
  assert_eq(layout.text_runs.length(), 5)
  w_assert_run(layout.text_runs[0], tx, 0, 0, 17, 8, 13, "x")
  w_assert_run(layout.text_runs[1], tAB, 8, 0, 17, 24, 18, "AB")
  w_assert_run(layout.text_runs[2], ty, 32, 0, 17, 8, 13, "y")
  w_assert_box(w_box(layout, w_id(doc, "lh")), 0, 0, 200, 24)
  // lh=2：line_h=14*2=28 > 13 → 28；baseline = 24 + (28-13)/2 + 10 = 24+7+10 = 41。
  w_assert_run(layout.text_runs[3], t2, 0, 24, 41, 16, 13, "ab")
  w_assert_box(w_box(layout, w_id(doc, "lh2")), 0, 24, 100, 28)
  // lh=1：line_h=max(14,13)=14；baseline = 52 + (14-13)/2 + 10 = 52+0+10 = 62。
  w_assert_run(layout.text_runs[4], t1, 0, 52, 62, 16, 13, "ab")
  w_assert_box(w_box(layout, w_id(doc, "lh1")), 0, 52, 100, 14)
}

///|
test "layout ifc edge: whitespace around blocks and empty inline ignored; leading br makes empty line" {
  let doc = w_doc("<body><div id=\"e1\" w=\"100\">  <span id=\"es\"></span>  <span id=\"es2\">a</span>  </div><div id=\"e2\" w=\"100\"> <div id=\"eb\" h=\"10\"></div> </div><div id=\"e3\" w=\"100\"><br>a</div></body>")
  let layout = w_layout(doc, 100, 100)
  let es = w_id(doc, "es")
  let es2 = w_id(doc, "es2")
  let ta = w_text(doc, "es2", "a")
  let t3a = w_text(doc, "e3", "a")
  // e1：前后空白与空 span 不产行/不产 run；只有 "a"(8px)。
  // e2：仅含块子项 eb（h=10），前后空白文本不生成 IFC 空行。
  // e3："<br>a" → 首行空行(21) + "a" 落在 y=31+21=52（box 总高 42）。
  assert_eq(layout.text_runs.length(), 2)
  w_assert_run(layout.text_runs[0], ta, 0, 0, 14, 8, 13, "a")
  w_assert_run(layout.text_runs[1], t3a, 0, 52, 66, 8, 13, "a")
  w_assert_box(w_box(layout, w_id(doc, "e1")), 0, 0, 100, 21)
  w_assert_box(w_box(layout, w_id(doc, "eb")), 0, 21, 100, 10)
  w_assert_box(w_box(layout, w_id(doc, "e2")), 0, 21, 100, 10)
  w_assert_box(w_box(layout, w_id(doc, "e3")), 0, 31, 100, 42)
  // 空 span 无片段；有文本的 es2 有片段。
  assert_eq(layout.inline_boxes.length(), 1)
  assert_true(!w_has_box(layout, es))
  w_assert_ibox(layout.inline_boxes[0], es2, 0, 0, 8, 21)
}

///|
test "layout ifc edge: one space text node between inline elements; block with only inline child" {
  let doc = w_doc("<body><div id=\"w\" w=\"100\"><span id=\"s1\">a</span> <span id=\"s2\">b</span></div><div id=\"only\" w=\"100\"><span id=\"os\">xy</span></div></body>")
  let layout = w_layout(doc, 100, 100)
  let s1 = w_id(doc, "s1")
  let s2 = w_id(doc, "s2")
  let os = w_id(doc, "os")
  let ta = w_text(doc, "s1", "a")
  let t_sp = w_text(doc, "w", " ")
  let tb = w_text(doc, "s2", "b")
  let txy = w_text(doc, "os", "xy")
  // 单独文本节点 " " 在两 span 间 → 一个空格 run；两 span 各一个片段。
  assert_eq(layout.text_runs.length(), 4)
  w_assert_run(layout.text_runs[0], ta, 0, 0, 14, 8, 13, "a")
  w_assert_run(layout.text_runs[1], t_sp, 8, 0, 14, 8, 13, " ")
  w_assert_run(layout.text_runs[2], tb, 16, 0, 14, 8, 13, "b")
  w_assert_run(layout.text_runs[3], txy, 0, 21, 35, 16, 13, "xy")
  w_assert_box(w_box(layout, w_id(doc, "w")), 0, 0, 100, 21)
  w_assert_box(w_box(layout, w_id(doc, "only")), 0, 21, 100, 21)
  assert_eq(layout.inline_boxes.length(), 3)
  w_assert_ibox(layout.inline_boxes[0], s1, 0, 0, 8, 21)
  w_assert_ibox(layout.inline_boxes[1], s2, 16, 0, 8, 21)
  w_assert_ibox(layout.inline_boxes[2], os, 0, 21, 16, 21)
  assert_true(!w_has_box(layout, s1))
  assert_true(!w_has_box(layout, os))
}

///|
test "layout ifc: empty line uses parent line-height" {
  let doc = w_doc("<body><div id=\"e\" w=\"100\" lh=\"2\"><br></div></body>")
  let layout = w_layout(doc, 100, 100)
  // 空行（仅 <br>）：用容器 style 的 line_height：14*2=28 → 块高 28，无 run。
  assert_eq(layout.text_runs.length(), 0)
  w_assert_box(w_box(layout, w_id(doc, "e")), 0, 0, 100, 28)
}

///|
test "layout flex: wrap rows (row wrap)" {
  let doc = w_doc("<body><div id=\"wrap\" display=\"flex\" w=\"100\" h=\"100\" wrap=\"wrap\" gap=\"0\"><div id=\"a\" w=\"40\" h=\"10\"></div><div id=\"b\" w=\"40\" h=\"10\"></div><div id=\"c\" w=\"40\" h=\"10\"></div></div></body>")
  let layout = w_layout(doc, 200, 100)
  w_assert_box(w_box(layout, w_id(doc, "a")), 0, 0, 40, 10)
  w_assert_box(w_box(layout, w_id(doc, "b")), 40, 0, 40, 10)
  w_assert_box(w_box(layout, w_id(doc, "c")), 0, 10, 40, 10)
}

///|
test "layout flex: column wrap + wrap-reverse row" {
  let doc = w_doc("<body><div id=\"col\" display=\"flex\" dir=\"column\" w=\"100\" h=\"100\" wrap=\"wrap\" gap=\"0\"><div id=\"a\" w=\"20\" h=\"40\"></div><div id=\"b\" w=\"20\" h=\"40\"></div><div id=\"c\" w=\"20\" h=\"40\"></div></div><div id=\"rev\" display=\"flex\" w=\"100\" h=\"100\" wrap=\"wrap-reverse\" gap=\"0\"><div id=\"d\" w=\"40\" h=\"10\"></div><div id=\"e\" w=\"40\" h=\"10\"></div><div id=\"f\" w=\"40\" h=\"10\"></div></div></body>")
  let layout = w_layout(doc, 200, 100)
  w_assert_box(w_box(layout, w_id(doc, "a")), 0, 0, 20, 40)
  w_assert_box(w_box(layout, w_id(doc, "b")), 0, 40, 20, 40)
  w_assert_box(w_box(layout, w_id(doc, "c")), 20, 0, 20, 40)
  w_assert_box(w_box(layout, w_id(doc, "d")), 0, 110, 40, 10)
  w_assert_box(w_box(layout, w_id(doc, "e")), 40, 110, 40, 10)
  w_assert_box(w_box(layout, w_id(doc, "f")), 0, 100, 40, 10)
}

test "flex-shrink: proportionally shrinks items when space is insufficient and respects shrink=0" {
  let doc = @html.parse("<div id=\"row\" style=\"display:flex;width:300px\"><div id=\"a\" style=\"width:200px;flex-shrink:1\"></div><div id=\"b\" style=\"width:200px;flex-shrink:2\"></div><div id=\"fixed\" style=\"width:50px;flex-shrink:0\"></div></div>")
  let ra = doc.by_id("row").unwrap()
  let a = doc.by_id("a").unwrap()
  let b = doc.by_id("b").unwrap()
  let fx = doc.by_id("fixed").unwrap()
  let get_style = fn(id : Int) -> StyleView {
    let s = StyleView::default()
    if id == ra {
      { ..s, display: "flex", flex_direction: "row", flex_wrap: "nowrap", width: 300 }
    } else if id == a {
      { ..s, width: 200, flex_shrink: 1.0 }
    } else if id == b {
      { ..s, width: 200, flex_shrink: 2.0 }
    } else {
      { ..s, width: 50, flex_shrink: 0.0 }
    }
  }
  let measure = fn(_t : String, _s : StyleView) -> TextMetrics { { width: 10, height: 16, ascent: 12, descent: 4 } }
  let l = layout_document(doc, 400, 300, get_style, measure)
  let wa = l.boxes.get(a).unwrap().w
  let wb = l.boxes.get(b).unwrap().w
  let wf = l.boxes.get(fx).unwrap().w
  // Total fixed base = 200 + 200 + 50 = 450, avail = 300 → deficit 150.
  // Shrink weights: 1*200=200 (a), 2*200=400 (b), fixed=0 → a shrinks by 50 -> 150, b shrinks by 100 -> 100, fixed stays 50.
  assert_eq(wf, 50)
  assert_eq(wa, 150)
  assert_eq(wb, 100)
  assert_eq(wa + wb + wf, 300)
}

test "min-width blocks over-shrinking and max-width caps flex-grow" {
  let doc = @html.parse("<div id=\"row\" style=\"display:flex;width:300px\"><div id=\"shrink\"></div><div id=\"nobreak\"></div></div>" +
                        "<div id=\"grow_row\" style=\"display:flex;width:500px\"><div id=\"g1\"></div><div id=\"g2\"></div></div>")
  let row = doc.by_id("row").unwrap()
  let sh = doc.by_id("shrink").unwrap()
  let nb = doc.by_id("nobreak").unwrap()
  let grow_row = doc.by_id("grow_row").unwrap()
  let g1 = doc.by_id("g1").unwrap()
  let g2 = doc.by_id("g2").unwrap()
  let get_style = fn(id : Int) -> StyleView {
    let s = StyleView::default()
    if id == row {
      { ..s, display: "flex", width: 200 }
    } else if id == sh {
      { ..s, width: 200, flex_shrink: 1.0, min_width: 120 }
    } else if id == nb {
      { ..s, width: 200, flex_shrink: 1.0 }
    } else if id == grow_row {
      { ..s, display: "flex", width: 500 }
    } else if id == g1 {
      { ..s, width: 50, flex_grow: 1.0, max_width: 180 }
    } else {
      { ..s, width: 50, flex_grow: 1.0 }
    }
  }
  let measure = fn(_t : String, _s : StyleView) -> TextMetrics { { width: 10, height: 16, ascent: 12, descent: 4 } }
  let l = layout_document(doc, 600, 400, get_style, measure)
  // shrink: 容器宽 200，缺口 200。sh 下限 min-width=120（最多减 80），首轮各减 100 使 sh 触下限冻结在 120，剩余 20 重分配给 nb → nb=80。
  assert_eq(l.boxes.get(sh).unwrap().w, 120)
  assert_eq(l.boxes.get(nb).unwrap().w, 80)
  // grow: 总可用 500，g1 到 max_width 180 后冻结，剩余 320 全给 g2（180+320=500）
  assert_eq(l.boxes.get(g1).unwrap().w, 180)
  assert_eq(l.boxes.get(g2).unwrap().w, 320)
}
