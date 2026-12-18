// engine/css — 值解析：长度 / 颜色 / transform / 阴影 / filter / 渐变 /
// background / animation / transition / 常用关键字枚举。
//
// 约定：
//   * 输入 token 数组给的是"已去空白"的 token（`strip_ws` 之后）；函数参数
//     里的逗号在参数收集阶段单独处理。
//   * 长度: px/em/rem/%/vw/vh/vmin/vmax/pt/pc/in/cm/mm/ch/ex + 无单位（hn 兼容:
//     无单位按 px 处理，`width: 236` / `translate-y: -8` 在 hn 示例里大量出现）。
//   * 颜色: #rgb/#rgba/#rrggbb/#rrggbbaa、rgb()/rgba()/hsl()/hsla()（逗号或
//     空格+`/` 语法）、常用命名色 + transparent + currentColor。
//   * transform: 结构化列表（Translate3d/RotateX/Perspective/Scale3d/Matrix…），
//     角度统一归一到 deg；translate 保留 Length（百分比需由调用方按盒尺寸解析）。
//   * 百分比色标位置归一到 0..1。

// ===========================================================================
// 长度
// ===========================================================================

pub(all) enum LengthUnit {
  Px
  Em
  Rem
  Percent
  Vw
  Vh
  Vmin
  Vmax
  Pt
  Pc
  In
  Cm
  Mm
  Ch
  Ex
  Unitless
  Other(String)
}

pub(all) struct Length {
  value : Double
  unit : LengthUnit
}

pub fn Length::px(v : Double) -> Length {
  { value: v, unit: Px }
}

pub fn Length::percent(v : Double) -> Length {
  { value: v, unit: Percent }
}

pub struct LengthContext {
  font_size : Double
  root_font_size : Double
  viewport_w : Double
  viewport_h : Double
}

pub fn LengthContext::new(
  font_size : Double,
  root_font_size : Double,
  viewport_w : Double,
  viewport_h : Double,
) -> LengthContext {
  { font_size, root_font_size, viewport_w, viewport_h }
}

pub fn Length::is_percent(self : Length) -> Bool {
  match self.unit {
    Percent => true
    _ => false
  }
}

// 解析为 px；Percent 用 viewport_w 兜底（样式计算里 Percent 会被保留，不调用）。
pub fn Length::to_px(self : Length, ctx : LengthContext) -> Double {
  let v = self.value
  match self.unit {
    Px => v
    Unitless => v
    Em => v * ctx.font_size
    Rem => v * ctx.root_font_size
    Percent => v * 0.01 * ctx.viewport_w
    Vw => v * 0.01 * ctx.viewport_w
    Vh => v * 0.01 * ctx.viewport_h
    Vmin => v * 0.01 * (if ctx.viewport_w < ctx.viewport_h { ctx.viewport_w } else { ctx.viewport_h })
    Vmax => v * 0.01 * (if ctx.viewport_w > ctx.viewport_h { ctx.viewport_w } else { ctx.viewport_h })
    Pt => v * 96.0 / 72.0
    Pc => v * 16.0
    In => v * 96.0
    Cm => v * 96.0 / 2.54
    Mm => v * 96.0 / 25.4
    Ch => v * 0.5 * ctx.font_size
    Ex => v * 0.5 * ctx.font_size
    Other(_) => v
  }
}

pub fn Length::unit_str(self : Length) -> String {
  match self.unit {
    Px => "px"
    Em => "em"
    Rem => "rem"
    Percent => "%"
    Vw => "vw"
    Vh => "vh"
    Vmin => "vmin"
    Vmax => "vmax"
    Pt => "pt"
    Pc => "pc"
    In => "in"
    Cm => "cm"
    Mm => "mm"
    Ch => "ch"
    Ex => "ex"
    Unitless => ""
    Other(u) => u
  }
}

pub fn Length::to_string(self : Length) -> String {
  fmt_num(self.value) + self.unit_str()
}

pub fn unit_from_str(u : String) -> LengthUnit {
  match u {
    "px" => Px
    "em" => Em
    "rem" => Rem
    "%" => Percent
    "vw" => Vw
    "vh" => Vh
    "vmin" => Vmin
    "vmax" => Vmax
    "pt" => Pt
    "pc" => Pc
    "in" => In
    "cm" => Cm
    "mm" => Mm
    "ch" => Ch
    "ex" => Ex
    "" => Unitless
    _ => Other(u)
  }
}

pub fn parse_length_token(tok : Token) -> Length? {
  match tok {
    Number(v) => Some({ value: v, unit: Unitless })
    Percentage(v) => Some({ value: v, unit: Percent })
    Dimension(v, u) => Some({ value: v, unit: unit_from_str(u) })
    _ => None
  }
}

pub fn parse_length_at(vt : Array[Token], i : Int) -> (Length, Int)? {
  if i >= vt.length() {
    return None
  }
  match parse_length_token(vt[i]) {
    Some(l) => Some((l, i + 1))
    None => None
  }
}

// 解析单个长度字符串（测试/诊断用）。
pub fn parse_length(source : String) -> Length? {
  let vt = strip_ws(tokenize(source))
  match parse_length_at(vt, 0) {
    Some((l, ni)) => if ni == vt.length() { Some(l) } else { None }
    None => None
  }
}

// ===========================================================================
// 颜色
// ===========================================================================

pub(all) struct Color {
  r : Int
  g : Int
  b : Int
  alpha : Double
}

pub fn Color::rgba(r : Int, g : Int, b : Int, alpha : Double) -> Color {
  { r: clamp_int(r, 0, 255), g: clamp_int(g, 0, 255), b: clamp_int(b, 0, 255), alpha: clamp_d(alpha, 0.0, 1.0) }
}

pub fn Color::rgb(r : Int, g : Int, b : Int) -> Color {
  Color::rgba(r, g, b, 1.0)
}

pub fn Color::transparent() -> Color {
  { r: 0, g: 0, b: 0, alpha: 0.0 }
}

pub fn Color::black() -> Color {
  { r: 0, g: 0, b: 0, alpha: 1.0 }
}

pub fn Color::white() -> Color {
  { r: 255, g: 255, b: 255, alpha: 1.0 }
}

fn clamp_int(v : Int, lo : Int, hi : Int) -> Int {
  if v < lo {
    lo
  } else if v > hi {
    hi
  } else {
    v
  }
}

fn clamp_d(v : Double, lo : Double, hi : Double) -> Double {
  if v < lo {
    lo
  } else if v > hi {
    hi
  } else {
    v
  }
}

fn fmt_alpha(a : Double) -> String {
  let r = (a * 10000.0).round() / 10000.0
  fmt_num(r)
}

pub fn Color::to_string(self : Color) -> String {
  if self.alpha >= 0.9999 {
    let sb = StringBuilder()
    sb.write_string("#")
    for c in [self.r, self.g, self.b] {
      let hi = c / 16
      let lo = c % 16
      let hex = "0123456789abcdef"
      sb.write_char(hex[hi].to_int().unsafe_to_char())
      sb.write_char(hex[lo].to_int().unsafe_to_char())
    }
    sb.to_string()
  } else {
    "rgba(" +
    self.r.to_string() +
    ", " +
    self.g.to_string() +
    ", " +
    self.b.to_string() +
    ", " +
    fmt_alpha(self.alpha) +
    ")"
  }
}

fn hex_val(c : Int) -> Int {
  if c >= 48 && c <= 57 {
    c - 48
  } else if c >= 97 && c <= 102 {
    c - 87
  } else if c >= 65 && c <= 70 {
    c - 55
  } else {
    -1
  }
}

fn hex_to_color(h : String) -> Color? {
  let n = h.length()
  let digits : Array[Int] = []
  for i in 0..<n {
    let v = hex_val(h[i].to_int())
    if v < 0 {
      return None
    }
    digits.push(v)
  }
  if n == 3 {
    Some(Color::rgba(digits[0] * 17, digits[1] * 17, digits[2] * 17, 1.0))
  } else if n == 4 {
    Some(Color::rgba(digits[0] * 17, digits[1] * 17, digits[2] * 17, (digits[3] * 17).to_double() / 255.0))
  } else if n == 6 {
    Some(Color::rgba(
      digits[0] * 16 + digits[1],
      digits[2] * 16 + digits[3],
      digits[4] * 16 + digits[5],
      1.0,
    ))
  } else if n == 8 {
    Some(Color::rgba(
      digits[0] * 16 + digits[1],
      digits[2] * 16 + digits[3],
      digits[4] * 16 + digits[5],
      (digits[6] * 16 + digits[7]).to_double() / 255.0,
    ))
  } else {
    None
  }
}

fn named_hex(name : String) -> String? {
  match name {
    "aliceblue" => Some("f0f8ff")
    "antiquewhite" => Some("faebd7")
    "aqua" => Some("00ffff")
    "aquamarine" => Some("7fffd4")
    "azure" => Some("f0ffff")
    "beige" => Some("f5f5dc")
    "bisque" => Some("ffe4c4")
    "black" => Some("000000")
    "blanchedalmond" => Some("ffebcd")
    "blue" => Some("0000ff")
    "blueviolet" => Some("8a2be2")
    "brown" => Some("a52a2a")
    "burlywood" => Some("deb887")
    "cadetblue" => Some("5f9ea0")
    "chartreuse" => Some("7fff00")
    "chocolate" => Some("d2691e")
    "coral" => Some("ff7f50")
    "cornflowerblue" => Some("6495ed")
    "cornsilk" => Some("fff8dc")
    "crimson" => Some("dc143c")
    "cyan" => Some("00ffff")
    "darkblue" => Some("00008b")
    "darkcyan" => Some("008b8b")
    "darkgoldenrod" => Some("b8860b")
    "darkgray" => Some("a9a9a9")
    "darkgreen" => Some("006400")
    "darkgrey" => Some("a9a9a9")
    "darkkhaki" => Some("bdb76b")
    "darkmagenta" => Some("8b008b")
    "darkolivegreen" => Some("556b2f")
    "darkorange" => Some("ff8c00")
    "darkorchid" => Some("9932cc")
    "darkred" => Some("8b0000")
    "darksalmon" => Some("e9967a")
    "darkseagreen" => Some("8fbc8f")
    "darkslateblue" => Some("483d8b")
    "darkslategray" => Some("2f4f4f")
    "darkslategrey" => Some("2f4f4f")
    "darkturquoise" => Some("00ced1")
    "darkviolet" => Some("9400d3")
    "deeppink" => Some("ff1493")
    "deepskyblue" => Some("00bfff")
    "dimgray" => Some("696969")
    "dimgrey" => Some("696969")
    "dodgerblue" => Some("1e90ff")
    "firebrick" => Some("b22222")
    "floralwhite" => Some("fffaf0")
    "forestgreen" => Some("228b22")
    "fuchsia" => Some("ff00ff")
    "gainsboro" => Some("dcdcdc")
    "ghostwhite" => Some("f8f8ff")
    "gold" => Some("ffd700")
    "goldenrod" => Some("daa520")
    "gray" => Some("808080")
    "green" => Some("008000")
    "greenyellow" => Some("adff2f")
    "grey" => Some("808080")
    "honeydew" => Some("f0fff0")
    "hotpink" => Some("ff69b4")
    "indianred" => Some("cd5c5c")
    "indigo" => Some("4b0082")
    "ivory" => Some("fffff0")
    "khaki" => Some("f0e68c")
    "lavender" => Some("e6e6fa")
    "lavenderblush" => Some("fff0f5")
    "lawngreen" => Some("7cfc00")
    "lemonchiffon" => Some("fffacd")
    "lightblue" => Some("add8e6")
    "lightcoral" => Some("f08080")
    "lightcyan" => Some("e0ffff")
    "lightgoldenrodyellow" => Some("fafad2")
    "lightgray" => Some("d3d3d3")
    "lightgreen" => Some("90ee90")
    "lightgrey" => Some("d3d3d3")
    "lightpink" => Some("ffb6c1")
    "lightsalmon" => Some("ffa07a")
    "lightseagreen" => Some("20b2aa")
    "lightskyblue" => Some("87cefa")
    "lightslategray" => Some("778899")
    "lightslategrey" => Some("778899")
    "lightsteelblue" => Some("b0c4de")
    "lightyellow" => Some("ffffe0")
    "lime" => Some("00ff00")
    "limegreen" => Some("32cd32")
    "linen" => Some("faf0e6")
    "magenta" => Some("ff00ff")
    "maroon" => Some("800000")
    "mediumaquamarine" => Some("66cdaa")
    "mediumblue" => Some("0000cd")
    "mediumorchid" => Some("ba55d3")
    "mediumpurple" => Some("9370db")
    "mediumseagreen" => Some("3cb371")
    "mediumslateblue" => Some("7b68ee")
    "mediumspringgreen" => Some("00fa9a")
    "mediumturquoise" => Some("48d1cc")
    "mediumvioletred" => Some("c71585")
    "midnightblue" => Some("191970")
    "mintcream" => Some("f5fffa")
    "mistyrose" => Some("ffe4e1")
    "moccasin" => Some("ffe4b5")
    "navajowhite" => Some("ffdead")
    "navy" => Some("000080")
    "oldlace" => Some("fdf5e6")
    "olive" => Some("808000")
    "olivedrab" => Some("6b8e23")
    "orange" => Some("ffa500")
    "orangered" => Some("ff4500")
    "orchid" => Some("da70d6")
    "palegoldenrod" => Some("eee8aa")
    "palegreen" => Some("98fb98")
    "paleturquoise" => Some("afeeee")
    "palevioletred" => Some("db7093")
    "papayawhip" => Some("ffefd5")
    "peachpuff" => Some("ffdab9")
    "peru" => Some("cd853f")
    "pink" => Some("ffc0cb")
    "plum" => Some("dda0dd")
    "powderblue" => Some("b0e0e6")
    "purple" => Some("800080")
    "rebeccapurple" => Some("663399")
    "red" => Some("ff0000")
    "rosybrown" => Some("bc8f8f")
    "royalblue" => Some("4169e1")
    "saddlebrown" => Some("8b4513")
    "salmon" => Some("fa8072")
    "sandybrown" => Some("f4a460")
    "seagreen" => Some("2e8b57")
    "seashell" => Some("fff5ee")
    "sienna" => Some("a0522d")
    "silver" => Some("c0c0c0")
    "skyblue" => Some("87ceeb")
    "slateblue" => Some("6a5acd")
    "slategray" => Some("708090")
    "slategrey" => Some("708090")
    "snow" => Some("fffafa")
    "springgreen" => Some("00ff7f")
    "steelblue" => Some("4682b4")
    "tan" => Some("d2b48c")
    "teal" => Some("008080")
    "thistle" => Some("d8bfd8")
    "tomato" => Some("ff6347")
    "turquoise" => Some("40e0d0")
    "violet" => Some("ee82ee")
    "wheat" => Some("f5deb3")
    "white" => Some("ffffff")
    "whitesmoke" => Some("f5f5f5")
    "yellow" => Some("ffff00")
    "yellowgreen" => Some("9acd32")
    _ => None
  }
}

pub fn named_color(name : String) -> Color? {
  let lower = name.to_lower()
  if lower == "transparent" {
    return Some(Color::transparent())
  }
  match named_hex(lower) {
    Some(h) => hex_to_color(h)
    None => None
  }
}

fn parse_rgb_args(args : Array[Token]) -> Color? {
  // 收集数值；支持逗号分隔与空格 + `/` alpha
  let vals : Array[(Double, Bool)] = []
  let mut i = 0
  while i < args.length() {
    match args[i] {
      Number(v) => {
        vals.push((v, false))
        i += 1
      }
      Percentage(v) => {
        vals.push((v, true))
        i += 1
      }
      Comma | Delim('/') => i += 1
      _ => i += 1
    }
  }
  if vals.length() < 3 {
    return None
  }
  let ch : Array[Int] = []
  for k in 0..<3 {
    let (v, pct) = vals[k]
    let cv = if pct { v * 2.55 } else { v }
    ch.push(clamp_int(cv.round().to_int(), 0, 255))
  }
  let mut alpha = 1.0
  if vals.length() >= 4 {
    let (av, apct) = vals[3]
    alpha = if apct { av / 100.0 } else { av }
  }
  Some(Color::rgba(ch[0], ch[1], ch[2], alpha))
}

fn parse_hsl_args(args : Array[Token]) -> Color? {
  let vals : Array[(Double, Bool)] = []
  let mut i = 0
  while i < args.length() {
    match args[i] {
      Number(v) => {
        vals.push((v, false))
        i += 1
      }
      Dimension(v, u) => {
        if u == "deg" || u == "rad" || u == "grad" || u == "turn" {
          vals.push((angle_to_deg(v, u), false))
        }
        i += 1
      }
      Percentage(v) => {
        vals.push((v, true))
        i += 1
      }
      _ => i += 1
    }
  }
  if vals.length() < 3 {
    return None
  }
  let h = vals[0].0
  let s = vals[1].0 / 100.0
  let l = vals[2].0 / 100.0
  let alpha = if vals.length() >= 4 {
    let (av, apct) = vals[3]
    if apct {
      av / 100.0
    } else {
      av
    }
  } else {
    1.0
  }
  let (r, g, b) = hsl_to_rgb(h, s, l)
  Some(Color::rgba(
    (r * 255.0).round().to_int(),
    (g * 255.0).round().to_int(),
    (b * 255.0).round().to_int(),
    alpha,
  ))
}

fn hsl_to_rgb(h : Double, s : Double, l : Double) -> (Double, Double, Double) {
  let ss = clamp_d(s, 0.0, 1.0)
  let ll = clamp_d(l, 0.0, 1.0)
  let c = (1.0 - (2.0 * ll - 1.0).abs()) * ss
  let hh = h - (h / 360.0).floor() * 360.0
  let hp = hh / 60.0
  let hp2 = hp - (hp / 2.0).floor() * 2.0
  let x = c * (1.0 - (hp2 - 1.0).abs())
  let mut r1 = 0.0
  let mut g1 = 0.0
  let mut b1 = 0.0
  if hp < 1.0 {
    r1 = c
    g1 = x
  } else if hp < 2.0 {
    r1 = x
    g1 = c
  } else if hp < 3.0 {
    g1 = c
    b1 = x
  } else if hp < 4.0 {
    g1 = x
    b1 = c
  } else if hp < 5.0 {
    r1 = x
    b1 = c
  } else {
    r1 = c
    b1 = x
  }
  let m = ll - c / 2.0
  (r1 + m, g1 + m, b1 + m)
}

fn angle_to_deg(v : Double, unit : String) -> Double {
  match unit {
    "deg" => v
    "rad" => v * 180.0 / 3.141592653589793
    "grad" => v * 0.9
    "turn" => v * 360.0
    _ => v
  }
}

fn collect_func_args(vt : Array[Token], i : Int) -> (Array[Token], Int) {
  // vt[i] 是 Function；收集直到匹配的 RParen（支持嵌套括号）
  let args : Array[Token] = []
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

// 在去空白 token 的 i 处解析一个颜色；current 用于 currentColor。
pub fn parse_color_at(vt : Array[Token], i : Int, current : Color) -> (Color, Int)? {
  if i >= vt.length() {
    return None
  }
  match vt[i] {
    Hash(h) => match hex_to_color(h) {
      Some(c) => Some((c, i + 1))
      None => None
    }
    Ident(name) => {
      if name == "currentcolor" {
        Some((current, i + 1))
      } else {
        match named_color(name) {
          Some(c) => Some((c, i + 1))
          None => None
        }
      }
    }
    Function(fname) => {
      let (args, next) = collect_func_args(vt, i)
      let lower = fname.to_lower()
      if lower == "rgb" || lower == "rgba" {
        match parse_rgb_args(args) {
          Some(c) => Some((c, next))
          None => None
        }
      } else if lower == "hsl" || lower == "hsla" {
        match parse_hsl_args(args) {
          Some(c) => Some((c, next))
          None => None
        }
      } else {
        None
      }
    }
    _ => None
  }
}

pub fn parse_color_tokens(vt : Array[Token], current : Color) -> Color? {
  match parse_color_at(vt, 0, current) {
    Some((c, ni)) => if ni == vt.length() { Some(c) } else { None }
    None => None
  }
}

pub fn parse_color_from_string(source : String) -> Color? {
  let vt = strip_ws(tokenize(source))
  parse_color_tokens(vt, Color::black())
}

// ===========================================================================
// 常用关键字枚举
// ===========================================================================

pub(all) enum Display {
  Block
  Inline
  InlineBlock
  Flex
  InlineFlex
  Grid
  InlineGrid
  None
  Contents
  Table
  TableRow
  TableCell
  ListItem
  Other(String)
}

pub fn Display::to_string(self : Display) -> String {
  match self {
    Block => "block"
    Inline => "inline"
    InlineBlock => "inline-block"
    Flex => "flex"
    InlineFlex => "inline-flex"
    Grid => "grid"
    InlineGrid => "inline-grid"
    None => "none"
    Contents => "contents"
    Table => "table"
    TableRow => "table-row"
    TableCell => "table-cell"
    ListItem => "list-item"
    Other(s) => s
  }
}

pub fn display_from_str(s : String) -> Display? {
  match s {
    "block" => Some(Block)
    "inline" => Some(Inline)
    "inline-block" => Some(InlineBlock)
    "flex" => Some(Flex)
    "inline-flex" => Some(InlineFlex)
    "grid" => Some(Grid)
    "inline-grid" => Some(InlineGrid)
    "none" => Some(Display::None)
    "contents" => Some(Contents)
    "table" => Some(Table)
    "table-row" => Some(TableRow)
    "table-cell" => Some(TableCell)
    "list-item" => Some(ListItem)
    _ => None
  }
}

pub(all) enum Position {
  Static
  Relative
  Absolute
  Fixed
  Sticky
}

pub fn Position::to_string(self : Position) -> String {
  match self {
    Static => "static"
    Relative => "relative"
    Absolute => "absolute"
    Fixed => "fixed"
    Sticky => "sticky"
  }
}

pub fn position_from_str(s : String) -> Position? {
  match s {
    "static" => Some(Static)
    "relative" => Some(Relative)
    "absolute" => Some(Absolute)
    "fixed" => Some(Fixed)
    "sticky" => Some(Sticky)
    _ => None
  }
}

pub(all) enum BoxSizing {
  ContentBox
  BorderBox
}

pub(all) enum Overflow {
  Visible
  Hidden
  Scroll
  Auto
  Clip
}

pub fn overflow_from_str(s : String) -> Overflow? {
  match s {
    "visible" => Some(Visible)
    "hidden" => Some(Hidden)
    "scroll" => Some(Scroll)
    "auto" => Some(Auto)
    "clip" => Some(Clip)
    _ => None
  }
}

pub(all) enum Visibility {
  Visible
  Hidden
  Collapse
}

pub(all) enum FlexDirection {
  Row
  RowReverse
  Column
  ColumnReverse
}

pub(all) enum FlexWrap {
  NoWrap
  Wrap
  WrapReverse
}

pub(all) enum JustifyContent {
  FlexStart
  FlexEnd
  Center
  SpaceBetween
  SpaceAround
  SpaceEvenly
}

pub(all) enum AlignItems {
  Stretch
  FlexStart
  FlexEnd
  Center
  Baseline
}

pub(all) enum TextAlign {
  Left
  Center
  Right
  Justify
  Start
  End
}

pub fn text_align_from_str(s : String) -> TextAlign? {
  match s {
    "left" => Some(Left)
    "center" => Some(Center)
    "right" => Some(Right)
    "justify" => Some(Justify)
    "start" => Some(Start)
    "end" => Some(End)
    _ => None
  }
}

pub(all) enum WhiteSpace {
  Normal
  NoWrap
  Pre
  PreWrap
  PreLine
}

pub fn white_space_from_str(s : String) -> WhiteSpace? {
  match s {
    "normal" => Some(Normal)
    "nowrap" => Some(NoWrap)
    "pre" => Some(Pre)
    "pre-wrap" => Some(PreWrap)
    "pre-line" => Some(PreLine)
    _ => None
  }
}

pub(all) enum TransformStyle {
  Flat
  Preserve3d
}

pub(all) enum BackfaceVisibility {
  Visible
  Hidden
}

pub(all) enum TextTransform {
  None
  Uppercase
  Lowercase
  Capitalize
}

pub(all) enum TextOverflow {
  Clip
  Ellipsis
}

pub(all) enum TextDecoration {
  Underline
  LineThrough
  Overline
}

pub(all) enum FontStyle {
  Normal
  Italic
  Oblique
}

pub(all) enum ObjectFit {
  Fill
  Contain
  Cover
  None
  ScaleDown
}

pub fn object_fit_from_str(s : String) -> ObjectFit? {
  match s {
    "fill" => Some(Fill)
    "contain" => Some(Contain)
    "cover" => Some(Cover)
    "none" => Some(ObjectFit::None)
    "scale-down" => Some(ScaleDown)
    _ => None
  }
}

pub(all) enum ListStyle {
  Auto
  None
  Disc
  Circle
  Square
  Decimal
}

pub fn list_style_from_str(s : String) -> ListStyle? {
  match s {
    "none" => Some(ListStyle::None)
    "disc" => Some(Disc)
    "circle" => Some(Circle)
    "square" => Some(Square)
    "decimal" => Some(Decimal)
    _ => None
  }
}

pub(all) enum Size {
  Auto
  Length(Length)
}

// ===========================================================================
// transform
// ===========================================================================

pub(all) enum TransformFunc {
  Translate(Length, Length)
  TranslateX(Length)
  TranslateY(Length)
  TranslateZ(Length)
  Translate3d(Length, Length, Length)
  Scale(Double, Double)
  ScaleX(Double)
  ScaleY(Double)
  ScaleZ(Double)
  Scale3d(Double, Double, Double)
  Rotate(Double)
  RotateX(Double)
  RotateY(Double)
  RotateZ(Double)
  Rotate3d(Double, Double, Double, Double) // axis x,y,z + angle(deg)
  Skew(Double, Double)
  SkewX(Double)
  SkewY(Double)
  Perspective(Length)
  Matrix(Array[Double])
  Matrix3d(Array[Double])
  Unknown(String)
}

fn parse_angle_token(tok : Token) -> Double? {
  match tok {
    Number(v) => Some(v) // hn 兼容：无单位角度按 deg
    Dimension(v, u) => Some(angle_to_deg(v, u))
    _ => None
  }
}

fn parse_num_token(tok : Token) -> Double? {
  match tok {
    Number(v) => Some(v)
    Percentage(v) => Some(v / 100.0)
    _ => None
  }
}

fn parse_scale_token(tok : Token) -> Double? {
  parse_num_token(tok)
}

fn parse_px_token(tok : Token) -> Double? {
  match tok {
    Number(v) => Some(v)
    Dimension(v, _) => Some(v)
    _ => None
  }
}

fn parse_transform_func(name : String, args : Array[Token]) -> TransformFunc {
  // args 已去空白与逗号
  let lower = name.to_lower()
  match lower {
    "translate" => {
      if args.length() >= 1 {
        match parse_length_token(args[0]) {
          Some(x) => {
            let y = if args.length() >= 2 {
              match parse_length_token(args[1]) {
                Some(l) => l
                None => Length::px(0.0)
              }
            } else {
              Length::px(0.0)
            }
            return Translate(x, y)
          }
          None => ()
        }
      }
      Unknown("translate")
    }
    "translatex" =>
      if args.length() >= 1 {
        match parse_length_token(args[0]) {
          Some(x) => TranslateX(x)
          None => Unknown("translateX")
        }
      } else {
        Unknown("translateX")
      }
    "translatey" =>
      if args.length() >= 1 {
        match parse_length_token(args[0]) {
          Some(y) => TranslateY(y)
          None => Unknown("translateY")
        }
      } else {
        Unknown("translateY")
      }
    "translatez" =>
      if args.length() >= 1 {
        match parse_length_token(args[0]) {
          Some(z) => TranslateZ(z)
          None => Unknown("translateZ")
        }
      } else {
        Unknown("translateZ")
      }
    "translate3d" =>
      if args.length() >= 3 {
        match (parse_length_token(args[0]), parse_length_token(args[1]), parse_length_token(args[2])) {
          (Some(x), Some(y), Some(z)) => Translate3d(x, y, z)
          _ => Unknown("translate3d")
        }
      } else {
        Unknown("translate3d")
      }
    "scale" => {
      if args.length() >= 1 {
        match parse_scale_token(args[0]) {
          Some(x) => {
            let y = if args.length() >= 2 {
              match parse_scale_token(args[1]) {
                Some(v) => v
                None => x
              }
            } else {
              x
            }
            return Scale(x, y)
          }
          None => ()
        }
      }
      Unknown("scale")
    }
    "scalex" =>
      if args.length() >= 1 {
        match parse_scale_token(args[0]) {
          Some(x) => ScaleX(x)
          None => Unknown("scaleX")
        }
      } else {
        Unknown("scaleX")
      }
    "scaley" =>
      if args.length() >= 1 {
        match parse_scale_token(args[0]) {
          Some(y) => ScaleY(y)
          None => Unknown("scaleY")
        }
      } else {
        Unknown("scaleY")
      }
    "scalez" =>
      if args.length() >= 1 {
        match parse_scale_token(args[0]) {
          Some(z) => ScaleZ(z)
          None => Unknown("scaleZ")
        }
      } else {
        Unknown("scaleZ")
      }
    "scale3d" =>
      if args.length() >= 3 {
        match (parse_scale_token(args[0]), parse_scale_token(args[1]), parse_scale_token(args[2])) {
          (Some(x), Some(y), Some(z)) => Scale3d(x, y, z)
          _ => Unknown("scale3d")
        }
      } else {
        Unknown("scale3d")
      }
    "rotate" =>
      if args.length() >= 1 {
        match parse_angle_token(args[0]) {
          Some(a) => Rotate(a)
          None => Unknown("rotate")
        }
      } else {
        Unknown("rotate")
      }
    "rotatex" =>
      if args.length() >= 1 {
        match parse_angle_token(args[0]) {
          Some(a) => RotateX(a)
          None => Unknown("rotateX")
        }
      } else {
        Unknown("rotateX")
      }
    "rotatey" =>
      if args.length() >= 1 {
        match parse_angle_token(args[0]) {
          Some(a) => RotateY(a)
          None => Unknown("rotateY")
        }
      } else {
        Unknown("rotateY")
      }
    "rotatez" =>
      if args.length() >= 1 {
        match parse_angle_token(args[0]) {
          Some(a) => RotateZ(a)
          None => Unknown("rotateZ")
        }
      } else {
        Unknown("rotateZ")
      }
    "rotate3d" =>
      if args.length() >= 4 {
        match (
          parse_num_token(args[0]),
          parse_num_token(args[1]),
          parse_num_token(args[2]),
          parse_angle_token(args[3]),
        ) {
          (Some(x), Some(y), Some(z), Some(a)) => Rotate3d(x, y, z, a)
          _ => Unknown("rotate3d")
        }
      } else {
        Unknown("rotate3d")
      }
    "skew" => {
      if args.length() >= 1 {
        match parse_angle_token(args[0]) {
          Some(x) => {
            let y = if args.length() >= 2 {
              match parse_angle_token(args[1]) {
                Some(v) => v
                None => 0.0
              }
            } else {
              0.0
            }
            return Skew(x, y)
          }
          None => ()
        }
      }
      Unknown("skew")
    }
    "skewx" =>
      if args.length() >= 1 {
        match parse_angle_token(args[0]) {
          Some(a) => SkewX(a)
          None => Unknown("skewX")
        }
      } else {
        Unknown("skewX")
      }
    "skewy" =>
      if args.length() >= 1 {
        match parse_angle_token(args[0]) {
          Some(a) => SkewY(a)
          None => Unknown("skewY")
        }
      } else {
        Unknown("skewY")
      }
    "perspective" =>
      if args.length() >= 1 {
        match parse_length_token(args[0]) {
          Some(l) => Perspective(l)
          None => Unknown("perspective")
        }
      } else {
        Unknown("perspective")
      }
    "matrix" =>
      if args.length() >= 6 {
        let nums : Array[Double] = []
        let mut ok = true
        for k in 0..<6 {
          match parse_num_token(args[k]) {
            Some(v) => nums.push(v)
            None => {
              ok = false
              break
            }
          }
        }
        if ok {
          Matrix(nums)
        } else {
          Unknown("matrix")
        }
      } else {
        Unknown("matrix")
      }
    "matrix3d" =>
      if args.length() >= 16 {
        let nums : Array[Double] = []
        let mut ok = true
        for k in 0..<16 {
          match parse_num_token(args[k]) {
            Some(v) => nums.push(v)
            None => {
              ok = false
              break
            }
          }
        }
        if ok {
          Matrix3d(nums)
        } else {
          Unknown("matrix3d")
        }
      } else {
        Unknown("matrix3d")
      }
    _ => Unknown(name)
  }
}

fn split_args_no_ws(args : Array[Token]) -> Array[Token] {
  let out : Array[Token] = []
  for t in args {
    match t {
      Whitespace | Comma => ()
      _ => out.push(t)
    }
  }
  out
}

pub fn parse_transform_tokens(tokens : Array[Token]) -> Array[TransformFunc] {
  let vt = strip_ws(tokens)
  let out : Array[TransformFunc] = []
  let mut i = 0
  while i < vt.length() {
    match vt[i] {
      Ident("none") => return []
      Function(name) => {
        let (args, next) = collect_func_args(vt, i)
        out.push(parse_transform_func(name, split_args_no_ws(args)))
        i = next
      }
      _ => i += 1
    }
  }
  out
}

pub fn parse_transform(source : String) -> Array[TransformFunc] {
  parse_transform_tokens(tokenize(source))
}

pub fn TransformFunc::to_string(self : TransformFunc) -> String {
  match self {
    Translate(x, y) => "translate(" + x.to_string() + ", " + y.to_string() + ")"
    TranslateX(x) => "translateX(" + x.to_string() + ")"
    TranslateY(y) => "translateY(" + y.to_string() + ")"
    TranslateZ(z) => "translateZ(" + z.to_string() + ")"
    Translate3d(x, y, z) => "translate3d(" + x.to_string() + ", " + y.to_string() + ", " + z.to_string() + ")"
    Scale(x, y) => "scale(" + fmt_num(x) + ", " + fmt_num(y) + ")"
    ScaleX(x) => "scaleX(" + fmt_num(x) + ")"
    ScaleY(y) => "scaleY(" + fmt_num(y) + ")"
    ScaleZ(z) => "scaleZ(" + fmt_num(z) + ")"
    Scale3d(x, y, z) => "scale3d(" + fmt_num(x) + ", " + fmt_num(y) + ", " + fmt_num(z) + ")"
    Rotate(a) => "rotate(" + fmt_num(a) + "deg)"
    RotateX(a) => "rotateX(" + fmt_num(a) + "deg)"
    RotateY(a) => "rotateY(" + fmt_num(a) + "deg)"
    RotateZ(a) => "rotateZ(" + fmt_num(a) + "deg)"
    Rotate3d(x, y, z, a) => "rotate3d(" + fmt_num(x) + ", " + fmt_num(y) + ", " + fmt_num(z) + ", " + fmt_num(a) + "deg)"
    Skew(x, y) => "skew(" + fmt_num(x) + "deg, " + fmt_num(y) + "deg)"
    SkewX(a) => "skewX(" + fmt_num(a) + "deg)"
    SkewY(a) => "skewY(" + fmt_num(a) + "deg)"
    Perspective(l) => "perspective(" + l.to_string() + ")"
    Matrix(m) => matrix_to_string("matrix", m)
    Matrix3d(m) => matrix_to_string("matrix3d", m)
    Unknown(s) => "unknown(" + s + ")"
  }
}

fn matrix_to_string(name : String, m : Array[Double]) -> String {
  let sb = StringBuilder()
  sb.write_string(name)
  sb.write_string("(")
  for k, v in m {
    if k > 0 {
      sb.write_string(", ")
    }
    sb.write_string(fmt_num(v))
  }
  sb.write_string(")")
  sb.to_string()
}

// ===========================================================================
// box-shadow / text-shadow
// ===========================================================================

pub(all) struct Shadow {
  offset_x : Double
  offset_y : Double
  blur : Double
  spread : Double
  color : Color
  inset : Bool
}

pub fn Shadow::to_string(self : Shadow) -> String {
  "shadow(" +
  fmt_num(self.offset_x) +
  ", " +
  fmt_num(self.offset_y) +
  ", " +
  fmt_num(self.blur) +
  ", " +
  fmt_num(self.spread) +
  ", " +
  self.color.to_string() +
  (if self.inset { ", inset" } else { "" }) +
  ")"
}

pub fn parse_shadow_list(
  tokens : Array[Token],
  current : Color,
  allow_inset : Bool,
) -> Array[Shadow] {
  let vt = strip_ws(tokens)
  let out : Array[Shadow] = []
  for group in split_top_commas(vt) {
    let g = strip_ws(group)
    let mut inset = false
    let mut color : Color? = None
    let offs : Array[Double] = []
    let mut i = 0
    while i < g.length() {
      match g[i] {
        Ident("none") => {
          i += 1
        }
        Ident("inset") => {
          if allow_inset {
            inset = true
          }
          i += 1
        }
        Number(v) => {
          offs.push(v)
          i += 1
        }
        Dimension(v, u) => {
          let px = if u == "px" {
            v
          } else if u == "em" || u == "rem" {
            v * 16.0
          } else {
            v
          }
          offs.push(px)
          i += 1
        }
        _ => match parse_color_at(g, i, current) {
          Some((c, ni)) => {
            color = Some(c)
            i = ni
          }
          None => i += 1
        }
      }
    }
    if offs.length() >= 2 {
      let c = match color {
        Some(c) => c
        None => current
      }
      out.push({
        offset_x: offs[0],
        offset_y: offs[1],
        blur: if offs.length() >= 3 { offs[2] } else { 0.0 },
        spread: if offs.length() >= 4 { offs[3] } else { 0.0 },
        color: c,
        inset,
      })
    }
  }
  out
}

// ===========================================================================
// filter
// ===========================================================================

pub(all) enum FilterFunc {
  Brightness(Double)
  Contrast(Double)
  Saturate(Double)
  Grayscale(Double)
  Invert(Double)
  Sepia(Double)
  Blur(Double)
  HueRotate(Double)
  DropShadow(Shadow)
  Opacity(Double)
  Unknown(String)
}

pub fn FilterFunc::to_string(self : FilterFunc) -> String {
  match self {
    Brightness(v) => "brightness(" + fmt_num(v) + ")"
    Contrast(v) => "contrast(" + fmt_num(v) + ")"
    Saturate(v) => "saturate(" + fmt_num(v) + ")"
    Grayscale(v) => "grayscale(" + fmt_num(v) + ")"
    Invert(v) => "invert(" + fmt_num(v) + ")"
    Sepia(v) => "sepia(" + fmt_num(v) + ")"
    Blur(px) => "blur(" + fmt_num(px) + "px)"
    HueRotate(deg) => "hue-rotate(" + fmt_num(deg) + "deg)"
    DropShadow(s) => "drop-shadow(" + s.to_string() + ")"
    Opacity(v) => "opacity(" + fmt_num(v) + ")"
    Unknown(s) => "unknown(" + s + ")"
  }
}

pub fn parse_filter_tokens(tokens : Array[Token], current : Color) -> Array[FilterFunc] {
  let vt = strip_ws(tokens)
  let out : Array[FilterFunc] = []
  let mut i = 0
  while i < vt.length() {
    match vt[i] {
      Ident("none") => return []
      Function(name) => {
        let (args, next) = collect_func_args(vt, i)
        let a = split_args_no_ws(args)
        let lower = name.to_lower()
        match lower {
          "brightness" => if a.length() >= 1 {
            match parse_num_token(a[0]) {
              Some(v) => out.push(Brightness(v))
              None => ()
            }
          }
          "contrast" => if a.length() >= 1 {
            match parse_num_token(a[0]) {
              Some(v) => out.push(Contrast(v))
              None => ()
            }
          }
          "saturate" => if a.length() >= 1 {
            match parse_num_token(a[0]) {
              Some(v) => out.push(Saturate(v))
              None => ()
            }
          }
          "grayscale" => if a.length() >= 1 {
            match parse_num_token(a[0]) {
              Some(v) => out.push(Grayscale(v))
              None => ()
            }
          }
          "invert" => if a.length() >= 1 {
            match parse_num_token(a[0]) {
              Some(v) => out.push(Invert(v))
              None => ()
            }
          }
          "sepia" => if a.length() >= 1 {
            match parse_num_token(a[0]) {
              Some(v) => out.push(Sepia(v))
              None => ()
            }
          }
          "opacity" => if a.length() >= 1 {
            match parse_num_token(a[0]) {
              Some(v) => out.push(Opacity(v))
              None => ()
            }
          }
          "blur" => if a.length() >= 1 {
            match parse_px_token(a[0]) {
              Some(v) => out.push(Blur(v))
              None => ()
            }
          }
          "hue-rotate" => if a.length() >= 1 {
            match parse_angle_token(a[0]) {
              Some(v) => out.push(HueRotate(v))
              None => ()
            }
          }
          "drop-shadow" => {
            let shadows = parse_shadow_list(args, current, false)
            if shadows.length() > 0 {
              out.push(DropShadow(shadows[0]))
            }
          }
          _ => out.push(Unknown(name + "(" + tokens_to_string(args) + ")"))
        }
        i = next
      }
      _ => i += 1
    }
  }
  out
}

// ===========================================================================
// background / 渐变
// ===========================================================================

pub(all) struct GradientStop {
  color : Color
  position : Double?
}

pub(all) enum BackgroundImage {
  NoImage
  LinearGradient(Double, Array[GradientStop]) // angle(deg, CSS 约定: 0=向上, 180=向下) + stops
  RadialGradient(String, Array[GradientStop]) // shape("circle"/"ellipse"/"default") + stops
  Url(String)
}

pub fn BackgroundImage::to_string(self : BackgroundImage) -> String {
  match self {
    NoImage => "none"
    LinearGradient(angle, stops) => {
      let sb = StringBuilder()
      sb.write_string("linear-gradient(")
      sb.write_string(fmt_num(angle))
      sb.write_string("deg")
      for s in stops {
        sb.write_string(", ")
        sb.write_string(s.color.to_string())
        match s.position {
          Some(p) => {
            sb.write_string(" ")
            sb.write_string(fmt_num((p * 10000.0).round() / 100.0))
            sb.write_string("%")
          }
          None => ()
        }
      }
      sb.write_string(")")
      sb.to_string()
    }
    RadialGradient(shape, stops) => {
      let sb = StringBuilder()
      sb.write_string("radial-gradient(")
      sb.write_string(shape)
      for s in stops {
        sb.write_string(", ")
        sb.write_string(s.color.to_string())
      }
      sb.write_string(")")
      sb.to_string()
    }
    Url(u) => "url(" + u + ")"
  }
}

fn parse_gradient_stops(groups : Array[Array[Token]], current : Color) -> Array[GradientStop] {
  let out : Array[GradientStop] = []
  for grp in groups {
    let g = strip_ws(grp)
    if g.length() == 0 {
      continue
    }
    match parse_color_at(g, 0, current) {
      Some((c, ni)) => {
        let mut pos : Double? = None
        let mut j = ni
        while j < g.length() {
          match g[j] {
            Percentage(v) => {
              pos = Some(v / 100.0)
              j += 1
            }
            Number(v) => {
              pos = Some(v / 100.0)
              j += 1
            }
            _ => j += 1
          }
        }
        out.push({ color: c, position: pos })
      }
      None => ()
    }
  }
  out
}

fn parse_gradient_direction(g : Array[Token]) -> Double? {
  let toks = strip_ws(g)
  if toks.length() == 0 {
    return None
  }
  match toks[0] {
    Ident("to") => {
      let mut horizontal = 0
      let mut vertical = 0
      for t in toks {
        match t {
          Ident("right") => horizontal = 1
          Ident("left") => horizontal = -1
          Ident("bottom") => vertical = 1
          Ident("top") => vertical = -1
          _ => ()
        }
      }
      if horizontal == 0 && vertical == 0 {
        None
      } else if horizontal == 1 && vertical == 0 {
        Some(90.0)
      } else if horizontal == -1 && vertical == 0 {
        Some(270.0)
      } else if horizontal == 0 && vertical == 1 {
        Some(180.0)
      } else if horizontal == 0 && vertical == -1 {
        Some(0.0)
      } else if horizontal == 1 && vertical == 1 {
        Some(135.0)
      } else if horizontal == -1 && vertical == 1 {
        Some(225.0)
      } else if horizontal == 1 && vertical == -1 {
        Some(45.0)
      } else {
        Some(315.0)
      }
    }
    _ => match parse_angle_token(toks[0]) {
      Some(a) => Some(a)
      None => None
    }
  }
}

fn parse_gradient_args(
  args : Array[Token],
  current : Color,
) -> (Array[GradientStop], Double, String) {
  let groups = split_top_commas(args)
  let mut angle = 180.0
  let mut shape = "default"
  let mut start = 0
  if groups.length() > 0 {
    let first = strip_ws(groups[0])
    let mut is_dir = false
    match parse_gradient_direction(first) {
      Some(a) => {
        angle = a
        is_dir = true
      }
      None => ()
    }
    if !is_dir {
      // 检查 radial 形状 / at 位置关键字
      let mut has_shape = false
      for t in first {
        match t {
          Ident("circle") => {
            shape = "circle"
            has_shape = true
          }
          Ident("ellipse") => {
            shape = "ellipse"
            has_shape = true
          }
          Ident("at") => {
            if shape == "default" {
              shape = "circle"
            }
            has_shape = true
          }
          _ => ()
        }
      }
      if has_shape {
        start = 1
      }
    } else {
      start = 1
    }
  }
  let rest : Array[Array[Token]] = []
  for k in start..<groups.length() {
    rest.push(groups[k])
  }
  (parse_gradient_stops(rest, current), angle, shape)
}

pub fn parse_background_tokens(
  tokens : Array[Token],
  current : Color,
) -> (Color, BackgroundImage) {
  let vt = strip_ws(tokens)
  let mut color = Color::transparent()
  let mut image = NoImage
  let mut i = 0
  while i < vt.length() {
    match vt[i] {
      Function(name) => {
        let lower = name.to_lower()
        if lower == "linear-gradient" || lower == "repeating-linear-gradient" {
          let (args, next) = collect_func_args(vt, i)
          let (stops, angle, _) = parse_gradient_args(args, current)
          if stops.length() >= 2 {
            image = LinearGradient(angle, stops)
          }
          i = next
        } else if lower == "radial-gradient" || lower == "repeating-radial-gradient" {
          let (args, next) = collect_func_args(vt, i)
          let (stops, _, shape) = parse_gradient_args(args, current)
          if stops.length() >= 2 {
            image = RadialGradient(shape, stops)
          }
          i = next
        } else {
          match parse_color_at(vt, i, current) {
            Some((c, ni)) => {
              color = c
              i = ni
            }
            None => i += 1
          }
        }
      }
      Url(u) => {
        image = Url(u)
        i += 1
      }
      Ident("none") => {
        image = NoImage
        i += 1
      }
      _ => match parse_color_at(vt, i, current) {
        Some((c, ni)) => {
          color = c
          i = ni
        }
        None => i += 1
      }
    }
  }
  (color, image)
}

// ===========================================================================
// animation / transition
// ===========================================================================

pub struct AnimationSpec {
  name : String
  duration : Double // ms
  delay : Double // ms
  timing : String
  iteration_count : Double // -1 = infinite
  direction : String
  fill_mode : String
  play_state : String
}

pub fn AnimationSpec::to_string(self : AnimationSpec) -> String {
  self.name +
  " " +
  fmt_num(self.duration) +
  "ms " +
  fmt_num(self.delay) +
  "ms " +
  self.timing +
  " " +
  fmt_num(self.iteration_count) +
  " " +
  self.direction +
  " " +
  self.fill_mode +
  " " +
  self.play_state
}

pub struct TransitionSpec {
  property : String
  duration : Double // ms
  delay : Double // ms
  timing : String
}

pub fn TransitionSpec::to_string(self : TransitionSpec) -> String {
  self.property +
  " " +
  fmt_num(self.duration) +
  "ms " +
  fmt_num(self.delay) +
  "ms " +
  self.timing
}

fn is_timing_keyword(s : String) -> Bool {
  match s {
    "ease" | "linear" | "ease-in" | "ease-out" | "ease-in-out" | "step-start"
    | "step-end" => true
    _ => false
  }
}

fn is_direction_keyword(s : String) -> Bool {
  match s {
    "normal" | "reverse" | "alternate" | "alternate-reverse" => true
    _ => false
  }
}

fn is_fill_keyword(s : String) -> Bool {
  match s {
    "none" | "forwards" | "backwards" | "both" => true
    _ => false
  }
}

fn is_play_keyword(s : String) -> Bool {
  match s {
    "running" | "paused" => true
    _ => false
  }
}

pub fn parse_animation_tokens(tokens : Array[Token]) -> Array[AnimationSpec] {
  let vt = strip_ws(tokens)
  let out : Array[AnimationSpec] = []
  for group in split_top_commas(vt) {
    let g = strip_ws(group)
    if g.length() == 0 {
      continue
    }
    let mut name = ""
    let mut duration = 0.0
    let mut delay = 0.0
    let mut timing = "ease"
    let mut iter = 1.0
    let mut direction = "normal"
    let mut fill_mode = "none"
    let mut play_state = "running"
    let mut n_times = 0
    let mut name_set = false
    let mut fill_set = false
    let mut i = 0
    while i < g.length() {
      match g[i] {
        Ident(s) => {
          let lower = s.to_lower()
          if lower == "infinite" {
            iter = -1.0
          } else if lower == "none" {
            if !fill_set && name_set {
              fill_mode = "none"
              fill_set = true
            } else if !name_set {
              name = ""
              name_set = true
            }
          } else if is_timing_keyword(lower) {
            timing = lower
          } else if is_direction_keyword(lower) {
            direction = lower
          } else if is_fill_keyword(lower) {
            fill_mode = lower
            fill_set = true
          } else if is_play_keyword(lower) {
            play_state = lower
          } else if !name_set {
            name = s
            name_set = true
          }
          i += 1
        }
        Function(fname) => {
          let (args, next) = collect_func_args(g, i)
          let lower = fname.to_lower()
          if lower == "cubic-bezier" || lower == "steps" || lower == "linear" {
            timing = lower + "(" + tokens_to_string(args) + ")"
          }
          i = next
        }
        Number(v) => {
          iter = v
          i += 1
        }
        Dimension(v, u) => {
          if u == "s" {
            let ms = (v * 1000.0).round()
            if n_times == 0 {
              duration = ms
            } else {
              delay = ms
            }
            n_times += 1
          } else if u == "ms" {
            let ms = v
            if n_times == 0 {
              duration = ms
            } else {
              delay = ms
            }
            n_times += 1
          }
          i += 1
        }
        _ => i += 1
      }
    }
    out.push({
      name,
      duration,
      delay,
      timing,
      iteration_count: iter,
      direction,
      fill_mode,
      play_state,
    })
  }
  out
}

pub fn parse_transition_tokens(tokens : Array[Token]) -> Array[TransitionSpec] {
  let vt = strip_ws(tokens)
  let out : Array[TransitionSpec] = []
  for group in split_top_commas(vt) {
    let g = strip_ws(group)
    if g.length() == 0 {
      continue
    }
    let mut prop = "all"
    let mut prop_set = false
    let mut duration = 0.0
    let mut delay = 0.0
    let mut timing = "ease"
    let mut n_times = 0
    let mut i = 0
    while i < g.length() {
      match g[i] {
        Ident(s) => {
          let lower = s.to_lower()
          if is_timing_keyword(lower) {
            timing = lower
          } else if !prop_set && lower != "none" {
            prop = lower
            prop_set = true
          } else if lower == "none" && !prop_set {
            prop = "none"
            prop_set = true
          }
          i += 1
        }
        Function(fname) => {
          let (args, next) = collect_func_args(g, i)
          let lower = fname.to_lower()
          if lower == "cubic-bezier" || lower == "steps" || lower == "linear" {
            timing = lower + "(" + tokens_to_string(args) + ")"
          }
          i = next
        }
        Dimension(v, u) => {
          if u == "s" {
            let ms = (v * 1000.0).round()
            if n_times == 0 {
              duration = ms
            } else {
              delay = ms
            }
            n_times += 1
          } else if u == "ms" {
            let ms = v
            if n_times == 0 {
              duration = ms
            } else {
              delay = ms
            }
            n_times += 1
          }
          i += 1
        }
        _ => i += 1
      }
    }
    out.push({ property: prop, duration, delay, timing })
  }
  out
}

pub fn parse_animation(source : String) -> Array[AnimationSpec] {
  parse_animation_tokens(tokenize(source))
}

pub fn parse_transition(source : String) -> Array[TransitionSpec] {
  parse_transition_tokens(tokenize(source))
}

// ---- 内部级联/长写覆盖用的构造器（style 包跨包构造/修改需要） ----

pub fn AnimationSpec::default() -> AnimationSpec {
  {
    name: "",
    duration: 0.0,
    delay: 0.0,
    timing: "ease",
    iteration_count: 1.0,
    direction: "normal",
    fill_mode: "none",
    play_state: "running",
  }
}

pub fn AnimationSpec::with_name(self : AnimationSpec, name : String) -> AnimationSpec {
  {
    name,
    duration: self.duration,
    delay: self.delay,
    timing: self.timing,
    iteration_count: self.iteration_count,
    direction: self.direction,
    fill_mode: self.fill_mode,
    play_state: self.play_state,
  }
}

pub fn AnimationSpec::with_duration(self : AnimationSpec, v : Double) -> AnimationSpec {
  {
    name: self.name,
    duration: v,
    delay: self.delay,
    timing: self.timing,
    iteration_count: self.iteration_count,
    direction: self.direction,
    fill_mode: self.fill_mode,
    play_state: self.play_state,
  }
}

pub fn AnimationSpec::with_delay(self : AnimationSpec, v : Double) -> AnimationSpec {
  {
    name: self.name,
    duration: self.duration,
    delay: v,
    timing: self.timing,
    iteration_count: self.iteration_count,
    direction: self.direction,
    fill_mode: self.fill_mode,
    play_state: self.play_state,
  }
}

pub fn AnimationSpec::with_timing(self : AnimationSpec, v : String) -> AnimationSpec {
  {
    name: self.name,
    duration: self.duration,
    delay: self.delay,
    timing: v,
    iteration_count: self.iteration_count,
    direction: self.direction,
    fill_mode: self.fill_mode,
    play_state: self.play_state,
  }
}

pub fn AnimationSpec::with_iteration_count(self : AnimationSpec, v : Double) -> AnimationSpec {
  {
    name: self.name,
    duration: self.duration,
    delay: self.delay,
    timing: self.timing,
    iteration_count: v,
    direction: self.direction,
    fill_mode: self.fill_mode,
    play_state: self.play_state,
  }
}

pub fn AnimationSpec::with_direction(self : AnimationSpec, v : String) -> AnimationSpec {
  {
    name: self.name,
    duration: self.duration,
    delay: self.delay,
    timing: self.timing,
    iteration_count: self.iteration_count,
    direction: v,
    fill_mode: self.fill_mode,
    play_state: self.play_state,
  }
}

pub fn AnimationSpec::with_fill_mode(self : AnimationSpec, v : String) -> AnimationSpec {
  {
    name: self.name,
    duration: self.duration,
    delay: self.delay,
    timing: self.timing,
    iteration_count: self.iteration_count,
    direction: self.direction,
    fill_mode: v,
    play_state: self.play_state,
  }
}

pub fn AnimationSpec::with_play_state(self : AnimationSpec, v : String) -> AnimationSpec {
  {
    name: self.name,
    duration: self.duration,
    delay: self.delay,
    timing: self.timing,
    iteration_count: self.iteration_count,
    direction: self.direction,
    fill_mode: self.fill_mode,
    play_state: v,
  }
}

pub fn TransitionSpec::default() -> TransitionSpec {
  { property: "all", duration: 0.0, delay: 0.0, timing: "ease" }
}

pub fn TransitionSpec::with_property(self : TransitionSpec, v : String) -> TransitionSpec {
  { property: v, duration: self.duration, delay: self.delay, timing: self.timing }
}

pub fn TransitionSpec::with_duration(self : TransitionSpec, v : Double) -> TransitionSpec {
  { property: self.property, duration: v, delay: self.delay, timing: self.timing }
}

pub fn TransitionSpec::with_delay(self : TransitionSpec, v : Double) -> TransitionSpec {
  { property: self.property, duration: self.duration, delay: v, timing: self.timing }
}

pub fn TransitionSpec::with_timing(self : TransitionSpec, v : String) -> TransitionSpec {
  { property: self.property, duration: self.duration, delay: self.delay, timing: v }
}

// ---- 枚举 to_string（debug / 测试 / 日志；lead 也可用于选择器等） ----

pub fn BoxSizing::to_string(self : BoxSizing) -> String {
  match self {
    ContentBox => "content-box"
    BorderBox => "border-box"
  }
}

pub fn Overflow::to_string(self : Overflow) -> String {
  match self {
    Visible => "visible"
    Hidden => "hidden"
    Scroll => "scroll"
    Auto => "auto"
    Clip => "clip"
  }
}

pub fn Visibility::to_string(self : Visibility) -> String {
  match self {
    Visible => "visible"
    Hidden => "hidden"
    Collapse => "collapse"
  }
}

pub fn FlexDirection::to_string(self : FlexDirection) -> String {
  match self {
    Row => "row"
    RowReverse => "row-reverse"
    Column => "column"
    ColumnReverse => "column-reverse"
  }
}

pub fn FlexWrap::to_string(self : FlexWrap) -> String {
  match self {
    NoWrap => "nowrap"
    Wrap => "wrap"
    WrapReverse => "wrap-reverse"
  }
}

pub fn JustifyContent::to_string(self : JustifyContent) -> String {
  match self {
    FlexStart => "flex-start"
    FlexEnd => "flex-end"
    Center => "center"
    SpaceBetween => "space-between"
    SpaceAround => "space-around"
    SpaceEvenly => "space-evenly"
  }
}

pub fn AlignItems::to_string(self : AlignItems) -> String {
  match self {
    Stretch => "stretch"
    FlexStart => "flex-start"
    FlexEnd => "flex-end"
    Center => "center"
    Baseline => "baseline"
  }
}

pub fn TextAlign::to_string(self : TextAlign) -> String {
  match self {
    Left => "left"
    Center => "center"
    Right => "right"
    Justify => "justify"
    Start => "start"
    End => "end"
  }
}

pub fn WhiteSpace::to_string(self : WhiteSpace) -> String {
  match self {
    Normal => "normal"
    NoWrap => "nowrap"
    Pre => "pre"
    PreWrap => "pre-wrap"
    PreLine => "pre-line"
  }
}

pub fn TransformStyle::to_string(self : TransformStyle) -> String {
  match self {
    Flat => "flat"
    Preserve3d => "preserve-3d"
  }
}

pub fn BackfaceVisibility::to_string(self : BackfaceVisibility) -> String {
  match self {
    Visible => "visible"
    Hidden => "hidden"
  }
}

pub fn TextTransform::to_string(self : TextTransform) -> String {
  match self {
    None => "none"
    Uppercase => "uppercase"
    Lowercase => "lowercase"
    Capitalize => "capitalize"
  }
}

pub fn TextOverflow::to_string(self : TextOverflow) -> String {
  match self {
    Clip => "clip"
    Ellipsis => "ellipsis"
  }
}

pub fn FontStyle::to_string(self : FontStyle) -> String {
  match self {
    Normal => "normal"
    Italic => "italic"
    Oblique => "oblique"
  }
}

pub fn ObjectFit::to_string(self : ObjectFit) -> String {
  match self {
    Fill => "fill"
    Contain => "contain"
    Cover => "cover"
    None => "none"
    ScaleDown => "scale-down"
  }
}

pub fn ListStyle::to_string(self : ListStyle) -> String {
  match self {
    Auto => "auto"
    None => "none"
    Disc => "disc"
    Circle => "circle"
    Square => "square"
    Decimal => "decimal"
  }
}

pub fn Size::to_string(self : Size) -> String {
  match self {
    Auto => "auto"
    Length(l) => l.to_string()
  }
}

pub fn TextDecoration::to_string(self : TextDecoration) -> String {
  match self {
    Underline => "underline"
    LineThrough => "line-through"
    Overline => "overline"
  }
}
