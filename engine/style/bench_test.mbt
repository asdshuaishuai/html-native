// 2000 卡 HTML+CSS 解析+级联基准（native）。
// 运行: cd engine && moon test ./style --target native -f 'bench*'
// 输出: 每个阶段 ms/次（loop 内取多轮平均）与页面字节数；数字随机器/构建变化。
// 仿真: 2000 张卡片（各带内联 style），约 320KB HTML + 14 条作者 CSS 规则
// （flex/盒模型/边框/阴影/伪类 :hover/:nth-child/媒体查询/自定义属性 var）。
// 参考 C99 基线（196KB 2000 卡）: parse ~4ms / layout ~11.7ms / paint ~15.5ms。

fn bench_css() -> String {
  "@media (max-width: 600px) { .card { width: 100%; } }\n" +
  "* { box-sizing: border-box; }\n" +
  "body { margin: 0; padding: 16px; background: #0b0e13; color: #e8eef7; font-family: system-ui, sans-serif; }\n" +
  "#cards { display: flex; flex-wrap: wrap; gap: 12px; }\n" +
  ".card { display: flex; flex-direction: column; gap: 6px; width: 236px; padding: 12px 14px; background: #111a26; border: 1px solid #223146; border-radius: 12px; box-shadow: 0 4px 12px rgba(0,0,0,0.35); opacity: 0.95; }\n" +
  ".card:hover { border-color: #4da3ff; }\n" +
  ".card .title { font-size: 14px; font-weight: 700; color: #f2f5fb; }\n" +
  ".card .meta { font-size: 11px; color: #8fa3bf; letter-spacing: 0.2px; }\n" +
  ".card .pill { display: inline-block; padding: 2px 8px; border-radius: 999px; background: #1b2735; color: #4da3ff; font-size: 10px; }\n" +
  ".card:nth-child(odd) { background: #0f1722; }\n" +
  ":root { --accent: #4da3ff; }\n" +
  ".card .pill { color: var(--accent, #4da3ff); }\n"
}

fn bench_html() -> String {
  let sb = StringBuilder()
  sb.write_string("<!DOCTYPE html><html><head><meta charset=\"utf-8\"><meta name=\"hn-window\" content=\"960x600\"><title>bench 2000 cards</title>")
  sb.write_string("<style>")
  sb.write_string(bench_css())
  sb.write_string("</style></head><body><div id=\"cards\">")
  for i in 0..<2000 {
    sb.write_string("<div class=\"card\" style=\"border-radius: 10px\"><div class=\"title\">Card ")
    sb.write_string(i.to_string())
    sb.write_string("</div><div class=\"meta\">desc &amp; more</div><span class=\"pill\">tag</span></div>")
  }
  sb.write_string("</div></body></html>")
  sb.to_string()
}

fn bench_ms(start : UInt64, end : UInt64, iters : Int) -> Double {
  // env.now() 为毫秒（native: 系统时钟毫秒）
  (end - start).to_double() / iters.to_double()
}

test "bench 2000 cards: html parse, css parse, cascade, full pipeline" {
  let page = bench_html()
  let css = bench_css()
  let env = StyleEnv::new().with_viewport(960, 600)
  let iters = 10
  // warmup
  let doc0 = @html.parse(page)
  let sheet0 = @css.parse_stylesheet(css)
  let _ = compute_document_styles(doc0, env)
  // 1) HTML parse（含内嵌 <style> 文本 token 化）
  let t0 = @env.now()
  for _ in 0..<iters {
    let _ = @html.parse(page)
  }
  let t1 = @env.now()
  // 2) CSS parse
  let t2 = @env.now()
  for _ in 0..<iters {
    let _ = @css.parse_stylesheet(css)
  }
  let t3 = @env.now()
  // 3) cascade only（预解析 doc + 外部 sheet；不含内嵌 <style> 重新解析）
  let doc = @html.parse(page)
  let t4 = @env.now()
  for _ in 0..<iters {
    let _ = compute_document_styles(doc, env)
  }
  let t5 = @env.now()
  // 4) full pipeline：html parse（内嵌 style）+ 内嵌 CSS 解析 + cascade + inline
  let t6 = @env.now()
  for _ in 0..<iters {
    let d = @html.parse(page)
    let _ = compute_document_styles(d, env)
  }
  let t7 = @env.now()
  let _ = sheet0
  let html_ms = bench_ms(t0, t1, iters)
  let css_ms = bench_ms(t2, t3, iters)
  let cascade_ms = bench_ms(t4, t5, iters)
  let full_ms = bench_ms(t6, t7, iters)
  println(
    "[bench 2000 cards] html_parse=" + html_ms.to_string() + "ms css_parse=" + css_ms.to_string() + "ms cascade=" + cascade_ms.to_string() + "ms full=" + full_ms.to_string() + "ms page_bytes=" + page.length().to_string() + " elements=" + doc.elements().length().to_string(),
  )
  assert_true(html_ms > 0.0 && css_ms >= 0.0 && cascade_ms > 0.0 && full_ms > 0.0)
}

test "prof components" {
  let page = bench_html()
  let env = StyleEnv::new().with_viewport(960, 600)
  let iters = 5
  let doc = @html.parse(page)
  let inline = "border-radius: 10px"
  let t0 = @env.now()
  for _ in 0..<iters {
    for _ in 0..<2000 {
      let _ = @css.parse_inline_style(inline)
    }
  }
  let t1 = @env.now()
  let t2 = @env.now()
  for _ in 0..<iters {
    let _ = compute_document_styles(doc, env)
  }
  let t3 = @env.now()
  // 无内嵌 style 的轻量 doc（只有 UA + inline），但 2000 张卡
  let sb = StringBuilder()
  sb.write_string("<html><head></head><body><div id=\"cards\">")
  for i in 0..<2000 {
    sb.write_string("<div class=\"card\" style=\"border-radius: 10px\"><div class=\"title\">Card ")
    sb.write_string(i.to_string())
    sb.write_string("</div><div class=\"meta\">desc</div><span class=\"pill\">tag</span></div>")
  }
  sb.write_string("</div></body></html>")
  let doc2 = @html.parse(sb.to_string())
  let t4 = @env.now()
  for _ in 0..<iters {
    let _ = compute_document_styles(doc2, env)
  }
  let t5 = @env.now()
  // 只有外部 sheet（不内嵌）→ 仍走同样的 cascade
  let sheet = @css.parse_stylesheet(bench_css())
  let doc3 = @html.parse(sb.to_string())
  let t6 = @env.now()
  for _ in 0..<iters {
    let _ = compute_styles(doc3, [sheet], env)
  }
  let t7 = @env.now()
  let a = (t1 - t0).to_double() / iters.to_double()
  let b = (t3 - t2).to_double() / iters.to_double()
  let c = (t5 - t4).to_double() / iters.to_double()
  let d = (t7 - t6).to_double() / iters.to_double()
  println(
    "[bench prof] inline_parse_2000=" + a.to_string() + "ms cascade_full=" + b.to_string() + "ms cascade_no_author=" + c.to_string() + "ms cascade_ext_sheets=" + d.to_string() + "ms n=" + doc2.elements().length().to_string(),
  )
  assert_true(a >= 0.0 && b > 0.0 && c > 0.0 && d > 0.0)
}


// 轻量 2000 卡（2000 个元素、~200KB，贴近 C99 基线 196KB 2000 卡）：单 div/卡。
fn bench_html_light() -> String {
  let sb = StringBuilder()
  sb.write_string("<!DOCTYPE html><html><head><meta charset=\"utf-8\"><title>light</title><style>")
  sb.write_string(bench_css())
  sb.write_string("</style></head><body><div id=\"cards\">")
  for i in 0..<2000 {
    sb.write_string("<div class=\"card\" style=\"border-radius: 10px\">Card ")
    sb.write_string(i.to_string())
    sb.write_string("</div>")
  }
  sb.write_string("</div></body></html>")
  sb.to_string()
}

test "bench 2000 cards light (2000 elements)" {
  let page = bench_html_light()
  let env = StyleEnv::new().with_viewport(960, 600)
  let iters = 20
  let _ = compute_document_styles(@html.parse(page), env)
  let t0 = @env.now()
  for _ in 0..<iters {
    let _ = @html.parse(page)
  }
  let t1 = @env.now()
  let doc = @html.parse(page)
  let t2 = @env.now()
  for _ in 0..<iters {
    let _ = compute_document_styles(doc, env)
  }
  let t3 = @env.now()
  let t4 = @env.now()
  for _ in 0..<iters {
    let d = @html.parse(page)
    let _ = compute_document_styles(d, env)
  }
  let t5 = @env.now()
  let parse_ms = (t1 - t0).to_double() / iters.to_double()
  let cascade_ms = (t3 - t2).to_double() / iters.to_double()
  let full_ms = (t5 - t4).to_double() / iters.to_double()
  println(
    "[bench 2000 light] html_parse=" + parse_ms.to_string() + "ms cascade=" + cascade_ms.to_string() + "ms full=" + full_ms.to_string() + "ms page_bytes=" + page.length().to_string() + " elements=" + doc.elements().length().to_string(),
  )
  assert_true(parse_ms > 0.0 && cascade_ms >= 0.0 && full_ms > 0.0)
}
