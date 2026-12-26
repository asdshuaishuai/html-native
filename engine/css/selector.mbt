// engine/css — CSS 选择器：解析 / specificity / 匹配（自研）
//
// 支持:
//   * 类型 tag、`*`、`.class`、`#id`、属性 [a]、[a=v]、[a~=v]、[a|=v]、
//     [a^=v]、[a$=v]、[a*=v]（可选 `i` 大小写不敏感）
//   * 复合、后代（空格）、子代 `>`、相邻兄弟 `+`、通用兄弟 `~`、群组 `,`
//   * 伪类: :hover :active :focus :focus-visible :focus-within :checked
//     :disabled :enabled :root :empty :first-child :last-child :only-child
//     :first-of-type :last-of-type :nth-child(An+B) :nth-last-child(An+B)
//     :not(...) :is(...) :where(...) :link :visited
//   * specificity: (inline, ids, classes, types)；:not/:is 取参数最大值；:where 为 0
//   * 伪元素（::before/::after）与未知伪类/未知函数 → 整个选择器无效（所在规则跳过）
//   * 状态匹配: PseudoContext { hovered, active, focused, states }；
//     :hover/:active 对悬停/按下元素及其祖先生效；:focus 只命中焦点元素；
//     :focus-within 命中焦点元素及其祖先；:checked/:disabled 可从 DOM 属性推断。
//   * 匹配是只读的；不分配（class token 扫描无分配；sibling 序号用 DOM 缓存的
//     elem_index/elem_count O(1)）。

pub struct Specificity {
  inline : Int
  ids : Int
  classes : Int
  types : Int
}

pub fn Specificity::new() -> Specificity {
  { inline: 0, ids: 0, classes: 0, types: 0 }
}

pub fn Specificity::add(self : Specificity, other : Specificity) -> Specificity {
  {
    inline: self.inline + other.inline,
    ids: self.ids + other.ids,
    classes: self.classes + other.classes,
    types: self.types + other.types,
  }
}

pub fn Specificity::compare(a : Specificity, b : Specificity) -> Int {
  if a.inline != b.inline {
    return if a.inline > b.inline { 1 } else { -1 }
  }
  if a.ids != b.ids {
    return if a.ids > b.ids { 1 } else { -1 }
  }
  if a.classes != b.classes {
    return if a.classes > b.classes { 1 } else { -1 }
  }
  if a.types != b.types {
    return if a.types > b.types { 1 } else { -1 }
  }
  0
}

pub fn Specificity::to_string(self : Specificity) -> String {
  "(" +
  self.inline.to_string() +
  "," +
  self.ids.to_string() +
  "," +
  self.classes.to_string() +
  "," +
  self.types.to_string() +
  ")"
}

pub(all) enum Combinator {
  Descendant
  Child
  AdjacentSibling
  GeneralSibling
}

pub(all) enum AttrOp {
  Exists
  Equals
  Includes
  DashMatch
  Prefix
  Suffix
  Substring
}

pub struct AttrSelector {
  name : String
  op : AttrOp
  value : String
  case_insensitive : Bool
}

pub(all) enum PseudoClass {
  Hover
  Active
  Focus
  FocusVisible
  FocusWithin
  Checked
  Disabled
  Enabled
  Root
  Empty
  FirstChild
  LastChild
  OnlyChild
  FirstOfType
  LastOfType
  NthChild(Int, Int)
  NthLastChild(Int, Int)
  Not(Array[Selector])
  Is(Array[Selector])
  Where(Array[Selector])
  Link
  Visited
}

pub struct CompoundSelector {
  tag : String?
  id : String?
  classes : Array[String]
  attrs : Array[AttrSelector]
  pseudos : Array[PseudoClass]
}

pub struct SelectorPart {
  combinator : Combinator
  compound : CompoundSelector
}

pub struct Selector {
  parts : Array[SelectorPart]
}

// ===========================================================================
// 解析
// ===========================================================================

priv struct SelParser {
  tokens : Array[Token]
  mut pos : Int
  end : Int
}

fn SelParser::new(tokens : Array[Token]) -> SelParser {
  { tokens, pos: 0, end: tokens.length() }
}

fn SelParser::peek(self : SelParser) -> Token {
  if self.pos < self.end {
    self.tokens[self.pos]
  } else {
    Eof
  }
}

fn SelParser::skip_ws(self : SelParser) -> Bool {
  let before = self.pos
  while self.pos < self.end {
    match self.tokens[self.pos] {
      Whitespace => self.pos += 1
      _ => break
    }
  }
  self.pos > before
}

fn is_delim(tok : Token, c : Char) -> Bool {
  match tok {
    Delim(d) => d == c
    _ => false
  }
}

fn is_end_token(tok : Token, stop_rparen : Bool) -> Bool {
  match tok {
    Comma => true
    Eof => true
    RParen => stop_rparen
    _ => false
  }
}

fn parse_anb(s : String) -> (Int, Int)? {
  let t = s.trim().to_owned().to_lower()
  if t.is_empty() {
    return None
  }
  if t == "odd" {
    return Some((2, 1))
  }
  if t == "even" {
    return Some((2, 0))
  }
  match t.find("n") {
    None => match parse_signed_int(t) {
      Some(b) => Some((0, b))
      None => None
    }
    Some(k) => {
      let before = t[:k].to_owned().trim().to_owned()
      let mut a = 1
      if before == "" || before == "+" {
        a = 1
      } else if before == "-" {
        a = -1
      } else {
        match parse_signed_int(before) {
          Some(v) => a = v
          None => return None
        }
      }
      let after = t[k + 1:].to_owned().trim().to_owned()
      let mut b = 0
      if !after.is_empty() {
        match parse_signed_int(after) {
          Some(v) => b = v
          None => return None
        }
      }
      Some((a, b))
    }
  }
}

fn parse_signed_int(s : String) -> Int? {
  let n = s.length()
  if n == 0 {
    return None
  }
  let mut i = 0
  let mut sign = 1
  if s[0].to_int() == 45 {
    sign = -1
    i = 1
  } else if s[0].to_int() == 43 {
    i = 1
  }
  if i >= n {
    return None
  }
  let mut v = 0
  while i < n {
    let c = s[i].to_int()
    if c >= 48 && c <= 57 {
      v = v * 10 + (c - 48)
      i += 1
    } else {
      return None
    }
  }
  Some(sign * v)
}

fn parse_attr_selector(p : SelParser) -> AttrSelector? {
  p.pos += 1 // '['
  let _ = p.skip_ws()
  let name = match p.peek() {
    Ident(n) => {
      p.pos += 1
      n.to_lower()
    }
    _ => return None
  }
  let _ = p.skip_ws()
  let mut op = Exists
  let mut value = ""
  match p.peek() {
    RBracket => {
      p.pos += 1
      return Some({ name, op, value, case_insensitive: false })
    }
    Delim('=') => {
      op = Equals
      p.pos += 1
    }
    Delim('~') => {
      p.pos += 1
      match p.peek() {
        Delim('=') => {
          p.pos += 1
          op = Includes
        }
        _ => return None
      }
    }
    Delim('|') => {
      p.pos += 1
      match p.peek() {
        Delim('=') => {
          p.pos += 1
          op = DashMatch
        }
        _ => return None
      }
    }
    Delim('^') => {
      p.pos += 1
      match p.peek() {
        Delim('=') => {
          p.pos += 1
          op = Prefix
        }
        _ => return None
      }
    }
    Delim('$') => {
      p.pos += 1
      match p.peek() {
        Delim('=') => {
          p.pos += 1
          op = Suffix
        }
        _ => return None
      }
    }
    Delim('*') => {
      p.pos += 1
      match p.peek() {
        Delim('=') => {
          p.pos += 1
          op = Substring
        }
        _ => return None
      }
    }
    _ => return None
  }
  let _ = p.skip_ws()
  match p.peek() {
    Ident(v) => {
      value = v
      p.pos += 1
    }
    Str(v) => {
      value = v
      p.pos += 1
    }
    Number(v) => {
      value = fmt_num(v)
      p.pos += 1
    }
    _ => return None
  }
  let _ = p.skip_ws()
  let mut ci = false
  match p.peek() {
    Ident(f) => {
      if f == "i" || f == "I" {
        ci = true
        p.pos += 1
      } else if f == "s" || f == "S" {
        p.pos += 1
      }
    }
    _ => ()
  }
  let _ = p.skip_ws()
  match p.peek() {
    RBracket => {
      p.pos += 1
      Some({ name, op, value, case_insensitive: ci })
    }
    _ => None
  }
}

fn parse_pseudo_class(p : SelParser) -> PseudoClass? {
  p.pos += 1 // ':'
  match p.peek() {
    Colon => None // 伪元素不支持 → 选择器无效（规则跳过）
    Ident(name) => {
      p.pos += 1
      let lower = name.to_lower()
      match lower {
        "hover" => Some(Hover)
        "active" => Some(Active)
        "focus" => Some(Focus)
        "focus-visible" => Some(FocusVisible)
        "focus-within" => Some(FocusWithin)
        "checked" => Some(Checked)
        "disabled" => Some(Disabled)
        "enabled" => Some(Enabled)
        "root" => Some(Root)
        "empty" => Some(Empty)
        "first-child" => Some(FirstChild)
        "last-child" => Some(LastChild)
        "only-child" => Some(OnlyChild)
        "first-of-type" => Some(FirstOfType)
        "last-of-type" => Some(LastOfType)
        "link" | "any-link" => Some(Link)
        "visited" => Some(Visited)
        _ => None
      }
    }
    Function(fname) => {
      p.pos += 1
      let lower = fname.to_lower()
      match lower {
        "not" | "is" | "where" => {
          let inner = match parse_selector_list_inner(p, true) {
            Some(l) => l
            None => return None
          }
          match p.peek() {
            RParen => p.pos += 1
            _ => return None
          }
          if lower == "not" {
            Some(Not(inner))
          } else if lower == "is" {
            Some(Is(inner))
          } else {
            Some(Where(inner))
          }
        }
        "nth-child" | "nth-last-child" => {
          let toks : Array[Token] = []
          let mut depth = 1
          while p.pos < p.end {
            match p.peek() {
              RParen => {
                if depth == 1 {
                  p.pos += 1
                  break
                } else {
                  depth -= 1
                  toks.push(p.peek())
                  p.pos += 1
                }
              }
              LParen => {
                depth += 1
                toks.push(p.peek())
                p.pos += 1
              }
              Eof => break
              t => {
                toks.push(t)
                p.pos += 1
              }
            }
          }
          let s = tokens_to_string(strip_ws(toks))
          match parse_anb(s) {
            Some((a, b)) =>
              if lower == "nth-child" {
                Some(NthChild(a, b))
              } else {
                Some(NthLastChild(a, b))
              }
            None => None
          }
        }
        _ => None
      }
    }
    _ => None
  }
}

fn parse_compound(p : SelParser) -> CompoundSelector? {
  let mut tag : String? = None
  let mut id : String? = None
  let classes : Array[String] = []
  let attrs : Array[AttrSelector] = []
  let pseudos : Array[PseudoClass] = []
  let mut count = 0
  // 类型选择器（可选，位于复合选择器开头）
  match p.peek() {
    Ident(name) => {
      tag = Some(name.to_lower())
      p.pos += 1
      count += 1
    }
    Delim('*') => {
      p.pos += 1
      count += 1
    }
    _ => ()
  }
  while true {
    match p.peek() {
      Hash(name) => {
        if id is Some(_) {
          return None
        }
        id = Some(name)
        p.pos += 1
        count += 1
      }
      Delim('.') => {
        p.pos += 1
        match p.peek() {
          Ident(n) => {
            classes.push(n)
            p.pos += 1
            count += 1
          }
          _ => return None
        }
      }
      LBracket => match parse_attr_selector(p) {
        Some(a) => {
          attrs.push(a)
          count += 1
        }
        None => return None
      }
      Colon => match parse_pseudo_class(p) {
        Some(ps) => {
          pseudos.push(ps)
          count += 1
        }
        None => return None
      }
      _ => break
    }
  }
  if count == 0 {
    return None
  }
  Some({ tag, id, classes, attrs, pseudos })
}

fn parse_complex(p : SelParser, stop_rparen : Bool) -> Selector? {
  let first = match parse_compound(p) {
    Some(c) => c
    None => return None
  }
  let parts : Array[SelectorPart] = [{ combinator: Descendant, compound: first }]
  while true {
    let had_ws = p.skip_ws()
    let nxt = p.peek()
    if is_end_token(nxt, stop_rparen) {
      break
    }
    if is_delim(nxt, '>') {
      p.pos += 1
      let _ = p.skip_ws()
      match parse_compound(p) {
        Some(c) => parts.push({ combinator: Child, compound: c })
        None => return None
      }
    } else if is_delim(nxt, '+') {
      p.pos += 1
      let _ = p.skip_ws()
      match parse_compound(p) {
        Some(c) => parts.push({ combinator: AdjacentSibling, compound: c })
        None => return None
      }
    } else if is_delim(nxt, '~') {
      p.pos += 1
      let _ = p.skip_ws()
      match parse_compound(p) {
        Some(c) => parts.push({ combinator: GeneralSibling, compound: c })
        None => return None
      }
    } else {
      if !had_ws {
        return None
      }
      match parse_compound(p) {
        Some(c) => parts.push({ combinator: Descendant, compound: c })
        None => return None
      }
    }
  }
  Some({ parts: parts })
}

fn parse_selector_list_inner(p : SelParser, stop_rparen : Bool) -> Array[Selector]? {
  let out : Array[Selector] = []
  while true {
    let _ = p.skip_ws()
    match parse_complex(p, stop_rparen) {
      Some(s) => out.push(s)
      None => return None
    }
    let _ = p.skip_ws()
    match p.peek() {
      Comma => {
        p.pos += 1
        continue
      }
      RParen => if stop_rparen {
        break
      } else {
        return None
      }
      Eof => if !stop_rparen {
        break
      } else {
        return None
      }
      _ => return None
    }
  }
  if out.length() == 0 {
    None
  } else {
    Some(out)
  }
}

// token 序列（选择器前导）→ 选择器列表；非法返回 None。
pub fn parse_selector_tokens(tokens : Array[Token]) -> Array[Selector]? {
  let toks : Array[Token] = []
  for t in tokens {
    match t {
      Eof => ()
      _ => toks.push(t)
    }
  }
  toks.push(Eof)
  let p = SelParser::new(toks)
  parse_selector_list_inner(p, false)
}

pub fn parse_selector_list(source : String) -> Array[Selector]? {
  parse_selector_tokens(tokenize(source))
}

pub fn parse_selector(source : String) -> Selector? {
  match parse_selector_list(source) {
    Some(sels) =>
      if sels.length() == 1 {
        Some(sels[0])
      } else {
        None
      }
    None => None
  }
}

// ===========================================================================
// specificity
// ===========================================================================

fn max_specificity(sels : Array[Selector]) -> Specificity {
  let mut best = Specificity::new()
  for s in sels {
    let sp = selector_specificity(s)
    if Specificity::compare(sp, best) > 0 {
      best = sp
    }
  }
  best
}

fn compound_specificity(c : CompoundSelector) -> Specificity {
  let mut spec = Specificity::new()
  if c.id is Some(_) {
    spec = { inline: 0, ids: spec.ids + 1, classes: spec.classes, types: spec.types }
  }
  spec = {
    inline: 0,
    ids: spec.ids,
    classes: spec.classes + c.classes.length() + c.attrs.length(),
    types: spec.types,
  }
  if c.tag is Some(_) {
    spec = { inline: 0, ids: spec.ids, classes: spec.classes, types: spec.types + 1 }
  }
  for p in c.pseudos {
    match p {
      Not(args) | Is(args) => {
        spec = spec.add(max_specificity(args))
      }
      Where(_) => ()
      _ => {
        spec = { inline: 0, ids: spec.ids, classes: spec.classes + 1, types: spec.types }
      }
    }
  }
  spec
}

pub fn selector_specificity(sel : Selector) -> Specificity {
  let mut spec = Specificity::new()
  for part in sel.parts {
    spec = spec.add(compound_specificity(part.compound))
  }
  spec
}

pub fn Selector::specificity(self : Selector) -> Specificity {
  selector_specificity(self)
}

// ===========================================================================
// 伪类状态
// ===========================================================================

pub struct PseudoState {
  hover : Bool
  active : Bool
  focus : Bool
  focus_visible : Bool
  focus_within : Bool
  checked : Bool
  disabled : Bool
  enabled : Bool
  link : Bool
  visited : Bool
}

pub fn PseudoState::none() -> PseudoState {
  {
    hover: false,
    active: false,
    focus: false,
    focus_visible: false,
    focus_within: false,
    checked: false,
    disabled: false,
    enabled: false,
    link: false,
    visited: false,
  }
}

fn ps_with(
  s : PseudoState,
  hover? : Bool = false,
  active? : Bool = false,
  focus? : Bool = false,
  focus_visible? : Bool = false,
  focus_within? : Bool = false,
  checked? : Bool = false,
  disabled? : Bool = false,
  enabled? : Bool = false,
  link? : Bool = false,
  visited? : Bool = false,
) -> PseudoState {
  {
    hover: hover || s.hover,
    active: active || s.active,
    focus: focus || s.focus,
    focus_visible: focus_visible || s.focus_visible,
    focus_within: focus_within || s.focus_within,
    checked: checked || s.checked,
    disabled: disabled || s.disabled,
    enabled: enabled || s.enabled,
    link: link || s.link,
    visited: visited || s.visited,
  }
}

pub fn PseudoState::with_checked(self : PseudoState) -> PseudoState {
  ps_with(self, checked=true)
}

pub fn PseudoState::with_disabled(self : PseudoState) -> PseudoState {
  ps_with(self, disabled=true)
}

pub fn PseudoState::with_enabled(self : PseudoState) -> PseudoState {
  ps_with(self, enabled=true)
}

pub fn PseudoState::with_focus(self : PseudoState) -> PseudoState {
  ps_with(self, focus=true, focus_visible=true)
}

pub fn PseudoState::with_hover(self : PseudoState) -> PseudoState {
  ps_with(self, hover=true)
}

pub fn PseudoState::with_visited(self : PseudoState) -> PseudoState {
  ps_with(self, visited=true)
}

pub struct PseudoContext {
  hovered : Int
  active : Int
  focused : Int
  states : Map[Int, PseudoState]
}

pub fn PseudoContext::new() -> PseudoContext {
  { hovered: -1, active: -1, focused: -1, states: Map([]) }
}

pub fn PseudoContext::with_hover(self : PseudoContext, node : Int) -> PseudoContext {
  { hovered: node, active: self.active, focused: self.focused, states: self.states }
}

pub fn PseudoContext::with_active(self : PseudoContext, node : Int) -> PseudoContext {
  { hovered: self.hovered, active: node, focused: self.focused, states: self.states }
}

pub fn PseudoContext::with_focus(self : PseudoContext, node : Int) -> PseudoContext {
  { hovered: self.hovered, active: self.active, focused: node, states: self.states }
}

pub fn PseudoContext::with_state(self : PseudoContext, node : Int, state : PseudoState) -> PseudoContext {
  self.states.set(node, state)
  self
}

pub fn PseudoContext::with_states(self : PseudoContext, states : Map[Int, PseudoState]) -> PseudoContext {
  { hovered: self.hovered, active: self.active, focused: self.focused, states }
}

// ===========================================================================
// 匹配
// ===========================================================================

fn is_self_or_ancestor(doc : @dom.Document, ancestor : Int, node : Int) -> Bool {
  if ancestor < 0 || node < 0 {
    return false
  }
  let mut cur = node
  while cur != @dom.NO_NODE {
    if cur == ancestor {
      return true
    }
    cur = doc.parent(cur)
  }
  false
}

fn is_form_control(tag : String) -> Bool {
  match tag {
    "input" | "button" | "select" | "textarea" | "option" | "optgroup"
    | "fieldset" | "meter" | "progress" => true
    _ => false
  }
}

fn effective_state(doc : @dom.Document, node : Int, ctx : PseudoContext) -> PseudoState {
  let base = match ctx.states.get(node) {
    Some(s) => s
    None => PseudoState::none()
  }
  let tag = doc.tag(node)
  let hover = base.hover ||
    (ctx.hovered != -1 && is_self_or_ancestor(doc, node, ctx.hovered))
  let active = base.active ||
    (ctx.active != -1 && is_self_or_ancestor(doc, node, ctx.active))
  let focus = base.focus || ctx.focused == node
  let focus_within = base.focus_within ||
    (ctx.focused != -1 && is_self_or_ancestor(doc, node, ctx.focused))
  let focus_visible = base.focus_visible || focus
  let checked = base.checked || doc.has_attr(node, "checked") ||
    (tag == "option" && doc.has_attr(node, "selected"))
  let disabled = base.disabled || doc.has_attr(node, "disabled")
  let enabled = base.enabled || (is_form_control(tag) && !disabled)
  let link = base.link || ((tag == "a" || tag == "area") && doc.has_attr(node, "href"))
  let visited = base.visited
  { hover, active, focus, focus_visible, focus_within, checked, disabled, enabled, link, visited }
}

fn nth_matches(index : Int, a : Int, b : Int) -> Bool {
  let diff = index - b
  if a == 0 {
    diff == 0
  } else {
    diff % a == 0 && diff / a >= 0
  }
}

fn element_prev_sibling(doc : @dom.Document, node : Int) -> Int {
  let mut cur = doc.prev_sibling(node)
  while cur != @dom.NO_NODE {
    if doc.is_element(cur) {
      return cur
    }
    cur = doc.prev_sibling(cur)
  }
  @dom.NO_NODE
}

fn pseudo_needs_state(p : PseudoClass) -> Bool {
  match p {
    Hover | Active | Focus | FocusVisible | FocusWithin | Checked | Disabled
    | Enabled | Link | Visited => true
    _ => false
  }
}

fn match_attr(doc : @dom.Document, node : Int, a : AttrSelector) -> Bool {
  match doc.get_attr(node, a.name) {
    None => false
    Some(actual) => {
      let av = if a.case_insensitive { actual.to_lower() } else { actual }
      let want = if a.case_insensitive { a.value.to_lower() } else { a.value }
      match a.op {
        Exists => true
        Equals => av == want
        Includes => {
          if want.is_empty() { return false }
          let mut found = false
          let n = av.length()
          let mut i = 0
          while i < n {
            while i < n && (av[i].to_int() == 32 || av[i].to_int() == 9 || av[i].to_int() == 10 || av[i].to_int() == 13) {
              i += 1
            }
            let s = i
            while i < n && !(av[i].to_int() == 32 || av[i].to_int() == 9 || av[i].to_int() == 10 || av[i].to_int() == 13) {
              i += 1
            }
            if i - s == want.length() && av[s:i].to_owned() == want {
              found = true
              break
            }
          }
          found
        }
        DashMatch => av == want || av.has_prefix(want + "-")
        Prefix => !want.is_empty() && av.has_prefix(want)
        Suffix => !want.is_empty() && av.has_suffix(want)
        Substring => !want.is_empty() && av.find(want) is Some(_)
      }
    }
  }
}

fn match_pseudo(
  doc : @dom.Document,
  node : Int,
  p : PseudoClass,
  ctx : PseudoContext,
  st : PseudoState,
) -> Bool {
  match p {
    Hover => st.hover
    Active => st.active
    Focus => st.focus
    FocusVisible => st.focus_visible
    FocusWithin => st.focus_within
    Checked => st.checked
    Disabled => st.disabled
    Enabled => st.enabled
    Root => doc.html != @dom.NO_NODE && node == doc.html
    Empty => {
      let mut c = doc.first_child(node)
      let mut empty = true
      while c != @dom.NO_NODE {
        if doc.is_element(c) {
          empty = false
          break
        }
        if doc.is_text(c) && doc.nodes[c].text.length() > 0 {
          empty = false
          break
        }
        c = doc.next_sibling(c)
      }
      empty
    }
    FirstChild => doc.nodes[node].elem_index == 1
    LastChild => {
      let par = doc.parent(node)
      par != @dom.NO_NODE && doc.nodes[node].elem_index == doc.nodes[par].elem_count && doc.nodes[par].elem_count > 0
    }
    OnlyChild => {
      let par = doc.parent(node)
      par != @dom.NO_NODE && doc.nodes[node].elem_index == 1 && doc.nodes[par].elem_count == 1
    }
    FirstOfType => {
      let tag = doc.tag(node)
      let mut cur = element_prev_sibling(doc, node)
      let mut ok = true
      while cur != @dom.NO_NODE {
        if doc.tag(cur) == tag {
          ok = false
          break
        }
        cur = element_prev_sibling(doc, cur)
      }
      ok
    }
    LastOfType => {
      let tag = doc.tag(node)
      let mut cur = doc.next_sibling(node)
      let mut ok = true
      while cur != @dom.NO_NODE {
        if doc.is_element(cur) && doc.tag(cur) == tag {
          ok = false
          break
        }
        cur = doc.next_sibling(cur)
      }
      ok
    }
    NthChild(a, b) => nth_matches(doc.nodes[node].elem_index, a, b)
    NthLastChild(a, b) => {
      let par = doc.parent(node)
      if par == @dom.NO_NODE {
        nth_matches(1, a, b)
      } else {
        let idx = doc.nodes[par].elem_count - doc.nodes[node].elem_index + 1
        nth_matches(idx, a, b)
      }
    }
    Not(args) => {
      let mut matched = false
      for s in args {
        if matches_selector(doc, node, s, ctx) {
          matched = true
          break
        }
      }
      !matched
    }
    Is(args) | Where(args) => {
      let mut matched = false
      for s in args {
        if matches_selector(doc, node, s, ctx) {
          matched = true
          break
        }
      }
      matched
    }
    Link => st.link
    Visited => st.visited
  }
}

fn match_compound(
  doc : @dom.Document,
  node : Int,
  c : CompoundSelector,
  ctx : PseudoContext,
) -> Bool {
  if !doc.is_element(node) {
    return false
  }
  match c.tag {
    Some(t) => if doc.tag(node) != t { return false }
    None => ()
  }
  match c.id {
    Some(v) => match doc.get_attr(node, "id") {
      Some(actual) => if actual != v { return false }
      None => return false
    }
    None => ()
  }
  if c.classes.length() > 0 {
    match doc.get_attr(node, "class") {
      Some(class_attr) => {
        for cls in c.classes {
          if !@dom.has_class_token(class_attr, cls) {
            return false
          }
        }
      }
      None => return false
    }
  }
  for a in c.attrs {
    if !match_attr(doc, node, a) {
      return false
    }
  }
  if c.pseudos.length() > 0 {
    let mut need_state = false
    for p in c.pseudos {
      if pseudo_needs_state(p) {
        need_state = true
        break
      }
    }
    let st = if need_state {
      effective_state(doc, node, ctx)
    } else {
      PseudoState::none()
    }
    for p in c.pseudos {
      if !match_pseudo(doc, node, p, ctx, st) {
        return false
      }
    }
  }
  true
}

fn match_from(
  doc : @dom.Document,
  node : Int,
  sel : Selector,
  idx : Int,
  ctx : PseudoContext,
) -> Bool {
  if !match_compound(doc, node, sel.parts[idx].compound, ctx) {
    return false
  }
  if idx == 0 {
    return true
  }
  let comb = sel.parts[idx].combinator
  match comb {
    Descendant => {
      let mut cur = doc.parent(node)
      while cur != @dom.NO_NODE {
        if doc.is_element(cur) && match_from(doc, cur, sel, idx - 1, ctx) {
          return true
        }
        cur = doc.parent(cur)
      }
      false
    }
    Child => {
      let par = doc.parent(node)
      par != @dom.NO_NODE && doc.is_element(par) && match_from(doc, par, sel, idx - 1, ctx)
    }
    AdjacentSibling => {
      let prev = element_prev_sibling(doc, node)
      prev != @dom.NO_NODE && match_from(doc, prev, sel, idx - 1, ctx)
    }
    GeneralSibling => {
      let mut cur = element_prev_sibling(doc, node)
      while cur != @dom.NO_NODE {
        if match_from(doc, cur, sel, idx - 1, ctx) {
          return true
        }
        cur = element_prev_sibling(doc, cur)
      }
      false
    }
  }
}

pub fn matches_selector(
  doc : @dom.Document,
  node : Int,
  sel : Selector,
  ctx : PseudoContext,
) -> Bool {
  if sel.parts.length() == 0 || !doc.is_element(node) {
    return false
  }
  match_from(doc, node, sel, sel.parts.length() - 1, ctx)
}

pub fn selector_to_string(sel : Selector) -> String {
  let sb = StringBuilder()
  for k, part in sel.parts {
    if k > 0 {
      match part.combinator {
        Descendant => sb.write_string(" ")
        Child => sb.write_string(" > ")
        AdjacentSibling => sb.write_string(" + ")
        GeneralSibling => sb.write_string(" ~ ")
      }
    }
    let c = part.compound
    match c.tag {
      Some(t) => sb.write_string(t)
      None => if c.id is None && c.classes.length() == 0 && c.attrs.length() == 0 && c.pseudos.length() == 0 {
        sb.write_string("*")
      }
    }
    match c.id {
      Some(v) => {
        sb.write_string("#")
        sb.write_string(v)
      }
      None => ()
    }
    for cl in c.classes {
      sb.write_string(".")
      sb.write_string(cl)
    }
    for a in c.attrs {
      sb.write_string("[")
      sb.write_string(a.name)
      sb.write_string("]")
    }
    for p in c.pseudos {
      match p {
        Hover => sb.write_string(":hover")
        Active => sb.write_string(":active")
        Focus => sb.write_string(":focus")
        FocusVisible => sb.write_string(":focus-visible")
        FocusWithin => sb.write_string(":focus-within")
        Checked => sb.write_string(":checked")
        Disabled => sb.write_string(":disabled")
        Enabled => sb.write_string(":enabled")
        Root => sb.write_string(":root")
        Empty => sb.write_string(":empty")
        FirstChild => sb.write_string(":first-child")
        LastChild => sb.write_string(":last-child")
        OnlyChild => sb.write_string(":only-child")
        FirstOfType => sb.write_string(":first-of-type")
        LastOfType => sb.write_string(":last-of-type")
        NthChild(a, b) => sb.write_string(":nth-child(" + a.to_string() + "n+" + b.to_string() + ")")
        NthLastChild(a, b) => sb.write_string(":nth-last-child(" + a.to_string() + "n+" + b.to_string() + ")")
        Not(_) => sb.write_string(":not(...)")
        Is(_) => sb.write_string(":is(...)")
        Where(_) => sb.write_string(":where(...)")
        Link => sb.write_string(":link")
        Visited => sb.write_string(":visited")
      }
    }
  }
  sb.to_string()
}
