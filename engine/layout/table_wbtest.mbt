// table_wbtest.mbt — <table> 表格布局原生单测。

fn table_test_measure(s : String, st : StyleView) -> TextMetrics {
  let w = s.length() * st.font_size / 2
  { width: w, height: st.font_size + 4, ascent: st.font_size - 2, descent: 2 }
}

test "table basic two-column rows align cells into grid" {
  let html = "<html><body><table id=\"t\" style=\"width:400px\"><tr id=\"r1\"><th id=\"a1\">Name</th><th id=\"b1\">Age</th></tr><tr id=\"r2\"><td id=\"a2\">Alice</td><td id=\"b2\">30</td></tr></table></body></html>"
  let doc = @html.parse(html)
  let l = layout_document(doc, 600, 600, fn(id : Int) -> StyleView {
    let st = StyleView::default()
    // UA table display: block handled by tag=="table" trigger; give cells block and padding 4
    let pad = match doc.get_attr(id, "id") { Some(_) => 4; None => 0 }
    { ..st, padding_left: pad, padding_right: pad, font_size: 12, line_height: 16.0 }
  }, table_test_measure)
  let a1 = l.boxes.get(doc.by_id("a1").unwrap()).unwrap()
  let b1 = l.boxes.get(doc.by_id("b1").unwrap()).unwrap()
  let a2 = l.boxes.get(doc.by_id("a2").unwrap()).unwrap()
  let b2 = l.boxes.get(doc.by_id("b2").unwrap()).unwrap()
  // Column x alignment: a1.x == a2.x, b1.x == b2.x, b1.x > a1.x
  assert_true(a1.x == a2.x)
  assert_true(b1.x == b2.x)
  assert_true(b1.x > a1.x)
  assert_true(b1.x == a1.x + a1.w)
  // Row y alignment & heights match within each row
  assert_eq(a1.y, b1.y)
  assert_eq(a2.y, b2.y)
  assert_eq(a1.h, b1.h)
  assert_eq(a2.h, b2.h)
  assert_true(a2.y >= a1.y + a1.h)
}

test "table thead/tbody and colspan distribute width" {
  let html = "<html><body><table id=\"t\"><thead><tr><th id=\"h1\" colspan=\"2\">Full</th></tr></thead><tbody><tr><td id=\"c1\">L</td><td id=\"c2\">R</td></tr></tbody></table></body></html>"
  let doc = @html.parse(html)
  let l = layout_document(doc, 400, 600, fn(id : Int) -> StyleView {
    { ..StyleView::default(), padding_left: 2, padding_right: 2, font_size: 12, line_height: 16.0 }
  }, table_test_measure)
  let h1 = l.boxes.get(doc.by_id("h1").unwrap()).unwrap()
  let c1 = l.boxes.get(doc.by_id("c1").unwrap()).unwrap()
  let c2 = l.boxes.get(doc.by_id("c2").unwrap()).unwrap()
  // colspan=2 spans both columns
  assert_eq(h1.w, c1.w + c2.w)
  assert_eq(h1.x, c1.x)
  assert_true(h1.y + h1.h <= c1.y)
  assert_eq(c1.y, c2.y)
}

test "table without tr children falls back to block flow" {
  let html = "<html><body><table id=\"t\"><div id=\"d1\">row one</div><div id=\"d2\">row two</div></table></body></html>"
  let doc = @html.parse(html)
  let l = layout_document(doc, 400, 600, fn(_id : Int) -> StyleView {
    { ..StyleView::default(), font_size: 12, line_height: 16.0 }
  }, table_test_measure)
  let d1 = l.boxes.get(doc.by_id("d1").unwrap()).unwrap()
  let d2 = l.boxes.get(doc.by_id("d2").unwrap()).unwrap()
  // Both divs are stacked vertically with same x (not side-by-side)
  assert_eq(d1.x, d2.x)
  assert_true(d2.y >= d1.y + d1.h)
}
