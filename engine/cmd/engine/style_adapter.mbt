// style_adapter.mbt — @style.ComputedStyle → 布局/绘制适配层（lead 集成）
// 样式语义（级联/继承/变量/媒体/伪类/transform 解析）由 parser-core 的 @css/@style 提供；
// 本文件只做"computed → 布局 StyleView / 渲染颜色/背景/3D 参数"的映射。

fn lctx(vw : Int, vh : Int) -> @css.LengthContext {
  @css.LengthContext::new(14.0, 16.0, vw.to_double(), vh.to_double())
}

fn len_px(l : @css.Length, ctx : @css.LengthContext, fallback : Int) -> Int {
  if l.is_percent() {
    fallback
  } else {
    l.to_px(ctx).to_int()
  }
}

fn size_px(s : @css.Size, ctx : @css.LengthContext, fallback : Int) -> Int {
  match s {
    Auto => fallback
    Length(l) => len_px(l, ctx, fallback)
  }
}

fn arr_len(l : Array[@css.Length], i : Int) -> @css.Length {
  if i < l.length() { l[i] } else { @css.Length::px(0.0) }
}

fn arr_size(l : Array[@css.Size], i : Int) -> @css.Size {
  if i < l.length() { l[i] } else { @css.Size::Auto }
}

fn display_for_layout(cs : @style.ComputedStyle) -> String {
  match cs.display.to_string() {
    "flex" | "inline-flex" => "flex"
    "none" => "none"
    "inline" | "inline-block" | "inline-table" | "table" | "table-row" | "table-cell" => "block"
    "grid" | "inline-grid" => "block"
    _ => "block"
  }
}

fn position_for_layout(cs : @style.ComputedStyle) -> String {
  match cs.position.to_string() {
    "absolute" => "absolute"
    "fixed" => "fixed"
    "relative" => "relative"
    "sticky" => "relative"
    _ => "static"
  }
}

fn overflow_hidden_of(cs : @style.ComputedStyle) -> Bool {
  let s = cs.overflow.to_string()
  s == "hidden" || s == "clip" || s == "scroll" || s == "auto"
}

fn to_layout_style(cs : @style.ComputedStyle, vw : Int, vh : Int) -> @layout.StyleView {
  let ctx = lctx(vw, vh)
  let dir = cs.flex_direction.to_string()
  let gap_len = if dir == "column" || dir == "column-reverse" { cs.row_gap } else { cs.column_gap }
  {
    display: display_for_layout(cs),
    position: position_for_layout(cs),
    flex_direction: if dir == "column" || dir == "column-reverse" { "column" } else { "row" },
    justify_content: cs.justify_content.to_string(),
    align_items: cs.align_items.to_string(),
    gap: len_px(gap_len, ctx, 0),
    width: size_px(cs.width, ctx, @layout.AUTO),
    height: size_px(cs.height, ctx, @layout.AUTO),
    padding_left: len_px(arr_len(cs.padding, 3), ctx, 0),
    padding_top: len_px(arr_len(cs.padding, 0), ctx, 0),
    padding_right: len_px(arr_len(cs.padding, 1), ctx, 0),
    padding_bottom: len_px(arr_len(cs.padding, 2), ctx, 0),
    margin_left: size_px(arr_size(cs.margin, 3), ctx, 0),
    margin_top: size_px(arr_size(cs.margin, 0), ctx, 0),
    margin_right: size_px(arr_size(cs.margin, 1), ctx, 0),
    margin_bottom: size_px(arr_size(cs.margin, 2), ctx, 0),
    left: size_px(cs.left, ctx, @layout.UNSET),
    top: size_px(cs.top, ctx, @layout.UNSET),
    right: size_px(cs.right, ctx, @layout.UNSET),
    bottom: size_px(cs.bottom, ctx, @layout.UNSET),
    overflow_hidden: overflow_hidden_of(cs),
    font_size: cs.font_size.to_int(),
  }
}

fn paint_color(c : @css.Color) -> @render.Color {
  @render.rgba(c.r, c.g, c.b, (c.alpha * 255.0).to_int())
}

fn paint_bg_color(cs : @style.ComputedStyle) -> @render.Color {
  paint_color(cs.background_color)
}

fn paint_bg_gradient(cs : @style.ComputedStyle) -> (@render.Color, @render.Color, Float)? {
  match cs.background_image {
    @css.BackgroundImage::LinearGradient(angle, stops) =>
      if stops.length() >= 2 {
        let first = stops[0]
        let last = stops[stops.length() - 1]
        Some((paint_color(first.color), paint_color(last.color), Float::from_double(angle)))
      } else if stops.length() == 1 {
        let c = paint_color(stops[0].color)
        Some((c, c, Float::from_double(angle)))
      } else {
        None
      }
    _ => None
  }
}

fn paint_border_radius(cs : @style.ComputedStyle, vw : Int, vh : Int) -> Int {
  len_px(cs.border_radius, lctx(vw, vh), 0)
}

/// 从 computed transform（transform 列表 + 独立变换字段）提取旋转/透视（伪 3D 卡用）。
fn transform_rotations(cs : @style.ComputedStyle) -> (Float, Float, Float, Float) {
  let mut rx = 0.0
  let mut ry = 0.0
  let mut rz = 0.0
  let mut tz = 0.0
  match cs.background_image {
    _ => ()
  }
  for tf in cs.transform {
    match tf {
      @css.TransformFunc::RotateX(deg) => rx += deg
      @css.TransformFunc::RotateY(deg) => ry += deg
      @css.TransformFunc::RotateZ(deg) | @css.TransformFunc::Rotate(deg) => rz += deg
      @css.TransformFunc::TranslateZ(l) => tz += l.to_px(lctx(960, 600))
      _ => ()
    }
  }
  // 独立变换字段（hn CSS 扩展）
  rx += cs.rotate_x
  ry += cs.rotate_y
  rz += cs.rotate
  tz += cs.translate_z
  (Float::from_double(rx), Float::from_double(ry), Float::from_double(rz), Float::from_double(tz))
}
