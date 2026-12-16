// engine/html — HTML 超集 tokenizer（WHATWG 常见状态子集 + hn 容错）
//
// 支持:
//   * doctype（name / PUBLIC / SYSTEM，宽松跳过其余内容）
//   * 注释 `<!-- ... -->`；未闭合注释吃满到 EOF 并诊断
//   * 开始标签 / 结束标签 / 属性（双引号/单引号/无引号/布尔），属性名小写；
//     重复属性保留第一个（HTML5 规则）并诊断
//   * 字符引用：数字十进制/十六进制（允许缺分号）、常用命名实体（见 entities.mbt）
//   * raw text / RCDATA：style、script、xmp、iframe、noembed、noframes、plaintext
//     原样；textarea、title 解码实体；均到匹配的 `</tag` 结束（大小写不敏感）
//   * `</>`、`<!...>`、`<?...`、`</非字母` 走"伪注释"容错（不中断）
//
// 有意不做（v1，见 engine/PARSER.md 支持矩阵）: 完整 WHATWG 状态机、CDATA、
// 属性值里的 `&` 边界细节、脚本转义状态、foreign content (SVG/MathML)。

pub enum Token {
  StartTag(name~ : String, attrs~ : Array[@dom.Attr], self_closing~ : Bool)
  EndTag(name~ : String)
  Text(text~ : String)
  Comment(data~ : String)
  Doctype(name~ : String, public_id~ : String?, system_id~ : String?)
  Eof
}

pub fn Token::to_string(self : Token) -> String {
  match self {
    StartTag(name~, attrs~, self_closing~) => {
      let sb = StringBuilder()
      sb.write_string("StartTag(")
      sb.write_string(name)
      for a in attrs {
        sb.write_string(" ")
        sb.write_string(a.name)
        if !a.value.is_empty() {
          sb.write_string("=\"")
          sb.write_string(a.value)
          sb.write_string("\"")
        }
      }
      if self_closing {
        sb.write_string(" /")
      }
      sb.write_string(")")
      sb.to_string()
    }
    EndTag(name~) => "EndTag(" + name + ")"
    Text(text~) => "Text(" + text + ")"
    Comment(data~) => "Comment(" + data + ")"
    Doctype(name~, public_id~, system_id~) => {
      let sb = StringBuilder()
      sb.write_string("Doctype(")
      sb.write_string(name)
      match public_id {
        Some(p) => {
          sb.write_string(" public=\"")
          sb.write_string(p)
          sb.write_string("\"")
        }
        None => ()
      }
      match system_id {
        Some(s) => {
          sb.write_string(" system=\"")
          sb.write_string(s)
          sb.write_string("\"")
        }
        None => ()
      }
      sb.write_string(")")
      sb.to_string()
    }
    Eof => "Eof"
  }
}

fn is_ascii_alpha(c : Int) -> Bool {
  (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
}

fn is_ascii_alnum(c : Int) -> Bool {
  is_ascii_alpha(c) || (c >= 48 && c <= 57)
}

fn is_ws_cu(c : Int) -> Bool {
  c == 32 || c == 9 || c == 10 || c == 13 || c == 12
}

fn lower_cu(c : Int) -> Int {
  if c >= 65 && c <= 90 {
    c + 32
  } else {
    c
  }
}

pub fn ascii_lower(s : String) -> String {
  let n = s.length()
  let mut need = false
  for i in 0..<n {
    let c = s[i].to_int()
    if c >= 65 && c <= 90 {
      need = true
      break
    }
  }
  if !need {
    return s
  }
  let sb = StringBuilder()
  let mut start = 0
  for i in 0..<n {
    let c = s[i].to_int()
    if c >= 65 && c <= 90 {
      if i > start {
        sb.write_substring(s, start, i - start)
      }
      sb.write_char((c + 32).unsafe_to_char())
      start = i + 1
    }
  }
  if start < n {
    sb.write_substring(s, start, n - start)
  }
  sb.to_string()
}

fn is_raw_text_tag(tag : String) -> Bool {
  match tag {
    "style" | "script" | "xmp" | "iframe" | "noembed" | "noframes" | "plaintext" =>
      true
    _ => false
  }
}

fn is_rcdata_tag(tag : String) -> Bool {
  tag == "title" || tag == "textarea"
}

fn find_sub(s : String, from : Int, needle : String) -> Int {
  let n = s.length()
  let m = needle.length()
  if m == 0 || from + m > n {
    return -1
  }
  let mut i = from
  while i + m <= n {
    let mut k = 0
    let mut ok = true
    while k < m {
      if s[i + k] != needle[k] {
        ok = false
        break
      }
      k += 1
    }
    if ok {
      return i
    }
    i += 1
  }
  -1
}

fn starts_with_ci(s : String, pos : Int, lit : String) -> Bool {
  let n = s.length()
  let m = lit.length()
  if pos + m > n {
    return false
  }
  let mut k = 0
  while k < m {
    if lower_cu(s[pos + k].to_int()) != lit[k].to_int() {
      return false
    }
    k += 1
  }
  true
}

fn codepoint_to_string(cp : Int) -> String {
  let mut c = cp
  if c == 0 || c > 0x10FFFF || (c >= 0xD800 && c <= 0xDFFF) {
    c = 0xFFFD
  }
  c.unsafe_to_char().to_string()
}

// 解码 [start, end) 内的字符引用；无 `&` 时零拷贝切片。
pub fn decode_entities_range(s : String, start : Int, end : Int) -> String {
  let mut has_amp = false
  for i in start..<end {
    if s[i].to_int() == 38 {
      has_amp = true
      break
    }
  }
  if !has_amp {
    return s[start:end].to_owned()
  }
  let sb = StringBuilder()
  let mut i = start
  while i < end {
    let c = s[i].to_int()
    if c != 38 {
      sb.write_char(s[i].unsafe_to_char())
      i += 1
      continue
    }
    match try_entity(s, i, end) {
      Some((consumed, repl)) => {
        sb.write_string(repl)
        i += consumed
      }
      None => {
        sb.write_char('&')
        i += 1
      }
    }
  }
  sb.to_string()
}

fn try_entity(s : String, amp : Int, end : Int) -> (Int, String)? {
  let mut i = amp + 1
  if i >= end {
    return None
  }
  let c0 = s[i].to_int()
  if c0 == 35 {
    // 数字实体
    i += 1
    if i >= end {
      return None
    }
    let mut hex = false
    if s[i].to_int() == 120 || s[i].to_int() == 88 {
      hex = true
      i += 1
    }
    let dstart = i
    let mut cp = 0
    let mut overflow = false
    while i < end {
      let c = s[i].to_int()
      let d = if c >= 48 && c <= 57 {
        c - 48
      } else if hex && c >= 97 && c <= 102 {
        c - 87
      } else if hex && c >= 65 && c <= 70 {
        c - 55
      } else {
        -1
      }
      if d < 0 {
        break
      }
      if cp > 0x10FFFF {
        overflow = true
      } else {
        cp = cp * (if hex { 16 } else { 10 }) + d
      }
      i += 1
    }
    if i == dstart {
      return None
    }
    if i < end && s[i].to_int() == 59 {
      i += 1
    }
    let out = if overflow { "\u{FFFD}" } else { codepoint_to_string(cp) }
    Some((i - amp, out))
  } else {
    // 命名实体
    let nstart = i
    let mut j = i
    while j < end && j - nstart < 32 && is_ascii_alnum(s[j].to_int()) {
      j += 1
    }
    if j == nstart {
      return None
    }
    let name = s[nstart:j].to_owned()
    if j < end && s[j].to_int() == 59 {
      match named_entity(name) {
        Some(rep) => Some((j + 1 - amp, rep))
        None => None
      }
    } else {
      match named_entity_legacy(name) {
        Some(rep) => Some((j - amp, rep))
        None => None
      }
    }
  }
}

priv struct Tokenizer {
  src : String
  len : Int
  mut pos : Int
  mut raw_tag : String
  mut raw_rcdata : Bool
  diags : Array[Diagnostic]
}

fn Tokenizer::new(src : String) -> Tokenizer {
  {
    src,
    len: src.length(),
    pos: 0,
    raw_tag: "",
    raw_rcdata: false,
    diags: [],
  }
}

fn Tokenizer::diag(self : Tokenizer, code : String, message : String, offset : Int) -> Unit {
  self.diags.push(Diagnostic::new(code, message, offset))
}

fn Tokenizer::cu(self : Tokenizer, i : Int) -> Int {
  if i >= 0 && i < self.len {
    self.src[i].to_int()
  } else {
    -1
  }
}

// 查找 raw 元素对应的 `</tag` 结束标签起始位置（大小写不敏感），-1 = 无。
fn Tokenizer::find_raw_end(self : Tokenizer, tag : String, from : Int) -> Int {
  let n = tag.length()
  let mut i = from
  while i + 2 + n <= self.len {
    if self.cu(i) == 60 && self.cu(i + 1) == 47 {
      let mut k = 0
      let mut ok = true
      while k < n {
        if lower_cu(self.cu(i + 2 + k)) != tag[k].to_int() {
          ok = false
          break
        }
        k += 1
      }
      if ok {
        let after = if i + 2 + n < self.len { self.cu(i + 2 + n) } else { 62 }
        if after == 62 || after == 47 || is_ws_cu(after) {
          return i
        }
      }
    }
    i += 1
  }
  -1
}

fn Tokenizer::skip_ws(self : Tokenizer) -> Unit {
  while self.pos < self.len && is_ws_cu(self.cu(self.pos)) {
    self.pos += 1
  }
}

fn Tokenizer::read_quoted(self : Tokenizer) -> String? {
  if self.pos >= self.len {
    return None
  }
  let q = self.cu(self.pos)
  if q != 34 && q != 39 {
    return None
  }
  self.pos += 1
  let start = self.pos
  while self.pos < self.len && self.cu(self.pos) != q {
    self.pos += 1
  }
  let end = self.pos
  if self.pos < self.len {
    self.pos += 1
  }
  Some(self.src[start:end].to_owned())
}

fn Tokenizer::parse_comment(self : Tokenizer) -> Token {
  let start = self.pos
  self.pos += 4
  let close = find_sub(self.src, self.pos, "-->")
  if close < 0 {
    let data = self.src[self.pos:].to_owned()
    self.pos = self.len
    self.diag("unterminated_comment", "comment reaches EOF without -->", start)
    Comment(data=data)
  } else {
    let data = self.src[self.pos:close].to_owned()
    self.pos = close + 3
    Comment(data=data)
  }
}

fn Tokenizer::parse_doctype(self : Tokenizer) -> Token {
  let start = self.pos
  // consume "<!doctype" (9 chars)
  self.pos = start + 9
  self.skip_ws()
  let nstart = self.pos
  while self.pos < self.len {
    let c = self.cu(self.pos)
    if is_ws_cu(c) || c == 62 {
      break
    }
    self.pos += 1
  }
  let name = ascii_lower(self.src[nstart:self.pos].to_owned())
  let mut public_id : String? = None
  let mut system_id : String? = None
  while self.pos < self.len {
    self.skip_ws()
    if self.pos >= self.len {
      break
    }
    let c = self.cu(self.pos)
    if c == 62 {
      self.pos += 1
      break
    }
    if starts_with_ci(self.src, self.pos, "public") &&
      (self.pos + 6 >= self.len || is_ws_cu(self.cu(self.pos + 6)) || self.cu(self.pos + 6) == 34 || self.cu(self.pos + 6) == 39) {
      self.pos += 6
      self.skip_ws()
      match self.read_quoted() {
        Some(v) => public_id = Some(v)
        None => ()
      }
    } else if starts_with_ci(self.src, self.pos, "system") &&
      (self.pos + 6 >= self.len || is_ws_cu(self.cu(self.pos + 6)) || self.cu(self.pos + 6) == 34 || self.cu(self.pos + 6) == 39) {
      self.pos += 6
      self.skip_ws()
      match self.read_quoted() {
        Some(v) => system_id = Some(v)
        None => ()
      }
    } else {
      // 未知内容跳过（直到下一个引号或 '>'）
      if c == 34 || c == 39 {
        let _ = self.read_quoted()
      } else {
        self.pos += 1
      }
    }
  }
  Doctype(name=name, public_id=public_id, system_id=system_id)
}

fn Tokenizer::parse_bogus_comment(self : Tokenizer, start : Int) -> Token {
  // start 指向 '<'；跳过 '<' 与第二个字符，扫到 '>'
  self.pos = start + 2
  while self.pos < self.len && self.cu(self.pos) != 62 {
    self.pos += 1
  }
  let data = self.src[start + 2:self.pos].to_owned()
  if self.pos < self.len {
    self.pos += 1
  }
  self.diag("bogus_comment", "unexpected markup declaration treated as comment", start)
  Comment(data=data)
}

fn Tokenizer::parse_end_tag(self : Tokenizer) -> Token {
  let start = self.pos
  self.pos += 2
  let nstart = self.pos
  while self.pos < self.len {
    let c = self.cu(self.pos)
    if is_ws_cu(c) || c == 62 || c == 47 {
      break
    }
    self.pos += 1
  }
  let name = ascii_lower(self.src[nstart:self.pos].to_owned())
  if name.is_empty() {
    // `</>` 或 `</ ...>`：跳过到 '>'，忽略
    while self.pos < self.len && self.cu(self.pos) != 62 {
      self.pos += 1
    }
    if self.pos < self.len {
      self.pos += 1
    }
    self.diag("stray_end_tag", "empty end tag ignored", start)
    return EndTag(name="")
  }
  // 结束标签尾部（空格/属性）宽松跳过到 '>'
  while self.pos < self.len && self.cu(self.pos) != 62 {
    self.pos += 1
  }
  if self.pos < self.len {
    self.pos += 1
  } else {
    self.diag("unterminated_end_tag", "end tag reaches EOF without >", start)
  }
  EndTag(name=name)
}

fn Tokenizer::parse_start_tag(self : Tokenizer) -> Token {
  let start = self.pos
  self.pos += 1 // '<'
  let nstart = self.pos
  while self.pos < self.len {
    let c = self.cu(self.pos)
    if is_ws_cu(c) || c == 62 || c == 47 {
      break
    }
    self.pos += 1
  }
  let name = ascii_lower(self.src[nstart:self.pos].to_owned())
  let attrs : Array[@dom.Attr] = []
  let mut self_closing = false
  while self.pos < self.len {
    // before attribute name
    while self.pos < self.len && is_ws_cu(self.cu(self.pos)) {
      self.pos += 1
    }
    if self.pos >= self.len {
      break
    }
    let c = self.cu(self.pos)
    if c == 62 {
      self.pos += 1
      break
    }
    if c == 47 {
      if self.pos + 1 < self.len && self.cu(self.pos + 1) == 62 {
        self_closing = true
        self.pos += 2
        break
      }
      // '/' 后被空白或其它：当作分隔符
      self.pos += 1
      continue
    }
    if c == 61 {
      // 属性名前的孤立 '='
      self.pos += 1
      continue
    }
    // 属性名
    let astart = self.pos
    while self.pos < self.len {
      let cc = self.cu(self.pos)
      if is_ws_cu(cc) || cc == 61 || cc == 62 || cc == 47 {
        break
      }
      self.pos += 1
    }
    let aname = ascii_lower(self.src[astart:self.pos].to_owned())
    if aname.is_empty() {
      self.pos += 1
      continue
    }
    // 可选的 = value
    self.skip_ws()
    let mut avalue = ""
    if self.pos < self.len && self.cu(self.pos) == 61 {
      self.pos += 1
      self.skip_ws()
      if self.pos < self.len {
        let q = self.cu(self.pos)
        if q == 34 || q == 39 {
          self.pos += 1
          let vstart = self.pos
          while self.pos < self.len && self.cu(self.pos) != q {
            self.pos += 1
          }
          let vend = self.pos
          if self.pos < self.len {
            self.pos += 1
          } else {
            self.diag(
              "unterminated_attr",
              "quoted attribute value reaches EOF: " + aname,
              astart,
            )
          }
          avalue = decode_entities_range(self.src, vstart, vend)
        } else {
          let vstart = self.pos
          while self.pos < self.len {
            let vc = self.cu(self.pos)
            if is_ws_cu(vc) || vc == 62 {
              break
            }
            self.pos += 1
          }
          avalue = decode_entities_range(self.src, vstart, self.pos)
        }
      }
    }
    // 重复属性：保留第一个（HTML5）
    let mut dup = false
    for existing in attrs {
      if existing.name == aname {
        dup = true
        break
      }
    }
    if dup {
      self.diag("duplicate_attr", "duplicate attribute ignored: " + aname, astart)
    } else {
      attrs.push(@dom.attr(aname, avalue))
    }
  }
  if self.pos >= self.len && !self_closing {
    // 到达 EOF 但没遇到 '>'：仍然产出标签（容错）
    if self.cu(self.pos - 1) != 62 {
      self.diag("unterminated_start_tag", "start tag reaches EOF without >: " + name, start)
    }
  }
  if is_raw_text_tag(name) || is_rcdata_tag(name) {
    self.raw_tag = name
    self.raw_rcdata = is_rcdata_tag(name)
  }
  StartTag(name=name, attrs=attrs, self_closing=self_closing)
}

fn Tokenizer::next(self : Tokenizer) -> Token {
  while true {
    // raw text / RCDATA 模式
    if !self.raw_tag.is_empty() {
      let tag = self.raw_tag
      let from = self.pos
      let endpos = self.find_raw_end(tag, from)
      if endpos < 0 {
        let text = if self.raw_rcdata {
          decode_entities_range(self.src, from, self.len)
        } else {
          self.src[from:].to_owned()
        }
        self.pos = self.len
        self.raw_tag = ""
        self.raw_rcdata = false
        if !text.is_empty() {
          return Text(text=text)
        }
        return Eof
      }
      if endpos > from {
        let text = if self.raw_rcdata {
          decode_entities_range(self.src, from, endpos)
        } else {
          self.src[from:endpos].to_owned()
        }
        self.pos = endpos
        return Text(text=text)
      }
      // endpos == from: 交出结束标签
      self.raw_tag = ""
      self.raw_rcdata = false
    }
    if self.pos >= self.len {
      return Eof
    }
    let c = self.cu(self.pos)
    if c != 60 {
      // 文本段，直到下一个 '<'
      let start = self.pos
      while self.pos < self.len && self.cu(self.pos) != 60 {
        self.pos += 1
      }
      let text = decode_entities_range(self.src, start, self.pos)
      return Text(text=text)
    }
    // c == '<'
    let start = self.pos
    if self.pos + 1 >= self.len {
      self.pos += 1
      return Text(text="<")
    }
    let n1 = self.cu(self.pos + 1)
    if n1 == 33 {
      // '!'
      if self.pos + 3 < self.len &&
        self.cu(self.pos + 2) == 45 &&
        self.cu(self.pos + 3) == 45 {
        return self.parse_comment()
      }
      if starts_with_ci(self.src, self.pos, "<!doctype") &&
        (self.pos + 9 >= self.len || is_ws_cu(self.cu(self.pos + 9)) || self.cu(self.pos + 9) == 62) {
        return self.parse_doctype()
      }
      return self.parse_bogus_comment(start)
    }
    if n1 == 63 {
      // '?'
      return self.parse_bogus_comment(start)
    }
    if n1 == 47 {
      // '/'
      if self.pos + 2 < self.len && is_ascii_alpha(self.cu(self.pos + 2)) {
        return self.parse_end_tag()
      }
      if self.pos + 2 < self.len && self.cu(self.pos + 2) == 62 {
        // `</>`
        return self.parse_end_tag()
      }
      return self.parse_bogus_comment(start)
    }
    if is_ascii_alpha(n1) {
      return self.parse_start_tag()
    }
    // 其它 '<'（如 `a < b`、`<3`）：按字面文本
    self.pos += 1
    return Text(text="<")
  }
  Eof
}

pub fn tokenize(source : String) -> Array[Token] {
  let (tokens, _) = tokenize_with_diagnostics(source)
  tokens
}

pub fn tokenize_with_diagnostics(source : String) -> (Array[Token], Array[Diagnostic]) {
  let tk = Tokenizer::new(source)
  let out : Array[Token] = []
  while true {
    let t = tk.next()
    out.push(t)
    match t {
      Eof => break
      _ => ()
    }
  }
  (out, tk.diags)
}
