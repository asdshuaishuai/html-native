// engine/css — 媒体查询（@media）解析与求值
//
// 支持: 逗号 = OR；`and` = AND；`not`（整条查询取反）；`only` 忽略；
// 媒体类型 screen/all/print/speech；特性:
//   width / min-width / max-width / height / min-height / max-height（px/em/rem）
//   orientation: portrait|landscape
//   prefers-color-scheme: dark|light
//   aspect-ratio / min-aspect-ratio / max-aspect-ratio（a/b）
//   hover / pointer 等交互特性：hover/fine/coarse → true，none → false（简化）
// 未知特性求值为 false（安全：不应用规则）。范围语法 `(width >= 600px)` 不支持。
// 嵌套 @media 在解析时合并为 And（见 parser.mbt）。

pub struct Viewport {
  width : Double
  height : Double
  prefers_dark : Bool
}

pub fn Viewport::new(width : Int, height : Int) -> Viewport {
  { width: width.to_double(), height: height.to_double(), prefers_dark: false }
}

pub fn Viewport::with_dark(self : Viewport, dark : Bool) -> Viewport {
  { width: self.width, height: self.height, prefers_dark: dark }
}

pub fn Viewport::with_size(self : Viewport, width : Int, height : Int) -> Viewport {
  { width: width.to_double(), height: height.to_double(), prefers_dark: self.prefers_dark }
}

pub(all) enum MediaValue {
  Len(Double, String) // value, unit
  Num(Double)
  Ratio(Double)
  Ident(String)
}

pub(all) enum MediaCondition {
  Always
  Never
  Feature(String, MediaValue)
  Not(MediaCondition)
  And(MediaCondition, MediaCondition)
  Or(MediaCondition, MediaCondition)
}

fn parse_media_value(s : String) -> MediaValue {
  let t = s.trim().to_owned()
  let lower = t.to_lower()
  // 长度: 数字 + 单位
  let units = ["px", "em", "rem", "vw", "vh"]
  for u in units {
    if lower.has_suffix(u) && lower.length() > u.length() {
      let num = lower[:lower.length() - u.length()].to_owned()
      match parse_num_prefix(num) {
        Some(v) => return Len(v, u)
        None => ()
      }
    }
  }
  // 比例 a/b
  match lower.find("/") {
    Some(k) => {
      let a = lower[:k].to_owned()
      let b = lower[k + 1:].to_owned()
      match (parse_num_prefix(a.trim().to_owned()), parse_num_prefix(b.trim().to_owned())) {
        (Some(av), Some(bv)) => if bv != 0.0 { return Ratio(av / bv) }
        _ => ()
      }
    }
    None => ()
  }
  match parse_num_prefix(lower) {
    Some(v) => Num(v)
    None => Ident(lower)
  }
}

fn parse_num_prefix(s : String) -> Double? {
  let n = s.length()
  let mut i = 0
  if i < n && (s[i].to_int() == 45 || s[i].to_int() == 43) {
    i += 1
  }
  let dstart = i
  let mut has_dot = false
  while i < n {
    let c = s[i].to_int()
    if c >= 48 && c <= 57 {
      i += 1
    } else if c == 46 && !has_dot {
      has_dot = true
      i += 1
    } else {
      break
    }
  }
  if i == dstart || i < n {
    return None
  }
  let d = @string.parse_double(s) catch { _ => return None }
  Some(d)
}

pub fn matches_media(cond : MediaCondition, vp : Viewport) -> Bool {
  match cond {
    Always => true
    Never => false
    Not(c) => !matches_media(c, vp)
    And(a, b) => matches_media(a, vp) && matches_media(b, vp)
    Or(a, b) => matches_media(a, vp) || matches_media(b, vp)
    Feature(name, value) => {
      let feature = name.to_lower()
      match feature {
        "width" => media_len_matches(vp.width, value, 0)
        "min-width" => media_len_matches(vp.width, value, 1)
        "max-width" => media_len_matches(vp.width, value, 2)
        "height" => media_len_matches(vp.height, value, 0)
        "min-height" => media_len_matches(vp.height, value, 1)
        "max-height" => media_len_matches(vp.height, value, 2)
        "orientation" => match value {
          Ident("portrait") => vp.height >= vp.width
          Ident("landscape") => vp.width > vp.height
          _ => false
        }
        "prefers-color-scheme" => match value {
          Ident("dark") => vp.prefers_dark
          Ident("light") => !vp.prefers_dark
          _ => false
        }
        "aspect-ratio" => media_ratio_matches(vp, value, 0)
        "min-aspect-ratio" => media_ratio_matches(vp, value, 1)
        "max-aspect-ratio" => media_ratio_matches(vp, value, 2)
        "hover" | "any-hover" => match value {
          Ident("hover") => true
          _ => false
        }
        "pointer" | "any-pointer" => match value {
          Ident("fine") | Ident("coarse") => true
          _ => false
        }
        _ => false
      }
    }
  }
}

// mode: 0 ==, 1 >=, 2 <=
fn media_len_matches(actual : Double, value : MediaValue, mode : Int) -> Bool {
  match value {
    Len(v, unit) => {
      let px = match unit {
        "px" => v
        "em" | "rem" => v * 16.0
        "vw" => v * 0.01 * 1024.0
        "vh" => v * 0.01 * 768.0
        _ => v
      }
      if mode == 0 {
        (actual - px).abs() < 0.01
      } else if mode == 1 {
        actual >= px - 0.001
      } else {
        actual <= px + 0.001
      }
    }
    Num(v) => {
      if mode == 0 {
        (actual - v).abs() < 0.01
      } else if mode == 1 {
        actual >= v
      } else {
        actual <= v
      }
    }
    _ => false
  }
}

fn media_ratio_matches(vp : Viewport, value : MediaValue, mode : Int) -> Bool {
  let actual = if vp.height > 0.0 { vp.width / vp.height } else { 0.0 }
  let target = match value {
    Ratio(r) => r
    Num(v) => v
    _ => return false
  }
  if mode == 0 {
    (actual - target).abs() < 0.01
  } else if mode == 1 {
    actual >= target - 0.0001
  } else {
    actual <= target + 0.0001
  }
}

// 从 @media 前导 token（不含 @media 与 `{`）构建条件。
pub fn parse_media_condition(tokens : Array[Token]) -> MediaCondition {
  let queries = split_top_commas(tokens)
  let mut result : MediaCondition? = None
  for q in queries {
    let c = parse_media_query(q)
    result = match result {
      Some(prev) => Some(Or(prev, c))
      None => Some(c)
    }
  }
  match result {
    Some(c) => c
    None => Always
  }
}

fn parse_media_query(tokens : Array[Token]) -> MediaCondition {
  let vt = strip_ws(tokens)
  if vt.length() == 0 {
    return Always
  }
  let mut i = 0
  let mut negated = false
  if i < vt.length() {
    match vt[i] {
      Ident("not") => {
        negated = true
        i += 1
      }
      Ident("only") => i += 1
      _ => ()
    }
  }
  let mut cond : MediaCondition = Always
  // 媒体类型
  if i < vt.length() {
    match vt[i] {
      Ident(t) => {
        let lower = t.to_lower()
        if lower != "and" {
          cond = match lower {
            "all" | "screen" => Always
            "print" | "speech" | "tty" | "tv" | "projection" | "handheld" => Never
            _ => Always
          }
          i += 1
        }
      }
      _ => ()
    }
  }
  // and (feature)
  while i < vt.length() {
    match vt[i] {
      Ident("and") => i += 1
      LParen => {
        // 收集到匹配 RParen
        let inner : Array[Token] = []
        let mut depth = 1
        i += 1
        while i < vt.length() && depth > 0 {
          match vt[i] {
            LParen => {
              depth += 1
              inner.push(vt[i])
            }
            RParen => {
              depth -= 1
              if depth > 0 {
                inner.push(vt[i])
              }
            }
            _ => inner.push(vt[i])
          }
          i += 1
        }
        let f = parse_feature(inner)
        cond = match cond {
          Always => f
          Never => Never
          _ => And(cond, f)
        }
      }
      _ => i += 1
    }
  }
  if negated {
    Not(cond)
  } else {
    cond
  }
}

fn parse_feature(inner : Array[Token]) -> MediaCondition {
  // inner 已去空白；形如 [Ident(name), Colon, values...] 或 [Ident(name)]
  if inner.length() == 0 {
    return Never
  }
  let name = match inner[0] {
    Ident(s) => s.to_lower()
    _ => return Never
  }
  // 找 Colon
  let mut colon = -1
  for k in 1..<inner.length() {
    match inner[k] {
      Colon => {
        colon = k
        break
      }
      _ => ()
    }
  }
  if colon < 0 {
    // 布尔特性
    return match name {
      "color" | "hover" | "pointer" => Always
      _ => Never
    }
  }
  let vals : Array[Token] = []
  for k in (colon + 1)..<inner.length() {
    vals.push(inner[k])
  }
  let vs = tokens_to_string(vals).trim().to_owned()
  Feature(name, parse_media_value(vs))
}
