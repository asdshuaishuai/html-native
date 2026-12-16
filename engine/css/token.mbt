// engine/css — CSS tokenizer（自研，CSS Syntax Level 3 子集）
//
// 支持: ident / function / at-keyword / hash / string / url() / number /
//       percentage / dimension / whitespace / 标点 / CDO/CDC / EOF；
//       注释 /* ... */ 跳过（等价空白）；字符串转义 `\x`；标识符转义 `\x` 最小支持。
// 不追求 CSS Syntax 全量边界（例如 unicode-range、bad-url 恢复细节），
// 但足以覆盖 hn 示例与常见 CSS。
//
// Token 值语义:
//   Hash("fff") 对应 `#fff`；Function("rgba") 对应 `rgba(`（`(` 已消费）；
//   Url("a.png") 对应 `url(a.png)`；Dimension(10.0, "px") 对应 `10px`；
//   Whitespace 连续空白压成一个 token；Eof 恒为最后一个 token。

pub(all) enum Token {
  Ident(String)
  Function(String)
  AtKeyword(String)
  Hash(String)
  Str(String)
  BadString
  Url(String)
  Number(Double)
  Percentage(Double)
  Dimension(Double, String)
  Whitespace
  Colon
  Semicolon
  Comma
  LBracket
  RBracket
  LParen
  RParen
  LBrace
  RBrace
  Delim(Char)
  CDO
  CDC
  Eof
}

pub fn Token::to_string(self : Token) -> String {
  match self {
    Ident(s) => "Ident(" + s + ")"
    Function(s) => "Function(" + s + ")"
    AtKeyword(s) => "AtKeyword(" + s + ")"
    Hash(s) => "Hash(" + s + ")"
    Str(s) => "Str(" + s + ")"
    BadString => "BadString"
    Url(s) => "Url(" + s + ")"
    Number(v) => "Number(" + fmt_num(v) + ")"
    Percentage(v) => "Percentage(" + fmt_num(v) + ")"
    Dimension(v, u) => "Dimension(" + fmt_num(v) + ", " + u + ")"
    Whitespace => "Whitespace"
    Colon => "Colon"
    Semicolon => "Semicolon"
    Comma => "Comma"
    LBracket => "LBracket"
    RBracket => "RBracket"
    LParen => "LParen"
    RParen => "RParen"
    LBrace => "LBrace"
    RBrace => "RBrace"
    Delim(c) => "Delim(" + c.to_string() + ")"
    CDO => "CDO"
    CDC => "CDC"
    Eof => "Eof"
  }
}

// 数字 → 字符串（整数不带 .0；供 toString/测试/序列化）
pub fn fmt_num(d : Double) -> String {
  if d == 0.0 {
    return "0"
  }
  let i = d.to_int()
  if i.to_double() == d && i > -1000000000 && i < 1000000000 {
    return i.to_string()
  }
  d.to_string()
}

fn cu(s : String, i : Int) -> Int {
  if i >= 0 && i < s.length() {
    s[i].to_int()
  } else {
    -1
  }
}

fn is_ws(c : Int) -> Bool {
  c == 32 || c == 9 || c == 10 || c == 13 || c == 12
}

fn is_digit(c : Int) -> Bool {
  c >= 48 && c <= 57
}

fn is_alpha(c : Int) -> Bool {
  (c >= 65 && c <= 90) || (c >= 97 && c <= 122)
}

fn is_ident_start_char(c : Int) -> Bool {
  is_alpha(c) || c == 95 || c >= 128
}

fn is_ident_char(c : Int) -> Bool {
  is_alpha(c) || is_digit(c) || c == 95 || c == 45 || c >= 128
}

fn is_hex(c : Int) -> Bool {
  is_digit(c) || (c >= 65 && c <= 70) || (c >= 97 && c <= 102)
}

priv struct Lexer {
  src : String
  len : Int
  mut pos : Int
  out : Array[Token]
  mut last_ws : Bool
}

fn Lexer::new(src : String) -> Lexer {
  { src, len: src.length(), pos: 0, out: [], last_ws: false }
}

fn Lexer::push(self : Lexer, t : Token) -> Unit {
  self.out.push(t)
  self.last_ws = false
}

fn Lexer::skip_string(self : Lexer, quote : Int) -> Unit {
  let n = self.len
  let sb = StringBuilder()
  let mut seg = self.pos
  let mut i = self.pos
  let mut bad = false
  while i < n {
    let c = cu(self.src, i)
    if c == quote {
      if i > seg {
        sb.write_substring(self.src, seg, i - seg)
      }
      self.pos = i + 1
      self.push(Str(sb.to_string()))
      return
    }
    if c == 10 || c == 13 || c == 12 {
      // 未转义换行：BadString
      if i > seg {
        sb.write_substring(self.src, seg, i - seg)
      }
      self.pos = i
      bad = true
      break
    }
    if c == 92 {
      if i > seg {
        sb.write_substring(self.src, seg, i - seg)
      }
      if i + 1 >= n {
        self.pos = n
        self.push(Str(sb.to_string()))
        return
      }
      let nc = cu(self.src, i + 1)
      if nc == 10 || nc == 13 || nc == 12 {
        // 转义换行：续行
        i += 2
      } else if is_hex(nc) {
        // 1-6 位 hex 转义
        let mut cp = 0
        let mut k = 0
        while k < 6 && i + 1 + k < n && is_hex(cu(self.src, i + 1 + k)) {
          let hc = cu(self.src, i + 1 + k)
          let d = if is_digit(hc) {
            hc - 48
          } else if hc >= 65 && hc <= 70 {
            hc - 55
          } else {
            hc - 87
          }
          cp = cp * 16 + d
          k += 1
        }
        i = i + 1 + k
        if i < n && is_ws(cu(self.src, i)) {
          i += 1
        }
        if cp > 0 && cp <= 0x10FFFF && !(cp >= 0xD800 && cp <= 0xDFFF) {
          sb.write_char(cp.unsafe_to_char())
        } else {
          sb.write_char('\u{FFFD}')
        }
      } else {
        sb.write_char(nc.unsafe_to_char())
        i += 2
      }
      seg = i
      continue
    }
    i += 1
  }
  if bad {
    self.push(BadString)
  } else {
    if i > seg {
      sb.write_substring(self.src, seg, i - seg)
    }
    self.pos = n
    self.push(Str(sb.to_string()))
  }
}

fn Lexer::read_ident_range(self : Lexer, from : Int) -> (String, Int) {
  let n = self.len
  let sb = StringBuilder()
  let mut seg = from
  let mut i = from
  while i < n {
    let c = cu(self.src, i)
    if c == 92 {
      if i + 1 < n {
        if i > seg {
          sb.write_substring(self.src, seg, i - seg)
        }
        let nc = cu(self.src, i + 1)
        if nc == 10 || nc == 13 || nc == 12 {
          i += 2
        } else {
          sb.write_char(nc.unsafe_to_char())
          i += 2
        }
        seg = i
        continue
      }
      break
    }
    if is_ident_char(c) {
      i += 1
      continue
    }
    break
  }
  if i > seg {
    sb.write_substring(self.src, seg, i - seg)
  }
  (sb.to_string(), i)
}

fn Lexer::read_number(self : Lexer) -> Double {
  let n = self.len
  let s = self.src
  let mut i = self.pos
  let mut sign = 1.0
  if i < n && cu(s, i) == 45 {
    sign = -1.0
    i += 1
  } else if i < n && cu(s, i) == 43 {
    i += 1
  }
  let mut val = 0.0
  while i < n && is_digit(cu(s, i)) {
    val = val * 10.0 + (cu(s, i) - 48).to_double()
    i += 1
  }
  if i < n && cu(s, i) == 46 {
    let dot = i
    i += 1
    let mut frac_int = 0
    let mut fdigits = 0
    while i < n && is_digit(cu(s, i)) {
      frac_int = frac_int * 10 + (cu(s, i) - 48)
      fdigits += 1
      i += 1
    }
    if fdigits > 0 {
      let mut div = 1.0
      for _ in 0..<fdigits {
        div = div * 10.0
      }
      val = val + frac_int.to_double() / div
    } else {
      // `1.` 边界：点不属于数字（保留给后续）；回退
      i = dot
    }
  }
  // 指数
  if i < n && (cu(s, i) == 101 || cu(s, i) == 69) {
    let mut j = i + 1
    let mut esign = 1
    if j < n && (cu(s, j) == 43 || cu(s, j) == 45) {
      if cu(s, j) == 45 {
        esign = -1
      }
      j += 1
    }
    let ds = j
    let mut e = 0
    while j < n && is_digit(cu(s, j)) {
      e = e * 10 + (cu(s, j) - 48)
      j += 1
    }
    if j > ds {
      let mut k = 0
      while k < e && k < 400 {
        if esign > 0 {
          val = val * 10.0
        } else {
          val = val / 10.0
        }
        k += 1
      }
      i = j
    }
  }
  self.pos = i
  sign * val
}

fn Lexer::consume(self : Lexer) -> Token {
  let n = self.len
  let s = self.src
  let start = self.pos
  let c = cu(s, start)
  // 数字（含 +/-/. 引导）
  let num_start = is_digit(c) ||
    (c == 46 && is_digit(cu(s, start + 1))) ||
    ((c == 43 || c == 45) &&
      (is_digit(cu(s, start + 1)) ||
        (cu(s, start + 1) == 46 && is_digit(cu(s, start + 2)))))
  if num_start {
    let v = self.read_number()
    let p = self.pos
    if p < n && cu(s, p) == 37 {
      self.pos = p + 1
      return Percentage(v)
    }
    let cc = cu(s, p)
    let unit_start = cc == 45 ||
      is_ident_start_char(cc) ||
      (cc == 92 && p + 1 < n)
    if unit_start {
      let (unit, np) = self.read_ident_range(p)
      if !unit.is_empty() {
        self.pos = np
        return Dimension(v, unit.to_lower())
      }
    }
    return Number(v)
  }
  // 标识符 / 函数 / url()
  let ident_like = is_ident_start_char(c) ||
    (c == 45 &&
      (is_ident_start_char(cu(s, start + 1)) ||
        cu(s, start + 1) == 45 ||
        (cu(s, start + 1) == 92 && start + 2 < n))) ||
    (c == 92 && start + 1 < n)
  if ident_like {
    let (name, np) = self.read_ident_range(start)
    if np < n && cu(s, np) == 40 {
      // '(' 紧跟
      if name.to_lower() == "url" {
        // 消费 url(...) 到 ')'（允许引号或无引号）
        let mut i = np + 1
        while i < n && is_ws(cu(s, i)) {
          i += 1
        }
        let mut val = ""
        if i < n && (cu(s, i) == 34 || cu(s, i) == 39) {
          let q = cu(s, i)
          i += 1
          let vs = i
          while i < n && cu(s, i) != q {
            i += 1
          }
          val = s[vs:i].to_owned()
          if i < n {
            i += 1
          }
          while i < n && is_ws(cu(s, i)) {
            i += 1
          }
          if i < n && cu(s, i) == 41 {
            i += 1
          }
        } else {
          let vs = i
          while i < n && cu(s, i) != 41 {
            i += 1
          }
          val = s[vs:i].to_owned().trim().to_owned()
          if i < n && cu(s, i) == 41 {
            i += 1
          }
        }
        self.pos = i
        return Url(val)
      }
      self.pos = np + 1
      return Function(name)
    }
    self.pos = np
    return Ident(name)
  }
  // 字符串
  if c == 34 || c == 39 {
    self.pos = start + 1
    self.skip_string(c)
    return self.out.pop().unwrap()
  }
  // 注释由上层跳过；这里遇到 '/' 交给标点
  if c == 35 {
    // '#'
    let nc = cu(s, start + 1)
    if is_ident_char(nc) || (nc == 92 && start + 2 < n) {
      let (name, np) = self.read_ident_range(start + 1)
      self.pos = np
      return Hash(name)
    }
    self.pos = start + 1
    return Delim('#')
  }
  if c == 64 {
    // '@'
    let nc = cu(s, start + 1)
    if is_ident_start_char(nc) || nc == 45 {
      let (name, np) = self.read_ident_range(start + 1)
      self.pos = np
      return AtKeyword(name)
    }
    self.pos = start + 1
    return Delim('@')
  }
  self.pos = start + 1
  match c {
    58 => Colon
    59 => Semicolon
    44 => Comma
    91 => LBracket
    93 => RBracket
    40 => LParen
    41 => RParen
    123 => LBrace
    125 => RBrace
    _ => Delim(c.unsafe_to_char())
  }
}

pub fn tokenize(source : String) -> Array[Token] {
  let lx = Lexer::new(source)
  let n = lx.len
  let s = lx.src
  while lx.pos < n {
    // 跳过空白与注释
    let mut skipped = false
    while lx.pos < n {
      let c = cu(s, lx.pos)
      if is_ws(c) {
        skipped = true
        lx.pos += 1
        continue
      }
      if c == 47 && lx.pos + 1 < n && cu(s, lx.pos + 1) == 42 {
        skipped = true
        let mut j = lx.pos + 2
        while j + 1 < n && !(cu(s, j) == 42 && cu(s, j + 1) == 47) {
          j += 1
        }
        if j + 1 < n {
          lx.pos = j + 2
        } else {
          lx.pos = n
        }
        continue
      }
      break
    }
    if lx.pos >= n {
      break
    }
    if skipped && lx.out.length() > 0 && !lx.last_ws {
      lx.out.push(Whitespace)
      lx.last_ws = true
    }
    // CDO/CDC（顶层忽略，解析器跳过）
    if cu(s, lx.pos) == 60 && lx.pos + 3 < n && cu(s, lx.pos + 1) == 33 && cu(s, lx.pos + 2) == 45 && cu(s, lx.pos + 3) == 45 {
      lx.pos += 4
      lx.out.push(CDO)
      continue
    }
    if cu(s, lx.pos) == 45 && lx.pos + 2 < n && cu(s, lx.pos + 1) == 45 && cu(s, lx.pos + 2) == 62 {
      lx.pos += 3
      lx.out.push(CDC)
      continue
    }
    let t = lx.consume()
    lx.push(t)
  }
  if lx.last_ws && lx.out.length() > 0 {
    let _ = lx.out.pop()
  }
  lx.out.push(Eof)
  lx.out
}

// 非空白 token 过滤（值解析用；保留原始 token 数组不动）。
pub fn strip_ws(tokens : Array[Token]) -> Array[Token] {
  let out : Array[Token] = []
  for t in tokens {
    match t {
      Whitespace | Eof => ()
      _ => out.push(t)
    }
  }
  out
}

// token 序列 → 可读文本（自定义属性值、诊断、debug 用）。不保证与原空白逐字符一致。
pub fn tokens_to_string(tokens : Array[Token]) -> String {
  let sb = StringBuilder()
  for t in tokens {
    match t {
      Whitespace => sb.write_string(" ")
      Ident(s) => sb.write_string(s)
      Function(s) => {
        sb.write_string(s)
        sb.write_string("(")
      }
      AtKeyword(s) => {
        sb.write_string("@")
        sb.write_string(s)
      }
      Hash(s) => {
        sb.write_string("#")
        sb.write_string(s)
      }
      Str(s) => {
        sb.write_string("\"")
        sb.write_string(s)
        sb.write_string("\"")
      }
      BadString => sb.write_string("\"")
      Url(s) => {
        sb.write_string("url(")
        sb.write_string(s)
        sb.write_string(")")
      }
      Number(v) => sb.write_string(fmt_num(v))
      Percentage(v) => {
        sb.write_string(fmt_num(v))
        sb.write_string("%")
      }
      Dimension(v, u) => {
        sb.write_string(fmt_num(v))
        sb.write_string(u)
      }
      Colon => sb.write_string(":")
      Semicolon => sb.write_string(";")
      Comma => sb.write_string(",")
      LBracket => sb.write_string("[")
      RBracket => sb.write_string("]")
      LParen => sb.write_string("(")
      RParen => sb.write_string(")")
      LBrace => sb.write_string("{")
      RBrace => sb.write_string("}")
      Delim(c) => sb.write_char(c)
      CDO | CDC => ()
      Eof => ()
    }
  }
  sb.to_string()
}

// 按顶层逗号切分（函数/括号/方括号内逗号不切）；保留 Whitespace token。
pub fn split_top_commas(tokens : Array[Token]) -> Array[Array[Token]] {
  let out : Array[Array[Token]] = []
  let mut cur : Array[Token] = []
  let mut depth = 0
  for t in tokens {
    match t {
      Function(_) | LParen | LBracket => {
        depth += 1
        cur.push(t)
      }
      RParen | RBracket => {
        if depth > 0 {
          depth -= 1
        }
        cur.push(t)
      }
      Comma => if depth == 0 {
        out.push(cur)
        cur = []
      } else {
        cur.push(t)
      }
      _ => cur.push(t)
    }
  }
  out.push(cur)
  out
}

// 去掉首尾 Whitespace（原地返回新数组）
pub fn trim_ws(tokens : Array[Token]) -> Array[Token] {
  let mut a = 0
  let mut b = tokens.length()
  while a < b {
    match tokens[a] {
      Whitespace => a += 1
      _ => break
    }
  }
  while b > a {
    match tokens[b - 1] {
      Whitespace => b -= 1
      _ => break
    }
  }
  let out : Array[Token] = []
  for i in a..<b {
    out.push(tokens[i])
  }
  out
}
