// engine/html — HTML 超集 tree builder（自研，常见子集 + 容错）
//
// 结构恢复策略（pragmatic WHATWG 子集，不追求 html5lib 全量）：
//   * 隐式 html/head/body：解析器总是产出 <html><head></head><body></body></html>
//     骨架；head 内容（meta/link/title/style/script/base/template/noscript）在
//     body 开始前进 head，其余元素/非空白文本隐式开 body。
//   * 已知 void 元素不压栈；自定义标签（含 '-' 或未知标签）的 `/>` 自闭合生效
//     （hn 超集：`<hn-mesh ... />` 不吞后续兄弟）；标准 HTML 非 void 标签的
//     `/>` 按 HTML5 忽略（`<div/>` 仍会吞后续内容）。
//   * 结束标签：从栈顶向下找匹配；找不到则忽略并诊断（stray_end_tag）。找到后
//     其上的"格式化元素"（b/i/em/strong/a/...）按次序重建（简化 adoption agency），
//     所以 `<b><i>x</b>y</i>` → `<b><i>x</i></b><i>y</i>`。
//   * 隐式闭合：p 被块级开始标签闭合；li/dt/dd/tr/td/th/option/optgroup/
//     thead/tbody/tfoot 按同类闭合；h1-h6 被子标题闭合；a/button 不嵌套。
//   * `<include>`：未展开时按空元素保留（不吞后续兄弟）；展开由 include.mbt
//     在解析前做源码级拼接（推荐 `parse_with_loader` / `parse_with_options`）。
//   * `<script>` 不执行（v0.5 无 JS）：内容保留为 raw text，并记一条
//     `script_not_executed` 诊断（每个文档最多一条）。
//   * 嵌套深度上限 512：超限的 start tag 被忽略并诊断（防病态/递归栈溢出）。
//   * `<template>` 当普通元素解析（不建惰性 fragment；UA display:none）。

const MAX_DEPTH : Int = 512

fn is_ws_only(s : String) -> Bool {
  let n = s.length()
  for i in 0..<n {
    let c = s[i].to_int()
    if !(c == 32 || c == 9 || c == 10 || c == 13 || c == 12) {
      return false
    }
  }
  true
}

fn is_void_tag(tag : String) -> Bool {
  match tag {
    "area" | "base" | "br" | "col" | "embed" | "hr" | "img" | "input" | "link"
    | "meta" | "param" | "source" | "track" | "wbr" | "basefont" | "bgsound"
    | "frame" | "keygen" => true
    _ => false
  }
}

fn is_head_content(tag : String) -> Bool {
  match tag {
    "base" | "basefont" | "bgsound" | "link" | "meta" | "title" | "style"
    | "script" | "noscript" | "template" | "noframes" => true
    _ => false
  }
}

fn is_formatting_tag(tag : String) -> Bool {
  match tag {
    "b" | "big" | "code" | "em" | "font" | "i" | "nobr" | "s" | "small"
    | "strike" | "strong" | "tt" | "u" | "a" => true
    _ => false
  }
}

fn is_heading_tag(tag : String) -> Bool {
  match tag {
    "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => true
    _ => false
  }
}

fn closes_p(tag : String) -> Bool {
  match tag {
    "address" | "article" | "aside" | "blockquote" | "details" | "div" | "dl"
    | "fieldset" | "figcaption" | "figure" | "footer" | "form" | "h1" | "h2"
    | "h3" | "h4" | "h5" | "h6" | "header" | "hgroup" | "hr" | "main" | "menu"
    | "nav" | "ol" | "p" | "pre" | "section" | "table" | "ul" => true
    _ => false
  }
}

// 标准 HTML 标签表（用于决定 `/>` 是否被尊重：标准非 void 标签按 HTML5 忽略）。
fn is_standard_tag(tag : String) -> Bool {
  match tag {
    "a" | "abbr" | "address" | "area" | "article" | "aside" | "audio" | "b"
    | "base" | "bdi" | "bdo" | "bgsound" | "big" | "blockquote" | "body" | "br"
    | "button" | "canvas" | "caption" | "center" | "cite" | "code" | "col"
    | "colgroup" | "data" | "datalist" | "dd" | "del" | "details" | "dfn"
    | "dialog" | "dir" | "div" | "dl" | "dt" | "em" | "embed" | "fieldset"
    | "figcaption" | "figure" | "font" | "footer" | "form" | "frame"
    | "frameset" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" | "head" | "header"
    | "hgroup" | "hr" | "html" | "i" | "iframe" | "img" | "input" | "ins"
    | "kbd" | "keygen" | "label" | "legend" | "li" | "link" | "main" | "map"
    | "mark" | "marquee" | "menu" | "meta" | "meter" | "nav" | "nobr"
    | "noframes" | "noscript" | "object" | "ol" | "optgroup" | "option"
    | "output" | "p" | "param" | "picture" | "pre" | "progress" | "q" | "rp"
    | "rt" | "ruby" | "s" | "samp" | "script" | "section" | "select" | "small"
    | "source" | "span" | "strike" | "strong" | "style" | "sub" | "summary"
    | "sup" | "table" | "tbody" | "td" | "template" | "textarea" | "tfoot"
    | "th" | "thead" | "time" | "title" | "tr" | "track" | "tt" | "u" | "ul"
    | "var" | "video" | "wbr" | "xmp" => true
    _ => false
  }
}

priv struct Builder {
  doc : @dom.Document
  diags : Array[Diagnostic]
  stack : Array[Int]
  mut phase : Int // 0=before html, 1=in head, 2=after head, 3=in body
  mut seen_doctype : Bool
  mut script_diag : Bool
}

fn Builder::new() -> Builder {
  {
    doc: @dom.Document::new(),
    diags: [],
    stack: [],
    phase: 0,
    seen_doctype: false,
    script_diag: false,
  }
}

fn Builder::diag(self : Builder, code : String, message : String) -> Unit {
  self.diags.push(Diagnostic::new(code, message, 0))
}

fn Builder::current(self : Builder) -> Int {
  if self.stack.length() > 0 {
    self.stack[self.stack.length() - 1]
  } else {
    self.doc.root
  }
}

fn Builder::has_open(self : Builder, tag : String) -> Bool {
  for x in self.stack {
    if self.doc.tag(x) == tag {
      return true
    }
  }
  false
}

fn Builder::merge_attrs(self : Builder, id : Int, attrs : Array[@dom.Attr]) -> Unit {
  for a in attrs {
    if !self.doc.has_attr(id, a.name) {
      self.doc.set_attr(id, a.name, a.value)
    }
  }
}

fn Builder::ensure_html(self : Builder, attrs : Array[@dom.Attr]) -> Int {
  if self.doc.html == @dom.NO_NODE {
    let id = self.doc.create_element("html", attrs)
    self.doc.append_child(self.doc.root, id)
    self.doc.set_html(id)
    self.stack.push(id)
  } else {
    self.merge_attrs(self.doc.html, attrs)
  }
  self.doc.html
}

fn Builder::ensure_head_exists(self : Builder) -> Int {
  let _ = self.ensure_html([])
  if self.doc.head == @dom.NO_NODE {
    let id = self.doc.create_element("head", [])
    self.doc.append_child(self.doc.html, id)
    self.doc.set_head(id)
  }
  self.doc.head
}

fn Builder::ensure_head_open(self : Builder, attrs : Array[@dom.Attr]) -> Int {
  let head = self.ensure_head_exists()
  self.merge_attrs(head, attrs)
  if self.current() != head {
    self.stack.push(head)
  }
  head
}

fn Builder::close_head(self : Builder) -> Unit {
  let head = self.doc.head
  if head == @dom.NO_NODE {
    return
  }
  // 弹出 head 及其内部仍打开的元素（noscript/template/...）
  while self.stack.length() > 0 {
    let top = self.stack.pop().unwrap()
    if top == head {
      break
    }
  }
  if self.phase == 1 {
    self.phase = 2
  }
}

fn Builder::ensure_body(self : Builder, attrs : Array[@dom.Attr]) -> Int {
  let _ = self.ensure_html([])
  let _ = self.ensure_head_exists()
  if self.has_open("head") {
    self.close_head()
  }
  if self.doc.body == @dom.NO_NODE {
    let id = self.doc.create_element("body", attrs)
    self.doc.append_child(self.doc.html, id)
    self.doc.set_body(id)
  } else {
    self.merge_attrs(self.doc.body, attrs)
  }
  let body = self.doc.body
  if !self.has_open("body") {
    // 清空栈中可能残留的 head 内元素，保持 [html]
    self.stack.clear()
    self.stack.push(self.doc.html)
    self.stack.push(body)
  }
  self.phase = 3
  body
}

// 把栈 pop 到（并含）最近一个 tag 匹配的元素；若它上面有格式化元素则重建。
fn Builder::pop_through(self : Builder, tag : String) -> Bool {
  let n = self.stack.length()
  let mut k = -1
  let mut i = n - 1
  while i >= 0 {
    if self.doc.tag(self.stack[i]) == tag {
      k = i
      break
    }
    i -= 1
  }
  if k < 0 {
    return false
  }
  // 收集将被弹出的格式化元素（k+1 .. n-1）
  let reopen : Array[Int] = []
  let mut j = k + 1
  while j < n {
    let id = self.stack[j]
    if is_formatting_tag(self.doc.tag(id)) {
      reopen.push(id)
    }
    j += 1
  }
  // 截断到 k（不含 k）
  while self.stack.length() > k {
    let _ = self.stack.pop()
  }
  // 重建格式化元素（浅克隆；attrs 拷贝）
  for old in reopen {
    let clone = self.doc.create_element(
      self.doc.tag(old),
      self.doc.nodes[old].attrs.copy(),
    )
    self.doc.append_child(self.current(), clone)
    self.stack.push(clone)
  }
  true
}

fn Builder::append_element(
  self : Builder,
  tag : String,
  attrs : Array[@dom.Attr],
  push : Bool,
) -> Int {
  let el = self.doc.create_element(tag, attrs)
  self.doc.append_child(self.current(), el)
  if push {
    self.stack.push(el)
  }
  el
}

// 处理 body 开始标签（phase 3 或刚隐式进入 body）。
fn Builder::start_tag_in_body(
  self : Builder,
  name : String,
  attrs : Array[@dom.Attr],
  self_closing : Bool,
) -> Unit {
  if name == "html" {
    if self.doc.html != @dom.NO_NODE {
      self.merge_attrs(self.doc.html, attrs)
    }
    return
  }
  if name == "head" {
    if self.doc.head != @dom.NO_NODE {
      self.merge_attrs(self.doc.head, attrs)
    }
    return
  }
  if name == "body" {
    let _ = self.ensure_body(attrs)
    return
  }
  if name == "include" {
    // 未展开的 include：空元素占位，不吞后续兄弟
    let _ = self.append_element(name, attrs, false)
    return
  }
  // 隐式闭合规则
  if closes_p(name) {
    let _ = self.pop_through("p")
  }
  if name == "li" {
    let _ = self.pop_through("li")
  }
  if name == "dt" || name == "dd" {
    let _ = self.pop_through("dt")
    let _ = self.pop_through("dd")
  }
  if name == "tr" {
    let _ = self.pop_through("tr")
  }
  if name == "td" || name == "th" {
    let _ = self.pop_through("td")
    let _ = self.pop_through("th")
  }
  if name == "thead" || name == "tbody" || name == "tfoot" {
    let _ = self.pop_through("thead")
    let _ = self.pop_through("tbody")
    let _ = self.pop_through("tfoot")
  }
  if name == "option" {
    let _ = self.pop_through("option")
  }
  if name == "optgroup" {
    let _ = self.pop_through("option")
    let _ = self.pop_through("optgroup")
  }
  if is_heading_tag(name) {
    // 标题元素不嵌套标题：仅当栈顶就是标题时弹掉
    while self.stack.length() > 0 && is_heading_tag(self.doc.tag(self.current())) {
      let _ = self.stack.pop()
    }
  }
  if name == "a" {
    let _ = self.pop_through("a")
  }
  if name == "button" {
    let _ = self.pop_through("button")
  }
  if self.stack.length() >= MAX_DEPTH {
    self.diag(
      "max_depth",
      "nesting deeper than " + MAX_DEPTH.to_string() + " ignored: <" + name + ">",
    )
    return
  }
  // 是否压栈：void 不压；自定义/未知标签的 `/>` 自闭合生效
  let is_void = is_void_tag(name)
  let honor_self_close = self_closing && !is_standard_tag(name)
  let push = !is_void && !honor_self_close
  let _ = self.append_element(name, attrs, push)
  if name == "script" && !self.script_diag {
    self.script_diag = true
    self.diag("script_not_executed", "<script> is parsed as raw text and not executed (hn has no JS)")
  }
}

fn Builder::start_tag(
  self : Builder,
  name : String,
  attrs : Array[@dom.Attr],
  self_closing : Bool,
) -> Unit {
  if name.is_empty() {
    return
  }
  match self.phase {
    0 => {
      if name == "html" {
        let _ = self.ensure_html(attrs)
        return
      }
      if name == "head" {
        let _ = self.ensure_html([])
        let _ = self.ensure_head_open(attrs)
        self.phase = 1
        return
      }
      if is_head_content(name) {
        let _ = self.ensure_html([])
        let _ = self.ensure_head_open([])
        self.phase = 1
        let is_void = is_void_tag(name)
        let honor_self_close = self_closing && !is_standard_tag(name)
        let _ = self.append_element(name, attrs, !is_void && !honor_self_close)
        if name == "script" && !self.script_diag {
          self.script_diag = true
          self.diag("script_not_executed", "<script> is parsed as raw text and not executed (hn has no JS)")
        }
        return
      }
      let _ = self.ensure_html([])
      let _ = self.ensure_head_exists()
      let _ = self.ensure_body([])
      self.start_tag_in_body(name, attrs, self_closing)
    }
    1 => {
      if name == "html" {
        self.merge_attrs(self.doc.html, attrs)
        return
      }
      if name == "head" {
        self.merge_attrs(self.doc.head, attrs)
        return
      }
      if name == "body" {
        self.close_head()
        let _ = self.ensure_body(attrs)
        return
      }
      if is_head_content(name) {
        // 目标 = 当前打开元素（head 或 head 内的 noscript/template），否则 head
        let target = if self.current() != @dom.NO_NODE && self.has_open("head") {
          self.current()
        } else {
          self.doc.head
        }
        let is_void = is_void_tag(name)
        let honor_self_close = self_closing && !is_standard_tag(name)
        let el = self.doc.create_element(name, attrs)
        self.doc.append_child(target, el)
        if !is_void && !honor_self_close {
          self.stack.push(el)
        }
        if name == "script" && !self.script_diag {
          self.script_diag = true
          self.diag("script_not_executed", "<script> is parsed as raw text and not executed (hn has no JS)")
        }
        return
      }
      // 其它内容：关 head，隐式开 body
      self.close_head()
      let _ = self.ensure_body([])
      self.start_tag_in_body(name, attrs, self_closing)
    }
    2 => {
      if name == "html" {
        if self.doc.html != @dom.NO_NODE {
          self.merge_attrs(self.doc.html, attrs)
        }
        return
      }
      if name == "head" {
        if self.doc.head != @dom.NO_NODE {
          self.merge_attrs(self.doc.head, attrs)
        }
        return
      }
      if name == "body" {
        let _ = self.ensure_body(attrs)
        return
      }
      if is_head_content(name) {
        // after head 的元数据标签按 HTML5 仍归入 head
        let _ = self.ensure_html([])
        let head = self.ensure_head_exists()
        let is_void = is_void_tag(name)
        let honor_self_close = self_closing && !is_standard_tag(name)
        let el = self.doc.create_element(name, attrs)
        self.doc.append_child(head, el)
        if !is_void && !honor_self_close {
          self.stack.push(el)
        }
        if name == "script" && !self.script_diag {
          self.script_diag = true
          self.diag("script_not_executed", "<script> is parsed as raw text and not executed (hn has no JS)")
        }
        return
      }
      let _ = self.ensure_body([])
      self.start_tag_in_body(name, attrs, self_closing)
    }
    _ => self.start_tag_in_body(name, attrs, self_closing)
  }
}

fn Builder::end_tag(self : Builder, name : String) -> Unit {
  if name.is_empty() {
    return
  }
  match self.phase {
    0 => {
      // 尚未进入 html：忽略游离结束标签
      if name == "html" || name == "head" || name == "body" {
        return
      }
      self.diag("stray_end_tag", "end tag before document start ignored: </" + name + ">")
    }
    1 => {
      if name == "head" {
        self.close_head()
        return
      }
      if name == "body" || name == "html" {
        self.close_head()
        return
      }
      if !self.pop_through(name) {
        // 常见：<meta>/<link> 等 void 的结束标签；忽略
        if !is_void_tag(name) {
          self.diag("stray_end_tag", "no matching open element for </" + name + ">")
        }
      }
    }
    2 => {
      if name == "html" || name == "head" || name == "body" {
        return
      }
      if !self.pop_through(name) {
        if !is_void_tag(name) {
          self.diag("stray_end_tag", "no matching open element for </" + name + ">")
        }
      }
    }
    _ => {
      if name == "body" || name == "html" {
        // 之后的字节仍归 body（HTML5: after body 内容重新进 body）
        if self.doc.html != @dom.NO_NODE && self.doc.body != @dom.NO_NODE {
          self.stack.clear()
          self.stack.push(self.doc.html)
          self.stack.push(self.doc.body)
        }
        self.phase = 3
        return
      }
      if name == "head" {
        return
      }
      if !self.pop_through(name) {
        if !is_void_tag(name) {
          self.diag("stray_end_tag", "no matching open element for </" + name + ">")
        }
      }
    }
  }
}

fn Builder::text(self : Builder, text : String) -> Unit {
  if text.is_empty() {
    return
  }
  if self.stack.length() > 1 {
    let top = self.current()
    if top == self.doc.head && is_ws_only(text) {
      return
    }
    // 进入 body 后，若栈顶是 html（如 </body> 后残留）则归 body
    if top == self.doc.html {
      if is_ws_only(text) {
        return
      }
      let _ = self.ensure_body([])
      self.doc.append_text(self.doc.body, text)
      return
    }
    self.doc.append_text(top, text)
    return
  }
  match self.phase {
    1 => {
      // 栈里只有 html（head 没开？不太可能）；空白丢弃，内容归 head
      if is_ws_only(text) {
        return
      }
      let head = self.ensure_head_open([])
      self.doc.append_text(head, text)
    }
    3 => {
      let _ = self.ensure_body([])
      self.doc.append_text(self.doc.body, text)
    }
    _ => {
      if is_ws_only(text) {
        return
      }
      let _ = self.ensure_body([])
      self.doc.append_text(self.doc.body, text)
    }
  }
}

fn Builder::comment(self : Builder, data : String) -> Unit {
  let id = self.doc.create_comment(data)
  match self.phase {
    0 => self.doc.append_child(self.doc.root, id)
    1 => {
      let target = if self.stack.length() > 0 { self.current() } else { self.doc.root }
      self.doc.append_child(target, id)
    }
    2 => {
      let target = if self.stack.length() > 1 {
        self.current()
      } else if self.doc.html != @dom.NO_NODE {
        self.doc.html
      } else {
        self.doc.root
      }
      self.doc.append_child(target, id)
    }
    _ => {
      let target = if self.stack.length() > 0 { self.current() } else { self.doc.root }
      self.doc.append_child(target, id)
    }
  }
}

fn Builder::doctype(self : Builder, name : String, public_id : String?, system_id : String?) -> Unit {
  if self.seen_doctype || self.phase != 0 {
    self.diag("stray_doctype", "doctype ignored (only the first, before content)")
    return
  }
  self.seen_doctype = true
  let id = self.doc.create_doctype(name, public_id, system_id)
  self.doc.append_child(self.doc.root, id)
  self.doc.set_doctype(id)
}

fn Builder::finish(self : Builder) -> Unit {
  // 保证骨架存在：html / head / body
  let _ = self.ensure_html([])
  let _ = self.ensure_head_exists()
  let _ = self.ensure_body([])
}

fn parse_internal(source : String) -> (@dom.Document, Array[Diagnostic]) {
  let tk = Tokenizer::new(source)
  let b = Builder::new()
  while true {
    let t = tk.next()
    match t {
      Eof => break
      StartTag(name~, attrs~, self_closing~) => b.start_tag(name, attrs, self_closing)
      EndTag(name~) => b.end_tag(name)
      Text(text~) => b.text(text)
      Comment(data~) => b.comment(data)
      Doctype(name~, public_id~, system_id~) => b.doctype(name, public_id, system_id)
    }
  }
  b.finish()
  let diags : Array[Diagnostic] = []
  diags.push_iter(b.diags.iter())
  diags.push_iter(tk.diags.iter())
  (b.doc, diags)
}

// ---------------------------------------------------------------------------
// 公开 API
// ---------------------------------------------------------------------------

pub struct ParseOptions {
  loader : ((String) -> String?)?
  base_dir : String
  max_include_depth : Int
  max_include_files : Int
}

pub fn ParseOptions::default() -> ParseOptions {
  {
    loader: None,
    base_dir: "",
    max_include_depth: 8,
    max_include_files: 128,
  }
}

pub struct ParseResult {
  doc : @dom.Document
  diagnostics : Array[Diagnostic]
  included : Array[String]
}

// 基础解析：不做 include 展开（`<include>` 保留为空元素占位）；无 loader。
pub fn parse(source : String) -> @dom.Document {
  let (doc, _) = parse_internal(source)
  doc
}

pub fn parse_with_diagnostics(source : String) -> (@dom.Document, Array[Diagnostic]) {
  parse_internal(source)
}

// 带 loader 的完整解析：先源码级展开 `<include src>`（相对包含文件目录），
// 再解析展开后的文本。loader 收到的是已词法归一化的相对路径
// （相对 base_dir；base_dir 为空 = 应用根/当前目录）。
pub fn parse_with_loader(
  source : String,
  load : (String) -> String?,
  base_dir? : String = "",
  max_depth? : Int = 8,
  max_files? : Int = 128,
) -> ParseResult {
  let inc = expand_includes(
    source,
    load,
    base_dir=base_dir,
    max_depth=max_depth,
    max_files=max_files,
  )
  let (doc, pdiags) = parse_internal(inc.text)
  let diags : Array[Diagnostic] = []
  diags.push_iter(pdiags.iter())
  diags.push_iter(inc.errors.iter())
  { doc, diagnostics: diags, included: inc.files }
}

pub fn parse_with_options(source : String, opts : ParseOptions) -> ParseResult {
  match opts.loader {
    Some(load) =>
      parse_with_loader(
        source,
        load,
        base_dir=opts.base_dir,
        max_depth=opts.max_include_depth,
        max_files=opts.max_include_files,
      )
    None => {
      let (doc, diags) = parse_internal(source)
      { doc, diagnostics: diags, included: [] }
    }
  }
}
