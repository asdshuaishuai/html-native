// table.mbt — HTML 表格基础布局（<table> 含真实 <tr> 行时按表格列/行排版）。
//
// 触发条件：容器 tag == "table"（或 display: table）且收集到至少一个 <tr> /
// display:table-row 子行（支持 thead/tbody/tfoot 分组）。若容器内没有表格行
// （例如 <table> 包裹普通 <div> 的历史页面），返回 -1 交回普通块流，不改变原行为。
//
// 支持：
// - thead / tbody / tfoot 分组与直接 <tr> 子行；
// - <td> / <th>（或 display: table-cell）单元格；colspan 跨列合并宽度分摊；
// - 按各列固有内容宽求和与容器可用宽自适应分配列宽（宽于内容时均摊剩余，窄于内容时按比例压缩）；
// - 每行高度取该行单元格在各自列宽下自然高度的最大值，单元格铺满整行高。

fn collect_table_rows(doc : @dom.Document, node : Int, get_style : (Int) -> StyleView) -> Array[Int] {
  let rows : Array[Int] = []
  for k in doc.element_children(node) {
    let ks = get_style(k)
    if ks.display == "none" { continue }
    let t = doc.tag(k)
    if t == "tr" || ks.display == "table-row" {
      rows.push(k)
    } else if t == "thead" || t == "tbody" || t == "tfoot" || ks.display == "table-row-group" || ks.display == "table-header-group" {
      for rk in doc.element_children(k) {
        let rks = get_style(rk)
        if rks.display != "none" && (doc.tag(rk) == "tr" || rks.display == "table-row") {
          rows.push(rk)
        }
      }
    }
  }
  rows
}

fn is_table_cell_node(doc : @dom.Document, k : Int, ks : StyleView) -> Bool {
  ks.display != "none" && (doc.tag(k) == "td" || doc.tag(k) == "th" || ks.display == "table-cell")
}

fn cell_colspan(doc : @dom.Document, cell : Int) -> Int {
  match doc.get_attr(cell, "colspan") {
    Some(s) => {
      let mut n = 0
      for ch in s.trim() {
        let c = ch.to_int()
        if c >= 48 && c <= 57 { n = n * 10 + (c - 48) }
      }
      if n >= 1 && n <= 100 { n } else { 1 }
    }
    None => 1
  }
}

fn cell_rowspan(doc : @dom.Document, cell : Int) -> Int {
  match doc.get_attr(cell, "rowspan") {
    Some(s) => {
      let mut n = 0
      for ch in s.trim() {
        let c = ch.to_int()
        if c >= 48 && c <= 57 { n = n * 10 + (c - 48) }
      }
      if n >= 1 && n <= 100 { n } else { 1 }
    }
    None => 1
  }
}

struct PlacedCell {
  id : Int
  row0 : Int
  col0 : Int
  rspan : Int
  cspan : Int
}

/// 尝试按表格布局；返回表格内容区高度（不含 table 自身 padding），不适用时返回 -1。
fn try_layout_table(
  doc : @dom.Document,
  node : Int,
  st : StyleView,
  cx : Int,
  cy : Int,
  cw : Int,
  get_style : (Int) -> StyleView,
  measure_text : (String, StyleView) -> TextMetrics,
  ctx : Ctx,
) -> Int {
  if doc.tag(node) != "table" && st.display != "table" { return -1 }
  let rows = collect_table_rows(doc, node, get_style)
  if rows.is_empty() { return -1 }

  // 1. 用网格占用表（含 rowspan 跨行占位）做 CSS 表格自动放置。
  let nrows = rows.length()
  let occ : Array[Array[Bool]] = []
  for _i in 0..<nrows { occ.push(Array::make(64, false)) }
  let placed : Array[PlacedCell] = []
  let mut ncols = 0
  for i in 0..<nrows {
    let mut cursor = 0
    for c in doc.element_children(rows[i]) {
      let ks = get_style(c)
      if !is_table_cell_node(doc, c, ks) { continue }
      let cs = cell_colspan(doc, c)
      let rs = cell_rowspan(doc, c)
      // 找到从 cursor 起连续 cs 列在当前行均未被上方 rowspan 占用的起点。
      let mut found = cursor
      while found + cs <= 64 {
        let mut clear = true
        for cc in found..<(found + cs) {
          if occ[i][cc] { clear = false; break }
        }
        if clear { break }
        found += 1
      }
      cursor = found + cs
      // 确保 occ 矩阵有 rspan 行容量
      while occ.length() < (i + rs).max(nrows) * 4 {
        occ.push(Array::make(64, false))
      }
      for rr in i..<((i + rs).min(nrows)) {
        for cc in found..<((found + cs).min(64)) {
          occ[rr][cc] = true
        }
      }
      placed.push({ id: c, row0: i, col0: found, rspan: (i + rs).min(nrows) - i, cspan: cs })
      if found + cs > ncols { ncols = found + cs }
    }
  }
  if ncols == 0 { return -1 }

  // 2. 固有列宽（含 padding 的 border-box 尺寸；跨列按缺口分摊）。
  let col_nat : Array[Int] = Array::make(ncols, 0)
  for pc in placed {
    let ks = get_style(pc.id)
    let (iw0, _) = intrinsic_size(doc, pc.id, ks, get_style, measure_text)
    let iw = if ks.width >= 0 { iw0.max(box_w_of(ks)) } else { iw0 }
    let span = pc.cspan.min(ncols - pc.col0)
    if span == 1 {
      if iw > col_nat[pc.col0] { col_nat[pc.col0] = iw }
    } else if span > 1 {
      let mut cur_sum = 0
      for c in pc.col0..<(pc.col0 + span) { cur_sum += col_nat[c] }
      let deficit = iw - cur_sum
      if deficit > 0 {
        let add = (deficit + span - 1) / span
        for c in pc.col0..<(pc.col0 + span) { col_nat[c] += add }
      }
    }
  }

  // 3. 分配实际列宽。
  let mut nat_sum = 0
  for c in col_nat { nat_sum += c }
  let target_w = (if st.width >= 0 { cw } else { cw.max(nat_sum) }).max(ncols * 24)
  let col_w : Array[Int] = Array::make(ncols, 0)
  if nat_sum <= 0 {
    let each = target_w / ncols
    for c in 0..<ncols { col_w[c] = each }
  } else if nat_sum <= target_w {
    let extra = target_w - nat_sum
    let add_each = extra / ncols
    let mut rem = extra - add_each * ncols
    for c in 0..<ncols {
      col_w[c] = col_nat[c] + add_each + (if rem > 0 { rem -= 1; 1 } else { 0 })
    }
  } else {
    let mut used = 0
    for c in 0..<ncols {
      let w = ((col_nat[c] * target_w) / nat_sum).max(24)
      col_w[c] = w
      used += w
    }
    let mut diff = target_w - used
    let mut idx = 0
    while diff != 0 {
      if diff > 0 { col_w[idx % ncols] += 1; diff -= 1 } else if col_w[idx % ncols] > 24 { col_w[idx % ncols] -= 1; diff += 1 }
      idx += 1
      if idx > ncols * 20 { break }
    }
  }

  // 4. 先按单列自然高求初始行高，再为 rowspan 跨行单元格补足高度缺口。
  let row_h : Array[Int] = Array::make(nrows, 16)
  for pc in placed {
    let mut cell_w = 0
    for c in pc.col0..<((pc.col0 + pc.cspan).min(ncols)) { cell_w += col_w[c] }
    if cell_w <= 0 { cell_w = 24 }
    let tmp_ctx : Ctx = { boxes: Map([]), runs: [], iboxes: [] }
    let (_, ch0) = layout_node(doc, pc.id, 0, 0, cell_w, 0, get_style(pc.id), get_style, measure_text, tmp_ctx)
    if pc.rspan == 1 {
      if ch0 > row_h[pc.row0] { row_h[pc.row0] = ch0 }
    } else {
      // Store required natural height scaled via temporary map below.
      let _ = ch0
    }
  }
  // 跨行单元格高度缺口分配（均摊到它所跨的各行）。
  for pc in placed {
    if pc.rspan <= 1 { continue }
    let mut cell_w = 0
    for c in pc.col0..<((pc.col0 + pc.cspan).min(ncols)) { cell_w += col_w[c] }
    if cell_w <= 0 { cell_w = 24 }
    let tmp_ctx : Ctx = { boxes: Map([]), runs: [], iboxes: [] }
    let (_, need_h) = layout_node(doc, pc.id, 0, 0, cell_w, 0, get_style(pc.id), get_style, measure_text, tmp_ctx)
    let mut have_h = 0
    for rr in pc.row0..<(pc.row0 + pc.rspan) { have_h += row_h[rr] }
    let deficit = need_h - have_h
    if deficit > 0 {
      let add_each = deficit / pc.rspan
      let mut rem = deficit - add_each * pc.rspan
      for rr in pc.row0..<(pc.row0 + pc.rspan) {
        row_h[rr] += add_each + (if rem > 0 { rem -= 1; 1 } else { 0 })
      }
    }
  }

  // 5. 计算每行顶部 y 与正式放置所有单元格（跨行格一次铺跨所有行）。
  let row_y : Array[Int] = Array::make(nrows, cy)
  let mut acc_y = cy
  for i in 0..<nrows {
    row_y[i] = acc_y
    acc_y += row_h[i]
  }
  for pc in placed {
    let mut cell_x = cx
    for c in 0..<pc.col0 { cell_x += col_w[c] }
    let mut cell_w = 0
    for c in pc.col0..<((pc.col0 + pc.cspan).min(ncols)) { cell_w += col_w[c] }
    if cell_w <= 0 { cell_w = 24 }
    let cell_y = row_y[pc.row0]
    let mut cell_h = 0
    for rr in pc.row0..<(pc.row0 + pc.rspan) { cell_h += row_h[rr] }
    let run_start = ctx.runs.length()
    let _ = lay_constrained(doc, pc.id, cell_x, cell_y, cell_w, cell_h, get_style, measure_text, ctx)
    // 纯文本单元格垂直居中（等价浏览器 td/th 默认 vertical-align: middle；无子元素时无 box 错位）
    if doc.element_children(pc.id).is_empty() && ctx.runs.length() > run_start {
      let mut min_top = 2147483647
      let mut max_bot = -1
      for ri in run_start..<ctx.runs.length() {
        let rr = ctx.runs[ri]
        if rr.y < min_top { min_top = rr.y }
        if rr.y + rr.height > max_bot { max_bot = rr.y + rr.height }
      }
      let content_h = max_bot - min_top
      let dy = (cell_h - content_h) / 2
      if dy > 0 {
        for ri in run_start..<ctx.runs.length() {
          let rr = ctx.runs[ri]
          ctx.runs[ri] = { ..rr, y: rr.y + dy, baseline: rr.baseline + dy }
        }
      }
    }
  }
  for i in 0..<nrows {
    place(ctx, rows[i], cx, row_y[i], target_w, row_h[i])
  }
  let total_h = acc_y - cy

  // 为非行分组的直接单元格以外的包裹容器（thead/tbody/tfoot）设置包裹 box 便于背景/选择器命中。
  for k in doc.element_children(node) {
    let ks = get_style(k)
    let t = doc.tag(k)
    if ks.display != "none" && (t == "thead" || t == "tbody" || t == "tfoot" || ks.display == "table-row-group" || ks.display == "table-header-group") {
      place(ctx, k, cx, cy, target_w, total_h)
    }
  }
  total_h
}
