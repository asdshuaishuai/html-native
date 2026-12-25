// engine/css — 样式表 / 内联声明 / @keyframes 解析（自研）
//
// 支持:
//   * 规则: 选择器列表 { 声明; ... }，声明值保留 token 数组（供 style 做 var()
//     替换与值解析）；`!important` 在解析期剥离并置 important 标志。
//   * at-rule: @media（可嵌套；条件合并为 And）、@keyframes（from/to/%）；
//     其它 @-rule（@import/@charset/@font-face/@supports/@layer/@page/未知）
//     安全跳过（块平衡跳过）并记 Diagnostic `skipped_at_rule`。
//   * 容错: 非法选择器 → 跳过整条规则 + `invalid_selector`；非法声明 → 跳过该
//     声明；未闭合块 → 尽量收尾 + 诊断。未知属性在解析期保留（style 决定
//     忽略或进 extra）。
//   * 嵌套 CSS（CSS Nesting）不支持。

pub struct Diagnostic {
  code : String
  message : String
  offset : Int
}

pub fn Diagnostic::new(code : String, message : String, offset : Int) -> Diagnostic {
  { code, message, offset }
}

pub struct Declaration {
  name : String
  value : Array[Token]
  important : Bool
}

pub struct Rule {
  selectors : Array[Selector]
  declarations : Array[Declaration]
  media : MediaCondition
  order : Int
}

pub struct KeyframeStop {
  offset : Double
  declarations : Array[Declaration]
}

pub struct Keyframes {
  name : String
  steps : Array[KeyframeStop]
}

pub struct Stylesheet {
  rules : Array[Rule]
  keyframes : Map[String, Keyframes]
  diagnostics : Array[Diagnostic]
}

fn combine_media(a : MediaCondition, b : MediaCondition) -> MediaCondition {
  match a {
    Always => b
    Never => Never
    _ =>
      match b {
        Always => a
        Never => Never
        _ => And(a, b)
      }
  }
}

priv struct Parser {
  tokens : Array[Token]
  mut pos : Int
  end : Int
  mut order : Int
  rules : Array[Rule]
  keyframes : Map[String, Keyframes]
  diags : Array[Diagnostic]
}

fn Parser::new(tokens : Array[Token]) -> Parser {
  { tokens, pos: 0, end: tokens.length(), order: 0, rules: [], keyframes: Map([]), diags: [] }
}

fn Parser::peek(self : Parser) -> Token {
  if self.pos < self.end {
    self.tokens[self.pos]
  } else {
    Eof
  }
}

fn Parser::diag(self : Parser, code : String, message : String) -> Unit {
  self.diags.push(Diagnostic::new(code, message, self.pos))
}

fn Parser::skip_ws(self : Parser) -> Unit {
  while self.pos < self.end {
    match self.tokens[self.pos] {
      Whitespace | CDO | CDC => self.pos += 1
      _ => break
    }
  }
}

// 跳过平衡的 `{...}`（进入时已消费 '{'）；处理嵌套块。返回是否找到对应 '}'。
fn Parser::skip_block(self : Parser) -> Bool {
  let mut depth = 1
  while self.pos < self.end {
    match self.tokens[self.pos] {
      LBrace => {
        depth += 1
        self.pos += 1
      }
      RBrace => {
        depth -= 1
        self.pos += 1
        if depth == 0 {
          return true
        }
      }
      _ => self.pos += 1
    }
  }
  false
}

// 收集到顶层 '{' 或 ';'（消费分隔符）。kind: 0='{', 1=';', 2=EOF, 3='}' 未消费
fn Parser::collect_prelude(self : Parser) -> (Array[Token], Int) {
  let out : Array[Token] = []
  let mut pdepth = 0
  let mut bdepth = 0
  while self.pos < self.end {
    match self.peek() {
      LBrace => if pdepth == 0 && bdepth == 0 {
        self.pos += 1
        return (out, 0)
      } else {
        out.push(self.peek())
        self.pos += 1
      }
      Semicolon => if pdepth == 0 && bdepth == 0 {
        self.pos += 1
        return (out, 1)
      } else {
        out.push(self.peek())
        self.pos += 1
      }
      RBrace => if pdepth == 0 && bdepth == 0 {
        return (out, 3)
      } else {
        out.push(self.peek())
        self.pos += 1
      }
      Function(_) | LParen => {
        pdepth += 1
        out.push(self.peek())
        self.pos += 1
      }
      RParen => {
        if pdepth > 0 {
          pdepth -= 1
        }
        out.push(self.peek())
        self.pos += 1
      }
      LBracket => {
        bdepth += 1
        out.push(self.peek())
        self.pos += 1
      }
      RBracket => {
        if bdepth > 0 {
          bdepth -= 1
        }
        out.push(self.peek())
        self.pos += 1
      }
      Eof => return (out, 2)
      _ => {
        out.push(self.peek())
        self.pos += 1
      }
    }
  }
  (out, 2)
}

fn skip_decl_error(p : Parser) -> Unit {
  while p.pos < p.end {
    match p.peek() {
      Semicolon => {
        p.pos += 1
        return
      }
      RBrace => return
      Eof => return
      _ => p.pos += 1
    }
  }
}

// 解析声明块（`{` 已消费）；消费对应 `}`。
fn parse_decl_block(p : Parser) -> Array[Declaration] {
  let out : Array[Declaration] = []
  while true {
    // skip ws / stray semicolons
    while p.pos < p.end {
      match p.peek() {
        Whitespace | Semicolon => p.pos += 1
        _ => break
      }
    }
    if p.pos >= p.end {
      p.diag("unclosed_block", "declaration block reaches EOF without }")
      break
    }
    match p.peek() {
      Eof => break
      RBrace => {
        p.pos += 1
        break
      }
      _ => ()
    }
    let name = match p.peek() {
      Ident(n) => {
        p.pos += 1
        if n.has_prefix("--") {
          n
        } else {
          n.to_lower()
        }
      }
      _ => {
        p.diag("invalid_declaration", "expected property name")
        skip_decl_error(p)
        continue
      }
    }
    // skip ws; expect ':'
    while p.pos < p.end && p.peek() is Whitespace {
      p.pos += 1
    }
    let mut has_colon = false
    match p.peek() {
      Colon => {
        has_colon = true
        p.pos += 1
      }
      _ => ()
    }
    if !has_colon {
      p.diag("invalid_declaration", "missing ':' after property " + name)
      skip_decl_error(p)
      continue
    }
    // value tokens
    let vt : Array[Token] = []
    let mut pdepth = 0
    let mut bdepth = 0
    while p.pos < p.end {
      match p.peek() {
        Semicolon => if pdepth == 0 && bdepth == 0 {
          p.pos += 1
          break
        } else {
          vt.push(p.peek())
          p.pos += 1
        }
        RBrace => if pdepth == 0 && bdepth == 0 {
          break
        } else {
          vt.push(p.peek())
          p.pos += 1
        }
        Function(_) | LParen => {
          pdepth += 1
          vt.push(p.peek())
          p.pos += 1
        }
        RParen => {
          if pdepth > 0 {
            pdepth -= 1
          }
          vt.push(p.peek())
          p.pos += 1
        }
        LBracket => {
          bdepth += 1
          vt.push(p.peek())
          p.pos += 1
        }
        RBracket => {
          if bdepth > 0 {
            bdepth -= 1
          }
          vt.push(p.peek())
          p.pos += 1
        }
        Eof => break
        _ => {
          vt.push(p.peek())
          p.pos += 1
        }
      }
    }
    let mut v = trim_ws(vt)
    let mut important = false
    // 从尾部识别 `! important`
    let mut last = v.length() - 1
    while last >= 0 && v[last] is Whitespace {
      last -= 1
    }
    if last >= 1 {
      let is_imp = match v[last] {
        Ident(s) => s.to_lower() == "important"
        _ => false
      }
      if is_imp {
        let mut bang = last - 1
        while bang >= 0 && v[bang] is Whitespace {
          bang -= 1
        }
        if bang >= 0 && is_delim(v[bang], '!') {
          important = true
          let nv : Array[Token] = []
          for i in 0..<bang {
            nv.push(v[i])
          }
          v = trim_ws(nv)
        }
      }
    }
    if v.length() > 0 {
      out.push({ name, value: v, important })
    }
  }
  out
}

fn parse_keyframes_body(p : Parser, name : String) -> Unit {
  let steps : Array[KeyframeStop] = []
  while true {
    while p.pos < p.end && p.peek() is Whitespace {
      p.pos += 1
    }
    if p.pos >= p.end {
      p.diag("unclosed_block", "@keyframes " + name + " reaches EOF without }")
      break
    }
    match p.peek() {
      RBrace => {
        p.pos += 1
        break
      }
      _ => ()
    }
    // 收集关键帧选择器到 '{'
    let sel_toks : Array[Token] = []
    let mut pdepth = 0
    while p.pos < p.end {
      match p.peek() {
        LBrace => if pdepth == 0 {
          break
        } else {
          sel_toks.push(p.peek())
          p.pos += 1
        }
        RBrace => break
        Semicolon => p.pos += 1
        Eof => break
        LParen => {
          pdepth += 1
          sel_toks.push(p.peek())
          p.pos += 1
        }
        _ => {
          sel_toks.push(p.peek())
          p.pos += 1
        }
      }
    }
    match p.peek() {
      LBrace => p.pos += 1
      _ => {
        p.diag("invalid_keyframe", "@keyframes " + name + ": expected '{'")
        if p.peek() is RBrace {
          p.pos += 1
        }
        break
      }
    }
    let decls = parse_decl_block(p)
    let offsets : Array[Double] = []
    for grp in split_top_commas(strip_ws(sel_toks)) {
      let g = strip_ws(grp)
      if g.length() == 0 {
        continue
      }
      match g[0] {
        Ident("from") => offsets.push(0.0)
        Ident("to") => offsets.push(1.0)
        Percentage(v) => offsets.push(v / 100.0)
        Number(v) => offsets.push(v / 100.0)
        _ => ()
      }
    }
    for off in offsets {
      steps.push({ offset: off, declarations: decls })
    }
  }
  p.keyframes.set(name, { name, steps })
}

fn handle_at_rule(p : Parser, name : String, parent_media : MediaCondition) -> Unit {
  let lower = name.to_lower()
  if lower == "media" {
    let (prelude, kind) = p.collect_prelude()
    if kind != 0 {
      p.diag("invalid_at_rule", "@media without block skipped")
      return
    }
    let cond = parse_media_condition(prelude)
    let combined = combine_media(parent_media, cond)
    parse_block(p, combined, true)
    return
  }
  if lower == "keyframes" || lower == "-webkit-keyframes" {
    let _ = p.skip_ws()
    let kname = match p.peek() {
      Ident(n) => {
        p.pos += 1
        n
      }
      Str(n) => {
        p.pos += 1
        n
      }
      _ => {
        p.diag("invalid_at_rule", "@keyframes without name skipped")
        let (_, _kind) = p.collect_prelude()
        return
      }
    }
    let _ = p.skip_ws()
    match p.peek() {
      LBrace => {
        p.pos += 1
        parse_keyframes_body(p, kname)
      }
      _ => p.diag("invalid_at_rule", "@keyframes " + kname + " without block skipped")
    }
    return
  }
  // 未知 / 不支持的 at-rule：安全跳过
  p.diag("skipped_at_rule", "@" + lower + " skipped")
  let (_, kind) = p.collect_prelude()
  if kind == 0 {
    let _ = p.skip_block()
  }
}

fn handle_qualified_rule(p : Parser, parent_media : MediaCondition) -> Unit {
  let prelude = match p.collect_prelude() {
    (toks, 0) => toks
    (_, 1) => {
      p.diag("invalid_rule", "rule without block skipped")
      return
    }
    (_, 2) => {
      p.diag("invalid_rule", "unexpected EOF in rule prelude")
      return
    }
    (_, _) => {
      p.diag("invalid_rule", "unexpected '}' in rule prelude")
      return
    }
  }
  let sels = match parse_selector_tokens(prelude) {
    Some(s) => s
    None => {
      p.diag("invalid_selector", "invalid selector; rule skipped")
      let _ = p.skip_block()
      return
    }
  }
  let decls = parse_decl_block(p)
  if sels.length() > 0 && decls.length() > 0 {
    p.rules.push({ selectors: sels, declarations: decls, media: parent_media, order: p.order })
    p.order += 1
  }
}

fn parse_block(p : Parser, parent_media : MediaCondition, stop_at_rbrace : Bool) -> Unit {
  while true {
    // 跳过空白 / CDO / CDC / 游离分号
    let mut moved = true
    while moved {
      moved = false
      while p.pos < p.end {
        match p.peek() {
          Whitespace | CDO | CDC | Semicolon => {
            p.pos += 1
            moved = true
          }
          _ => break
        }
      }
    }
    if p.pos >= p.end {
      if stop_at_rbrace {
        p.diag("unclosed_block", "block reaches EOF without }")
      }
      return
    }
    match p.peek() {
      Eof => {
        if stop_at_rbrace {
          p.diag("unclosed_block", "block reaches EOF without }")
        }
        return
      }
      RBrace => {
        if stop_at_rbrace {
          p.pos += 1
          return
        }
        p.pos += 1
        continue
      }
      AtKeyword(name) => {
        let start = p.pos
        p.pos += 1
        handle_at_rule(p, name, parent_media)
        if p.pos == start {
          p.pos += 1
        }
      }
      _ => {
        let start = p.pos
        handle_qualified_rule(p, parent_media)
        if p.pos == start {
          p.pos += 1
        }
      }
    }
  }
}

// 解析完整样式表。错误不抛出，写入 diagnostics。
let stylesheet_cache : Map[String, Stylesheet] = Map([])
const STYLESHEET_CACHE_MAX : Int = 32

/// 解析样式表（带字符串内容缓存：相同样式文本直接复用已解析的 Stylesheet；调用方只读使用）。
pub fn parse_stylesheet(source : String) -> Stylesheet {
  match stylesheet_cache.get(source) {
    Some(sh) => return sh
    None => ()
  }
  let tokens = tokenize(source)
  let p = Parser::new(tokens)
  parse_block(p, Always, false)
  let sh = { rules: p.rules, keyframes: p.keyframes, diagnostics: p.diags }
  if stylesheet_cache.length() >= STYLESHEET_CACHE_MAX { stylesheet_cache.clear() }
  stylesheet_cache.set(source, sh)
  sh
}

// 解析元素 style 属性（或内联声明串）→ 声明数组；不产生 diagnostics。
pub fn parse_inline_style(source : String) -> Array[Declaration] {
  let tokens = tokenize(source)
  let p = Parser::new(tokens)
  parse_decl_block(p)
}

pub fn parse_inline_style_with_diagnostics(source : String) -> (Array[Declaration], Array[Diagnostic]) {
  let tokens = tokenize(source)
  let p = Parser::new(tokens)
  let decls = parse_decl_block(p)
  (decls, p.diags)
}

pub fn Stylesheet::keyframes_get(self : Stylesheet, name : String) -> Keyframes? {
  self.keyframes.get(name)
}

// 多张样式表合并查找 @keyframes（后者覆盖前者）。
pub fn find_keyframes(sheets : Array[Stylesheet], name : String) -> Keyframes? {
  let mut found : Keyframes? = None
  for sh in sheets {
    match sh.keyframes.get(name) {
      Some(k) => found = Some(k)
      None => ()
    }
  }
  found
}

// 把声明数组拼回可读 CSS 值文本（诊断/debug 用）。
pub fn declaration_value_string(d : Declaration) -> String {
  tokens_to_string(d.value)
}
