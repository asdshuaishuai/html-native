// tooltip.mbt — 悬停 title 属性提示浮层（无需 JS，延迟 600ms 出现，移走即消失）。

let tt_hover_node : Ref[Int] = { val: -1 }
let tt_since_ms : Ref[Int64] = { val: 0 }
let tt_drawn_for : Ref[Int] = { val: -1 }

fn find_title_for_tooltip(doc : @dom.Document, node : Int) -> String {
  let mut cur = node
  while cur >= 0 && doc.is_element(cur) {
    let t = doc.get_attr(cur, "title")
    match t {
      Some(v) => { let s = v.trim().to_owned(); if s != "" { return s } }
      None => ()
    }
    cur = doc.parent(cur)
  }
  ""
}

/// 返回 true 表示 tooltip 已到点需要触发一次重绘。
fn should_redraw_for_tooltip(doc : @dom.Document, hovered : Int) -> Bool {
  if hovered != tt_hover_node.val {
    tt_hover_node.val = hovered
    tt_since_ms.val = now_ms()
    tt_drawn_for.val = -1
    // 旧 tooltip 若曾画过，hover 变更需要触发一次重绘清掉它
    return hovered < 0
  }
  if hovered < 0 { return false }
  if tt_drawn_for.val == hovered { return false }
  if now_ms() - tt_since_ms.val >= 600 {
    let t = find_title_for_tooltip(doc, hovered)
    if t != "" { return true }
  }
  false
}

fn paint_hover_tooltip(doc : @dom.Document, hovered : Int, layout : @layout.Layout, canvas : @render.Canvas, vw : Int, vh : Int) -> Unit {
  if hovered < 0 || !doc.is_attached(hovered) { tt_drawn_for.val = -1; return }
  if now_ms() - tt_since_ms.val < 600 { return }
  let title = find_title_for_tooltip(doc, hovered)
  if title == "" { return }
  // Limit tooltip length for layout sanity
  let txt = @text.text_prefix_chars(title, 80)
  let b = match layout.boxes.get(hovered) { Some(bb) => bb; None => return }
  let st_txt : @layout.StyleView = { ..@layout.StyleView::default(), font_size: 12 }
  let tw = measure_text_styled(txt, st_txt).width
  let pad = 8
  let bw = tw + pad * 2
  let bh = 26
  let mut tx = b.x
  if tx + bw > vw - 4 { tx = (vw - 4 - bw).max(4) }
  let mut ty = b.y + b.h + 4
  if ty + bh > vh - 4 && b.y - bh - 4 >= 0 { ty = b.y - bh - 4 }
  let fx = Float::from_int(tx)
  let fy = Float::from_int(ty)
  canvas.fill_round_rect(fx + 2.0, fy + 3.0, Float::from_int(bw), Float::from_int(bh), 5.0, @render.rgba(0, 0, 0, 90))
  canvas.fill_round_rect(fx, fy, Float::from_int(bw), Float::from_int(bh), 5.0, @render.rgba(28, 34, 48, 246))
  canvas.stroke_round_rect(fx, fy, Float::from_int(bw), Float::from_int(bh), 5.0, 1.0, @render.rgba(110, 135, 185, 230))
  draw_text(canvas, tx + pad, ty + 17, txt, @render.rgba(238, 242, 250, 255), 1)
  tt_drawn_for.val = hovered
}
