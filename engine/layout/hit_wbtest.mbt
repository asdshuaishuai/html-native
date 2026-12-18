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
