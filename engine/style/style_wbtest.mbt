fn len_of_size(s : @css.Size) -> @css.Length {
  match s {
    @css.Size::Length(l) => l
    @css.Size::Auto => @css.Length::px(-999.0)
  }
}

test "style basic" {
  let doc = @html.parse("<style>.card { display: flex; gap: 8px; padding: 12px 14px; background: #111a26; color: #fff; }</style><div class=\"card\"><span>x</span></div>")
  let styles = compute_document_styles(doc, StyleEnv::new())
  let div = doc.elements_by_class("card")[0]
  let cs = styles.get(div).unwrap()
  assert_eq(cs.display.to_string(), "flex")
  assert_eq(cs.gap.value, 8.0)
  assert_eq(cs.padding[0].value, 12.0)
  assert_eq(cs.padding[1].value, 14.0)
  assert_eq(cs.background_color.to_string(), "#111a26")
  assert_eq(cs.color.to_string(), "#ffffff")
  assert_eq(styles.get(doc.body).unwrap().display.to_string(), "block")
  assert_eq(styles.get(doc.body).unwrap().margin[0].to_string(), "8px")
}

test "style cascade: specificity, order, important, inline, UA" {
  let doc = @html.parse("<style>\n    div { color: red; font-size: 20px; }\n    .a { color: green; }\n    #x { color: blue; }\n    div.a { color: purple; }\n    .imp { color: orange !important; }\n    p { color: #111; }\n    body { color: #222; }\n    a { text-decoration: none; }\n    h1 { }\n  </style><body><div id=\"x\" class=\"a imp\" style=\"font-size: 30px\">t</div><p>p</p><div>plain</div><span>s</span><a href=\"#\">link</a><h1>H</h1></body>")
  let styles = compute_document_styles(doc, StyleEnv::new())
  let x = doc.by_id("x").unwrap()
  let cs = styles.get(x).unwrap()
  // !important 胜 id；inline font-size 胜 div 规则
  assert_eq(cs.color.to_string(), "#ffa500")
  assert_eq(cs.font_size, 30.0)
  let p = doc.elements_by_tag("p")[0]
  assert_eq(styles.get(p).unwrap().color.to_string(), "#111111")
  let divs = doc.elements_by_tag("div")
  let plain = styles.get(divs[1]).unwrap()
  // body 的 #222 继承到普通 div；div 自身 color:red 覆盖（作者规则命中 div → red）
  assert_eq(plain.color.to_string(), "#ff0000")
  // UA 生效
  assert_eq(styles.get(doc.body).unwrap().margin[0].to_string(), "8px")
  let span = doc.elements_by_tag("span")[0]
  assert_eq(styles.get(span).unwrap().display.to_string(), "inline")
  assert_eq(styles.get(span).unwrap().color.to_string(), "#222222") // span 在 body 下，继承 body 的 #222
  let a = doc.elements_by_tag("a")[0]
  assert_eq(styles.get(a).unwrap().color.to_string(), "#0969da")
  assert_eq(styles.get(a).unwrap().text_decoration.length(), 0) // 作者 text-decoration:none 覆盖 UA
  let h1 = doc.elements_by_tag("h1")[0]
  assert_eq(styles.get(h1).unwrap().font_size, 32.0)
  assert_eq(styles.get(h1).unwrap().font_weight, 700)
  assert_eq(len_of_size(styles.get(h1).unwrap().margin[0]).value, 21.0)
  assert_eq(len_of_size(styles.get(h1).unwrap().margin[2]).value, 7.0)
}

test "style inheritance, initial, inherit, unset, opacity" {
  let doc = @html.parse("<style>\n    .p { color: #123456; font-size: 20px; letter-spacing: 2px; text-align: center; opacity: 0.8; }\n    .c { color: inherit; font-size: 50%; }\n    .d { color: initial; font-size: initial; }\n    .e { color: unset; }\n  </style><div class=\"p\"><span class=\"c\">x</span><span class=\"d\">y</span><span class=\"e\">z</span></div>")
  let styles = compute_document_styles(doc, StyleEnv::new())
  let p = doc.elements_by_tag("div")[0]
  let ps = styles.get(p).unwrap()
  assert_eq(ps.letter_spacing, 2.0)
  assert_eq(ps.text_align.to_string(), "center")
  assert_eq(ps.opacity, 0.8)
  let spans = doc.elements_by_tag("span")
  let c = styles.get(spans[0]).unwrap()
  assert_eq(c.color.to_string(), "#123456")
  assert_eq(c.font_size, 10.0)
  assert_eq(c.letter_spacing, 2.0)
  assert_eq(c.text_align.to_string(), "center")
  assert_eq(c.opacity, 0.8) // C99 兼容：opacity 继承
  let d = styles.get(spans[1]).unwrap()
  assert_eq(d.color.to_string(), "#000000")
  assert_eq(d.font_size, 16.0)
  assert_eq(d.letter_spacing, 2.0) // 未设的继承属性仍继承
  let e = styles.get(spans[2]).unwrap()
  assert_eq(e.color.to_string(), "#123456") // unset = 继承（继承属性）
  assert_eq(e.font_size, 20.0)
}

test "style shorthands and longhand cascade order" {
  let doc = @html.parse("<style>\n    .a { margin: 0 auto; margin-top: 10px; padding: 1px 2px 3px 4px; border: 1px solid #333; border-left-color: red; border-top: none; border-radius: 8px; }\n    .b { margin-top: 10px; margin: 0; }\n    .c { gap: 6px 10px; flex: 1 2 30px; background: #123 url(a.png) no-repeat; }\n    .d { background-image: linear-gradient(90deg, #000, #fff); background: #f00; }\n    .e { flex: 1; }\n    .f { flex: none; }\n    .g { border-width: 2px 4px; border-style: solid; }\n  </style><div class=\"a\">a</div><div class=\"b\">b</div><div class=\"c\">c</div><div class=\"d\">d</div><div class=\"e\">e</div><div class=\"f\">f</div><div class=\"g\">g</div>")
  // 上面的 class 没有 id/class 属性！用 class 选择器需写 class 属性
  let doc2 = @html.parse("<style>\n    .a { margin: 0 auto; margin-top: 10px; padding: 1px 2px 3px 4px; border: 1px solid #333; border-left-color: red; border-top: none; border-radius: 8px; }\n    .b { margin-top: 10px; margin: 0; }\n    .c { gap: 6px 10px; flex: 1 2 30px; background: #123 url(a.png) no-repeat; }\n    .d { background-image: linear-gradient(90deg, #000, #fff); background: #f00; }\n    .e { flex: 1; }\n    .f { flex: none; }\n    .g { border-width: 2px 4px; border-style: solid; }\n  </style><div class=\"a\">a</div><div class=\"b\">b</div><div class=\"c\">c</div><div class=\"d\">d</div><div class=\"e\">e</div><div class=\"f\">f</div><div class=\"g\">g</div>")
  let _ = doc
  let styles = compute_document_styles(doc2, StyleEnv::new())
  let divs = doc2.elements_by_tag("div")
  let a = styles.get(divs[0]).unwrap()
  assert_eq(a.margin[0].to_string(), "10px")
  assert_eq(a.margin[1].to_string(), "auto")
  assert_eq(a.margin[2].to_string(), "0px")
  assert_eq(a.margin[3].to_string(), "auto")
  assert_eq(a.padding[0].value, 1.0)
  assert_eq(a.padding[1].value, 2.0)
  assert_eq(a.padding[2].value, 3.0)
  assert_eq(a.padding[3].value, 4.0)
  assert_eq(a.border_width[0].value, 0.0) // border-top: none
  assert_eq(a.border_width[1].value, 1.0)
  assert_eq(a.border_width[3].value, 1.0)
  assert_eq(a.border_color[3].to_string(), "#ff0000")
  assert_eq(a.border_color[1].to_string(), "#333333")
  assert_eq(a.border_radius.value, 8.0)
  let b = styles.get(divs[1]).unwrap()
  assert_eq(b.margin[0].to_string(), "0px")
  assert_eq(b.margin[1].to_string(), "0px")
  let c = styles.get(divs[2]).unwrap()
  assert_eq(c.row_gap.value, 6.0)
  assert_eq(c.column_gap.value, 10.0)
  assert_eq(c.gap.value, 6.0)
  assert_eq(c.flex_grow, 1.0)
  assert_eq(c.flex_shrink, 2.0)
  assert_eq(len_of_size(c.flex_basis).value, 30.0)
  assert_eq(c.background_color.to_string(), "#112233")
  match c.background_image {
    @css.BackgroundImage::Url(u) => assert_eq(u, "a.png")
    _ => fail("expected url background")
  }
  let d = styles.get(divs[3]).unwrap()
  assert_eq(d.background_color.to_string(), "#ff0000")
  match d.background_image {
    @css.BackgroundImage::NoImage => ()
    _ => fail("background shorthand should reset image to none")
  }
  let e = styles.get(divs[4]).unwrap()
  assert_eq(e.flex_grow, 1.0)
  assert_eq(e.flex_shrink, 1.0)
  assert_eq(len_of_size(e.flex_basis).value, 0.0)
  let f = styles.get(divs[5]).unwrap()
  assert_eq(f.flex_grow, 0.0)
  assert_eq(f.flex_shrink, 0.0)
  assert_eq(f.flex_basis.to_string(), "auto")
  let g = styles.get(divs[6]).unwrap()
  assert_eq(g.border_width[0].value, 2.0)
  assert_eq(g.border_width[1].value, 4.0)
  assert_eq(g.border_width[2].value, 2.0)
  assert_eq(g.border_width[3].value, 4.0)
}

test "style variables and var() fallback" {
  let doc = @html.parse("<style>\n    :root { --ink: #e8eef7; --pad: 12px; --accent: #4da3ff; }\n    .a { color: var(--ink); padding: var(--pad) var(--pad); border: 1px solid var(--line, #262e3d); background: var(--accent); }\n    .b { --ink: #ff0000; color: var(--ink); }\n    .c { color: var(--missing); background: #00ff00; }\n    .d { color: var(--missing, #abcdef); }\n    .e { margin: var(--m, 10px); }\n    .f { --x: var(--y); --y: 4px; padding: var(--x); }\n  </style><div class=\"a\">a</div><div class=\"b\">b</div><div class=\"c\">c</div><div class=\"d\">d</div><div class=\"e\">e</div><div class=\"f\">f</div>")
  let styles = compute_document_styles(doc, StyleEnv::new())
  let divs = doc.elements_by_tag("div")
  let a = styles.get(divs[0]).unwrap()
  assert_eq(a.color.to_string(), "#e8eef7")
  assert_eq(a.padding[0].value, 12.0)
  assert_eq(a.padding[1].value, 12.0)
  assert_eq(a.border_color[0].to_string(), "#262e3d")
  assert_eq(a.border_width[0].value, 1.0)
  assert_eq(a.background_color.to_string(), "#4da3ff")
  assert_eq(a.get_custom("--pad"), Some("12px"))
  assert_eq(a.get_custom("--accent"), Some("#4da3ff"))
  let b = styles.get(divs[1]).unwrap()
  assert_eq(b.color.to_string(), "#ff0000")
  assert_eq(b.get_custom("--ink"), Some("#ff0000"))
  let c = styles.get(divs[2]).unwrap()
  // var 无法解析 → 该声明 invalid，回落初始/继承（body 默认黑）
  assert_eq(c.color.to_string(), "#000000")
  assert_eq(c.background_color.to_string(), "#00ff00")
  let d = styles.get(divs[3]).unwrap()
  assert_eq(d.color.to_string(), "#abcdef")
  let e = styles.get(divs[4]).unwrap()
  assert_eq(e.margin[0].to_string(), "10px")
  let f = styles.get(divs[5]).unwrap()
  assert_eq(f.padding[0].value, 4.0)
  assert_eq(f.get_custom("--x"), Some("4px"))
}

test "style media queries + style media attr" {
  let src = "<style>\n    .a { width: 100%; color: red; }\n    @media (max-width: 600px) { .a { width: 50%; color: blue; } }\n    @media (min-width: 601px) { .a { height: 10px; } }\n    @media screen and (prefers-color-scheme: dark) { .a { background: #000; } }\n    @media print { .a { color: green; } }\n  </style><style media=\"(min-width: 601px)\">.a { padding: 3px; }</style><div class=\"a\">x</div>"
  let doc = @html.parse(src)
  let div = doc.elements_by_tag("div")[0]
  let s500 = compute_document_styles(doc, StyleEnv::new().with_viewport(500, 800))
  let c500 = s500.get(div).unwrap()
  assert_eq(len_of_size(c500.width).unit_str(), "%")
  assert_eq(len_of_size(c500.width).value, 50.0)
  assert_eq(c500.color.to_string(), "#0000ff")
  assert_eq(c500.height.to_string(), "auto")
  assert_eq(c500.padding[0].value, 0.0) // 601 媒体不满足
  assert_eq(c500.background_color.to_string(), "rgba(0, 0, 0, 0)")
  let s800 = compute_document_styles(doc, StyleEnv::new().with_viewport(800, 600))
  let c800 = s800.get(div).unwrap()
  assert_eq(len_of_size(c800.width).value, 100.0)
  assert_eq(c800.color.to_string(), "#ff0000")
  assert_eq(len_of_size(c800.height).value, 10.0)
  assert_eq(c800.padding[0].value, 3.0)
  let sdark = compute_document_styles(doc, StyleEnv::new().with_viewport(800, 600).with_dark(true))
  assert_eq(sdark.get(div).unwrap().background_color.to_string(), "#000000")
}

test "style pseudo states: hover/active/focus/focus-within/checked/disabled/nth/not" {
  let doc = @html.parse("<style>\n    .box { color: blue; border: 1px solid #000; }\n    .btn { color: #111; border: 1px solid #000; }\n    .btn:hover { color: #222; background: #eee; }\n    .btn:active { color: #333; }\n    .btn:focus { color: #444; }\n    .box:hover { border-color: red; }\n    .box:focus-within { background: #123; }\n    input:checked { color: #008000; }\n    input:disabled { opacity: 0.5; }\n    li:nth-child(2n+1) { color: red; }\n    li:first-child { font-weight: 700; }\n    li:last-child { font-style: italic; }\n    div:not(.skip) { color: blue; }\n    .skip { color: #999; }\n  </style><div class=\"box\"><button class=\"btn\">b</button><input type=\"checkbox\" checked><input type=\"checkbox\" disabled></div><div class=\"skip\">s</div><ul><li>1</li><li>2</li><li>3</li></ul>")
  let _ = doc
  let doc2 = @html.parse("<style>\n    .box { color: blue; border: 1px solid #000; }\n    .btn { color: #111; border: 1px solid #000; }\n    .btn:hover { color: #222; background: #eee; }\n    .btn:active { color: #333; }\n    .btn:focus { color: #444; }\n    .box:hover { border-color: red; }\n    .box:focus-within { background: #123; }\n    input:checked { color: #008000; }\n    input:disabled { opacity: 0.5; }\n    li:nth-child(2n+1) { color: red; }\n    li:first-child { font-weight: 700; }\n    li:last-child { font-style: italic; }\n    div:not(.skip) { color: blue; }\n    .skip { color: #999; }\n  </style><div class=\"box\"><button class=\"btn\">b</button><input type=\"checkbox\" checked><input type=\"checkbox\" disabled></div><div class=\"skip\">s</div><ul><li>1</li><li>2</li><li>3</li></ul>")
  let styles = compute_document_styles(doc2, StyleEnv::new())
  let box = doc2.elements_by_class("box")[0]
  let btn = doc2.elements_by_tag("button")[0]
  let b0 = styles.get(box).unwrap()
  assert_eq(b0.color.to_string(), "#0000ff")
  assert_eq(b0.border_color[0].to_string(), "#000000")
  assert_eq(styles.get(btn).unwrap().color.to_string(), "#111111")
  // hover 按钮：:hover 命中按钮 + 祖先 .box
  let hover = compute_document_styles(doc2, StyleEnv::new().with_hover(btn))
  let bh = hover.get(btn).unwrap()
  assert_eq(bh.color.to_string(), "#222222")
  assert_eq(bh.background_color.to_string(), "#eeeeee")
  assert_eq(hover.get(box).unwrap().border_color[0].to_string(), "#ff0000")
  // active
  let active = compute_document_styles(doc2, StyleEnv::new().with_active(btn))
  assert_eq(active.get(btn).unwrap().color.to_string(), "#333333")
  // focus + focus-within
  let focus = compute_document_styles(doc2, StyleEnv::new().with_focus(btn))
  assert_eq(focus.get(btn).unwrap().color.to_string(), "#444444")
  assert_eq(focus.get(box).unwrap().background_color.to_string(), "#112233")
  // checked / disabled（DOM 属性推断）
  let inputs = doc2.elements_by_tag("input")
  let checked_cs = styles.get(inputs[0]).unwrap()
  assert_eq(checked_cs.color.to_string(), "#008000")
  let disabled_cs = styles.get(inputs[1]).unwrap()
  assert_eq(disabled_cs.opacity, 0.5)
  // nth-child / first / last / not
  let lis = doc2.elements_by_tag("li")
  let l0 = styles.get(lis[0]).unwrap()
  assert_eq(l0.color.to_string(), "#ff0000")
  assert_eq(l0.font_weight, 700)
  let l1 = styles.get(lis[1]).unwrap()
  assert_eq(l1.color.to_string(), "#000000") // li 在 ul 下，继承 body 黑
  assert_eq(l1.font_weight, 400)
  let l2 = styles.get(lis[2]).unwrap()
  assert_eq(l2.font_style.to_string(), "italic")
  assert_eq(l2.color.to_string(), "#ff0000")
  // :not(.skip) 命中 .box 但不命中 .skip；.skip 用自身 #999
  let skip = doc2.elements_by_class("skip")[0]
  assert_eq(styles.get(skip).unwrap().color.to_string(), "#999999")
  // 显式 states 覆盖（checked 通过 PseudoState）
  let inputs2 = doc2.elements_by_tag("input")
  let env = StyleEnv::new().with_state(inputs2[1], @css.PseudoState::none().with_checked())
  let st2 = compute_document_styles(doc2, env)
  assert_eq(st2.get(inputs2[1]).unwrap().color.to_string(), "#008000")
}

test "style visual / 3D fields" {
  let doc = @html.parse("<style>\n    .hero { width: 50%; height: 120px; padding: 8px 12px; margin: 4px auto; border: 2px solid rgba(24, 30, 42, 0.85); border-radius: 14px; opacity: 0.85;\n      background: linear-gradient(135deg, #1b2735 0%, #090a0f 100%);\n      box-shadow: 0 4px 12px rgba(0, 0, 0, 0.4), inset 0 0 0 1px #ffffff;\n      transform: rotateY(40deg) translateZ(60px) scale(1.2) perspective(800px) rotate3d(0, 1, 0, 45deg);\n      transform-origin: left top; transform-style: preserve-3d; backface-visibility: hidden; perspective: 1000px;\n      translate-y: -8px; scale: 1.1; rotate-y: 30deg; filter: brightness(1.2) blur(2px); }\n  </style><div class=\"hero\">x</div>")
  let styles = compute_document_styles(doc, StyleEnv::new())
  let hero = doc.elements_by_class("hero")[0]
  let cs = styles.get(hero).unwrap()
  assert_eq(len_of_size(cs.width).unit_str(), "%")
  assert_eq(len_of_size(cs.width).value, 50.0)
  assert_eq(len_of_size(cs.height).value, 120.0)
  assert_eq(cs.padding[0].value, 8.0)
  assert_eq(cs.padding[1].value, 12.0)
  assert_eq(len_of_size(cs.margin[0]).value, 4.0)
  assert_eq(cs.margin[1].to_string(), "auto")
  assert_eq(cs.border_width[0].value, 2.0)
  assert_eq(cs.border_color[0].to_string(), "rgba(24, 30, 42, 0.85)")
  assert_eq(cs.border_radius.value, 14.0)
  assert_eq(cs.opacity, 0.85)
  assert_eq(cs.background_color.to_string(), "rgba(0, 0, 0, 0)")
  match cs.background_image {
    @css.BackgroundImage::LinearGradient(angle, stops) => {
      assert_eq(angle, 135.0)
      assert_eq(stops.length(), 2)
      assert_eq(stops[0].color.to_string(), "#1b2735")
      assert_eq(stops[0].position, Some(0.0))
      assert_eq(stops[1].color.to_string(), "#090a0f")
      assert_eq(stops[1].position, Some(1.0))
    }
    _ => fail("expected linear gradient")
  }
  assert_eq(cs.box_shadow.length(), 2)
  assert_eq(cs.box_shadow[0].offset_y, 4.0)
  assert_eq(cs.box_shadow[0].blur, 12.0)
  assert_true(cs.box_shadow[1].inset)
  assert_eq(cs.box_shadow[1].spread, 1.0)
  assert_eq(cs.transform.length(), 5)
  assert_eq(cs.transform[0].to_string(), "rotateY(40deg)")
  assert_eq(cs.transform[1].to_string(), "translateZ(60px)")
  assert_eq(cs.transform[2].to_string(), "scale(1.2, 1.2)")
  assert_eq(cs.transform[3].to_string(), "perspective(800px)")
  assert_eq(cs.transform[4].to_string(), "rotate3d(0, 1, 0, 45deg)")
  assert_eq(cs.transform_origin.x.to_string(), "0%")
  assert_eq(cs.transform_origin.y.to_string(), "0%")
  assert_eq(cs.transform_style.to_string(), "preserve-3d")
  assert_eq(cs.backface_visibility.to_string(), "hidden")
  assert_eq(cs.perspective, 1000.0)
  assert_eq(cs.translate_y, -8.0)
  assert_eq(cs.scale, 1.1)
  assert_eq(cs.scale_x, 1.0)
  assert_eq(cs.rotate_y, 30.0)
  assert_eq(cs.filter.length(), 2)
  assert_eq(cs.filter[0].to_string(), "brightness(1.2)")
  assert_eq(cs.filter[1].to_string(), "blur(2px)")
}

test "style keyframes, animation, transition" {
  let doc = @html.parse("<style>\n    @keyframes spin { from { rotate: 0; } to { rotate: 360; } }\n    @keyframes pulse { 0% { opacity: 0.5; } 50% { opacity: 1; } 100% { opacity: 0.5; } }\n    .a { animation: spin 1s ease-out infinite alternate; transition: opacity .3s, transform .5s ease-in 100ms; }\n    .b { animation: pulse 2s linear 1; }\n  </style><div class=\"a\">a</div><div class=\"b\">b</div>")
  let styles = compute_document_styles(doc, StyleEnv::new())
  assert_true(styles.keyframes.contains("spin"))
  let kf = styles.get_keyframes("spin").unwrap()
  assert_eq(kf.steps.length(), 2)
  assert_eq(kf.steps[0].offset, 0.0)
  assert_eq(kf.steps[1].offset, 1.0)
  assert_eq(kf.steps[0].declarations[0].name, "rotate")
  let a = styles.get(doc.elements_by_tag("div")[0]).unwrap()
  assert_eq(a.animations.length(), 1)
  assert_eq(a.animations[0].name, "spin")
  assert_eq(a.animations[0].duration, 1000.0)
  assert_eq(a.animations[0].delay, 0.0)
  assert_eq(a.animations[0].timing, "ease-out")
  assert_eq(a.animations[0].iteration_count, -1.0)
  assert_eq(a.animations[0].direction, "alternate")
  assert_eq(a.transitions.length(), 2)
  assert_eq(a.transitions[0].property, "opacity")
  assert_eq(a.transitions[0].duration, 300.0)
  assert_eq(a.transitions[1].property, "transform")
  assert_eq(a.transitions[1].duration, 500.0)
  assert_eq(a.transitions[1].delay, 100.0)
  assert_eq(a.transitions[1].timing, "ease-in")
  let b = styles.get(doc.elements_by_tag("div")[1]).unwrap()
  assert_eq(b.animations[0].name, "pulse")
  assert_eq(b.animations[0].duration, 2000.0)
  assert_eq(b.animations[0].iteration_count, 1.0)
}

test "style text/flex/misc fields + extra + invalid values" {
  let doc = @html.parse("<style>\n    .card { position: relative; z-index: 5; top: 10px; left: -4px; box-sizing: border-box; overflow: hidden;\n      flex-direction: column; flex-wrap: wrap; justify-content: space-between; align-items: center;\n      font-family: \"PingFang SC\", sans-serif; font-weight: 600; font-style: italic; line-height: 1.5;\n      letter-spacing: 0.5px; text-transform: uppercase; white-space: nowrap; text-overflow: ellipsis;\n      text-decoration: underline line-through; text-shadow: 0 1px 2px #000; object-fit: cover; aspect-ratio: 16 / 9;\n      cursor: pointer; pointer-events: none; list-style: none; -webkit-line-clamp: 3;\n      flex-grow: 2; flex-shrink: 0.5; order: 3; align-self: flex-end; min-width: 40px; max-width: 80%; }\n    .bad { color: notacolor; display: nonsense; width: 10px; clip-path: circle(50%); unknown-prop: foo bar; }\n  </style><div class=\"card\">c</div><div class=\"bad\">b</div>")
  let styles = compute_document_styles(doc, StyleEnv::new())
  let divs = doc.elements_by_tag("div")
  let c = styles.get(divs[0]).unwrap()
  assert_eq(c.position.to_string(), "relative")
  assert_eq(c.z_index, 5)
  assert_eq(len_of_size(c.top).value, 10.0)
  assert_eq(len_of_size(c.left).value, -4.0)
  assert_eq(c.box_sizing.to_string(), "border-box")
  assert_eq(c.overflow.to_string(), "hidden")
  assert_eq(c.flex_direction.to_string(), "column")
  assert_eq(c.flex_wrap.to_string(), "wrap")
  assert_eq(c.justify_content.to_string(), "space-between")
  assert_eq(c.align_items.to_string(), "center")
  assert_eq(c.font_family, "\"PingFang SC\", sans-serif")
  assert_eq(c.font_weight, 600)
  assert_eq(c.font_style.to_string(), "italic")
  assert_eq(c.line_height, 1.5)
  assert_eq(c.letter_spacing, 0.5)
  assert_eq(c.text_transform.to_string(), "uppercase")
  assert_eq(c.white_space.to_string(), "nowrap")
  assert_eq(c.text_overflow.to_string(), "ellipsis")
  assert_eq(c.text_decoration.length(), 2)
  assert_eq(c.text_shadow.length(), 1)
  assert_eq(c.text_shadow[0].offset_y, 1.0)
  assert_eq(c.object_fit.to_string(), "cover")
  assert_eq(c.aspect_ratio, 16.0 / 9.0)
  assert_eq(c.cursor, "pointer")
  assert_eq(c.pointer_events, "none")
  assert_eq(c.list_style.to_string(), "none")
  assert_eq(c.line_clamp, 3)
  assert_eq(c.flex_grow, 2.0)
  assert_eq(c.flex_shrink, 0.5)
  assert_eq(c.order, 3)
  match c.align_self {
    Some(a) => assert_eq(a.to_string(), "flex-end")
    None => fail("align-self should be set")
  }
  assert_eq(len_of_size(c.min_width).value, 40.0)
  assert_eq(len_of_size(c.max_width).unit_str(), "%")
  assert_eq(len_of_size(c.max_width).value, 80.0)
  let bad = styles.get(divs[1]).unwrap()
  assert_eq(bad.color.to_string(), "#000000")
  assert_eq(bad.display.to_string(), "block")
  assert_eq(len_of_size(bad.width).value, 10.0)
  assert_eq(bad.get_extra("clip-path"), Some("circle(50%)"))
  assert_eq(bad.get_extra("unknown-prop"), Some("foo bar"))
  assert_eq(bad.get_extra("color"), None)
}

test "style page API: compute_styles external + compute_page_styles" {
  let doc = @html.parse("<style>.a { color: red; }</style><div class=\"a\">x</div><div class=\"b\">y</div>")
  let ext = @css.parse_stylesheet(".a { color: blue; } .b { padding: 4px; }")
  let styles = compute_styles(doc, [ext], StyleEnv::new())
  let divs = doc.elements_by_tag("div")
  assert_eq(styles.get(divs[0]).unwrap().color.to_string(), "#ff0000") // 内嵌 <style> 在 ext 之后 → red 胜
  // 注意：external 在前、内嵌 <style> 在后 → 内嵌 red 胜
  assert_eq(styles.get(divs[1]).unwrap().padding[0].value, 4.0)
  // 重新验证：内嵌 red 应覆盖 ext blue
  let doc2 = @html.parse("<style>.a { color: red; }</style><div class=\"a\">x</div>")
  let s2 = compute_page_styles(doc2, [".a { color: blue; }"], StyleEnv::new())
  assert_eq(s2.get(doc2.elements_by_tag("div")[0]).unwrap().color.to_string(), "#ff0000")
}

test "style hx/hn examples-like page parses and cascades" {
  let src = "<!DOCTYPE html><html><head><meta charset=\"utf-8\"><meta name=\"hn-window\" content=\"460x560\"><meta name=\"hn-title\" content=\"include-demo\"><style>body { margin: 0; padding: 16px; background: #0b0e13; } .card { display:flex; gap:10px; padding:14px 16px; background:linear-gradient(135deg,#1b2735,#090a0f); border-radius:12px; } .title { color:#f2f5fb; font-size:13; font-weight:700; } .pill:hover { background:#4da3ff; }</style></head><body><div class=\"card\"><div class=\"title\">T</div><div class=\"pill\">P</div><hn-scene camera=\"perspective 45deg\"><hn-mesh geo=\"box\" size=\"1 1 1\"/></hn-scene></div></body></html>"
  let res = @html.parse_with_loader(src, fn(_p) { None })
  let m = @html.manifest(res.doc)
  assert_eq(m.title, Some("include-demo"))
  assert_eq(m.window_width, 460)
  assert_eq(m.window_height, 560)
  let styles = compute_document_styles(res.doc, StyleEnv::new().with_viewport(460, 560))
  assert_eq(styles.get(res.doc.body).unwrap().margin[0].to_string(), "0px")
  assert_eq(styles.get(res.doc.body).unwrap().padding[0].value, 16.0)
  assert_eq(styles.get(res.doc.body).unwrap().background_color.to_string(), "#0b0e13")
  let card = res.doc.elements_by_class("card")[0]
  let cs = styles.get(card).unwrap()
  assert_eq(cs.display.to_string(), "flex")
  assert_eq(cs.background_image.to_string(), "linear-gradient(135deg, #1b2735, #090a0f)")
  let title = res.doc.elements_by_class("title")[0]
  assert_eq(styles.get(title).unwrap().font_size, 13.0)
  let scene = res.doc.elements_by_tag("hn-scene")[0]
  assert_eq(styles.get(scene).unwrap().display.to_string(), "block")
  let pill = res.doc.elements_by_class("pill")[0]
  let hov = compute_document_styles(res.doc, StyleEnv::new().with_hover(pill))
  assert_eq(hov.get(pill).unwrap().background_color.to_string(), "#4da3ff")
}

test "showcase-style cascade: page gradient / tilt / perspective / panel / hn-mesh" {
  let css = "html, body { margin: 0; padding: 0; background: #070a18; color: #eef2ff; font-family: monospace; font-size: 14px; }\n" +
    ".page { width: 1280px; height: 880px; padding: 34px 40px; background: linear-gradient(160deg, #080b1c, #11102a 55%, #180d2b); }\n" +
    ".panel { background: #0d1228; border-radius: 24px; padding: 14px; width: 566px; height: 308px; }\n" +
    ".tilt-stage { position: relative; width: 538px; height: 258px; perspective: 1000px; display: flex; justify-content: center; align-items: center; }\n" +
    ".tilt-card { position: relative; width: 430px; height: 263px; transform-style: preserve-3d; transform: rotateY(-20deg) rotateX(7deg) translateZ(24px); }\n" +
    ".tilt-card.right { transform: rotateY(20deg) rotateX(7deg) translateZ(24px); }\n" +
    ".card-gloss { position: absolute; left: 0; top: 0; width: 430px; height: 263px; border-radius: 20px; background: linear-gradient(118deg, rgba(255,255,255,0.30), rgba(255,255,255,0.02) 38%, rgba(255,255,255,0) 62%); transform: translateZ(38px); }\n"
  let head = "<!DOCTYPE html><html><head><meta name=\"hn-window\" content=\"1280x880\"><meta name=\"hn-title\" content=\"Neb · Pseudo 3D Baseline\"><meta name=\"hn-theme\" content=\"dark\">"
  let body = "<style>" + css + "</style></head><body><div class=\"page\"><div class=\"panel\"><div class=\"tilt-stage\"><div class=\"tilt-card\"><div class=\"card-gloss\"></div></div><div class=\"tilt-card right\"></div></div></div><div class=\"mesh-box\"><hn-mesh src=\"a.ppm\" cols=\"40\" rows=\"26\"></hn-mesh></div></div>"
  let doc = @html.parse(head + body)
  let m = @html.manifest(doc)
  assert_eq(m.title, Some("Neb · Pseudo 3D Baseline"))
  assert_eq(m.window_width, 1280)
  assert_eq(m.window_height, 880)
  assert_eq(m.theme, Some("dark"))
  let styles = compute_document_styles(doc, StyleEnv::new().with_viewport(1280, 880))
  let page = doc.elements_by_class("page")[0]
  let p = styles.get(page).unwrap()
  assert_eq(len_of_size(p.width).value, 1280.0)
  assert_eq(len_of_size(p.height).value, 880.0)
  assert_eq(p.padding[0].value, 34.0)
  assert_eq(p.padding[1].value, 40.0)
  match p.background_image {
    @css.BackgroundImage::LinearGradient(angle, stops) => {
      assert_eq(angle, 160.0)
      assert_eq(stops.length(), 3)
      assert_eq(stops[0].color.to_string(), "#080b1c")
      assert_eq(stops[1].color.to_string(), "#11102a")
      assert_eq(stops[1].position, Some(0.55))
      assert_eq(stops[2].color.to_string(), "#180d2b")
    }
    _ => fail("page gradient missing")
  }
  let cards = doc.elements_by_class("tilt-card")
  let c0 = styles.get(cards[0]).unwrap()
  assert_eq(c0.transform.length(), 3)
  assert_eq(c0.transform[0].to_string(), "rotateY(-20deg)")
  assert_eq(c0.transform[1].to_string(), "rotateX(7deg)")
  assert_eq(c0.transform[2].to_string(), "translateZ(24px)")
  assert_eq(c0.transform_style.to_string(), "preserve-3d")
  assert_eq(c0.position.to_string(), "relative")
  let c1 = styles.get(cards[1]).unwrap()
  assert_eq(c1.transform[0].to_string(), "rotateY(20deg)")
  let stage = doc.elements_by_class("tilt-stage")[0]
  let st = styles.get(stage).unwrap()
  assert_eq(st.display.to_string(), "flex")
  assert_eq(st.perspective, 1000.0)
  assert_eq(st.justify_content.to_string(), "center")
  assert_eq(st.align_items.to_string(), "center")
  let panel = doc.elements_by_class("panel")[0]
  let pn = styles.get(panel).unwrap()
  assert_eq(len_of_size(pn.width).value, 566.0)
  assert_eq(len_of_size(pn.height).value, 308.0)
  assert_eq(pn.background_color.to_string(), "#0d1228")
  assert_eq(pn.border_radius.value, 24.0)
  let gloss = styles.get(doc.elements_by_class("card-gloss")[0]).unwrap()
  match gloss.background_image {
    @css.BackgroundImage::LinearGradient(angle, stops) => {
      assert_eq(angle, 118.0)
      assert_eq(stops.length(), 3)
      assert_eq(stops[0].color.to_string(), "rgba(255, 255, 255, 0.3)")
      assert_eq(stops[1].position, Some(0.38))
      assert_eq(stops[2].color.alpha, 0.0)
    }
    _ => fail("gloss gradient missing")
  }
  assert_eq(gloss.transform[0].to_string(), "translateZ(38px)")
  let mesh = doc.elements_by_tag("hn-mesh")[0]
  assert_eq(styles.get(mesh).unwrap().display.to_string(), "block")
  assert_eq(styles.diagnostics.length(), 0)
}

test "attribute existence selector [attr] matches only elements with the attribute" {
  let doc = @html.parse("<html><body><input id=\"a\" required><input id=\"b\"><div id=\"c\" open>x</div><div id=\"d\"></div></body></html>")
  let css = "input[required] { color: #ff0000; } div[open] { color: #00ff00; }"
  let styles = compute_page_styles(doc, [css], StyleEnv::new().with_viewport(400, 300))
  let a = styles.get(doc.by_id("a").unwrap()).unwrap()
  let b = styles.get(doc.by_id("b").unwrap()).unwrap()
  let c = styles.get(doc.by_id("c").unwrap()).unwrap()
  let d = styles.get(doc.by_id("d").unwrap()).unwrap()
  assert_eq(a.color.r, 255)
  assert_true(b.color.r != 255)
  assert_eq(c.color.g, 255)
  assert_true(d.color.g != 255)
}
