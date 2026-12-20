// engine/style — 属性值应用（长写属性 → ComputedStyle 字段）
//
// 单元约定（computed value）:
//   * 长度: px/em/rem/vw/vh/vmin/vmax/pt/... 已解析为 px；百分比保留为 Percent
//     （width/height/margin/padding/top/left/... 由 layout 按包含块解析；
//      transform 的 translate() 里的百分比同样保留）。
//   * 颜色: 解析为 Color{r,g,b,alpha}；currentColor 用当前元素 color 解析。
//   * 无效值/未知值: 忽略该声明（保持继承/初始值）；未识别属性写入 `extra`
//     （name → 文本），供后续扩展消费。
//   * 未知/不支持的关键字（如 display:grid 之外的未知值）: 忽略。

fn len_ctx(st : ComputedStyle, env : StyleEnv, root_font : Double) -> @css.LengthContext {
  @css.LengthContext::new(
    st.font_size,
    root_font,
    env.viewport.width,
    env.viewport.height,
  )
}

fn clamp01(v : Double) -> Double {
  if v < 0.0 {
    0.0
  } else if v > 1.0 {
    1.0
  } else {
    v
  }
}

fn resolve_len(l : @css.Length, ctx : @css.LengthContext) -> @css.Length {
  if l.is_percent() {
    l
  } else {
    @css.Length::px(l.to_px(ctx))
  }
}

fn size_from_token(tok : @css.Token, ctx : @css.LengthContext, allow_auto : Bool) -> @css.Size? {
  match tok {
    Ident("auto") => if allow_auto {
      Some(@css.Size::Auto)
    } else {
      None
    }
    Ident("content") => if allow_auto {
      Some(@css.Size::Auto)
    } else {
      None
    }
    _ =>
      match @css.parse_length_token(tok) {
        Some(l) => Some(@css.Size::Length(resolve_len(l, ctx)))
        None => None
      }
  }
}

fn nonpercent_px(tok : @css.Token, ctx : @css.LengthContext) -> Double? {
  match @css.parse_length_token(tok) {
    Some(l) =>
      if l.is_percent() {
        None
      } else {
        Some(l.to_px(ctx))
      }
    None => None
  }
}

fn angle_deg_tok(tok : @css.Token) -> Double? {
  match tok {
    Number(v) => Some(v)
    Dimension(v, u) =>
      match u {
        "deg" => Some(v)
        "rad" => Some(v * 180.0 / 3.141592653589793)
        "grad" => Some(v * 0.9)
        "turn" => Some(v * 360.0)
        _ => None
      }
    _ => None
  }
}

fn num_tok(tok : @css.Token) -> Double? {
  match tok {
    Number(v) => Some(v)
    Percentage(v) => Some(v / 100.0)
    _ => None
  }
}

fn time_ms_tok(tok : @css.Token) -> Double? {
  match tok {
    Dimension(v, "s") => Some((v * 1000.0).round())
    Dimension(v, "ms") => Some(v)
    Number(v) => if v == 0.0 {
      Some(0.0)
    } else {
      None
    }
    _ => None
  }
}

fn set_extra(st : ComputedStyle, name : String, value : String) -> Unit {
  let arr = st.extra.copy()
  let mut i = 0
  while i < arr.length() {
    if arr[i].0 == name {
      arr[i] = (name, value)
      st.extra = arr
      return
    }
    i += 1
  }
  arr.push((name, value))
  st.extra = arr
}

fn apply_font_size(
  st : ComputedStyle,
  tokens : Array[@css.Token],
  parent : ComputedStyle?,
  env : StyleEnv,
  root_font : Double,
  is_root : Bool,
) -> Unit {
  let vt = @css.strip_ws(tokens)
  if vt.length() == 0 {
    return
  }
  let _ = parent
  let parent_fs = st.font_size
  let rem_base = if is_root { env.root_font_size } else { root_font }
  let vw = env.viewport.width
  let vh = env.viewport.height
  match vt[0] {
    Ident(kw) => match kw.to_lower() {
      "xx-small" => st.font_size = 9.0
      "x-small" => st.font_size = 10.0
      "small" => st.font_size = 13.0
      "medium" => st.font_size = 16.0
      "large" => st.font_size = 18.0
      "x-large" => st.font_size = 24.0
      "xx-large" => st.font_size = 32.0
      "smaller" => st.font_size = clamp_fs(parent_fs * 0.833)
      "larger" => st.font_size = clamp_fs(parent_fs * 1.2)
      _ => ()
    }
    _ =>
      match @css.parse_length_token(vt[0]) {
        Some(l) => {
          let fs = match l.unit {
            @css.LengthUnit::Em => l.value * parent_fs
            @css.LengthUnit::Rem => l.value * rem_base
            @css.LengthUnit::Percent => l.value * 0.01 * parent_fs
            _ => l.to_px(@css.LengthContext::new(parent_fs, rem_base, vw, vh))
          }
          if fs > 0.0 {
            st.font_size = clamp_fs(fs)
          }
        }
        None => ()
      }
  }
}

fn clamp_fs(v : Double) -> Double {
  if v < 1.0 {
    1.0
  } else {
    v
  }
}

fn apply_color(st : ComputedStyle, tokens : Array[@css.Token]) -> Unit {
  let vt = @css.strip_ws(tokens)
  match @css.parse_color_tokens(vt, st.color) {
    Some(c) => st.color = c
    None => ()
  }
}

fn apply_border_width(
  st : ComputedStyle,
  idx : Int,
  tokens : Array[@css.Token],
  ctx : @css.LengthContext,
) -> Unit {
  let vt = tokens
  if vt.length() == 0 {
    return
  }
  match vt[0] {
    Ident("thin") => st.border_width[idx] = @css.Length::px(1.0)
    Ident("medium") => st.border_width[idx] = @css.Length::px(3.0)
    Ident("thick") => st.border_width[idx] = @css.Length::px(5.0)
    _ =>
      match nonpercent_px(vt[0], ctx) {
        Some(px) => if px >= 0.0 {
          st.border_width[idx] = @css.Length::px(px)
        }
        None => ()
      }
  }
}

fn apply_border_style(st : ComputedStyle, idx : Int, tokens : Array[@css.Token]) -> Unit {
  let vt = tokens
  if vt.length() == 0 {
    return
  }
  match vt[0] {
    Ident(s) => match s.to_lower() {
      "none" | "hidden" => st.border_width[idx] = @css.Length::px(0.0)
      _ => () // solid/dashed/... 仅支持实线绘制（宽度保持）
    }
    _ => ()
  }
}

fn apply_border_color(st : ComputedStyle, idx : Int, tokens : Array[@css.Token]) -> Unit {
  let vt = tokens
  match @css.parse_color_tokens(vt, st.color) {
    Some(c) => st.border_color[idx] = c
    None => ()
  }
}

fn apply_border_radius(
  st : ComputedStyle,
  tokens : Array[@css.Token],
  ctx : @css.LengthContext,
) -> Unit {
  let vt = @css.strip_ws(tokens)
  if vt.length() == 0 {
    return
  }
  match @css.parse_length_token(vt[0]) {
    Some(l) => {
      let r = resolve_len(l, ctx)
      if !r.is_percent() && r.value < 0.0 {
        return
      }
      st.border_radius = r
    }
    None => ()
  }
}

fn apply_dim(
  st : ComputedStyle,
  name : String,
  vt : Array[@css.Token],
  ctx : @css.LengthContext,
) -> Unit {
  if vt.length() == 0 {
    return
  }
  match size_from_token(vt[0], ctx, true) {
    Some(sz) =>
      match name {
        "width" => st.width = sz
        "height" => st.height = sz
        "min-width" => st.min_width = sz
        "max-width" => st.max_width = sz
        "min-height" => st.min_height = sz
        "max-height" => st.max_height = sz
        "flex-basis" => st.flex_basis = sz
        "top" => st.top = sz
        "right" => st.right = sz
        "bottom" => st.bottom = sz
        "left" => st.left = sz
        _ => ()
      }
    None => ()
  }
}

fn apply_margin(st : ComputedStyle, idx : Int, vt : Array[@css.Token], ctx : @css.LengthContext) -> Unit {
  if vt.length() == 0 {
    return
  }
  match size_from_token(vt[0], ctx, true) {
    Some(sz) => st.margin[idx] = sz
    None => ()
  }
}

fn apply_padding(st : ComputedStyle, idx : Int, vt : Array[@css.Token], ctx : @css.LengthContext) -> Unit {
  if vt.length() == 0 {
    return
  }
  match @css.parse_length_token(vt[0]) {
    Some(l) => st.padding[idx] = resolve_len(l, ctx)
    None => ()
  }
}

fn apply_gap(st : ComputedStyle, name : String, vt : Array[@css.Token], ctx : @css.LengthContext) -> Unit {
  if vt.length() == 0 {
    return
  }
  match @css.parse_length_token(vt[0]) {
    Some(l) => {
      let r = resolve_len(l, ctx)
      if name == "row-gap" {
        st.row_gap = r
        st.gap = r
      } else {
        st.column_gap = r
      }
    }
    None => ()
  }
}

fn apply_transform_origin(
  st : ComputedStyle,
  tokens : Array[@css.Token],
  ctx : @css.LengthContext,
) -> Unit {
  let vt = @css.strip_ws(tokens)
  if vt.length() == 0 {
    return
  }
  let mut x : @css.Length? = None
  let mut y : @css.Length? = None
  let mut z : @css.Length? = None
  let mut i = 0
  while i < vt.length() && i < 3 {
    let mut v : @css.Length? = None
    match vt[i] {
      Ident("left") => v = Some(@css.Length::percent(0.0))
      Ident("center") => v = Some(@css.Length::percent(50.0))
      Ident("right") => v = Some(@css.Length::percent(100.0))
      Ident("top") => v = Some(@css.Length::percent(0.0))
      Ident("bottom") => v = Some(@css.Length::percent(100.0))
      _ =>
        match @css.parse_length_token(vt[i]) {
          Some(l) => v = Some(resolve_len(l, ctx))
          None => ()
        }
    }
    if i == 2 {
      match @css.parse_length_token(vt[i]) {
        Some(l) => z = Some(resolve_len(l, ctx))
        None => ()
      }
      i += 1
      continue
    }
    match v {
      Some(val) =>
        if i == 0 {
          // 关键字 top/bottom 作为第一个值（`transform-origin: top`）→ 语义为 y
          match vt[i] {
            Ident("top") | Ident("bottom") => {
              y = Some(val)
              x = Some(@css.Length::percent(50.0))
            }
            _ => x = Some(val)
          }
        } else {
          y = Some(val)
        }
      None => ()
    }
    i += 1
  }
  if x is Some(xv) {
    st.transform_origin.x = xv
  }
  if y is Some(yv) {
    st.transform_origin.y = yv
  }
  if z is Some(zv) {
    st.transform_origin.z = zv
  }
}

fn apply_independent_transform(
  st : ComputedStyle,
  name : String,
  vt : Array[@css.Token],
  ctx : @css.LengthContext,
) -> Unit {
  match name {
    "translate" => {
      match nonpercent_px(vt[0], ctx) {
        Some(x) => st.translate_x = x
        None => ()
      }
      if vt.length() >= 2 {
        match nonpercent_px(vt[1], ctx) {
          Some(y) => st.translate_y = y
          None => ()
        }
      }
    }
    "translate-x" => match nonpercent_px(vt[0], ctx) {
      Some(x) => st.translate_x = x
      None => ()
    }
    "translate-y" => match nonpercent_px(vt[0], ctx) {
      Some(y) => st.translate_y = y
      None => ()
    }
    "translate-z" => match nonpercent_px(vt[0], ctx) {
      Some(z) => st.translate_z = z
      None => ()
    }
    "scale" => match num_tok(vt[0]) {
      Some(v) => st.scale = v
      None => ()
    }
    "scale-x" => match num_tok(vt[0]) {
      Some(v) => st.scale_x = v
      None => ()
    }
    "scale-y" => match num_tok(vt[0]) {
      Some(v) => st.scale_y = v
      None => ()
    }
    "rotate" | "rotate-z" => match angle_deg_tok(vt[0]) {
      Some(a) => st.rotate = a
      None => ()
    }
    "rotate-x" => match angle_deg_tok(vt[0]) {
      Some(a) => st.rotate_x = a
      None => ()
    }
    "rotate-y" => match angle_deg_tok(vt[0]) {
      Some(a) => st.rotate_y = a
      None => ()
    }
    "skew-x" => match angle_deg_tok(vt[0]) {
      Some(a) => st.skew_x = a
      None => ()
    }
    "skew-y" => match angle_deg_tok(vt[0]) {
      Some(a) => st.skew_y = a
      None => ()
    }
    _ => ()
  }
}

fn apply_property(
  name : String,
  tokens : Array[@css.Token],
  st : ComputedStyle,
  env : StyleEnv,
  root_font : Double,
) -> Unit {
  let vt = @css.strip_ws(tokens)
  if vt.length() == 0 {
    return
  }
  let ctx = len_ctx(st, env, root_font)
  match name {
    "display" =>
      match vt[0] {
        Ident(s) => match @css.display_from_str(s.to_lower()) {
          Some(d) => st.display = d
          None => ()
        }
        _ => ()
      }
    "position" =>
      match vt[0] {
        Ident(s) => match @css.position_from_str(s.to_lower()) {
          Some(p) => st.position = p
          None => ()
        }
        _ => ()
      }
    "box-sizing" =>
      match vt[0] {
        Ident("border-box") => st.box_sizing = @css.BoxSizing::BorderBox
        Ident("content-box") => st.box_sizing = @css.BoxSizing::ContentBox
        _ => ()
      }
    "overflow" =>
      match vt[0] {
        Ident(s) => match @css.overflow_from_str(s.to_lower()) {
          Some(o) => st.overflow = o
          None => ()
        }
        _ => ()
      }
    "visibility" =>
      match vt[0] {
        Ident("visible") => st.visibility = @css.Visibility::Visible
        Ident("hidden") => st.visibility = @css.Visibility::Hidden
        Ident("collapse") => st.visibility = @css.Visibility::Collapse
        _ => ()
      }
    "z-index" =>
      match vt[0] {
        Ident("auto") => st.z_index = 0
        Number(v) => st.z_index = v.to_int()
        _ => ()
      }
    "opacity" =>
      match num_tok(vt[0]) {
        Some(v) => st.opacity = clamp01(v)
        None => ()
      }
    "width" | "height" | "min-width" | "max-width" | "min-height" | "max-height" | "flex-basis" | "top" | "right" | "bottom" | "left" =>
      apply_dim(st, name, vt, ctx)
    "margin-top" => apply_margin(st, 0, vt, ctx)
    "margin-right" => apply_margin(st, 1, vt, ctx)
    "margin-bottom" => apply_margin(st, 2, vt, ctx)
    "margin-left" => apply_margin(st, 3, vt, ctx)
    "padding-top" => apply_padding(st, 0, vt, ctx)
    "padding-right" => apply_padding(st, 1, vt, ctx)
    "padding-bottom" => apply_padding(st, 2, vt, ctx)
    "padding-left" => apply_padding(st, 3, vt, ctx)
    "row-gap" | "column-gap" => apply_gap(st, name, vt, ctx)
    "margin" => {
      let a = expand_box4(vt, "margin-", true)
      for x in a {
        match x.name {
          "margin-top" => apply_margin(st, 0, x.tokens, ctx)
          "margin-right" => apply_margin(st, 1, x.tokens, ctx)
          "margin-bottom" => apply_margin(st, 2, x.tokens, ctx)
          "margin-left" => apply_margin(st, 3, x.tokens, ctx)
          _ => ()
        }
      }
    }
    "padding" => {
      let a = expand_box4(vt, "padding-", false)
      for x in a {
        match x.name {
          "padding-top" => apply_padding(st, 0, x.tokens, ctx)
          "padding-right" => apply_padding(st, 1, x.tokens, ctx)
          "padding-bottom" => apply_padding(st, 2, x.tokens, ctx)
          "padding-left" => apply_padding(st, 3, x.tokens, ctx)
          _ => ()
        }
      }
    }
    "background-color" =>
      match @css.parse_color_tokens(vt, st.color) {
        Some(c) => st.background_color = c
        None => ()
      }
    "background-image" => {
      let (_, img) = @css.parse_background_tokens(tokens, st.color)
      st.background_image = img
    }
    "background" => {
      let (c, img) = @css.parse_background_tokens(tokens, st.color)
      st.background_color = c
      st.background_image = img
    }
    "box-shadow" => {
      if vt.length() == 1 && vt[0] is Ident("none") {
        st.box_shadow = []
      } else {
        st.box_shadow = @css.parse_shadow_list(tokens, st.color, true)
      }
    }
    "text-shadow" => {
      if vt.length() == 1 && vt[0] is Ident("none") {
        st.text_shadow = []
      } else {
        st.text_shadow = @css.parse_shadow_list(tokens, st.color, false)
      }
    }
    "filter" => st.filter = @css.parse_filter_tokens(tokens, st.color)
    "transform" => st.transform = @css.parse_transform_tokens(tokens)
    "transform-origin" => apply_transform_origin(st, tokens, ctx)
    "perspective" =>
      match vt[0] {
        Ident("none") => st.perspective = 0.0
        _ =>
          match nonpercent_px(vt[0], ctx) {
            Some(px) => if px >= 0.0 {
              st.perspective = px
            }
            None => ()
          }
      }
    "transform-style" =>
      match vt[0] {
        Ident("preserve-3d") => st.transform_style = @css.TransformStyle::Preserve3d
        Ident("flat") => st.transform_style = @css.TransformStyle::Flat
        _ => ()
      }
    "backface-visibility" =>
      match vt[0] {
        Ident("visible") => st.backface_visibility = @css.BackfaceVisibility::Visible
        Ident("hidden") => st.backface_visibility = @css.BackfaceVisibility::Hidden
        _ => ()
      }
    "translate" | "translate-x" | "translate-y" | "translate-z" | "scale" | "scale-x" | "scale-y" | "rotate" | "rotate-x" | "rotate-y" | "rotate-z" | "skew-x" | "skew-y" =>
      apply_independent_transform(st, name, vt, ctx)
    "font-weight" =>
      match vt[0] {
        Ident(s) => match s.to_lower() {
          "normal" => st.font_weight = 400
          "bold" => st.font_weight = 700
          "bolder" => st.font_weight = 700
          "lighter" => st.font_weight = 300
          _ => ()
        }
        Number(v) => st.font_weight = v.to_int()
        _ => ()
      }
    "font-style" =>
      match vt[0] {
        Ident("normal") => st.font_style = @css.FontStyle::Normal
        Ident("italic") => st.font_style = @css.FontStyle::Italic
        Ident("oblique") => st.font_style = @css.FontStyle::Oblique
        _ => ()
      }
    "font-family" => {
      let s = @css.tokens_to_string(tokens).trim().to_owned()
      if !s.is_empty() {
        st.font_family = s
      }
    }
    "line-height" =>
      match vt[0] {
        Ident("normal") => st.line_height = 1.45
        Number(v) => if v > 0.0 {
          st.line_height = v
        }
        Percentage(v) => if v > 0.0 {
          st.line_height = v / 100.0
        }
        Dimension(v, u) => {
          let px = match u {
            "px" => v
            "em" => v * st.font_size
            "rem" => v * root_font
            "%" => v * 0.01 * st.font_size
            _ => v
          }
          if px > 0.0 {
            st.line_height = px / st.font_size
          }
        }
        _ => ()
      }
    "letter-spacing" | "word-spacing" =>
      match vt[0] {
        Ident("normal") =>
          if name == "letter-spacing" {
            st.letter_spacing = 0.0
          } else {
            st.word_spacing = 0.0
          }
        _ =>
          match nonpercent_px(vt[0], ctx) {
            Some(px) =>
              if name == "letter-spacing" {
                st.letter_spacing = px
              } else {
                st.word_spacing = px
              }
            None => ()
          }
      }
    "text-align" =>
      match vt[0] {
        Ident(s) => match @css.text_align_from_str(s.to_lower()) {
          Some(a) => st.text_align = a
          None => ()
        }
        _ => ()
      }
    "text-transform" =>
      match vt[0] {
        Ident("none") => st.text_transform = @css.TextTransform::None
        Ident("uppercase") => st.text_transform = @css.TextTransform::Uppercase
        Ident("lowercase") => st.text_transform = @css.TextTransform::Lowercase
        Ident("capitalize") => st.text_transform = @css.TextTransform::Capitalize
        _ => ()
      }
    "white-space" =>
      match vt[0] {
        Ident(s) => match @css.white_space_from_str(s.to_lower()) {
          Some(w) => st.white_space = w
          None => ()
        }
        _ => ()
      }
    "text-decoration" => {
      let out : Array[@css.TextDecoration] = []
      let mut none = false
      for t in vt {
        match t {
          Ident(s) => match s.to_lower() {
            "none" => none = true
            "underline" => out.push(@css.TextDecoration::Underline)
            "line-through" => out.push(@css.TextDecoration::LineThrough)
            "overline" => out.push(@css.TextDecoration::Overline)
            _ => ()
          }
          _ => ()
        }
      }
      st.text_decoration = if none { [] } else { out }
    }
    "text-overflow" =>
      match vt[0] {
        Ident("ellipsis") => st.text_overflow = @css.TextOverflow::Ellipsis
        Ident("clip") => st.text_overflow = @css.TextOverflow::Clip
        _ => ()
      }
    "line-clamp" | "-webkit-line-clamp" =>
      match vt[0] {
        Ident("none") => st.line_clamp = 0
        Number(v) => {
          let iv = v.to_int()
          st.line_clamp = if iv > 0 { iv } else { 0 }
        }
        _ => ()
      }
    "cursor" =>
      match vt[0] {
        Ident(s) => st.cursor = s.to_lower()
        _ => ()
      }
    "pointer-events" =>
      match vt[0] {
        Ident(s) => st.pointer_events = s.to_lower()
        _ => ()
      }
    "object-fit" =>
      match vt[0] {
        Ident(s) => match @css.object_fit_from_str(s.to_lower()) {
          Some(o) => st.object_fit = o
          None => ()
        }
        _ => ()
      }
    "list-style-type" =>
      match vt[0] {
        Ident(s) => match @css.list_style_from_str(s.to_lower()) {
          Some(l) => st.list_style = l
          None => ()
        }
        _ => ()
      }
    "aspect-ratio" => {
      if vt.length() == 1 {
        match num_tok(vt[0]) {
          Some(v) => if v > 0.0 {
            st.aspect_ratio = v
          }
          None => ()
        }
      } else if vt.length() >= 3 {
        match (num_tok(vt[0]), num_tok(vt[2])) {
          (Some(a), Some(b)) => if a > 0.0 && b > 0.0 {
            st.aspect_ratio = a / b
          }
          _ => ()
        }
      }
    }
    "flex-direction" =>
      match vt[0] {
        Ident("row") => st.flex_direction = @css.FlexDirection::Row
        Ident("row-reverse") => st.flex_direction = @css.FlexDirection::RowReverse
        Ident("column") => st.flex_direction = @css.FlexDirection::Column
        Ident("column-reverse") => st.flex_direction = @css.FlexDirection::ColumnReverse
        _ => ()
      }
    "flex-wrap" =>
      match vt[0] {
        Ident("nowrap") => st.flex_wrap = @css.FlexWrap::NoWrap
        Ident("wrap") => st.flex_wrap = @css.FlexWrap::Wrap
        Ident("wrap-reverse") => st.flex_wrap = @css.FlexWrap::WrapReverse
        _ => ()
      }
    "justify-content" =>
      match vt[0] {
        Ident(s) => match s.to_lower() {
          "flex-start" | "start" | "left" => st.justify_content = @css.JustifyContent::FlexStart
          "flex-end" | "end" | "right" => st.justify_content = @css.JustifyContent::FlexEnd
          "center" => st.justify_content = @css.JustifyContent::Center
          "space-between" => st.justify_content = @css.JustifyContent::SpaceBetween
          "space-around" => st.justify_content = @css.JustifyContent::SpaceAround
          "space-evenly" => st.justify_content = @css.JustifyContent::SpaceEvenly
          _ => ()
        }
        _ => ()
      }
    "align-items" =>
      match vt[0] {
        Ident(s) => match s.to_lower() {
          "stretch" => st.align_items = @css.AlignItems::Stretch
          "flex-start" | "start" => st.align_items = @css.AlignItems::FlexStart
          "flex-end" | "end" => st.align_items = @css.AlignItems::FlexEnd
          "center" => st.align_items = @css.AlignItems::Center
          "baseline" => st.align_items = @css.AlignItems::Baseline
          _ => ()
        }
        _ => ()
      }
    "align-self" =>
      match vt[0] {
        Ident("auto") => st.align_self = None
        Ident(s) => match s.to_lower() {
          "stretch" => st.align_self = Some(@css.AlignItems::Stretch)
          "flex-start" | "start" => st.align_self = Some(@css.AlignItems::FlexStart)
          "flex-end" | "end" => st.align_self = Some(@css.AlignItems::FlexEnd)
          "center" => st.align_self = Some(@css.AlignItems::Center)
          "baseline" => st.align_self = Some(@css.AlignItems::Baseline)
          _ => ()
        }
        _ => ()
      }
    "flex-grow" =>
      match num_tok(vt[0]) {
        Some(v) => if v >= 0.0 {
          st.flex_grow = v
        }
        None => ()
      }
    "flex-shrink" =>
      match num_tok(vt[0]) {
        Some(v) => if v >= 0.0 {
          st.flex_shrink = v
        }
        None => ()
      }
    "order" =>
      match vt[0] {
        Number(v) => st.order = v.to_int()
        _ => ()
      }
    "flex" => {
      // 兜底（正常应由简写展开处理）
      for a in expand_flex(vt) {
        match a.name {
          "flex-grow" =>
            match num_tok(a.tokens[0]) {
              Some(v) => st.flex_grow = v
              None => ()
            }
          "flex-shrink" =>
            match num_tok(a.tokens[0]) {
              Some(v) => st.flex_shrink = v
              None => ()
            }
          "flex-basis" =>
            match size_from_token(a.tokens[0], ctx, true) {
              Some(sz) => st.flex_basis = sz
              None => ()
            }
          _ => ()
        }
      }
    }
    "gap" => {
      let a = expand_gap(vt)
      for x in a {
        apply_gap(st, x.name, x.tokens, ctx)
      }
    }
    _ =>
      if name.has_prefix("--") {
        ()
      } else {
        set_extra(st, name, @css.tokens_to_string(tokens).trim().to_owned())
      }
  }
}

fn apply_animations(expanded : Map[String, Winner], st : ComputedStyle) -> Unit {
  match expanded.get("animation") {
    Some(w) => st.animations = @css.parse_animation_tokens(w.tokens)
    None => ()
  }
  let has_lh = expanded.get("animation-name") is Some(_) ||
    expanded.get("animation-duration") is Some(_) ||
    expanded.get("animation-delay") is Some(_) ||
    expanded.get("animation-timing-function") is Some(_) ||
    expanded.get("animation-iteration-count") is Some(_) ||
    expanded.get("animation-direction") is Some(_) ||
    expanded.get("animation-fill-mode") is Some(_) ||
    expanded.get("animation-play-state") is Some(_)
  if !has_lh {
    return
  }
  if st.animations.length() == 0 {
    st.animations = [@css.AnimationSpec::default()]
  }
  let cur = st.animations[0]
  let mut next = cur
  match expanded.get("animation-name") {
    Some(w) => match @css.strip_ws(w.tokens)[0] {
      Ident(s) => next = next.with_name(if s == "none" { "" } else { s })
      Str(s) => next = next.with_name(s)
      _ => ()
    }
    None => ()
  }
  match expanded.get("animation-duration") {
    Some(w) => match time_ms_tok(@css.strip_ws(w.tokens)[0]) {
      Some(ms) => next = next.with_duration(ms)
      None => ()
    }
    None => ()
  }
  match expanded.get("animation-delay") {
    Some(w) => match time_ms_tok(@css.strip_ws(w.tokens)[0]) {
      Some(ms) => next = next.with_delay(ms)
      None => ()
    }
    None => ()
  }
  match expanded.get("animation-timing-function") {
    Some(w) => next = next.with_timing(@css.tokens_to_string(@css.strip_ws(w.tokens)).trim().to_owned())
    None => ()
  }
  match expanded.get("animation-iteration-count") {
    Some(w) => match @css.strip_ws(w.tokens)[0] {
      Ident("infinite") => next = next.with_iteration_count(-1.0)
      Number(v) => next = next.with_iteration_count(v)
      _ => ()
    }
    None => ()
  }
  match expanded.get("animation-direction") {
    Some(w) => match @css.strip_ws(w.tokens)[0] {
      Ident(s) => next = next.with_direction(s.to_lower())
      _ => ()
    }
    None => ()
  }
  match expanded.get("animation-fill-mode") {
    Some(w) => match @css.strip_ws(w.tokens)[0] {
      Ident(s) => next = next.with_fill_mode(s.to_lower())
      _ => ()
    }
    None => ()
  }
  match expanded.get("animation-play-state") {
    Some(w) => match @css.strip_ws(w.tokens)[0] {
      Ident(s) => next = next.with_play_state(s.to_lower())
      _ => ()
    }
    None => ()
  }
  st.animations[0] = next
}

fn apply_transitions(expanded : Map[String, Winner], st : ComputedStyle) -> Unit {
  match expanded.get("transition") {
    Some(w) => st.transitions = @css.parse_transition_tokens(w.tokens)
    None => ()
  }
  let has_lh = expanded.get("transition-property") is Some(_) ||
    expanded.get("transition-duration") is Some(_) ||
    expanded.get("transition-delay") is Some(_) ||
    expanded.get("transition-timing-function") is Some(_)
  if !has_lh {
    return
  }
  if st.transitions.length() == 0 {
    st.transitions = [@css.TransitionSpec::default()]
  }
  let mut next = st.transitions[0]
  match expanded.get("transition-property") {
    Some(w) => match @css.strip_ws(w.tokens)[0] {
      Ident(s) => next = next.with_property(s.to_lower())
      _ => ()
    }
    None => ()
  }
  match expanded.get("transition-duration") {
    Some(w) => match time_ms_tok(@css.strip_ws(w.tokens)[0]) {
      Some(ms) => next = next.with_duration(ms)
      None => ()
    }
    None => ()
  }
  match expanded.get("transition-delay") {
    Some(w) => match time_ms_tok(@css.strip_ws(w.tokens)[0]) {
      Some(ms) => next = next.with_delay(ms)
      None => ()
    }
    None => ()
  }
  match expanded.get("transition-timing-function") {
    Some(w) => next = next.with_timing(@css.tokens_to_string(@css.strip_ws(w.tokens)).trim().to_owned())
    None => ()
  }
  st.transitions[0] = next
}

// 收集函数参数（与 css/value.mbt 的 collect_func_args 一致；expand_background 用）。
fn collect_func_args_style(vt : Array[@css.Token], i : Int) -> (Array[@css.Token], Int) {
  let args : Array[@css.Token] = []
  let mut j = i + 1
  let mut depth = 1
  while j < vt.length() {
    match vt[j] {
      Function(_) | LParen => {
        depth += 1
        args.push(vt[j])
      }
      RParen => {
        depth -= 1
        if depth == 0 {
          return (args, j + 1)
        }
        args.push(vt[j])
      }
      _ => args.push(vt[j])
    }
    j += 1
  }
  (args, j)
}
