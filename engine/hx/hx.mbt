// engine/hx — M3 hx-* 纯逻辑：触发/目标/swap/表单编码/DOM 片段导入。
// 契约见 docs/phase1-network-agent.md 与 engine/cmd/engine/hx_runtime.mbt。

pub const SWAP_INNER : Int = 0
pub const SWAP_OUTER : Int = 1
pub const SWAP_APPEND : Int = 2
pub const SWAP_PREPEND : Int = 3

pub(all) struct HxCarrier {
  node : Int
  method : String
  url : String
  target : String
  swap : Int
  load : Bool
  click : Bool
  every_ms : Int
  input_event : Bool
  change_event : Bool
  submit_event : Bool
}

pub fn swap_mode(s : String) -> Int {
  match s.trim().to_owned() {
    "outerHTML" | "outerhtml" => SWAP_OUTER
    "append" | "beforeend" => SWAP_APPEND
    "prepend" | "afterbegin" => SWAP_PREPEND
    _ => SWAP_INNER
  }
}

/// 解析 hx-trigger 文本：load / click / every Ns|Nms（空格分隔；未知 token 忽略）。
/// 判断 hx-trigger 文本是否包含指定事件 token（如 "input" / "change"，忽略 delay:xx 等修饰后缀）。
pub fn trig_has_token(trigger : String, token : String) -> Bool {
  let norm = trigger.replace(old=",", new=" ").replace(old="\t", new=" ")
  for raw in norm.split(" ") {
    let s = raw.trim().to_owned()
    if s == token { return true }
  }
  false
}

pub fn parse_trigger(trigger : String) -> (Bool, Bool, Int) {
  let t = trigger.trim()
  if t == "" {
    return (false, true, 0)
  }
  let mut load = false
  let mut click = false
  let mut every = 0
  let norm = t.replace(old=",", new=" ").replace(old="\t", new=" ")
  let toks : Array[String] = []
  for tv in norm.split(" ") {
    let s = tv.to_owned()
    if s != "" {
      toks.push(s)
    }
  }
  let mut i = 0
  while i < toks.length() {
    let tk = toks[i].trim().to_owned()
    if tk == "load" {
      load = true
    } else if tk == "click" || tk == "change" || tk == "input" {
      if tk == "click" {
        click = true
      }
    } else if tk == "every" {
      i += 1
      if i < toks.length() {
        let spec = toks[i].trim().to_owned()
        if spec.ends_with("ms") {
          let n = parse_int_prefix(spec[0:spec.length() - 2].to_owned())
          every = n
        } else if spec.ends_with("s") {
          let n = parse_int_prefix(spec[0:spec.length() - 1].to_owned())
          every = n * 1000
        } else {
          // 无单位按秒（C99 strtod 口径的整数简化）
          every = parse_int_prefix(spec) * 1000
        }
      }
    } else if tk.starts_with("every") && tk.length() > 5 {
      // 容错：every1s
      let spec = tk[5:].to_owned()
      if spec.ends_with("ms") {
        every = parse_int_prefix(spec[0:spec.length() - 2].to_owned())
      } else if spec.ends_with("s") {
        every = parse_int_prefix(spec[0:spec.length() - 1].to_owned()) * 1000
      }
    }
    i += 1
  }
  if every > 0 {
    if every < 50 {
      every = 50
    }
    if every > 3600000 {
      every = 3600000
    }
  }
  (load, click, every)
}

fn parse_int_prefix(s : String) -> Int {
  let mut n = 0
  let mut any = false
  for ch in s {
    let c = ch.to_int()
    if c >= 48 && c <= 57 {
      n = n * 10 + (c - 48)
      any = true
    } else {
      break
    }
  }
  if any { n } else { 0 }
}

pub fn scan(doc : @dom.Document) -> Array[HxCarrier] {
  let out : Array[HxCarrier] = []
  for id in doc.elements() {
    if !doc.is_attached(id) {
      continue
    }
    let mut post = false
    let mut url = ""
    match doc.get_attr(id, "hx-post") {
      Some(v) => if v != "" {
        post = true
        url = v
      }
      None => ()
    }
    if !post {
      match doc.get_attr(id, "hx-get") {
        Some(v) => if v != "" { url = v }
        None => ()
      }
    }
    if url == "" {
      continue
    }
    let target = match doc.get_attr(id, "hx-target") { Some(v) => v; None => "" }
    let swap = match doc.get_attr(id, "hx-swap") { Some(v) => swap_mode(v); None => SWAP_INNER }
    let trig = match doc.get_attr(id, "hx-trigger") { Some(v) => v; None => "" }
    let (load0, click0, every) = parse_trigger(trig)
    let tag_l = doc.tag(id)
    // htmx 默认触发器规范：未显式声明 hx-trigger 时，<form> 默认 submit，input/select/textarea 默认 change，其余默认 click。
    let def_is_form = trig == "" && tag_l == "form"
    let def_is_field = trig == "" && (tag_l == "input" || tag_l == "select" || tag_l == "textarea")
    let click = if def_is_form || def_is_field { false } else { click0 }
    out.push({
      node: id,
      method: if post { "POST" } else { "GET" },
      url,
      target,
      swap,
      load: load0,
      click,
      every_ms: every,
      input_event: trig_has_token(trig, "input"),
      change_event: if def_is_field { true } else { trig_has_token(trig, "change") },
      submit_event: if def_is_form { true } else { trig_has_token(trig, "submit") },
    })
  }
  out
}

pub fn find_carrier(doc : @dom.Document, node : Int) -> Int {
  let mut cur = node
  while cur >= 0 {
    if doc.is_element(cur) {
      let has_post = match doc.get_attr(cur, "hx-post") { Some(v) => v != ""; None => false }
      let has_get = match doc.get_attr(cur, "hx-get") { Some(v) => v != ""; None => false }
      if has_post || has_get {
        return cur
      }
    }
    cur = doc.parent(cur)
  }
  -1
}

pub fn resolve_target(doc : @dom.Document, carrier : Int, target : String) -> Int {
  let t = target.trim().to_owned()
  if t == "" || t == "this" {
    if carrier >= 0 {
      match doc.get_attr(carrier, "id") {
        Some(v) => if v != "" { return carrier }
        None => ()
      }
    }
    return -1
  }
  let id = if t.starts_with("#") { t[1:].to_owned() } else { t }
  if id == "" {
    return -1
  }
  for n in doc.elements() {
    if doc.is_attached(n) {
      match doc.get_attr(n, "id") {
        Some(v) => if v == id {
          return n
        }
        None => ()
      }
    }
  }
  -1
}

pub fn url_encode(s : String) -> String {
  let b = @utf8.encode(s)
  let sb = StringBuilder()
  for i = 0; i < b.length(); i = i + 1 {
    let c = b[i].to_int() & 0xFF
    let keep = (c >= 65 && c <= 90) || (c >= 97 && c <= 122) || (c >= 48 && c <= 57) || c == 45 || c == 95 || c == 46 || c == 126
    if keep {
      sb.write_char(c.unsafe_to_char())
    } else {
      let hex = "0123456789ABCDEF"
      sb.write_char('%')
      sb.write_char(hex[(c >> 4) & 15].to_int().unsafe_to_char())
      sb.write_char(hex[c & 15].to_int().unsafe_to_char())
    }
  }
  sb.to_string()
}

pub fn url_decode(s : String) -> String {
  let out : Array[Byte] = []
  let b = @utf8.encode(s)
  let mut i = 0
  while i < b.length() {
    let c = b[i].to_int() & 0xFF
    if c == 37 && i + 2 < b.length() {
      let h1 = hexval(b[i + 1].to_int() & 0xFF)
      let h2 = hexval(b[i + 2].to_int() & 0xFF)
      if h1 >= 0 && h2 >= 0 {
        out.push((h1 * 16 + h2).to_byte())
        i += 3
        continue
      }
    }
    if c == 43 {
      out.push(b' ')
    } else {
      out.push(b[i])
    }
    i += 1
  }
  let arr : FixedArray[Byte] = FixedArray::make(out.length(), 0)
  for k = 0; k < out.length(); k = k + 1 {
    arr[k] = out[k]
  }
  @utf8.decode_lossy(Bytes::from_array(arr))
}

fn hexval(c : Int) -> Int {
  if c >= 48 && c <= 57 {
    c - 48
  } else if c >= 65 && c <= 70 {
    c - 55
  } else if c >= 97 && c <= 102 {
    c - 87
  } else {
    -1
  }
}

pub fn join_query(url : String, form : String) -> String {
  let f = form.trim().to_owned()
  if f == "" {
    return url
  }
  if url.contains("?") {
    if url.ends_with("?") || url.ends_with("&") {
      url + f
    } else {
      url + "&" + f
    }
  } else {
    url + "?" + f
  }
}

fn form_walk(doc : @dom.Document, node : Int, parts : Array[String]) -> Unit {
  if doc.is_element(node) {
    let tag = doc.tag(node)
    let name = match doc.get_attr(node, "name") { Some(v) => v; None => "" }
    if name != "" && !doc.has_attr(node, "disabled") {
      if tag == "input" {
        let ty = match doc.get_attr(node, "type") { Some(v) => v.to_lower(); None => "text" }
        let ok = if ty == "checkbox" || ty == "radio" {
          doc.has_attr(node, "checked")
        } else {
          ty != "submit" && ty != "button" && ty != "reset" && ty != "file" && ty != "image"
        }
        if ok {
          let mut value = match doc.get_attr(node, "value") { Some(v) => v; None => "" }
          if (ty == "checkbox" || ty == "radio") && value == "" && !doc.has_attr(node, "value") {
            value = "on"
          }
          parts.push(url_encode(name) + "=" + url_encode(value))
        }
      } else if tag == "textarea" {
        let txt = doc.text_content(node)
        let value = if txt != "" {
          txt
        } else {
          match doc.get_attr(node, "value") { Some(v) => v; None => "" }
        }
        parts.push(url_encode(name) + "=" + url_encode(value))
      } else if tag == "select" {
        let mut chosen = -1
        let mut first = -1
        for k in doc.children(node) {
          if doc.is_element(k) && doc.tag(k) == "option" {
            if first < 0 { first = k }
            if doc.has_attr(k, "selected") { chosen = k; break }
          }
        }
        let opt = if chosen >= 0 { chosen } else { first }
        if opt >= 0 {
          let value = match doc.get_attr(opt, "value") {
            Some(v) => v
            None => doc.text_content(opt)
          }
          parts.push(url_encode(name) + "=" + url_encode(value))
        }
      }
    }
  }
  for k in doc.children(node) {
    form_walk(doc, k, parts)
  }
}

/// 收集指定根节点子树内的表单字段（htmx `<form>` 提交作用域）。
pub fn form_encode_from(doc : @dom.Document, root : Int) -> String {
  let parts : Array[String] = []
  if root >= 0 { form_walk(doc, root, parts) }
  parts.join("&")
}

pub fn find_form_ancestor(doc : @dom.Document, node : Int) -> Int {
  let mut cur = node
  while cur >= 0 && doc.is_element(cur) {
    if doc.tag(cur) == "form" { return cur }
    cur = doc.parent(cur)
  }
  -1
}

/// 收集文档内所有 input/textarea（树序；C99 口径：整文档表单值；name=value&...）。
pub fn form_encode(doc : @dom.Document) -> String {
  let parts : Array[String] = []
  if doc.body >= 0 {
    form_walk(doc, doc.body, parts)
  }
  let sb = StringBuilder()
  let mut i = 0
  while i < parts.length() {
    if i > 0 {
      sb.write_char('&')
    }
    sb.write_string(parts[i])
    i += 1
  }
  sb.to_string()
}

fn import_children_before(doc : @dom.Document, parent : Int, src : @dom.Document, src_parent : Int, before : Int) -> Unit {
  for k in src.children(src_parent) {
    if src.is_element(k) {
      let nid = doc.create_element(src.tag(k), [])
      for (an, av) in src.attrs(k) {
        doc.set_attr(nid, an, av)
      }
      if before >= 0 {
        doc.insert_before(parent, nid, before)
      } else {
        doc.append_child(parent, nid)
      }
      import_children_before(doc, nid, src, k, -1)
    } else if src.is_text(k) {
      let t = src.text_content(k)
      if t != "" {
        let tid = doc.create_text(t)
        if before >= 0 {
          doc.insert_before(parent, tid, before)
        } else {
          doc.append_child(parent, tid)
        }
      }
    }
  }
}

fn import_children(doc : @dom.Document, parent : Int, src : @dom.Document, src_parent : Int) -> Unit {
  import_children_before(doc, parent, src, src_parent, -1)
}

fn detach_children(doc : @dom.Document, node : Int) -> Unit {
  for k in doc.children(node) {
    doc.remove_subtree(k)
  }
}

/// 把响应片段换入目标：INNER/APPEND/PREPEND/OUTER（OUTER 用 detach+append 保持兄弟顺序）。
pub fn apply_swap(doc : @dom.Document, target : Int, mode : Int, fragment_html : String) -> Bool {
  if target < 0 || !doc.is_element(target) {
    return false
  }
  let src = @html.parse(fragment_html)
  let src_body = src.body
  if mode == SWAP_INNER {
    detach_children(doc, target)
    import_children(doc, target, src, src_body)
    true
  } else if mode == SWAP_APPEND {
    import_children(doc, target, src, src_body)
    true
  } else if mode == SWAP_PREPEND {
    let first = doc.first_child(target)
    import_children_before(doc, target, src, src_body, first)
    true
  } else {
    // OUTER：替换 target 为片段（插在 target 原位置，后续兄弟顺序保持）。
    let parent = doc.parent(target)
    if parent < 0 {
      return false
    }
    let after = doc.next_sibling(target)
    doc.remove_subtree(target)
    import_children_before(doc, parent, src, src_body, after)
    true
  }
}


/// 极简 JSON object 解析（hx-vals / hx-headers）：字符串/数字/布尔/空对象；返回保序键值对。
pub fn parse_json_object(src : String) -> Array[(String, String)]? {
  let s = src.trim().to_owned()
  if s.length() < 2 || s[0] != '{' {
    return None
  }
  let out : Array[(String, String)] = []
  let mut i = 1
  let n = s.length()
  fn skip_ws(s : String, i : Int) -> Int {
    let mut j = i
    while j < s.length() {
      let c = s[j].to_int()
      if c == 32 || c == 9 || c == 10 || c == 13 { j += 1 } else { break }
    }
    j
  }
  fn read_str(s : String, i : Int) -> (String, Int)? {
    if i >= s.length() || s[i] != '"' {
      return None
    }
    let sb = StringBuilder()
    let mut j = i + 1
    while j < s.length() {
      let ch = s[j]
      let c = ch.to_int()
      if c == 34 {
        return Some((sb.to_string(), j + 1))
      }
      if c == 92 && j + 1 < s.length() {
        let e = s[j + 1]
        let ec = e.to_int()
        if ec == 110 { sb.write_char('\n') }
        else if ec == 114 { sb.write_char('\r') }
        else if ec == 116 { sb.write_char('\t') }
        else { sb.write_char(e.to_int().unsafe_to_char()) }
        j += 2
        continue
      }
      sb.write_char(ch.to_int().unsafe_to_char())
      j += 1
    }
    None
  }
  while i < n {
    i = skip_ws(s, i)
    if i >= n || s[i] == '}' {
      return Some(out)
    }
    if s[i] == ',' {
      i += 1
      continue
    }
    match read_str(s, i) {
      Some((k, ni)) => {
        i = skip_ws(s, ni)
        if i >= n || s[i] != ':' {
          return None
        }
        i = skip_ws(s, i + 1)
        if i >= n {
          return None
        }
        let mut v = ""
        if s[i] == '"' {
          match read_str(s, i) {
            Some((vv, vi)) => { v = vv; i = vi }
            None => return None
          }
        } else {
          let start = i
          while i < n {
            let c = s[i].to_int()
            if c == 44 || c == 125 { break }
            i += 1
          }
          v = s[start:i].trim().to_owned()
        }
        out.push((k, v))
      }
      None => return None
    }
  }
  None
}

/// 沿命中链向上查找绑定了指定 input/change 触发的 hx 载体。
pub fn find_event_carrier(doc : @dom.Document, node : Int, kind : String) -> Int {
  let mut cur = node
  while cur >= 0 {
    if doc.is_element(cur) {
      let has_url = (match doc.get_attr(cur, "hx-get") { Some(v) => v != ""; None => false }) ||
        (match doc.get_attr(cur, "hx-post") { Some(v) => v != ""; None => false })
      if has_url {
        let tag_c = doc.tag(cur)
        let def_t = if tag_c == "input" || tag_c == "select" || tag_c == "textarea" { "change" } else if tag_c == "form" { "submit" } else { "click" }
        let trig = match doc.get_attr(cur, "hx-trigger") { Some(v) => v; None => def_t }
        if trig_has_token(trig, kind) { return cur }
      }
    }
    cur = doc.parent(cur)
  }
  -1
}

/// 是否为提交按钮（沿祖先找 button[type=submit] 或无 type 的 button，或 input[type=submit]）。
pub fn is_submit_button(doc : @dom.Document, node : Int) -> Bool {
  let mut cur = node
  while cur >= 0 && doc.is_element(cur) {
    let t = doc.tag(cur)
    if t == "button" {
      let ty = match doc.get_attr(cur, "type") { Some(v) => v.trim().to_lower().to_owned(); None => "submit".to_string() }
      return ty == "submit" || ty == ""
    }
    if t == "input" {
      let ty = match doc.get_attr(cur, "type") { Some(v) => v.trim().to_lower().to_owned(); None => "text".to_string() }
      return ty == "submit"
    }
    cur = doc.parent(cur)
  }
  false
}

pub fn find_submit_button(doc : @dom.Document, node : Int) -> Int {
  let mut cur = node
  while cur >= 0 && doc.is_element(cur) {
    let t = doc.tag(cur)
    if t == "button" {
      let ty = match doc.get_attr(cur, "type") { Some(v) => v.trim().to_lower().to_owned(); None => "submit".to_string() }
      return if ty == "submit" || ty == "" { cur } else { -1 }
    }
    if t == "input" {
      let ty = match doc.get_attr(cur, "type") { Some(v) => v.trim().to_lower().to_owned(); None => "text".to_string() }
      return if ty == "submit" { cur } else { -1 }
    }
    cur = doc.parent(cur)
  }
  -1
}
