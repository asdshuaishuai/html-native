// engine/dom — hn engine 自用 DOM（arena 数组 + 稳定 Int 节点 id）
//
// 设计取舍:
//   * 文档拥有一块 `nodes : Array[Node]`，节点 id == 下标，创建后永不复用/移动，
//     因此 computed style、事件命中、布局缓存都可以直接用 Int 做索引/键。
//   * 只支持 append-only 构造（解析器、Markdown 直染、片段插入都走 append）：
//     `append_child` 维护 parent/first_child/last_child/prev_sibling/next_sibling，
//     并维护每个元素的 `elem_index`（在元素兄弟中的 1-based 序号）与父节点的
//     `elem_count`（元素子节点数），所以 `:nth-child/:first-child/:last-child`
//     匹配是 O(1)，不会在 2000 卡场景退化成 O(n²)。
//   * 没有 remove/insert_before（v1 不需要）; 若后续加入，需要重算 elem_index。
//   * `Document` 是节点 0（DocumentRoot）；`doc.html/head/body` 是隐式结构的入口
//     （解析器保证存在；手搓 DOM 时可为 NO_NODE）。
//   * 属性是保序的 `Array[Attr]`，name 由解析器小写化；查找为线性（元素属性通常
//     < 10 个）。id/class 查询走全表扫描 + 无分配 class token 匹配。
//   * MoonBit String 是 UTF-16；`s[i]` 是 UInt16 code unit，`.to_int()` 后可比较。

pub const NO_NODE : Int = -1

fn is_element_kind(k : NodeKind) -> Bool {
  match k {
    Element => true
    _ => false
  }
}

fn is_text_kind(k : NodeKind) -> Bool {
  match k {
    Text => true
    _ => false
  }
}

fn is_comment_kind(k : NodeKind) -> Bool {
  match k {
    Comment => true
    _ => false
  }
}

pub enum NodeKind {
  DocumentRoot
  Doctype
  Element
  Text
  Comment
}

pub struct Attr {
  name : String
  mut value : String
}

pub struct Node {
  kind : NodeKind
  // Element: 小写标签名；其它节点为 ""
  tag : String
  // Element: 保序属性表；Doctype: 可选 public/system（name 存在 tag 里）
  mut attrs : Array[Attr]
  // Text/Comment: 内容；Doctype: doctype name
  mut text : String
  mut parent : Int
  mut first_child : Int
  mut last_child : Int
  mut prev_sibling : Int
  mut next_sibling : Int
  mut child_count : Int
  // 1-based index among element siblings (0 for non-elements)
  mut elem_index : Int
  // number of element children (valid for elements/root)
  mut elem_count : Int
}

pub struct Document {
  nodes : Array[Node]
  root : Int
  mut html : Int
  mut head : Int
  mut body : Int
  mut doctype : Int
  mut version : Int
}

// ---------------------------------------------------------------------------
// 构造
// ---------------------------------------------------------------------------

fn mk_node(kind : NodeKind, tag : String, text : String) -> Node {
  {
    kind,
    tag,
    attrs: [],
    text,
    parent: NO_NODE,
    first_child: NO_NODE,
    last_child: NO_NODE,
    prev_sibling: NO_NODE,
    next_sibling: NO_NODE,
    child_count: 0,
    elem_index: 0,
    elem_count: 0,
  }
}

pub fn Document::new() -> Document {
  {
    nodes: [mk_node(DocumentRoot, "", "")],
    root: 0,
    html: NO_NODE,
    head: NO_NODE,
    body: NO_NODE,
    doctype: NO_NODE,
    version: 1,
  }
}

pub fn Document::create_element(
  self : Document,
  tag : String,
  attrs : Array[Attr],
) -> Int {
  let id = self.nodes.length()
  let n = mk_node(Element, tag, "")
  n.attrs = attrs
  self.nodes.push(n)
  id
}

pub fn Document::set_html(self : Document, id : Int) -> Unit {
  self.html = id
}

pub fn Document::set_head(self : Document, id : Int) -> Unit {
  self.head = id
}

pub fn Document::set_body(self : Document, id : Int) -> Unit {
  self.body = id
}

pub fn Document::set_doctype(self : Document, id : Int) -> Unit {
  self.doctype = id
}

pub fn Document::version(self : Document) -> Int { self.version }

fn Document::bump_ver(self : Document) -> Unit { self.version = self.version + 1 }

pub fn Document::create_text(self : Document, text : String) -> Int {
  self.bump_ver()
  let id = self.nodes.length()
  self.nodes.push(mk_node(Text, "", text))
  id
}

pub fn Document::create_comment(self : Document, text : String) -> Int {
  self.bump_ver()
  let id = self.nodes.length()
  self.nodes.push(mk_node(Comment, "", text))
  id
}

pub fn Document::create_doctype(
  self : Document,
  name : String,
  public_id : String?,
  system_id : String?,
) -> Int {
  self.bump_ver()
  let id = self.nodes.length()
  let n = mk_node(Doctype, name, name)
  match public_id {
    Some(s) => n.attrs.push({ name: "public", value: s })
    None => ()
  }
  match system_id {
    Some(s) => n.attrs.push({ name: "system", value: s })
    None => ()
  }
  self.nodes.push(n)
  id
}

fn reindex_element_children(doc : Document, parent : Int) -> Unit {
  let mut idx = 0
  let mut cur = doc.nodes[parent].first_child
  while cur != NO_NODE {
    if is_element_kind(doc.nodes[cur].kind) {
      idx += 1
      doc.nodes[cur].elem_index = idx
    }
    cur = doc.nodes[cur].next_sibling
  }
  doc.nodes[parent].elem_count = idx
}

pub fn Document::insert_before(self : Document, parent : Int, child : Int, at : Int) -> Unit {
  self.bump_ver()
  if parent < 0 || parent >= self.nodes.length() || child < 0 || child >= self.nodes.length() || child == parent {
    return
  }
  if at < 0 || at >= self.nodes.length() || self.nodes[at].parent != parent || at == child {
    if at == child { return }
    self.append_child(parent, child)
    return
  }
  // 防环
  let mut cur = parent
  while cur != NO_NODE {
    if cur == child { return }
    cur = self.nodes[cur].parent
  }
  if self.nodes[child].parent != NO_NODE {
    self.detach(child)
  }
  let r = self.nodes[at]
  let prev = r.prev_sibling
  let c = self.nodes[child]
  c.parent = parent
  c.prev_sibling = prev
  c.next_sibling = at
  r.prev_sibling = child
  if prev != NO_NODE {
    self.nodes[prev].next_sibling = child
  } else {
    self.nodes[parent].first_child = child
  }
  self.nodes[parent].child_count = self.nodes[parent].child_count + 1
  reindex_element_children(self, parent)
}

pub fn Document::append_child(self : Document, parent : Int, child : Int) -> Unit {
  self.bump_ver()
  if parent < 0 || parent >= self.nodes.length() {
    return
  }
  if child < 0 || child >= self.nodes.length() || child == parent {
    return
  }
  // 防环：child 不能是 parent 的祖先
  let mut cur = parent
  while cur != NO_NODE {
    if cur == child {
      return
    }
    cur = self.nodes[cur].parent
  }
  // 已挂过则先摘除旧链接（append-only 语义下的安全兜底）
  let old_parent = self.nodes[child].parent
  if old_parent != NO_NODE {
    self.detach(child)
  }
  let p = self.nodes[parent]
  let c = self.nodes[child]
  c.parent = parent
  c.prev_sibling = p.last_child
  c.next_sibling = NO_NODE
  if p.last_child != NO_NODE {
    self.nodes[p.last_child].next_sibling = child
  } else {
    p.first_child = child
  }
  p.last_child = child
  p.child_count = p.child_count + 1
  if is_element_kind(c.kind) {
    p.elem_count = p.elem_count + 1
    c.elem_index = p.elem_count
  }
}

pub fn Document::detach(self : Document, child : Int) -> Unit {
  self.bump_ver()
  if child < 0 || child >= self.nodes.length() {
    return
  }
  let c = self.nodes[child]
  let parent = c.parent
  if parent == NO_NODE {
    return
  }
  let p = self.nodes[parent]
  if c.prev_sibling != NO_NODE {
    self.nodes[c.prev_sibling].next_sibling = c.next_sibling
  } else {
    p.first_child = c.next_sibling
  }
  if c.next_sibling != NO_NODE {
    self.nodes[c.next_sibling].prev_sibling = c.prev_sibling
  } else {
    p.last_child = c.prev_sibling
  }
  if p.child_count > 0 {
    p.child_count = p.child_count - 1
  }
  c.parent = NO_NODE
  c.prev_sibling = NO_NODE
  c.next_sibling = NO_NODE
  c.elem_index = 0
  reindex_element_children(self, parent)
}

/// 从文档树中移除节点及其整棵子树（arena 节点 id 稳定、不复用；从树中脱离并清空子树链接）。
pub fn Document::remove_subtree(self : Document, id : Int) -> Unit {
  self.bump_ver()
  if id <= 0 || id >= self.nodes.length() || self.nodes[id].parent == NO_NODE {
    return
  }
  let kids : Array[Int] = []
  let mut c = self.nodes[id].first_child
  while c != NO_NODE {
    kids.push(c)
    c = self.nodes[c].next_sibling
  }
  for k in kids {
    self.remove_subtree(k)
  }
  self.detach(id)
  self.nodes[id].first_child = NO_NODE
  self.nodes[id].last_child = NO_NODE
  self.nodes[id].child_count = 0
  self.nodes[id].elem_count = 0
  self.nodes[id].attrs = []
  self.nodes[id].text = ""
}

// 追加文本；若父节点最后一个孩子已是文本节点则合并（减少碎片节点）。
pub fn Document::append_text(self : Document, parent : Int, text : String) -> Unit {
  self.bump_ver()
  if text.is_empty() {
    return
  }
  if parent < 0 || parent >= self.nodes.length() {
    return
  }
  let last = self.nodes[parent].last_child
  if last != NO_NODE && is_text_kind(self.nodes[last].kind) {
    let n = self.nodes[last]
    n.text = n.text + text
    return
  }
  let id = self.create_text(text)
  self.append_child(parent, id)
}

// ---------------------------------------------------------------------------
// 读取
// ---------------------------------------------------------------------------

pub fn Document::tag(self : Document, id : Int) -> String {
  if id >= 0 && id < self.nodes.length() {
    self.nodes[id].tag
  } else {
    ""
  }
}

pub fn Document::is_element(self : Document, id : Int) -> Bool {
  id >= 0 && id < self.nodes.length() && is_element_kind(self.nodes[id].kind)
}

pub fn Document::is_text(self : Document, id : Int) -> Bool {
  id >= 0 && id < self.nodes.length() && is_text_kind(self.nodes[id].kind)
}

pub fn Document::is_comment(self : Document, id : Int) -> Bool {
  id >= 0 && id < self.nodes.length() && is_comment_kind(self.nodes[id].kind)
}

pub fn Document::node_kind(self : Document, id : Int) -> NodeKind {
  if id >= 0 && id < self.nodes.length() {
    self.nodes[id].kind
  } else {
    Comment
  }
}

pub fn Document::parent(self : Document, id : Int) -> Int {
  if id >= 0 && id < self.nodes.length() {
    self.nodes[id].parent
  } else {
    NO_NODE
  }
}

pub fn Document::first_child(self : Document, id : Int) -> Int {
  if id >= 0 && id < self.nodes.length() {
    self.nodes[id].first_child
  } else {
    NO_NODE
  }
}

pub fn Document::last_child(self : Document, id : Int) -> Int {
  if id >= 0 && id < self.nodes.length() {
    self.nodes[id].last_child
  } else {
    NO_NODE
  }
}

pub fn Document::next_sibling(self : Document, id : Int) -> Int {
  if id >= 0 && id < self.nodes.length() {
    self.nodes[id].next_sibling
  } else {
    NO_NODE
  }
}

pub fn Document::prev_sibling(self : Document, id : Int) -> Int {
  if id >= 0 && id < self.nodes.length() {
    self.nodes[id].prev_sibling
  } else {
    NO_NODE
  }
}

pub fn Document::child_count(self : Document, id : Int) -> Int {
  if id >= 0 && id < self.nodes.length() {
    self.nodes[id].child_count
  } else {
    0
  }
}

pub fn Document::children(self : Document, id : Int) -> Array[Int] {
  let out : Array[Int] = []
  let mut c = self.first_child(id)
  while c != NO_NODE {
    out.push(c)
    c = self.next_sibling(c)
  }
  out
}

pub fn Document::element_children(self : Document, id : Int) -> Array[Int] {
  let out : Array[Int] = []
  let mut c = self.first_child(id)
  while c != NO_NODE {
    if is_element_kind(self.nodes[c].kind) {
      out.push(c)
    }
    c = self.next_sibling(c)
  }
  out
}

/// 节点是否仍挂在文档根上（detach 后为 false；供查询过滤 ghost 节点）。
pub fn Document::is_attached(self : Document, id : Int) -> Bool {
  if id < 0 || id >= self.nodes.length() {
    return false
  }
  let mut cur = id
  while cur >= 0 && cur < self.nodes.length() {
    if cur == self.root {
      return true
    }
    cur = self.nodes[cur].parent
  }
  false
}

pub fn Document::elements(self : Document) -> Array[Int] {
  let out : Array[Int] = []
  let n = self.nodes.length()
  for i in 0..<n {
    if is_element_kind(self.nodes[i].kind) && self.is_attached(i) {
      out.push(i)
    }
  }
  out
}

pub fn Document::get_attr(self : Document, id : Int, name : String) -> String? {
  if id < 0 || id >= self.nodes.length() {
    return None
  }
  let attrs = self.nodes[id].attrs
  for a in attrs {
    if a.name == name {
      return Some(a.value)
    }
  }
  None
}

pub fn Document::attr(self : Document, id : Int, name : String) -> String {
  match self.get_attr(id, name) {
    Some(v) => v
    None => ""
  }
}

pub fn Document::has_attr(self : Document, id : Int, name : String) -> Bool {
  self.get_attr(id, name) is Some(_)
}

pub fn Document::set_attr(self : Document, id : Int, name : String, value : String) -> Unit {
  self.bump_ver()
  if id < 0 || id >= self.nodes.length() {
    return
  }
  let attrs = self.nodes[id].attrs
  for a in attrs {
    if a.name == name {
      a.value = value
      return
    }
  }
  attrs.push({ name, value })
}

pub fn Document::remove_attr(self : Document, id : Int, name : String) -> Unit {
  self.bump_ver()
  if id < 0 || id >= self.nodes.length() {
    return
  }
  let attrs = self.nodes[id].attrs
  let mut i = 0
  while i < attrs.length() {
    if attrs[i].name == name {
      let _ = attrs.remove(i)
      return
    }
    i += 1
  }
}

/// 属性快照（保序）：供 DOM 导入/克隆等需要枚举全部属性的调用方使用。
pub fn Document::attrs(self : Document, id : Int) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  if id < 0 || id >= self.nodes.length() || !is_element_kind(self.nodes[id].kind) {
    return out
  }
  for a in self.nodes[id].attrs {
    out.push((a.name, a.value))
  }
  out
}

pub fn Document::by_id(self : Document, id_value : String) -> Int? {
  if id_value.is_empty() {
    return None
  }
  let n = self.nodes.length()
  for i in 0..<n {
    if is_element_kind(self.nodes[i].kind) && self.is_attached(i) {
      match self.get_attr(i, "id") {
        Some(v) => if v == id_value { return Some(i) }
        None => ()
      }
    }
  }
  None
}

pub fn Document::elements_by_tag(self : Document, tag : String) -> Array[Int] {
  let out : Array[Int] = []
  let lower = tag.to_lower()
  let n = self.nodes.length()
  for i in 0..<n {
    if is_element_kind(self.nodes[i].kind) && self.is_attached(i) && self.nodes[i].tag == lower {
      out.push(i)
    }
  }
  out
}

pub fn Document::elements_by_class(self : Document, cls : String) -> Array[Int] {
  let out : Array[Int] = []
  let n = self.nodes.length()
  for i in 0..<n {
    if is_element_kind(self.nodes[i].kind) && self.is_attached(i) {
      match self.get_attr(i, "class") {
        Some(v) => if has_class_token(v, cls) { out.push(i) }
        None => ()
      }
    }
  }
  out
}

pub fn Document::elements_by_attr(self : Document, name : String) -> Array[Int] {
  let out : Array[Int] = []
  let n = self.nodes.length()
  for i in 0..<n {
    if is_element_kind(self.nodes[i].kind) && self.is_attached(i) && self.has_attr(i, name) {
      out.push(i)
    }
  }
  out
}

pub fn Document::text_content(self : Document, id : Int) -> String {
  if id < 0 || id >= self.nodes.length() {
    return ""
  }
  let sb = StringBuilder()
  // 显式栈（先序），避免深树递归
  let stack : Array[Int] = [id]
  while stack.length() > 0 {
    let cur = stack.pop().unwrap()
    let n = self.nodes[cur]
    match n.kind {
      Text => sb.write_string(n.text)
      Element | DocumentRoot => {
        let kids = self.children(cur)
        let mut i = kids.length() - 1
        while i >= 0 {
          stack.push(kids[i])
          i -= 1
        }
      }
      _ => ()
    }
  }
  sb.to_string()
}

// ---------------------------------------------------------------------------
// 小工具
// ---------------------------------------------------------------------------

pub fn is_ascii_ws(c : Int) -> Bool {
  c == 32 || c == 9 || c == 10 || c == 13 || c == 12
}

// ASCII 空白分词后的 class token 匹配（不分配；cls 大小写敏感）。
pub fn has_class_token(class_attr : String, cls : String) -> Bool {
  let m = cls.length()
  if m == 0 || class_attr.is_empty() {
    return false
  }
  let n = class_attr.length()
  let mut i = 0
  while i < n {
    while i < n && is_ascii_ws(class_attr[i].to_int()) {
      i += 1
    }
    let start = i
    while i < n && !is_ascii_ws(class_attr[i].to_int()) {
      i += 1
    }
    if i - start == m {
      let mut same = true
      let mut k = 0
      while k < m {
        if class_attr[start + k] != cls[k] {
          same = false
          break
        }
        k += 1
      }
      if same {
        return true
      }
    }
  }
  false
}

// 组装 HTML 属性数组的便捷函数（html 包使用）。
pub fn attr(name : String, value : String) -> Attr {
  { name, value }
}
