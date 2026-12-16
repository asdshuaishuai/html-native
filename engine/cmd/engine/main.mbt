/// Phase 0 垂直切片占位：先验证 hn:os + frame.present 链路；
/// 真正的解析/布局/渲染接入见后续提交（parser-core / render-3d）。
fn parse_bench_frames(m : @html.Manifest) -> Int {
  match m.get("hn-bench") {
    Some(v) => {
      let mut n = 0
      for ch in v {
        let c = ch.to_int()
        if c >= 48 && c <= 57 {
          n = n * 10 + (c - 48)
        } else {
          break
        }
      }
      if n < 1 { 1 } else { n }
    }
    None => 1
  }
}

fn main {
  let t0 = now_ms()
  let w = viewport_width()
  let h = viewport_height()
  let page = load_page()
  log_str("engine: page bytes=" + @utf8.encode(page).length().to_string() + " viewport=" + w.to_string() + "x" + h.to_string())
  let t_parse0 = now_ms()
  let parsed = @html.parse_with_loader(page, fn(name : String) -> String? {
    match load_asset(name) {
      Some(b) => Some(@utf8.decode_lossy(b))
      None => None
    }
  })
  let doc = parsed.doc
  let manifest = @html.manifest(doc)
  match manifest.get("hn-render-scale") {
    Some(v) => {
      let mut pct = 0
      for ch in v {
        let c = ch.to_int()
        if c >= 48 && c <= 57 { pct = pct * 10 + (c - 48) } else { break }
      }
      if pct > 0 { set_render_scale(pct) }
    }
    None => ()
  }
  let t_parse1 = now_ms()
  let styles = @style.compute_document_styles(doc, @style.StyleEnv::new().with_viewport(w, h))
  let t_style = now_ms()
  let get_layout_style = fn(id : Int) -> @layout.StyleView {
    match styles.get(id) {
      Some(cs) => to_layout_style(cs, w, h)
      None => @layout.StyleView::default()
    }
  }
  let layout = @layout.layout_document(doc, w, h, get_layout_style, measure_text)
  let t_layout = now_ms()
  let canvas = @render.Canvas::new(w, h)
  let images : Map[String, @render.Image] = Map([])
  paint_document(doc, styles, layout, canvas, w, h, images)
  let t_paint = now_ms()
  // 基准：manifest hn-bench=N → 重复渲染 N 帧（图片缓存复用），记录 paint 均值
  let bench_n = parse_bench_frames(@html.manifest(doc))
  let mut bench_ms : Int64 = 0
  if bench_n > 1 {
    let tb0 = now_ms()
    for _i = 1; _i < bench_n; _i = _i + 1 {
      paint_document(doc, styles, layout, canvas, w, h, images)
    }
    let tb1 = now_ms()
    bench_ms = tb1 - tb0
    let avg_x100 = if bench_n > 1 { bench_ms * 100 / Int64::from_int(bench_n - 1) } else { 0 }
    log_str("bench: frames=" + (bench_n - 1).to_string() + " total_ms=" + bench_ms.to_string() + " avg_ms_x100=" + avg_x100.to_string())
  }
  let t_paint_total = now_ms()
  log_str("engine: elements=" + doc.elements().length().to_string() + " parse_ms=" + (t_parse1 - t_parse0).to_string() + " style_ms=" + (t_style - t_parse1).to_string() + " layout_ms=" + (t_layout - t_style).to_string() + " paint_ms=" + (t_paint - t_layout).to_string() + " bench_frames=" + (bench_n - 1).to_string())
  let pixels = canvas.pixels
  let rc = frame_present(w, h, pixels, w * h * 4)
  let t1 = now_ms()
  let _ = t_paint_total
  log_str("present rc=" + rc.to_string() + " elapsed_ms=" + (t1 - t0).to_string())
}
