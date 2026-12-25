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

  // 1. 收集每行单元格与列跨度，求最大列数。
  let nrows = rows.length()
  let row_cells : Array[Array[Int]] = []
  let row_spans : Array[Array[Int]] = []
  let mut ncols = 0
  for i in 0..<nrows {
    let cells : Array[Int] = []
    let spans : Array[Int] = []
    let mut sc = 0
    for c in doc.element_children(rows[i]) {
      let ks = get_style(c)
      if is_table_cell_node(doc, c, ks) {
        let sp = cell_colspan(doc, c)
        cells.push(c)
        spans.push(sp)
        sc += sp
      }
    }
    if sc > ncols { ncols = sc }
    row_cells.push(cells)
    row_spans.push(spans)
  }
  if ncols == 0 { return -1 }

  // 2. 固有列宽（含 padding 的 border-box 尺寸）。
  let col_nat : Array[Int] = Array::make(ncols, 0)
  for i in 0..<nrows {
    let mut col = 0
    for j, cell in row_cells[i] {
      let span = row_spans[i][j]
      let ks = get_style(cell)
      let (iw0, _) = intrinsic_size(doc, cell, ks, get_style, measure_text)
      let iw = if ks.width >= 0 { iw0.max(box_w_of(ks)) } else { iw0 }
      if span == 1 {
        if iw > col_nat[col] { col_nat[col] = iw }
      } else {
        let mut cur_sum = 0
        for c in col..<((col + span).min(ncols)) { cur_sum += col_nat[c] }
        let deficit = iw - cur_sum
        if deficit > 0 {
          let add = (deficit + span - 1) / span
          for c in col..<((col + span).min(ncols)) { col_nat[c] += add }
        }
      }
      col += span
    }
  }

  // 3. 分配实际列宽。
  let mut nat_sum = 0
  for c in col_nat { nat_sum += c }
  let target_w = (if st.width >= 0 { cw } else { cw.max(nat_sum) }).max(ncols * 24)
  let col_w : Array[Int] = Array::make(ncols, 0)
  if nat_sum <= 0 {
    for c in col_w {
      let _ = c
    }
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
    // 校正舍入误差
    let mut diff = target_w - used
    let mut idx = 0
    while diff != 0 {
      if diff > 0 {
        col_w[idx % ncols] += 1
        diff -= 1
      } else {
        if col_w[idx % ncols] > 24 { col_w[idx % ncols] -= 1; diff += 1 }
      }
      idx += 1
      if idx > ncols * 20 { break }
    }
  }

  // 4. 逐行测高并正式放置单元格。
  let mut cur_y = cy
  for i in 0..<nrows {
    let cells = row_cells[i]
    let spans = row_spans[i]
    let mut row_h = 0
    let mut col = 0
    // 预跑测高使用独立临时 Ctx，避免污染正式 text_runs/iboxes。
    for j, cell in cells {
      let span = spans[j]
      let mut cell_w = 0
      for c in col..<((col + span).min(ncols)) { cell_w += col_w[c] }
      if cell_w <= 0 { cell_w = 24 }
      let tmp_runs : Array[TextRun] = []
      let tmp_ib : Array[InlineBox] = []
      let tmp_ctx : Ctx = { boxes: Map([]), runs: tmp_runs, iboxes: tmp_ib }
      let (_, ch) = layout_node(doc, cell, 0, 0, cell_w, 0, get_style(cell), get_style, measure_text, tmp_ctx)
      if ch > row_h { row_h = ch }
      col += span
    }
    if row_h <= 0 { row_h = 16 }
    col = 0
    for j, cell in cells {
      let span = spans[j]
      let mut cell_w = 0
      for c in col..<((col + span).min(ncols)) { cell_w += col_w[c] }
      if cell_w <= 0 { cell_w = 24 }
      // 计算该列起点 x 坐标
      let mut cell_x = cx
      let mut c2 = 0
      while c2 < col {
        cell_x += col_w[c2]
        c2 += 1
      }
      let _ = lay_constrained(doc, cell, cell_x, cur_y, cell_w, row_h, get_style, measure_text, ctx)
      col += span
    }
    place(ctx, rows[i], cx, cur_y, target_w, row_h)
    cur_y += row_h
  }

  // 为非行分组的直接单元格以外的包裹容器（thead/tbody/tfoot）设置包裹 box 便于背景/选择器命中。
  let total_h = cur_y - cy
  for k in doc.element_children(node) {
    let ks = get_style(k)
    let t = doc.tag(k)
    if ks.display != "none" && (t == "thead" || t == "tbody" || t == "tfoot" || ks.display == "table-row-group" || ks.display == "table-header-group") {
      place(ctx, k, cx, cy, target_w, total_h)
    }
  }
  total_h
}
