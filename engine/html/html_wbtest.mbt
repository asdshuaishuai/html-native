test "html basic" {
  let doc = parse("<p>Hello &amp; <b>world</b></p>")
  inspect(doc.to_html(), content="<html><head></head><body><p>Hello &amp; <b>world</b></p></body></html>")
  assert_eq(doc.html, 1)
  assert_eq(doc.tag(doc.body), "body")
  let ps = doc.elements_by_tag("p")
  assert_eq(ps.length(), 1)
  assert_eq(doc.text_content(ps[0]), "Hello & world")
}

test "html implicit structure + head content" {
  let doc = parse("<meta charset=\"utf-8\"><meta name=\"hn-window\" content=\"460x560\"><title>T</title><style>.a{color:red}</style><div>hi</div>")
  assert_eq(doc.tag(doc.html), "html")
  assert_eq(doc.tag(doc.head), "head")
  assert_eq(doc.tag(doc.body), "body")
  assert_eq(doc.elements_by_tag("meta").length(), 2)
  assert_eq(doc.elements_by_tag("title").length(), 1)
  assert_eq(doc.elements_by_tag("style").length(), 1)
  let div = doc.elements_by_tag("div")[0]
  assert_eq(doc.parent(div), doc.body)
  assert_eq(doc.text_content(div), "hi")
  // head 与 body 同级，均挂在 html 下
  assert_eq(doc.parent(doc.head), doc.html)
  assert_eq(doc.parent(doc.body), doc.html)
}

test "html full document + doctype + comments" {
  let doc = parse("<!DOCTYPE html><!-- top --><html lang=\"zh\"><head><meta charset=\"utf-8\"></head><body class=\"page\"><!-- c --><div id=\"a\">x</div></body></html>")
  assert_eq(doc.doctype, 1)
  assert_eq(doc.nodes[doc.doctype].tag, "html")
  assert_eq(doc.attr(doc.html, "lang"), "zh")
  assert_eq(doc.attr(doc.body, "class"), "page")
  assert_eq(doc.elements_by_tag("div").length(), 1)
  let div = doc.by_id("a").unwrap()
  assert_eq(doc.text_content(div), "x")
  inspect(doc.to_html(), content="<!DOCTYPE html><!-- top --><html lang=\"zh\"><head><meta charset=\"utf-8\"></head><body class=\"page\"><!-- c --><div id=\"a\">x</div></body></html>")
}

test "html attributes: quoted unquoted boolean duplicate entities" {
  let doc = parse("<div id=main class='a b' data-x=\"1 &amp; 2\" hidden title=\"a &lt; b\" data-x=\"dup\">ok</div>")
  let div = doc.elements_by_tag("div")[0]
  assert_eq(doc.attr(div, "id"), "main")
  assert_eq(doc.attr(div, "class"), "a b")
  assert_eq(doc.attr(div, "data-x"), "1 & 2")
  assert_true(doc.has_attr(div, "hidden"))
  assert_eq(doc.attr(div, "title"), "a < b")
  let (_, diags) = parse_with_diagnostics("<div data-x=\"1\" data-x=\"2\"></div>")
  assert_true(diags.any(fn(d) { d.code == "duplicate_attr" }))
  // 属性名小写
  let d2 = parse("<div DATA-Foo=\"Bar\"></div>")
  assert_eq(d2.attr(d2.elements_by_tag("div")[0], "data-foo"), "Bar")
}

test "html void + self-closing" {
  let doc = parse("<div><img src=a.png><br><input type=\"text\" disabled><hr><span>x</span></div>")
  let div = doc.elements_by_tag("div")[0]
  let kids = doc.element_children(div)
  inspect(kids.map(fn(id) { doc.tag(id) }), content="[img, br, input, hr, span]")
  assert_eq(doc.text_content(div), "x")
  // 自定义标签的 /> 自闭合生效，不吞后续兄弟
  let doc2 = parse("<hn-scene><hn-mesh geo=\"box\" size=\"1 1 1\" /><hn-light type=\"ambient\" /></hn-scene><p>after</p>")
  let scene = doc2.elements_by_tag("hn-scene")[0]
  assert_eq(doc2.element_children(scene).length(), 2)
  assert_eq(doc2.elements_by_tag("hn-light")[0] |> fn(x) { doc2.parent(x) }, scene)
  let p = doc2.elements_by_tag("p")[0]
  assert_eq(doc2.parent(p), doc2.body)
  // 标准非 void 标签的 /> 按 HTML5 忽略（div 仍打开）
  let doc3 = parse("<div/>text")
  assert_eq(doc3.text_content(doc3.elements_by_tag("div")[0]), "text")
}

test "html raw text style script textarea title" {
  let doc = parse("<style>.a > .b { content: \"<x>\"; } /* &amp; */</style><script>if (a < b && c > d) { x = \"</div>\"; }</script><textarea>a &amp; <b> c</textarea><title>T &amp; <i>U</i></title><p>x &amp; y</p>")
  let style_el = doc.elements_by_tag("style")[0]
  assert_eq(doc.text_content(style_el), ".a > .b { content: \"<x>\"; } /* &amp; */")
  let script_el = doc.elements_by_tag("script")[0]
  assert_true(doc.text_content(script_el).contains("a < b && c > d"))
  let ta = doc.elements_by_tag("textarea")[0]
  assert_eq(doc.text_content(ta), "a & <b> c")
  let title = doc.elements_by_tag("title")[0]
  assert_eq(doc.text_content(title), "T & <i>U</i>")
  let p = doc.elements_by_tag("p")[0]
  assert_eq(doc.text_content(p), "x & y")
  // script 不执行诊断
  let (_, diags) = parse_with_diagnostics("<script>x()</script>")
  assert_true(diags.any(fn(d) { d.code == "script_not_executed" }))
}

test "html entities named numeric hex unknown legacy" {
  let doc = parse("<p>&lt;&gt;&amp;&quot;&apos;&nbsp;&mdash;&hellip;&copy;&#65;&#x42;&#x1F600;&unknown; &amp &lt</p>")
  let p = doc.elements_by_tag("p")[0]
  assert_eq(doc.text_content(p), "<>&\"'\u{00A0}—…©AB\u{1F600}&unknown; & <")
  // 属性里的实体
  let d2 = parse("<a title=\"a&amp;b&#33;\">x</a>")
  assert_eq(d2.attr(d2.elements_by_tag("a")[0], "title"), "a&b!")
  // 非法数字实体保留 &，后面文本保留
  let d3 = parse("<p>a &#x; b &#; c</p>")
  assert_eq(d3.text_content(d3.elements_by_tag("p")[0]), "a &#x; b &#; c")
}

test "html malformed: misnesting + unclosed + auto close" {
  // 格式化元素简化 adoption：</b> 时把上面的 <i> 重建
  let doc = parse("<p><b>bold <i>italic</b> still</i></p>")
  inspect(doc.inner_html(doc.elements_by_tag("p")[0]), content="<b>bold <i>italic</i></b><i> still</i>")
  // 未闭合标签 EOF 收尾
  let d2 = parse("<div><span>abc")
  assert_eq(d2.text_content(d2.elements_by_tag("div")[0]), "abc")
  assert_eq(d2.elements_by_tag("span").length(), 1)
  // 错嵌套：</div> 时弹出 span；后续内容回到 body
  let d3 = parse("<div><span>x</div>y")
  assert_eq(d3.elements_by_tag("span").length(), 1)
  assert_eq(d3.text_content(d3.elements_by_tag("div")[0]), "x")
  assert_eq(d3.text_content(d3.body), "xy")
  // stray end tag 诊断
  let (_, diags) = parse_with_diagnostics("</div><p>x</p>")
  assert_true(diags.any(fn(d) { d.code == "stray_end_tag" }))
  // p / li 隐式闭合
  let d4 = parse("<p>one<p>two<div>three</div>")
  assert_eq(d4.elements_by_tag("p").length(), 2)
  let d5 = parse("<ul><li>a<li>b</ul>")
  let ul = d5.elements_by_tag("ul")[0]
  assert_eq(d5.element_children(ul).length(), 2)
  assert_eq(d5.text_content(d5.elements_by_tag("li")[1]), "b")
  // 嵌套 a 不叠加
  let d6 = parse("<a href=\"1\">x<a href=\"2\">y</a>")
  assert_eq(d6.elements_by_tag("a").length(), 2)
  assert_eq(d6.parent(d6.elements_by_tag("a")[1]), d6.body)
}

test "html hn extensions: attrs custom tags meta manifest link" {
  let src = "<html><head><meta name=\"hn-window\" content=\"460x560@10,20\"><meta name=\"hn-title\" content=\"演示\"><meta name=\"hn-transparent\" content=\"1\"><meta name=\"hn-frameless\" content=\"0\"><meta name=\"hn-theme\" content=\"dark\"><meta name=\"hn-level\" content=\"floating\"><meta name=\"hn-spaces\" content=\"all\"><meta name=\"hn-draggable\" content=\"0\"><meta name=\"hn-shadow\" content=\"0\"><meta name=\"hn-click-through\" content=\"1\"><meta name=\"hn-surface\" content=\"popup\"><meta name=\"hn-custom\" content=\"zzz\"><link rel=\"stylesheet\" href=\"a.css\"><link rel=\"icon\" href=\"i.png\"></head><body><div hx-get=\"/api\" hx-trigger=\"click\" hx-target=\"#out\" hn-mesh=\"yes\" data-x=\"1\">x</div><hn-scene camera=\"perspective 45deg\"><hn-mesh geo=\"box\" size=\"1 1 1\" /><hn-light type=\"directional\" dir=\"-1 -2 -1\" /><hn-camera /></hn-scene></body></html>"
  let doc = parse(src)
  let div = doc.elements_by_tag("div")[0]
  assert_eq(doc.attr(div, "hx-get"), "/api")
  assert_eq(doc.attr(div, "hx-trigger"), "click")
  assert_eq(doc.attr(div, "hn-mesh"), "yes")
  assert_eq(doc.elements_by_tag("hn-scene")[0] |> fn(x) { doc.attr(x, "camera") }, "perspective 45deg")
  let scene = doc.elements_by_tag("hn-scene")[0]
  assert_eq(doc.element_children(scene).length(), 3)
  assert_eq(doc.elements_by_tag("hn-mesh").length(), 1)
  assert_eq(doc.elements_by_tag("hn-light").length(), 1)
  assert_eq(doc.elements_by_tag("hn-camera").length(), 1)
  let m = manifest(doc)
  assert_true(m.has_window)
  assert_eq(m.window_width, 460)
  assert_eq(m.window_height, 560)
  assert_eq(m.window_x, 10)
  assert_eq(m.window_y, 20)
  assert_eq(m.title, Some("演示"))
  assert_eq(m.theme, Some("dark"))
  assert_eq(m.frameless, false) // hn-frameless="0"
  assert_eq(m.draggable, false)
  assert_eq(m.shadow, false)
  assert_true(m.transparent)
  assert_true(m.click_through)
  assert_eq(m.level, "floating")
  assert_eq(m.spaces, "all")
  assert_eq(m.surface, "popup")
  assert_eq(m.get("hn-custom"), Some("zzz"))
  assert_eq(m.entries.length(), 12)
  // 默认值
  let m2 = manifest(parse("<p>x</p>"))
  assert_eq(m2.frameless, true)
  assert_eq(m2.draggable, true)
  assert_eq(m2.shadow, true)
  assert_eq(m2.transparent, false)
  assert_eq(m2.has_window, false)
  // 资源引用保留
  let links = stylesheet_links(doc)
  assert_eq(links.length(), 1)
  assert_eq(links[0].href, "a.css")
  let blocks = style_blocks(parse("<style media=\"screen\">.a{color:red}</style><div style=\"color:blue\">x</div>"))
  assert_eq(blocks.length(), 1)
  assert_eq(blocks[0].text, ".a{color:red}")
  assert_eq(blocks[0].media, Some("screen"))
  let inl = inline_styles(parse("<div style=\"color:blue\">x</div><p>y</p>"))
  assert_eq(inl.length(), 1)
  assert_eq(inl[0].style, "color:blue")
}

test "html include: nested relative, missing, cycle, depth, comment, no-src" {
  // 文件表: 根页面在 examples/，引用 fixtures/inc-card.html；片段内相对本片段目录引用 inc-card-foot.html
  let files : Map[String, String] = Map([
    ("site/fixtures/card.html", "<div class=\"card\">card <include src=\"foot.html\"></div>"),
    ("site/fixtures/foot.html", "<span>foot</span>"),
    ("site/cycle-a.html", "<div>a<include src=\"cycle-b.html\"></div>"),
    ("site/cycle-b.html", "<div>b<include src=\"cycle-a.html\"></div>"),
  ])
  let load = fn(path : String) -> String? { files.get(path) }
  let src = "<html><body><!-- <include src=\"nope.html\"> --><include src=\"fixtures/card.html\"><include src=\"fixtures/card.html\"/><include src=\"missing.html\"><include><p>after</p></body></html>"
  let res = parse_with_loader(src, load, base_dir="site")
  assert_eq(res.included, ["site/fixtures/card.html", "site/fixtures/foot.html", "site/fixtures/card.html", "site/fixtures/foot.html"])
  assert_eq(res.doc.elements_by_class("card").length(), 2)
  assert_eq(res.doc.elements_by_tag("span").length(), 2)
  let body_text = res.doc.text_content(res.doc.body)
  assert_true(body_text.contains("foot"))
  assert_true(body_text.contains("after"))
  // 注释未被展开/删除
  assert_true(res.doc.to_html().contains("<!-- <include src=\"nope.html\"> -->"))
  // 缺失 → 注释占位 + 诊断
  assert_true(res.doc.to_html().contains("<!--include missing: missing.html-->"))
  assert_true(res.diagnostics.any(fn(d) { d.code == "include_missing" }))
  // 无 src 的 include 被丢弃
  assert_eq(res.doc.elements_by_tag("include").length(), 0)
  // 环检测
  let cyc = parse_with_loader("<include src=\"cycle-a.html\">", load, base_dir="site")
  assert_true(cyc.doc.to_html().contains("<!--include cycle: cycle-a.html-->"))
  assert_true(cyc.diagnostics.any(fn(d) { d.code == "include_cycle" }))
  // 深度限制
  let deep_files : Map[String, String] = Map([
    ("d/a.html", "a<include src=\"b.html\">"),
    ("d/b.html", "b<include src=\"c.html\">"),
    ("d/c.html", "c<include src=\"d.html\">"),
    ("d/d.html", "d"),
  ])
  let load2 = fn(path : String) -> String? { deep_files.get(path) }
  let deep = parse_with_loader("<include src=\"a.html\">", load2, base_dir="d", max_depth=2)
  assert_true(deep.diagnostics.any(fn(d) { d.code == "include_too_deep" }))
  assert_true(deep.doc.text_content(deep.doc.body).contains("ab"))
  // 配额
  let many : Map[String, String] = Map([("m/x.html", "x")])
  let load3 = fn(path : String) -> String? { many.get(path) }
  let quota = parse_with_loader("<include src=\"x.html\"><include src=\"x.html\"><include src=\"x.html\">", load3, base_dir="m", max_files=2)
  assert_eq(quota.included.length(), 2)
  assert_true(quota.diagnostics.any(fn(d) { d.code == "include_budget" }))
  assert_true(quota.doc.to_html().contains("<!--include budget: x.html-->"))
  // expand_includes 独立 API
  let inc = expand_includes("<p><include src=\"fixtures/foot.html\"></p>", load, base_dir="site")
  assert_eq(inc.text, "<p><span>foot</span></p>")
  assert_eq(inc.files, ["site/fixtures/foot.html"])
  // 无 include 时零拷贝原样返回
  let same = expand_includes("<p>plain</p>", load)
  assert_eq(same.text, "<p>plain</p>")
  assert_eq(same.files.length(), 0)
}

test "html tokenizer surface" {
  let toks = tokenize("<!doctype html><div a=1 b=\"x\">t&amp;<br/></div><!--c-->")
  assert_true(toks[0] is Doctype(name="html", ..))
  assert_true(toks[1] is StartTag(name="div", ..))
  let mut saw_br = false
  let mut saw_end = false
  for t in toks {
    match t {
      StartTag(name~, self_closing~, ..) => if name == "br" && self_closing {
        saw_br = true
      }
      EndTag(name~) => if name == "div" {
        saw_end = true
      }
      _ => ()
    }
  }
  assert_true(saw_br)
  assert_true(saw_end)
  // 属性: 引号/无引号/布尔/重复保留第一个
  let t2 = tokenize("<input disabled type=text value='a b' type=hidden>")
  match t2[0] {
    StartTag(name~, attrs~, ..) => {
      assert_eq(name, "input")
      assert_eq(attrs.length(), 3)
      assert_eq(attrs[0].name, "disabled")
      assert_eq(attrs[0].value, "")
      assert_eq(attrs[1].value, "text")
      assert_eq(attrs[2].value, "a b")
    }
    _ => fail("expected start tag")
  }
}
