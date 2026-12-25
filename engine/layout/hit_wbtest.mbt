///|
fn mk_doc(html : String) -> @dom.Document {
  @html.parse(html)
}

///|
fn mk_layout(doc : @dom.Document, w : Int, h : Int) -> Layout {
  // 与 cmd 一致的简化 style：用固定盒做 hit 测试（不依赖 @style）
  let by_id : Map[Int, (Int, Int, Int, Int)] = Map([])
  let els = doc.elements()
  for id in els {
    let tag = doc.tag(id)
    if tag == "box" || tag == "dot" || tag == "clip" || tag == "inner" {
      let x = match doc.get_attr(id, "x") { Some(v) => parse_i(v); None => 0 }
      let y = match doc.get_attr(id, "y") { Some(v) => parse_i(v); None => 0 }
      let ww = match doc.get_attr(id, "w") { Some(v) => parse_i(v); None => 10 }
      let hh = match doc.get_attr(id, "h") { Some(v) => parse_i(v); None => 10 }
      by_id.set(id, (x, y, ww, hh))
    }
  }
  let boxes : Map[Int, Box] = Map([])
  for id in els {
    match by_id.get(id) {
      Some((x, y, ww, hh)) => boxes.set(id, { node: id, x, y, w: ww, h: hh })
      None => ()
    }
  }
  { boxes, text_runs: [], inline_boxes: [], viewport_w: w, viewport_h: h }
}

///|
fn parse_i(s : String) -> Int {
  let mut n = 0
  for ch in s {
    let c = ch.to_int()
    if c >= 48 && c <= 57 {
      n = n * 10 + (c - 48)
    }
  }
  n
}

///|
test "hit: deepest child / topmost later sibling / outside" {
  let doc = mk_doc(
    "<body><box id=\"a\" x=\"0\" y=\"0\" w=\"100\" h=\"100\"><box id=\"a1\" x=\"10\" y=\"10\" w=\"30\" h=\"30\"></box></box><box id=\"b\" x=\"50\" y=\"0\" w=\"100\" h=\"100\"></box></body>",
  )
  let layout = mk_layout(doc, 400, 300)
  let a = doc.by_id("a").unwrap()
  let a1 = doc.by_id("a1").unwrap()
  let b = doc.by_id("b").unwrap()
  assert_eq(hit_test(doc, layout, 15, 15, fn(_id) { false }), a1)
  // 空区：body 铺满视口 → 命中 body；视口外 → -1
  assert_eq(hit_test(doc, layout, 300, 200, fn(_id) { false }), doc.body)
  assert_eq(hit_test(doc, layout, 450, 350, fn(_id) { false }), -1)
  // 后绘制在上：b 覆盖 a 的右半边（DOM 中 b 在后）
  assert_eq(hit_test(doc, layout, 70, 20, fn(_id) { false }), b)
  assert_eq(hit_test(doc, layout, 90, 20, fn(_id) { false }), b)
  assert_eq(hit_test(doc, layout, 60, 20, fn(_id) { false }), b)
  // a 独有区域（b 从 x=50 开始）
  assert_eq(hit_test(doc, layout, 20, 50, fn(_id) { false }), a)
}

///|
test "hit: overflow hidden clips children; outside parent box not hit" {
  let doc = mk_doc(
    "<body><box id=\"clip\" x=\"0\" y=\"0\" w=\"100\" h=\"100\"><box id=\"inner\" x=\"80\" y=\"80\" w=\"100\" h=\"100\"></box></box></body>",
  )
  let layout = mk_layout(doc, 400, 300)
  let clip = doc.by_id("clip").unwrap()
  let inner = doc.by_id("inner").unwrap()
  let hide = fn(id : Int) -> Bool { id == clip }
  assert_eq(hit_test(doc, layout, 90, 90, hide), inner)
  // 裁剪外：inner 的越界部分不可命中，只剩 body
  assert_eq(hit_test(doc, layout, 150, 150, hide), doc.body)
  // 不裁剪时越界部分可命中
  assert_eq(hit_test(doc, layout, 150, 150, fn(_id) { false }), inner)
}

///|
test "hit: text node maps to parent element; skipped tags" {
  let doc = mk_doc("<body><box id=\"p\" x=\"0\" y=\"0\" w=\"100\" h=\"40\">hello</box><script></script></body>")
  let layout = mk_layout(doc, 200, 100)
  let p = doc.by_id("p").unwrap()
  assert_eq(hit_test(doc, layout, 5, 5, fn(_id) { false }), p)
}

///|
test "subtree layout and hit: independent origin, drawable excluded from canvas flow" {
  let doc = mk_doc(
    "<body>" +
    "<canvas id=\"cv\" content=\"drawable\" style=\"width:400;height:300\">" +
    "<box id=\"card\" drawable style=\"width:200;height:100\">" +
    "<dot id=\"innerBtn\" style=\"width:50;height:20\"></dot>" +
    "</box>" +
    "</canvas><box id=\"outer\" x=\"10\" y=\"10\" w=\"20\" h=\"20\"></box>" +
    "</body>",
  )
  let card = doc.by_id("card").unwrap()
  let btn = doc.by_id("innerBtn").unwrap()
  let cv = doc.by_id("cv").unwrap()
  let outer = doc.by_id("outer").unwrap()
  let get_style = fn(id : Int) -> StyleView {
    let s = StyleView::default()
    if id == card {
      { ..s, width: 200, height: 100 }
    } else if id == btn {
      { ..s, width: 50, height: 20 }
    } else if id == cv || id == outer {
      { ..s, width: 400, height: 300 }
    } else {
      s
    }
  }
  let measure = fn(_t : String, _s : StyleView) -> TextMetrics { { width: 10, height: 10, ascent: 8, descent: 2 } }
  // canvas 普通流布局：drawable 子节点不占用 flow；canvas 盒宽 400。
  let page_l = layout_document(doc, 600, 400, get_style, measure)
  assert_true(page_l.boxes.get(card).is_none())
  assert_eq(page_l.boxes.get(cv).unwrap().w, 400)
  // 子树独立布局：根在局部 (0,0) 宽 200 高 100；btn 在子树内可命中。
  let sub_l = layout_subtree(doc, card, 400, 300, get_style, measure)
  let cb = sub_l.boxes.get(card).unwrap()
  assert_eq(cb.x, 0)
  assert_eq(cb.y, 0)
  assert_eq(cb.w, 200)
  assert_eq(cb.h, 100)
  let h_in = hit_test_subtree(doc, sub_l, card, 10, 10, fn(_id : Int) { false })
  assert_eq(h_in, btn)
  assert_eq(hit_test_subtree(doc, sub_l, card, 300, 250, fn(_id : Int) { false }), -1)
}
