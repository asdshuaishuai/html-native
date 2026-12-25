// engine/style — DOM + CSSOM → computed style（自研级联/继承/变量/媒体/伪类）
//
// 公开入口（详见 engine/PARSER.md）:
//   let styles = @style.compute_document_styles(doc, env)   // 自动收集 <style> + style 属性
//   let styles = @style.compute_styles(doc, external_sheets, env) // 外链 CSS 在前，再内嵌 <style>
//   let styles = @style.compute_page_styles(doc, ["a.css 文本"], env)
//   let cs = styles.get(node_id)   // ComputedStyle?（按稳定 DOM node id 取）
//
// 级联口径（与 C99 hn_style.c 对齐 + CSS 常规）:
//   UA(origin 0) < 作者样式(origin 1) < 内联 style；!important 胜普通；
//   同源内按 (specificity, 源码顺序, 声明顺序)；后声明覆盖前声明。
//   简写在级联前展开为长写（margin→margin-top/...、border→border-*-*、
//   flex→flex-grow/shrink/basis、background→background-color/image、gap→row/column-gap），
//   所以 `margin: 0; margin-top: 8px` 与反向顺序都正确。
//   `--x` 自定义属性：继承自父；本元素声明覆盖；var() 在值解析前替换（带 fallback、
//   环检测、最多 16 层）。`var()` 无法解析的声明按 invalid 丢弃（回落到继承/初始值）。
//   媒体查询：compute 时按 env.viewport 过滤规则（不匹配的规则不参与级联）。
//   伪类：用 env.hovered / env.active / env.focused（node id，-1 = 无）+ env.states
//   覆盖（checked/disabled 等）；:hover/:active 自动作用于祖先。
//   继承字段: color, font-size/weight/style/family, line-height, letter-spacing,
//   word-spacing, text-align, text-transform, white-space, visibility, cursor,
//   list-style, opacity（C99 兼容：opacity 继承，绘制端不要重复乘父级）, 自定义属性。
//   长度在 computed 值里: 非百分比单位（em/rem/vw/vh/pt/...）已解析为 px，百分比保留；
//   布局/绘制只需处理 px 与 Percent（`Length`）。
//   CSS-wide keyword: `inherit`（继承属性保留继承值）、`initial`（继承属性重置为初始值）、
//   `unset`；非继承属性上的 `inherit` 近似为 `unset`（已知缺口，见 PARSER.md）。

pub(all) struct TransformOrigin {
  mut x : @css.Length
  mut y : @css.Length
  mut z : @css.Length
}

pub fn TransformOrigin::center() -> TransformOrigin {
  { x: @css.Length::percent(50.0), y: @css.Length::percent(50.0), z: @css.Length::px(0.0) }
}

pub(all) struct ComputedStyle {
  // ---- 盒 / 布局 ----
  mut display : @css.Display
  mut position : @css.Position
  mut box_sizing : @css.BoxSizing
  mut overflow : @css.Overflow
  mut visibility : @css.Visibility
  mut z_index : Int
  mut opacity : Double
  mut width : @css.Size
  mut height : @css.Size
  mut min_width : @css.Size
  mut max_width : @css.Size
  mut min_height : @css.Size
  mut max_height : @css.Size
  margin : Array[@css.Size] // top right bottom left
  padding : Array[@css.Length] // top right bottom left
  border_width : Array[@css.Length] // top right bottom left (px)
  border_color : Array[@css.Color] // top right bottom left
  mut border_radius : @css.Length // px 或 %
  mut top : @css.Size
  mut right : @css.Size
  mut bottom : @css.Size
  mut left : @css.Size
  // ---- flex ----
  mut flex_direction : @css.FlexDirection
  mut flex_wrap : @css.FlexWrap
  mut justify_content : @css.JustifyContent
  mut align_items : @css.AlignItems
  mut align_self : @css.AlignItems? // None = 未设（用容器 align_items）
  mut flex_grow : Double
  mut flex_shrink : Double
  mut flex_basis : @css.Size
  mut order : Int
  mut gap : @css.Length // = row_gap（单值快捷；两值用 row_gap/column_gap）
  mut row_gap : @css.Length
  mut column_gap : @css.Length
  // ---- 文本 / 字体 ----
  mut color : @css.Color
  mut font_size : Double // px（已解析）
  mut font_weight : Int
  mut font_style : @css.FontStyle
  mut font_family : String
  mut line_height : Double // 倍数（1.45 = 缺省；px/% 已换算为倍数）
  mut letter_spacing : Double // px
  mut word_spacing : Double // px
  mut text_align : @css.TextAlign
  mut text_transform : @css.TextTransform
  mut white_space : @css.WhiteSpace
  mut text_decoration : Array[@css.TextDecoration]
  mut text_overflow : @css.TextOverflow
  mut line_clamp : Int
  mut text_shadow : Array[@css.Shadow]
  // ---- 背景 / 阴影 / 滤镜 ----
  mut background_color : @css.Color
  mut background_image : @css.BackgroundImage
  mut box_shadow : Array[@css.Shadow]
  mut filter : Array[@css.FilterFunc]
  // ---- 变换 / 3D（供 render/scene 转矩阵） ----
  mut transform : Array[@css.TransformFunc]
  transform_origin : TransformOrigin
  mut perspective : Double // px；0 = none
  mut transform_style : @css.TransformStyle
  mut backface_visibility : @css.BackfaceVisibility
  // 独立 transform 属性（hn/CSS 独立变换；与 transform 列表叠加；顺序见 PARSER.md）：
  mut translate_x : Double // px
  mut translate_y : Double // px
  mut translate_z : Double // px
  mut scale : Double // 等比缺省 1；最终 x 缩放 = scale * scale_x
  mut scale_x : Double
  mut scale_y : Double
  mut rotate : Double // deg（绕 Z）
  mut rotate_x : Double // deg
  mut rotate_y : Double // deg
  mut skew_x : Double // deg
  mut skew_y : Double // deg
  // ---- 杂项 ----
  mut cursor : String
  mut pointer_events : String
  mut object_fit : @css.ObjectFit
  mut list_style : @css.ListStyle
  mut aspect_ratio : Double // 0 = 未设
  // ---- 动画 / 过渡（解析并保留；插值/应用由渲染/动画层消费） ----
  mut animations : Array[@css.AnimationSpec]
  mut transitions : Array[@css.TransitionSpec]
  // ---- 自定义属性（解析后的字符串值，继承）与未类型化属性 ----
  mut custom : Array[(String, String)]
  mut extra : Array[(String, String)]
}

pub fn ComputedStyle::get_extra(self : ComputedStyle, name : String) -> String? {
  for e in self.extra {
    if e.0 == name {
      return Some(e.1)
    }
  }
  None
}

pub fn ComputedStyle::get_custom(self : ComputedStyle, name : String) -> String? {
  let mut found : String? = None
  for e in self.custom {
    if e.0 == name {
      found = Some(e.1)
    }
  }
  found
}

// 共享不可变空数组（default_style 用；任何写入都走 copy-on-write/整体替换，不就地改共享数组）
let empty_pairs : Array[(String, String)] = []
let empty_shadows : Array[@css.Shadow] = []
let empty_filters : Array[@css.FilterFunc] = []
let empty_transforms : Array[@css.TransformFunc] = []
let empty_anims : Array[@css.AnimationSpec] = []
let empty_trans : Array[@css.TransitionSpec] = []
let empty_texdeco : Array[@css.TextDecoration] = []

fn default_style() -> ComputedStyle {
  let zero_len = @css.Length::px(0.0)
  let zero_sz = @css.Size::Length(zero_len)
  let black = @css.Color::black()
  {
    display: @css.Display::Block,
    position: @css.Position::Static,
    box_sizing: @css.BoxSizing::ContentBox,
    overflow: @css.Overflow::Visible,
    visibility: @css.Visibility::Visible,
    z_index: 0,
    opacity: 1.0,
    width: @css.Size::Auto,
    height: @css.Size::Auto,
    min_width: @css.Size::Auto,
    max_width: @css.Size::Auto,
    min_height: @css.Size::Auto,
    max_height: @css.Size::Auto,
    margin: [zero_sz, zero_sz, zero_sz, zero_sz],
    padding: [zero_len, zero_len, zero_len, zero_len],
    border_width: [zero_len, zero_len, zero_len, zero_len],
    border_color: [black, black, black, black],
    border_radius: zero_len,
    top: @css.Size::Auto,
    right: @css.Size::Auto,
    bottom: @css.Size::Auto,
    left: @css.Size::Auto,
    flex_direction: @css.FlexDirection::Row,
    flex_wrap: @css.FlexWrap::NoWrap,
    justify_content: @css.JustifyContent::FlexStart,
    align_items: @css.AlignItems::Stretch,
    align_self: None,
    flex_grow: 0.0,
    flex_shrink: 1.0,
    flex_basis: @css.Size::Auto,
    order: 0,
    gap: zero_len,
    row_gap: zero_len,
    column_gap: zero_len,
    color: black,
    font_size: 16.0,
    font_weight: 400,
    font_style: @css.FontStyle::Normal,
    font_family: "system",
    line_height: 1.45,
    letter_spacing: 0.0,
    word_spacing: 0.0,
    text_align: @css.TextAlign::Left,
    text_transform: @css.TextTransform::None,
    white_space: @css.WhiteSpace::Normal,
    text_decoration: empty_texdeco,
    text_overflow: @css.TextOverflow::Clip,
    line_clamp: 0,
    text_shadow: empty_shadows,
    background_color: @css.Color::transparent(),
    background_image: @css.BackgroundImage::NoImage,
    box_shadow: empty_shadows,
    filter: empty_filters,
    transform: empty_transforms,
    transform_origin: TransformOrigin::center(),
    perspective: 0.0,
    transform_style: @css.TransformStyle::Flat,
    backface_visibility: @css.BackfaceVisibility::Visible,
    translate_x: 0.0,
    translate_y: 0.0,
    translate_z: 0.0,
    scale: 1.0,
    scale_x: 1.0,
    scale_y: 1.0,
    rotate: 0.0,
    rotate_x: 0.0,
    rotate_y: 0.0,
    skew_x: 0.0,
    skew_y: 0.0,
    cursor: "auto",
    pointer_events: "auto",
    object_fit: @css.ObjectFit::Fill,
    list_style: @css.ListStyle::Auto,
    aspect_ratio: 0.0,
    animations: empty_anims,
    transitions: empty_trans,
    custom: empty_pairs,
    extra: empty_pairs,
  }
}

fn inherit_style(st : ComputedStyle, p : ComputedStyle) -> Unit {
  st.color = p.color
  st.font_size = p.font_size
  st.font_weight = p.font_weight
  st.font_style = p.font_style
  st.font_family = p.font_family
  st.line_height = p.line_height
  st.letter_spacing = p.letter_spacing
  st.word_spacing = p.word_spacing
  st.text_align = p.text_align
  st.text_transform = p.text_transform
  st.white_space = p.white_space
  st.visibility = p.visibility
  st.cursor = p.cursor
  st.list_style = p.list_style
  st.opacity = p.opacity
  if p.custom.length() > 0 {
    st.custom = p.custom.copy()
  }
}

fn is_inherited_prop(name : String) -> Bool {
  match name {
    "color" | "font-size" | "font-weight" | "font-style" | "font-family"
    | "line-height" | "letter-spacing" | "word-spacing" | "text-align"
    | "text-transform" | "white-space" | "visibility" | "cursor"
    | "list-style-type" | "opacity" => true
    _ => false
  }
}

fn initial_tokens(name : String) -> Array[@css.Token]? {
  match name {
    "color" => Some([@css.Token::Hash("000000")])
    "font-size" => Some([@css.Token::Number(16.0)])
    "font-weight" => Some([@css.Token::Number(400.0)])
    "font-style" => Some([@css.Token::Ident("normal")])
    "font-family" => Some([@css.Token::Ident("system")])
    "line-height" => Some([@css.Token::Number(1.45)])
    "letter-spacing" => Some([@css.Token::Number(0.0)])
    "word-spacing" => Some([@css.Token::Number(0.0)])
    "text-align" => Some([@css.Token::Ident("left")])
    "text-transform" => Some([@css.Token::Ident("none")])
    "white-space" => Some([@css.Token::Ident("normal")])
    "visibility" => Some([@css.Token::Ident("visible")])
    "cursor" => Some([@css.Token::Ident("auto")])
    "list-style-type" => Some([@css.Token::Ident("disc")])
    "opacity" => Some([@css.Token::Number(1.0)])
    _ => None
  }
}

// ===========================================================================
// 简写展开（在级联 winner 选出后、var() 替换后执行）
// ===========================================================================

priv struct Assign {
  name : String
  tokens : Array[@css.Token]
}

fn asn(name : String, tokens : Array[@css.Token]) -> Assign {
  { name, tokens }
}

fn slice_tokens(tokens : Array[@css.Token], a : Int, b : Int) -> Array[@css.Token] {
  let out : Array[@css.Token] = []
  if a < 0 {
    return out
  }
  for k in a..<b {
    if k < tokens.length() {
      out.push(tokens[k])
    }
  }
  out
}

fn expand_box4(vt : Array[@css.Token], prefix : String, is_margin : Bool) -> Array[Assign] {
  let vals : Array[Array[@css.Token]] = []
  let mut i = 0
  while i < vt.length() {
    match vt[i] {
      Ident("auto") =>
        if is_margin {
          vals.push([vt[i]])
          i += 1
        } else {
          return []
        }
      _ =>
        match @css.parse_length_at(vt, i) {
          Some((_, ni)) => {
            vals.push(slice_tokens(vt, i, ni))
            i = ni
          }
          None => return []
        }
    }
  }
  if vals.length() == 0 || vals.length() > 4 {
    return []
  }
  let t = vals[0]
  let r = if vals.length() > 1 { vals[1] } else { t }
  let b = if vals.length() > 2 { vals[2] } else { t }
  let l = if vals.length() > 3 { vals[3] } else { r }
  [
    asn(prefix + "top", t),
    asn(prefix + "right", r),
    asn(prefix + "bottom", b),
    asn(prefix + "left", l),
  ]
}

fn expand_gap(vt : Array[@css.Token]) -> Array[Assign] {
  let vals : Array[Array[@css.Token]] = []
  let mut i = 0
  while i < vt.length() {
    match @css.parse_length_at(vt, i) {
      Some((_, ni)) => {
        vals.push(slice_tokens(vt, i, ni))
        i = ni
      }
      None => return []
    }
  }
  if vals.length() == 0 || vals.length() > 2 {
    return []
  }
  let row = vals[0]
  let col = if vals.length() > 1 { vals[1] } else { row }
  [asn("row-gap", row), asn("column-gap", col)]
}

fn expand_flex(vt : Array[@css.Token]) -> Array[Assign] {
  if vt.length() == 1 {
    match vt[0] {
      Ident("none") => return [asn("flex-grow", [Number(0.0)]), asn("flex-shrink", [Number(0.0)]), asn("flex-basis", [Ident("auto")])]
      Ident("auto") => return [asn("flex-grow", [Number(1.0)]), asn("flex-shrink", [Number(1.0)]), asn("flex-basis", [Ident("auto")])]
      Ident("initial") => return [asn("flex-grow", [Number(0.0)]), asn("flex-shrink", [Number(1.0)]), asn("flex-basis", [Ident("auto")])]
      _ => ()
    }
  }
  let mut grow : Double? = None
  let mut shrink : Double? = None
  let mut basis : Array[@css.Token]? = None
  let mut i = 0
  while i < vt.length() {
    match vt[i] {
      Number(v) => {
        if grow is None {
          grow = Some(v)
          i += 1
        } else if shrink is None {
          shrink = Some(v)
          i += 1
        } else {
          return []
        }
      }
      Ident("auto") | Ident("content") => {
        if basis is None {
          basis = Some([vt[i]])
          i += 1
        } else {
          return []
        }
      }
      _ =>
        match @css.parse_length_at(vt, i) {
          Some((_, ni)) => {
            if basis is None {
              basis = Some(slice_tokens(vt, i, ni))
              i = ni
            } else {
              return []
            }
          }
          None => return []
        }
    }
  }
  if grow is None && basis is None {
    return []
  }
  let g = match grow {
    Some(v) => v
    None => 1.0
  }
  let s = match shrink {
    Some(v) => v
    None => 1.0
  }
  let b = match basis {
    Some(t) => t
    None => [@css.Token::Number(0.0)]
  }
  [
    asn("flex-grow", [@css.Token::Number(g)]),
    asn("flex-shrink", [@css.Token::Number(s)]),
    asn("flex-basis", b),
  ]
}

fn is_border_style_kw(s : String) -> Bool {
  match s {
    "none" | "hidden" | "solid" | "dashed" | "dotted" | "double" | "groove"
    | "ridge" | "inset" | "outset" => true
    _ => false
  }
}

fn is_border_width_kw(s : String) -> Bool {
  s == "thin" || s == "medium" || s == "thick"
}

fn is_zero_border_style(s : String) -> Bool {
  s == "none" || s == "hidden"
}

fn expand_border_side(side : String, vt : Array[@css.Token]) -> Array[Assign] {
  let mut width : Array[@css.Token]? = None
  let mut style : Array[@css.Token]? = None
  let mut color : Array[@css.Token]? = None
  let mut i = 0
  while i < vt.length() {
    match vt[i] {
      Ident(s) => {
        let lower = s.to_lower()
        if is_border_style_kw(lower) {
          if style is None {
            style = Some([vt[i]])
            i += 1
          } else {
            return []
          }
        } else if is_border_width_kw(lower) {
          if width is None {
            width = Some([vt[i]])
            i += 1
          } else {
            return []
          }
        } else {
          match @css.parse_color_at(vt, i, @css.Color::black()) {
            Some((_, ni)) => {
              if color is None {
                color = Some(slice_tokens(vt, i, ni))
                i = ni
              } else {
                return []
              }
            }
            None => return []
          }
        }
      }
      Number(_) | Dimension(_, _) | Percentage(_) => {
        if width is None {
          width = Some([vt[i]])
          i += 1
        } else {
          return []
        }
      }
      _ =>
        match @css.parse_color_at(vt, i, @css.Color::black()) {
          Some((_, ni)) => {
            if color is None {
              color = Some(slice_tokens(vt, i, ni))
              i = ni
            } else {
              return []
            }
          }
          None => return []
        }
    }
  }
  let style_v : @css.Token = match style {
    Some(t) => t[0]
    None => Ident("solid")
  }
  let style_name = match style_v {
    Ident(s) => s.to_lower()
    _ => "solid"
  }
  let width_toks : Array[@css.Token] = if is_zero_border_style(style_name) {
    [Number(0.0)]
  } else {
    match width {
      Some(w) => w
      None => [Ident("medium")]
    }
  }
  let color_toks : Array[@css.Token] = match color {
    Some(c) => c
    None => [Ident("currentcolor")]
  }
  [
    asn("border-" + side + "-width", width_toks),
    asn("border-" + side + "-style", [style_v]),
    asn("border-" + side + "-color", color_toks),
  ]
}

fn expand_border(vt : Array[@css.Token]) -> Array[Assign] {
  let out : Array[Assign] = []
  for side in ["top", "right", "bottom", "left"] {
    let part = expand_border_side(side, vt)
    if part.length() == 0 {
      return []
    }
    for a in part {
      out.push(a)
    }
  }
  out
}

fn expand_border_width(vt : Array[@css.Token]) -> Array[Assign] {
  let vals : Array[Array[@css.Token]] = []
  for t in vt {
    match t {
      Ident(s) => if is_border_width_kw(s.to_lower()) {
        vals.push([t])
      } else {
        return []
      }
      Number(_) | Dimension(_, _) | Percentage(_) => vals.push([t])
      _ => return []
    }
  }
  if vals.length() == 0 || vals.length() > 4 {
    return []
  }
  let top = vals[0]
  let right = if vals.length() > 1 { vals[1] } else { top }
  let bottom = if vals.length() > 2 { vals[2] } else { top }
  let left = if vals.length() > 3 { vals[3] } else { right }
  [
    asn("border-top-width", top),
    asn("border-right-width", right),
    asn("border-bottom-width", bottom),
    asn("border-left-width", left),
  ]
}

fn expand_border_style(vt : Array[@css.Token]) -> Array[Assign] {
  let vals : Array[Array[@css.Token]] = []
  for t in vt {
    match t {
      Ident(s) => if is_border_style_kw(s.to_lower()) {
        vals.push([t])
      } else {
        return []
      }
      _ => return []
    }
  }
  if vals.length() == 0 || vals.length() > 4 {
    return []
  }
  let top = vals[0]
  let right = if vals.length() > 1 { vals[1] } else { top }
  let bottom = if vals.length() > 2 { vals[2] } else { top }
  let left = if vals.length() > 3 { vals[3] } else { right }
  [
    asn("border-top-style", top),
    asn("border-right-style", right),
    asn("border-bottom-style", bottom),
    asn("border-left-style", left),
  ]
}

fn expand_border_color(vt : Array[@css.Token]) -> Array[Assign] {
  let vals : Array[Array[@css.Token]] = []
  let mut i = 0
  while i < vt.length() {
    match @css.parse_color_at(vt, i, @css.Color::black()) {
      Some((_, ni)) => {
        vals.push(slice_tokens(vt, i, ni))
        i = ni
      }
      None => return []
    }
  }
  if vals.length() == 0 || vals.length() > 4 {
    return []
  }
  let top = vals[0]
  let right = if vals.length() > 1 { vals[1] } else { top }
  let bottom = if vals.length() > 2 { vals[2] } else { top }
  let left = if vals.length() > 3 { vals[3] } else { right }
  [
    asn("border-top-color", top),
    asn("border-right-color", right),
    asn("border-bottom-color", bottom),
    asn("border-left-color", left),
  ]
}

fn expand_background(vt : Array[@css.Token]) -> Array[Assign] {
  let mut color_toks : Array[@css.Token]? = None
  let mut image_toks : Array[@css.Token]? = None
  let mut i = 0
  while i < vt.length() {
    match vt[i] {
      Function(name) => {
        let lower = name.to_lower()
        if lower == "linear-gradient" || lower == "repeating-linear-gradient" ||
          lower == "radial-gradient" || lower == "repeating-radial-gradient" {
          let (_, next) = collect_func_args_style(vt, i)
          if image_toks is None {
            image_toks = Some(slice_tokens(vt, i, next))
          }
          i = next
        } else {
          match @css.parse_color_at(vt, i, @css.Color::transparent()) {
            Some((_, ni)) => {
              if color_toks is None {
                color_toks = Some(slice_tokens(vt, i, ni))
              }
              i = ni
            }
            None => i += 1
          }
        }
      }
      Url(_) => {
        if image_toks is None {
          image_toks = Some([vt[i]])
        }
        i += 1
      }
      Ident("none") => {
        if image_toks is None {
          image_toks = Some([vt[i]])
        }
        i += 1
      }
      _ =>
        match @css.parse_color_at(vt, i, @css.Color::transparent()) {
          Some((_, ni)) => {
            if color_toks is None {
              color_toks = Some(slice_tokens(vt, i, ni))
            }
            i = ni
          }
          None => i += 1
        }
    }
  }
  let c : Array[@css.Token] = match color_toks {
    Some(t) => t
    None => [@css.Token::Ident("transparent")]
  }
  let im : Array[@css.Token] = match image_toks {
    Some(t) => t
    None => [@css.Token::Ident("none")]
  }
  [asn("background-color", c), asn("background-image", im)]
}

fn expand_list_style(vt : Array[@css.Token]) -> Array[Assign] {
  for t in vt {
    match t {
      Ident(s) => {
        let lower = s.to_lower()
        match @css.list_style_from_str(lower) {
          Some(_) => return [asn("list-style-type", [t])]
          None => ()
        }
      }
      _ => ()
    }
  }
  []
}

fn is_shorthand(name : String) -> Bool {
  match name {
    "margin" | "padding" | "gap" | "flex" | "border" | "border-top"
    | "border-right" | "border-bottom" | "border-left" | "border-width"
    | "border-style" | "border-color" | "background" | "list-style" => true
    _ => false
  }
}

fn expand_shorthand(name : String, tokens : Array[@css.Token]) -> Array[Assign] {
  let vt = @css.strip_ws(tokens)
  match name {
    "margin" => expand_box4(vt, "margin-", true)
    "padding" => expand_box4(vt, "padding-", false)
    "gap" => expand_gap(vt)
    "flex" => expand_flex(vt)
    "border" => expand_border(vt)
    "border-top" => expand_border_side("top", vt)
    "border-right" => expand_border_side("right", vt)
    "border-bottom" => expand_border_side("bottom", vt)
    "border-left" => expand_border_side("left", vt)
    "border-width" => expand_border_width(vt)
    "border-style" => expand_border_style(vt)
    "border-color" => expand_border_color(vt)
    "background" => expand_background(vt)
    "list-style" => expand_list_style(vt)
    _ => [asn(name, tokens)]
  }
}

// ===========================================================================
// var() 替换与自定义属性
// ===========================================================================

priv struct VarEnv {
  locals : Map[String, Array[@css.Token]]
  parent : Array[(String, String)]
  cache : Map[String, Array[@css.Token]]
  visiting : Array[String]
}

fn VarEnv::new(
  locals : Map[String, Array[@css.Token]],
  parent : Array[(String, String)],
) -> VarEnv {
  { locals, parent, cache: Map([]), visiting: [] }
}

fn tokenize_value(s : String) -> Array[@css.Token] {
  let toks = @css.tokenize(s)
  let out : Array[@css.Token] = []
  for t in toks {
    match t {
      Eof => ()
      _ => out.push(t)
    }
  }
  out
}

fn VarEnv::resolve(self : VarEnv, name : String) -> Array[@css.Token]? {
  if name.is_empty() {
    return None
  }
  match self.locals.get(name) {
    Some(raw) => {
      for v in self.visiting {
        if v == name {
          return None
        }
      }
      self.visiting.push(name)
      let res = substitute_vars(raw, self, 0)
      let _ = self.visiting.pop()
      match res {
        Some(t) => {
          self.cache.set(name, t)
          Some(t)
        }
        None => None
      }
    }
    None =>
      match self.cache.get(name) {
        Some(t) => Some(t)
        None => {
          let mut found : String? = None
          for e in self.parent {
            if e.0 == name {
              found = Some(e.1)
            }
          }
          match found {
            Some(v) => {
              let t = tokenize_value(v)
              self.cache.set(name, t)
              Some(t)
            }
            None => None
          }
        }
      }
  }
}

fn has_var(tokens : Array[@css.Token]) -> Bool {
  for t in tokens {
    match t {
      Function(n) => if n.to_lower() == "var" {
        return true
      }
      _ => ()
    }
  }
  false
}

fn substitute_vars(
  tokens : Array[@css.Token],
  env : VarEnv,
  depth : Int,
) -> Array[@css.Token]? {
  if depth > 16 {
    return None
  }
  let out : Array[@css.Token] = []
  let mut i = 0
  while i < tokens.length() {
    match tokens[i] {
      Function(n) =>
        if n.to_lower() == "var" {
          // 收集 var(...) 参数直到匹配 RParen
          let inner : Array[@css.Token] = []
          let mut j = i + 1
          let mut d = 1
          while j < tokens.length() {
            match tokens[j] {
              Function(_) | LParen => {
                d += 1
                inner.push(tokens[j])
                j += 1
              }
              RParen => {
                d -= 1
                if d == 0 {
                  j += 1
                  break
                } else {
                  inner.push(tokens[j])
                  j += 1
                }
              }
              _ => {
                inner.push(tokens[j])
                j += 1
              }
            }
          }
          // 顶层第一个逗号
          let mut comma = -1
          let mut dd = 0
          for k in 0..<inner.length() {
            match inner[k] {
              Function(_) | LParen => dd += 1
              RParen => if dd > 0 {
                dd -= 1
              }
              Comma => if dd == 0 && comma < 0 {
                comma = k
              }
              _ => ()
            }
          }
          let name_toks = if comma >= 0 {
            slice_tokens(inner, 0, comma)
          } else {
            inner
          }
          let name = @css.tokens_to_string(@css.strip_ws(name_toks)).trim().to_owned()
          let mut replaced = false
          match env.resolve(name) {
            Some(val) =>
              match substitute_vars(val, env, depth + 1) {
                Some(sub) => {
                  for x in sub {
                    out.push(x)
                  }
                  replaced = true
                }
                None => ()
              }
            None => ()
          }
          if !replaced {
            if comma >= 0 {
              let fb = slice_tokens(inner, comma + 1, inner.length())
              match substitute_vars(fb, env, depth + 1) {
                Some(sub) => {
                  for x in sub {
                    out.push(x)
                  }
                }
                None => return None
              }
            } else {
              return None
            }
          }
          i = j
        } else {
          out.push(tokens[i])
          i += 1
        }
      t => {
        out.push(t)
        i += 1
      }
    }
  }
  Some(out)
}

fn single_ident_lower(tokens : Array[@css.Token]) -> String? {
  let vt = @css.strip_ws(tokens)
  if vt.length() == 1 {
    match vt[0] {
      Ident(s) => Some(s.to_lower())
      _ => None
    }
  } else {
    None
  }
}

fn set_custom(st : ComputedStyle, name : String, value : String) -> Unit {
  let arr = st.custom.copy()
  let mut i = 0
  while i < arr.length() {
    if arr[i].0 == name {
      arr[i] = (name, value)
      st.custom = arr
      return
    }
    i += 1
  }
  arr.push((name, value))
  st.custom = arr
}

// ===========================================================================
// 级联索引与 winner
// ===========================================================================

priv struct PreDecl {
  name : String
  tokens : Array[@css.Token]
  order : Int
  important : Bool
}

priv struct DynDecl {
  di : Int
  decl : @css.Declaration
}

priv struct CompiledRule {
  // 无 var()/非自定义/非 CSS-wide 的声明在编译期预展开为长写候选，直接进 expanded
  pre : Array[PreDecl]
  // 需要运行时处理的声明（--x / 含 var()）
  dynamic : Array[DynDecl]
  order : Int
  origin : Int // 0 = UA, 1 = author
}

priv struct CompiledSel {
  sel : @css.Selector
  rule_pos : Int
  spec : @css.Specificity
}

priv struct RuleIndex {
  compiled : Array[CompiledRule]
  sels : Array[CompiledSel]
  by_tag : Map[String, Array[Int]]
  by_class : Map[String, Array[Int]]
  by_id : Map[String, Array[Int]]
  universal : Array[Int]
  mut next_order : Int
  mut hover_simple : Bool
  mut active_simple : Bool
  mut focus_simple : Bool
}

fn RuleIndex::new() -> RuleIndex {
  {
    compiled: [],
    sels: [],
    by_tag: Map([]),
    by_class: Map([]),
    by_id: Map([]),
    universal: [],
    next_order: 0,
    hover_simple: true,
    active_simple: true,
    focus_simple: true,
  }
}

fn push_bucket(map : Map[String, Array[Int]], key : String, val : Int) -> Unit {
  match map.get(key) {
    Some(a) => a.push(val)
    None => map.set(key, [val])
  }
}

fn RuleIndex::add_rules(
  self : RuleIndex,
  rules : Array[@css.Rule],
  origin : Int,
  viewport : @css.Viewport,
) -> Unit {
  for rule in rules {
    if !@css.matches_media(rule.media, viewport) {
      continue
    }
    let pos = self.compiled.length()
    let rule_order = self.next_order
    let pre : Array[PreDecl] = []
    let dynamic : Array[DynDecl] = []
    for di, d in rule.declarations {
      if d.name.has_prefix("--") || has_var(d.value) {
        dynamic.push({ di, decl: d })
        continue
      }
      let mut toks = d.value
      match single_ident_lower(d.value) {
        Some("inherit") => continue
        Some("unset") => continue
        Some("initial") =>
          if is_inherited_prop(d.name) {
            match initial_tokens(d.name) {
              Some(t) => toks = t
              None => continue
            }
          } else {
            continue
          }
        _ => ()
      }
      let order = rule_order * 100000 + di
      if is_shorthand(d.name) {
        for a in expand_shorthand(d.name, toks) {
          pre.push({ name: a.name, tokens: a.tokens, order, important: d.important })
        }
      } else {
        pre.push({ name: d.name, tokens: toks, order, important: d.important })
      }
    }
    self.compiled.push({ pre, dynamic, order: rule_order, origin })
    self.next_order += 1
    for sel in rule.selectors {
      let sp = @css.selector_specificity(sel)
      let c = sel.parts[sel.parts.length() - 1].compound
      let has_h = sel_has_pseudo_kind(c, 0)
      let has_a = sel_has_pseudo_kind(c, 1)
      let has_f = sel_has_pseudo_kind(c, 2)
      let simple_compound = sel.parts.length() == 1 && !compound_has_complex_pseudo(c)
      if has_h && !simple_compound { self.hover_simple = false }
      if has_a && !simple_compound { self.active_simple = false }
      if has_f && !simple_compound { self.focus_simple = false }
      let si = self.sels.length()
      self.sels.push({ sel, rule_pos: pos, spec: sp })
      match c.id {
        Some(v) => push_bucket(self.by_id, v, si)
        None =>
          if c.classes.length() > 0 {
            push_bucket(self.by_class, c.classes[0], si)
          } else {
            match c.tag {
              Some(t) => push_bucket(self.by_tag, t, si)
              None => self.universal.push(si)
            }
          }
      }
    }
  }
}

fn sel_has_pseudo_kind(c : @css.CompoundSelector, kind : Int) -> Bool {
  for p in c.pseudos {
    match p {
      @css.PseudoClass::Hover => if kind == 0 { return true }
      @css.PseudoClass::Active => if kind == 1 { return true }
      @css.PseudoClass::Focus | @css.PseudoClass::FocusVisible | @css.PseudoClass::FocusWithin => if kind == 2 { return true }
      _ => ()
    }
  }
  false
}

fn compound_has_complex_pseudo(c : @css.CompoundSelector) -> Bool {
  for p in c.pseudos {
    match p {
      @css.PseudoClass::Not(_) | @css.PseudoClass::Is(_) | @css.PseudoClass::Where(_) => return true
      _ => ()
    }
  }
  false
}

fn append_class_candidates(
  index : RuleIndex,
  class_attr : String,
  cands : Array[Int],
) -> Unit {
  let n = class_attr.length()
  let mut i = 0
  while i < n {
    while i < n && (class_attr[i].to_int() == 32 || class_attr[i].to_int() == 9 || class_attr[i].to_int() == 10 || class_attr[i].to_int() == 13) {
      i += 1
    }
    let s = i
    while i < n && !(class_attr[i].to_int() == 32 || class_attr[i].to_int() == 9 || class_attr[i].to_int() == 10 || class_attr[i].to_int() == 13) {
      i += 1
    }
    if i > s {
      match index.by_class.get_from_string(class_attr.unsafe_view(start=s, end=i)) {
        Some(a) =>
          for x in a {
            cands.push(x)
          }
        None => ()
      }
    }
  }
}

priv struct Winner {
  tokens : Array[@css.Token]
  important : Bool
  inline : Bool
  origin : Int
  spec : @css.Specificity
  order : Int
}

fn beats(a : Winner, b : Winner) -> Bool {
  if a.origin != b.origin {
    return a.origin > b.origin
  }
  if a.important != b.important {
    return a.important
  }
  if a.inline != b.inline {
    return a.inline
  }
  let c = @css.Specificity::compare(a.spec, b.spec)
  if c != 0 {
    return c > 0
  }
  a.order >= b.order
}

fn add_candidate(
  winners : Map[String, Winner],
  name : String,
  tokens : Array[@css.Token],
  important : Bool,
  inline : Bool,
  origin : Int,
  spec : @css.Specificity,
  order : Int,
) -> Unit {
  let w : Winner = { tokens, important, inline, origin, spec, order }
  match winners.get(name) {
    Some(old) => if beats(w, old) {
      winners.set(name, w)
    }
    None => winners.set(name, w)
  }
}

// ===========================================================================
// 计算入口
// ===========================================================================

pub struct StyleEnv {
  viewport : @css.Viewport
  root_font_size : Double
  hovered : Int
  active : Int
  focused : Int
  states : Map[Int, @css.PseudoState]
}

pub fn StyleEnv::new() -> StyleEnv {
  {
    viewport: @css.Viewport::new(1024, 768),
    root_font_size: 16.0,
    hovered: -1,
    active: -1,
    focused: -1,
    states: Map([]),
  }
}

pub fn StyleEnv::with_viewport(self : StyleEnv, width : Int, height : Int) -> StyleEnv {
  {
    viewport: self.viewport.with_size(width, height),
    root_font_size: self.root_font_size,
    hovered: self.hovered,
    active: self.active,
    focused: self.focused,
    states: self.states,
  }
}

pub fn StyleEnv::with_dark(self : StyleEnv, dark : Bool) -> StyleEnv {
  {
    viewport: self.viewport.with_dark(dark),
    root_font_size: self.root_font_size,
    hovered: self.hovered,
    active: self.active,
    focused: self.focused,
    states: self.states,
  }
}

pub fn StyleEnv::with_hover(self : StyleEnv, node : Int) -> StyleEnv {
  {
    viewport: self.viewport,
    root_font_size: self.root_font_size,
    hovered: node,
    active: self.active,
    focused: self.focused,
    states: self.states,
  }
}

pub fn StyleEnv::with_active(self : StyleEnv, node : Int) -> StyleEnv {
  {
    viewport: self.viewport,
    root_font_size: self.root_font_size,
    hovered: self.hovered,
    active: node,
    focused: self.focused,
    states: self.states,
  }
}

pub fn StyleEnv::with_focus(self : StyleEnv, node : Int) -> StyleEnv {
  {
    viewport: self.viewport,
    root_font_size: self.root_font_size,
    hovered: self.hovered,
    active: self.active,
    focused: node,
    states: self.states,
  }
}

pub fn StyleEnv::with_state(self : StyleEnv, node : Int, state : @css.PseudoState) -> StyleEnv {
  self.states.set(node, state)
  self
}

pub struct ComputedStyles {
  styles : Array[ComputedStyle?]
  node_count : Int
  diagnostics : Array[@css.Diagnostic]
  // 合并所有参与级联的样式表（外部 + 内嵌 <style>）的 @keyframes（同名后者覆盖）
  keyframes : Map[String, @css.Keyframes]
}

pub fn ComputedStyles::get_keyframes(self : ComputedStyles, name : String) -> @css.Keyframes? {
  self.keyframes.get(name)
}

pub fn ComputedStyles::set_opacity(self : ComputedStyles, node : Int, v : Double) -> Unit {
  if node >= 0 && node < self.styles.length() {
    match self.styles[node] {
      Some(cs) => {
        let n = cs
        n.opacity = v
        self.styles[node] = Some(n)
      }
      None => ()
    }
  }
}

pub fn ComputedStyles::set_transform(self : ComputedStyles, node : Int, t : Array[@css.TransformFunc]) -> Unit {
  if node >= 0 && node < self.styles.length() {
    match self.styles[node] {
      Some(cs) => {
        let n = cs
        n.transform = t
        self.styles[node] = Some(n)
      }
      None => ()
    }
  }
}

pub fn ComputedStyles::set_independent(self : ComputedStyles, node : Int, name : String, v : Double) -> Unit {
  if node >= 0 && node < self.styles.length() {
    match self.styles[node] {
      Some(cs) => {
        let n = cs
        if name == "translate-x" { n.translate_x = v }
        else if name == "translate-y" { n.translate_y = v }
        else if name == "translate-z" { n.translate_z = v }
        else if name == "rotate" { n.rotate = v }
        else if name == "rotate-x" { n.rotate_x = v }
        else if name == "rotate-y" { n.rotate_y = v }
        else if name == "scale" { n.scale = v }
        else if name == "scale-x" { n.scale_x = v }
        else if name == "scale-y" { n.scale_y = v }
        else if name == "skew-x" { n.skew_x = v }
        else if name == "skew-y" { n.skew_y = v }
        self.styles[node] = Some(n)
      }
      None => ()
    }
  }
}

pub fn ComputedStyles::get(self : ComputedStyles, node : Int) -> ComputedStyle? {
  if node >= 0 && node < self.styles.length() {
    self.styles[node]
  } else {
    None
  }
}

pub fn ComputedStyles::has(self : ComputedStyles, node : Int) -> Bool {
  self.get(node) is Some(_)
}

let ua_cache : Ref[@css.Stylesheet?] = Ref(None)

fn ua_stylesheet() -> @css.Stylesheet {
  match ua_cache.val {
    Some(s) => s
    None => {
      let s = @css.parse_stylesheet(ua_css())
      ua_cache.val = Some(s)
      s
    }
  }
}

fn compute_element(
  doc : @dom.Document,
  id : Int,
  parent : ComputedStyle?,
  index : RuleIndex,
  ctx : @css.PseudoContext,
  env : StyleEnv,
  root_font : Double,
) -> ComputedStyle {
  let st = default_style()
  match parent {
    Some(p) => inherit_style(st, p)
    None => ()
  }
  let winners : Map[String, Winner] = Map([])
  let expanded : Map[String, Winner] = Map([])
  // ---- 收集匹配规则候选（按最右复合选择器的 id/class/tag 建桶） ----
  let cands : Array[Int] = []
  for s in index.universal {
    cands.push(s)
  }
  match index.by_tag.get(doc.tag(id)) {
    Some(a) =>
      for s in a {
        cands.push(s)
      }
    None => ()
  }
  match doc.get_attr(id, "id") {
    Some(v) =>
      match index.by_id.get(v) {
        Some(a) =>
          for s in a {
            cands.push(s)
          }
        None => ()
      }
    None => ()
  }
  match doc.get_attr(id, "class") {
    Some(cv) => append_class_candidates(index, cv, cands)
    None => ()
  }
  for ci in cands {
    let cs = index.sels[ci]
    if @css.matches_selector(doc, id, cs.sel, ctx) {
      let rule = index.compiled[cs.rule_pos]
      for p in rule.pre {
        add_candidate(expanded, p.name, p.tokens, p.important, false, rule.origin, cs.spec, p.order)
      }
      for dy in rule.dynamic {
        add_candidate(
          winners,
          dy.decl.name,
          dy.decl.value,
          dy.decl.important,
          false,
          rule.origin,
          cs.spec,
          rule.order * 100000 + dy.di,
        )
      }
    }
  }
  // ---- 内联 style（最高优先级；inline=true；important 仍可被 author important 的优先级规则处理） ----
  match doc.get_attr(id, "style") {
    Some(style_attr) => {
      let decls = @css.parse_inline_style(style_attr)
      for di, d in decls {
        add_candidate(
          winners,
          d.name,
          d.value,
          d.important,
          true,
          1,
          @css.Specificity::new(),
          di,
        )
      }
    }
    None => ()
  }
  // ---- 自定义属性：父继承 + 本元素 winner；递归解析 var() ----
  let local_custom : Map[String, Array[@css.Token]] = Map([])
  for kv in winners.iter() {
    let name = kv.0
    if name.has_prefix("--") {
      local_custom.set(name, kv.1.tokens)
    }
  }
  let vars = VarEnv::new(local_custom, st.custom)
  for kv in local_custom.iter() {
    let name = kv.0
    match vars.resolve(name) {
      Some(t) => set_custom(st, name, @css.tokens_to_string(t).trim().to_owned())
      None => ()
    }
  }
  // ---- var 替换 + 简写展开（仅 dynamic 声明 + inline；规则声明的无 var 属性已预展开直入 expanded） ----
  for kv in winners.iter() {
    let name = kv.0
    let w = kv.1
    if name.has_prefix("--") {
      continue
    }
    let resolved = if has_var(w.tokens) {
      match substitute_vars(w.tokens, vars, 0) {
        Some(t) => t
        None => continue
      }
    } else {
      w.tokens
    }
    let mut toks = resolved
    match single_ident_lower(resolved) {
      Some("inherit") => continue
      Some("unset") => continue
      Some("initial") => {
        if is_inherited_prop(name) {
          match initial_tokens(name) {
            Some(t) => toks = t
            None => continue
          }
        } else {
          continue
        }
      }
      _ => ()
    }
    if is_shorthand(name) {
      for a in expand_shorthand(name, toks) {
        add_candidate(expanded, a.name, a.tokens, w.important, w.inline, w.origin, w.spec, w.order)
      }
    } else {
      // 非简写：保留空白（font-family / extra 需要）；apply_property 内按需 strip
      add_candidate(expanded, name, toks, w.important, w.inline, w.origin, w.spec, w.order)
    }
  }
  // ---- 应用：font-size → color → 边框（width/color/style）→ 其它 → 动画/过渡 ----
  match expanded.get("font-size") {
    Some(w) => apply_font_size(st, w.tokens, parent, env, root_font, id == doc.html)
    None => ()
  }
  match expanded.get("color") {
    Some(w) => apply_color(st, w.tokens)
    None => ()
  }
  // 边框颜色缺省 currentColor
  for i in 0..<4 {
    st.border_color[i] = st.color
  }
  let sides = ["top", "right", "bottom", "left"]
  let bctx = len_ctx(st, env, root_font)
  for i in 0..<4 {
    match expanded.get("border-" + sides[i] + "-width") {
      Some(w) => apply_border_width(st, i, w.tokens, bctx)
      None => ()
    }
  }
  for i in 0..<4 {
    match expanded.get("border-" + sides[i] + "-color") {
      Some(w) => apply_border_color(st, i, w.tokens)
      None => ()
    }
  }
  for i in 0..<4 {
    match expanded.get("border-" + sides[i] + "-style") {
      Some(w) => apply_border_style(st, i, w.tokens)
      None => ()
    }
  }
  match expanded.get("border-radius") {
    Some(w) => apply_border_radius(st, w.tokens, bctx)
    None => ()
  }
  for kv in expanded.iter() {
    let name = kv.0
    let w = kv.1
    if name == "font-size" || name == "color" || name == "animation" || name == "transition" {
      continue
    }
    if name.has_prefix("animation-") || name.has_prefix("transition-") {
      continue
    }
    if name.has_prefix("border-") {
      continue
    }
    apply_property(name, w.tokens, st, env, root_font)
  }
  apply_animations(expanded, st)
  apply_transitions(expanded, st)
  st
}

fn compute_styles_core(
  doc : @dom.Document,
  external : Array[@css.Stylesheet],
  env : StyleEnv,
  reuse_idx? : RuleIndex,
) -> ComputedStyles {
  let sheets : Array[@css.Stylesheet] = []
  let diags : Array[@css.Diagnostic] = []
  let keyframes : Map[String, @css.Keyframes] = Map([])
  for sh in external {
    sheets.push(sh)
    for d in sh.diagnostics {
      diags.push(d)
    }
    for kv in sh.keyframes.iter() {
      keyframes.set(kv.0, kv.1)
    }
  }
  // 内嵌 <style>（含 media 属性；文档顺序追加在 external 之后）
  for b in @html.style_blocks(doc) {
    let src = match b.media {
      Some(m) => if m.trim().is_empty() {
        b.text
      } else {
        "@media " + m + " { " + b.text + " }"
      }
      None => b.text
    }
    let sh = @css.parse_stylesheet(src)
    sheets.push(sh)
    for d in sh.diagnostics {
      diags.push(d)
    }
    for kv in sh.keyframes.iter() {
      keyframes.set(kv.0, kv.1)
    }
  }
  let viewport = env.viewport
  let index = match reuse_idx {
    Some(ri) => ri
    None => {
      let ri = RuleIndex::new()
      ri.add_rules(ua_stylesheet().rules, 0, viewport)
      for sh in sheets { ri.add_rules(sh.rules, 1, viewport) }
      ri
    }
  }
  let mut ctx = @css.PseudoContext::new()
  if env.hovered >= 0 {
    ctx = ctx.with_hover(env.hovered)
  }
  if env.active >= 0 {
    ctx = ctx.with_active(env.active)
  }
  if env.focused >= 0 {
    ctx = ctx.with_focus(env.focused)
  }
  if env.states.length() > 0 {
    ctx = ctx.with_states(env.states)
  }
  let n = doc.nodes.length()
  let styles : Array[ComputedStyle?] = []
  for _ in 0..<n {
    styles.push(None)
  }
  let mut root_font = if env.root_font_size > 0.0 { env.root_font_size } else { 16.0 }
  for id in 0..<n {
    if doc.is_element(id) {
      let p = doc.parent(id)
      let parent : ComputedStyle? = if p >= 0 && doc.is_element(p) {
        styles[p]
      } else {
        None
      }
      let st = compute_element(doc, id, parent, index, ctx, env, root_font)
      styles[id] = Some(st)
      if doc.html != @dom.NO_NODE && id == doc.html {
        root_font = st.font_size
      }
    }
  }
  { styles, node_count: n, diagnostics: diags, keyframes }
}

// 核心入口：external 样式表在前，再内嵌 <style>，再元素 style 属性。
pub fn compute_styles(
  doc : @dom.Document,
  sheets : Array[@css.Stylesheet],
  env : StyleEnv,
) -> ComputedStyles {
  compute_styles_core(doc, sheets, env)
}

// 只要文档内嵌 <style> + style 属性（最常见入口）。
pub fn compute_document_styles(doc : @dom.Document, env : StyleEnv) -> ComputedStyles {
  compute_styles_core(doc, [], env)
}

// 便捷：外部 CSS 文本按顺序解析后参与级联（再叠加内嵌 <style>）。
let page_index_cache : Ref[(Array[String], String, Double, Double, RuleIndex)?] = { val: None }

fn str_array_eq(a : Array[String], b : Array[String]) -> Bool {
  if a.length() != b.length() { return false }
  for i = 0; i < a.length(); i = i + 1 { if a[i] != b[i] { return false } }
  true
}

fn inline_style_signature(doc : @dom.Document) -> String {
  let sb = StringBuilder()
  for b in @html.style_blocks(doc) {
    sb.write_string(b.text)
    sb.write_char('|')
    sb.write_string(b.media.unwrap_or(""))
    sb.write_char('\n')
  }
  sb.to_string()
}

pub fn compute_page_styles(
  doc : @dom.Document,
  external_css : Array[String],
  env : StyleEnv,
) -> ComputedStyles {
  let sheets : Array[@css.Stylesheet] = []
  for src in external_css {
    sheets.push(@css.parse_stylesheet(src))
  }
  let inline_key = inline_style_signature(doc)
  match page_index_cache.val {
    Some((ex_prev, inl_prev, vw, vh, ri)) =>
      if vw == env.viewport.width && vh == env.viewport.height && inl_prev == inline_key && str_array_eq(ex_prev, external_css) {
        return compute_styles_core(doc, sheets, env, reuse_idx=ri)
      }
    None => ()
  }
  let result = compute_styles_core(doc, sheets, env)
  // Build fresh index for reuse on next calls with identical stylesheet inputs.
  let ri_new = RuleIndex::new()
  ri_new.add_rules(ua_stylesheet().rules, 0, env.viewport)
  for sh in sheets { ri_new.add_rules(sh.rules, 1, env.viewport) }
  for b in @html.style_blocks(doc) {
    let src = match b.media {
      Some(m) => if m.trim().is_empty() { b.text } else { "@media " + m + " { " + b.text + " }" }
      None => b.text
    }
    ri_new.add_rules(@css.parse_stylesheet(src).rules, 1, env.viewport)
  }
  page_index_cache.val = Some((external_css.copy(), inline_key, env.viewport.width, env.viewport.height, ri_new))
  result
}

/// 值拷贝克隆 ComputedStyles（防止动画/过渡采样原地修改基础样式缓存）。
pub fn ComputedStyles::clone_values(self : ComputedStyles) -> ComputedStyles {
  let arr : Array[ComputedStyle?] = []
  for item in self.styles {
    match item {
      Some(cs) => arr.push(Some({ ..cs, }))
      None => arr.push(None)
    }
  }
  { styles: arr, node_count: self.node_count, diagnostics: self.diagnostics, keyframes: self.keyframes }
}

// 默认 env（1024x768、无伪类状态）的快捷入口。
pub fn compute_document_styles_default(doc : @dom.Document) -> ComputedStyles {
  compute_document_styles(doc, StyleEnv::new())
}


/// 局部伪类样式重算：仅当相关伪类规则均为简单单部分选择器（无 `A:hover B` 后代穿透）时，
/// 对 nodes 列表中的元素按文档序重新执行 compute_element，其余样式保持不变。
/// 返回 false 表示存在复杂选择器需全量重算。
pub fn recompute_pseudo_nodes(
  doc : @dom.Document,
  external_css : Array[String],
  styles : ComputedStyles,
  env : StyleEnv,
  nodes : Array[Int],
) -> Bool {
  let sheets : Array[@css.Stylesheet] = []
  for src in external_css {
    sheets.push(@css.parse_stylesheet(src))
  }
  let inline_key = inline_style_signature(doc)
  let mut use_ri : RuleIndex? = None
  match page_index_cache.val {
    Some((ex_prev, inl_prev, vw, vh, cached)) =>
      if vw == env.viewport.width && vh == env.viewport.height && inl_prev == inline_key && str_array_eq(ex_prev, external_css) && cached.compiled.length() > 0 {
        use_ri = Some(cached)
      }
    None => ()
  }
  let ri = match use_ri {
    Some(r) => r
    None => {
      for b in @html.style_blocks(doc) {
        let src = match b.media {
          Some(m) => if m.trim().is_empty() { b.text } else { "@media " + m + " { " + b.text + " }" }
          None => b.text
        }
        sheets.push(@css.parse_stylesheet(src))
      }
      let fresh = RuleIndex::new()
      fresh.add_rules(ua_stylesheet().rules, 0, env.viewport)
      for sh in sheets { fresh.add_rules(sh.rules, 1, env.viewport) }
      fresh
    }
  }
  if (env.hovered >= 0 && !ri.hover_simple) || (env.active >= 0 && !ri.active_simple) || (env.focused >= 0 && !ri.focus_simple) {
    return false
  }
  let root_font = if doc.html >= 0 {
    match styles.get(doc.html) { Some(hs) => hs.font_size; None => env.root_font_size }
  } else { env.root_font_size }
  let list = nodes.copy()
  list.sort()
  for id in list {
    if !doc.is_element(id) { continue }
    let p = doc.parent(id)
    let parent : ComputedStyle? = if p >= 0 && doc.is_element(p) { styles.get(p) } else { None }
    let cctx = @css.PseudoContext::new().with_hover(env.hovered).with_active(env.active).with_focus(env.focused)
    let st = compute_element(doc, id, parent, ri, cctx, env, root_font)
    styles.styles[id] = Some(st)
  }
  true
}
