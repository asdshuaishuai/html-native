///|
fn hx_doc(html : String) -> @dom.Document {
  @html.parse(html)
}

///|
test "trigger parse" {
  let (l, c, e) = parse_trigger("")
  assert_false(l)
  assert_true(c)
  assert_eq(e, 0)
  let (l2, c2, e2) = parse_trigger("load every 8s")
  assert_true(l2)
  assert_false(c2)
  assert_eq(e2, 8000)
  let (l3, c3, e3) = parse_trigger("every 1500ms click")
  assert_false(l3)
  assert_true(c3)
  assert_eq(e3, 1500)
  let (l4, c4, e4) = parse_trigger("load, click")
  assert_true(l4)
  assert_true(c4)
  assert_eq(e4, 0)
  let (_, _, e5) = parse_trigger("every 1ms")
  assert_eq(e5, 50)
  let (_, _, e6) = parse_trigger("every 2")
  assert_eq(e6, 2000)
}

///|
test "scan / find_carrier / resolve_target" {
  let doc = hx_doc("<body><div id=\"go\" hx-get=\"sys://host\" hx-target=\"out\" hx-trigger=\"load\"></div><div id=\"out\"></div><div id=\"wrap\"><span id=\"s\" hx-post=\"/x\"></span></div></body>")
  let cs = scan(doc)
  assert_eq(cs.length(), 2)
  assert_eq(cs[0].node, doc.by_id("go").unwrap())
  assert_eq(cs[0].method, "GET")
  assert_eq(cs[0].target, "out")
  assert_true(cs[0].load)
  assert_eq(cs[1].method, "POST")
  let wrap = doc.by_id("wrap").unwrap()
  assert_eq(find_carrier(doc, wrap), -1)
  let s = doc.by_id("s").unwrap()
  assert_eq(find_carrier(doc, s), s)
  let out = doc.by_id("out").unwrap()
  assert_eq(resolve_target(doc, cs[0].node, "out"), out)
  assert_eq(resolve_target(doc, cs[0].node, ""), cs[0].node)
  assert_eq(resolve_target(doc, cs[0].node, "#out"), out)
  assert_eq(resolve_target(doc, cs[0].node, "missing"), -1)
  assert_eq(resolve_target(doc, cs[0].node, "#"), -1)
}

///|
test "form_encode disabled/tree order/textarea text/checkbox default" {
  let doc = hx_doc("<body><input name=\"a\" value=\"1\"><input name=\"d\" value=\"x\" disabled><div><input name=\"b\" value=\"2\"></div><textarea name=\"t\">txt</textarea><input type=\"checkbox\" name=\"c\" checked></body>")
  assert_eq(form_encode(doc), "a=1&b=2&t=txt&c=on")
}

///|
test "url encode/decode + join_query" {
  assert_eq(url_encode("a b&c=中"), "a%20b%26c%3D%E4%B8%AD")
  assert_eq(url_decode("a%20b%26c%3D%E4%B8%AD"), "a b&c=中")
  assert_eq(url_decode("a+b"), "a b")
  assert_eq(join_query("http://h/x", "a=1"), "http://h/x?a=1")
  assert_eq(join_query("http://h/x?k=1", "a=1"), "http://h/x?k=1&a=1")
  assert_eq(join_query("http://h/x?", "a=1"), "http://h/x?a=1")
  assert_eq(join_query("http://h/x", ""), "http://h/x")
}

///|
test "form_encode inputs/textarea/checkbox" {
  let doc = hx_doc("<body><input name=\"a\" value=\"1 2\"><input name=\"b\" value=\"x\"><input type=\"checkbox\" name=\"c\" checked><input type=\"checkbox\" name=\"d\"><textarea name=\"t\">hi</textarea><input name=\"e\" value=\"中\"></body>")
  assert_eq(form_encode(doc), "a=1%202&b=x&c=on&t=hi&e=%E4%B8%AD")
}

///|
test "apply_swap inner/append/prepend/outer" {
  let doc = hx_doc("<body><div id=\"t\"><b>old</b></div><div id=\"x\"></div></body>")
  let t = doc.by_id("t").unwrap()
  assert_true(apply_swap(doc, t, SWAP_INNER, "<span class=\"k\">new</span>text"))
  assert_eq(doc.text_content(t), "newtext")
  assert_eq(doc.tag(doc.children(t)[0]), "span")
  assert_eq(doc.get_attr(doc.children(t)[0], "class"), Some("k"))
  assert_true(apply_swap(doc, t, SWAP_APPEND, "<i>A</i>"))
  assert_eq(doc.text_content(t), "newtextA")
  assert_true(apply_swap(doc, t, SWAP_PREPEND, "<u>P</u>"))
  assert_eq(doc.text_content(t), "PnewtextA")
  // outerHTML: target replaced, following sibling preserved
  assert_true(apply_swap(doc, t, SWAP_OUTER, "<em id=\"n\">N</em>"))
  let body = doc.body
  assert_eq(doc.parent(t), -1)
  assert_true(doc.by_id("t") is None)
  assert_true(doc.by_id("n") is Some(_))
  assert_true(doc.by_id("x") is Some(_))
  assert_eq(doc.text_content(body), "N")
  // detached ghosts 不参与 scan / target / form
  assert_eq(scan(doc).length(), 0)
  // 后续兄弟顺序保留
  assert_eq(doc.children(body).length(), 2)
  assert_eq(doc.tag(doc.children(body)[0]), "em")
  assert_eq(doc.tag(doc.children(body)[1]), "div")
}

///|
test "apply_swap prepend/outer multi-node order" {
  let doc = hx_doc("<body><div id=\"t\"><b>old</b></div><div id=\"x\">X</div></body>")
  let t = doc.by_id("t").unwrap()
  assert_true(apply_swap(doc, t, SWAP_PREPEND, "<i>1</i><i>2</i>"))
  assert_eq(doc.text_content(t), "12old")
  assert_eq(doc.tag(doc.children(t)[0]), "i")
  assert_eq(doc.tag(doc.children(t)[2]), "b")
  assert_true(apply_swap(doc, t, SWAP_OUTER, "<em>A</em><em>B</em>"))
  let body = doc.body
  assert_eq(doc.text_content(body), "ABX")
  let kids = doc.children(body)
  assert_eq(kids.length(), 3)
  assert_eq(doc.tag(kids[0]), "em")
  assert_eq(doc.tag(kids[1]), "em")
  assert_eq(doc.tag(kids[2]), "div")
  assert_eq(doc.get_attr(kids[2], "id"), Some("x"))
}

///|
test "parse_json_object basic/escapes/bad" {
  let o = parse_json_object("{\"a\":\"1\",\"b\":2,\"c\":true}").unwrap()
  assert_eq(o.length(), 3)
  assert_eq(o[0], ("a", "1"))
  assert_eq(o[1], ("b", "2"))
  assert_eq(o[2], ("c", "true"))
  let e = parse_json_object("{\"k\":\"x\\\"y\"}").unwrap()
  assert_eq(e[0].1, "x\"y")
  assert_true(parse_json_object("not json") is None)
  assert_true(parse_json_object("{}").unwrap().length() == 0)
}

///|
test "form_encode select uses selected/first option value" {
  let doc = @html.parse("<body><select name=\"s\"><option value=\"a\">A</option><option value=\"b\" selected>B</option></select><select name=\"t\"><option>C</option></select></body>")
  let q = form_encode(doc)
  assert_true(q.contains("s=b"))
  assert_true(q.contains("t=C"))
}
