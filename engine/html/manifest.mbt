// engine/html — `<meta name="hn-*">` → 应用清单 Manifest
//
// 字段/缺省对齐 C99 hn_doc_manifest（hn_context.c）:
//   frameless 缺省 true（hn 语义：窗口即画布，hn-frameless="0" 才要系统标题栏）
//   draggable 缺省 true、shadow 缺省 true、transparent 缺省 false、
//   click_through 缺省 false、surface "window"、level "normal"、presence "auto"、
//   reveal "paint"。
//   hn-window 支持 "WxH" 与 "WxH@X,Y"（整数像素；小数不支持）。
//   布尔值：content 为 "false" 或 "0" → false，其余（含空串）→ true（与 C99 一致）。
// `entries` 保留所有 `hn-*` meta 的原始 (name, content)，供扩展字段读取。

pub struct Manifest {
  entries : Array[(String, String)]
  window_width : Int
  window_height : Int
  window_x : Int
  window_y : Int
  has_window : Bool
  title : String?
  theme : String?
  transparent : Bool
  frameless : Bool
  draggable : Bool
  shadow : Bool
  click_through : Bool
  surface : String
  level : String
  spaces : String
  presence : String
  reveal : String
  applet : String?
  lifecycle : String?
}

fn truthy(s : String) -> Bool {
  s != "false" && s != "0"
}

fn parse_int_at(s : String, start : Int) -> (Int, Int)? {
  let n = s.length()
  let mut i = start
  while i < n && (s[i].to_int() == 32 || s[i].to_int() == 9) {
    i += 1
  }
  let mut sign = 1
  if i < n && s[i].to_int() == 45 {
    sign = -1
    i += 1
  } else if i < n && s[i].to_int() == 43 {
    i += 1
  }
  let dstart = i
  let mut v = 0
  while i < n {
    let c = s[i].to_int()
    if c >= 48 && c <= 57 {
      v = v * 10 + (c - 48)
      i += 1
    } else {
      break
    }
  }
  if i == dstart {
    return None
  }
  Some((sign * v, i))
}

fn parse_window_size(s : String) -> (Int, Int, Int, Int, Bool) {
  let mut w = 0
  let mut h = 0
  let mut x = 0
  let mut y = 0
  let n = s.length()
  let mut i = 0
  let wres = parse_int_at(s, i)
  match wres {
    None => return (0, 0, 0, 0, false)
    Some((vw, ni)) => {
      w = vw
      i = ni
    }
  }
  while i < n && (s[i].to_int() == 32 || s[i].to_int() == 9) {
    i += 1
  }
  if i >= n || (s[i].to_int() != 120 && s[i].to_int() != 88) {
    return (0, 0, 0, 0, false)
  }
  i += 1
  match parse_int_at(s, i) {
    None => return (0, 0, 0, 0, false)
    Some((vh, ni)) => {
      h = vh
      i = ni
    }
  }
  while i < n && (s[i].to_int() == 32 || s[i].to_int() == 9) {
    i += 1
  }
  if i < n && s[i].to_int() == 64 {
    i += 1
    match parse_int_at(s, i) {
      Some((vx, ni)) => {
        x = vx
        i = ni
      }
      None => ()
    }
    while i < n && (s[i].to_int() == 32 || s[i].to_int() == 9) {
      i += 1
    }
    if i < n && s[i].to_int() == 44 {
      i += 1
      match parse_int_at(s, i) {
        Some((vy, _)) => y = vy
        None => ()
      }
    }
  }
  (w, h, x, y, true)
}

pub fn Manifest::get(self : Manifest, name : String) -> String? {
  for e in self.entries {
    if e.0 == name {
      return Some(e.1)
    }
  }
  None
}

pub fn manifest(doc : @dom.Document) -> Manifest {
  let entries : Array[(String, String)] = []
  let mut window_width = 0
  let mut window_height = 0
  let mut window_x = 0
  let mut window_y = 0
  let mut has_window = false
  let mut title : String? = None
  let mut theme : String? = None
  let mut transparent = false
  let mut frameless = true
  let mut draggable = true
  let mut shadow = true
  let mut click_through = false
  let mut surface = "window"
  let mut level = "normal"
  let mut spaces = ""
  let mut presence = "auto"
  let mut reveal = "paint"
  let mut applet : String? = None
  let mut lifecycle : String? = None
  for id in doc.elements() {
    if doc.tag(id) == "meta" {
      let name = doc.get_attr(id, "name")
      let content = doc.get_attr(id, "content")
      match (name, content) {
        (Some(nm), Some(ct)) =>
          if nm.has_prefix("hn-") {
            entries.push((nm, ct))
            match nm {
              "hn-window" => {
                let (w, h, x, y, ok) = parse_window_size(ct)
                if ok {
                  window_width = w
                  window_height = h
                  window_x = x
                  window_y = y
                  has_window = true
                } else {
                  // 解析失败：保持未设置（has_window=false）
                  has_window = false
                }
              }
              "hn-title" => title = Some(ct)
              "hn-theme" => theme = Some(ct)
              "hn-transparent" => transparent = truthy(ct)
              "hn-frameless" => frameless = truthy(ct)
              "hn-draggable" => draggable = truthy(ct)
              "hn-shadow" => shadow = truthy(ct)
              "hn-click-through" => click_through = truthy(ct)
              "hn-surface" => {
                if ct.has_prefix("popup") {
                  surface = "popup"
                } else if ct.has_prefix("layer") {
                  surface = "layer"
                } else {
                  surface = "window"
                }
              }
              "hn-level" => {
                if ct == "floating" {
                  level = "floating"
                } else if ct == "desktop" {
                  level = "desktop"
                } else {
                  level = "normal"
                }
              }
              "hn-spaces" => spaces = if ct == "all" { "all" } else { "" }
              "hn-presence" => {
                if ct == "ghost" || ct == "none" {
                  presence = "ghost"
                } else if ct == "app" {
                  presence = "app"
                } else {
                  presence = "auto"
                }
              }
              "hn-reveal" => {
                if ct == "fade" {
                  reveal = "fade"
                } else if ct == "none" {
                  reveal = "none"
                } else {
                  reveal = "paint"
                }
              }
              "hn-applet" => if !ct.is_empty() { applet = Some(ct) }
              "hn-lifecycle" => lifecycle = Some(ct)
              _ => ()
            }
          }
        _ => ()
      }
    }
  }
  {
    entries,
    window_width,
    window_height,
    window_x,
    window_y,
    has_window,
    title,
    theme,
    transparent,
    frameless,
    draggable,
    shadow,
    click_through,
    surface,
    level,
    spaces,
    presence,
    reveal,
    applet,
    lifecycle,
  }
}
