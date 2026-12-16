// engine/dom — HTML 序列化与调试输出

fn is_void_tag(tag : String) -> Bool {
  match tag {
    "area" | "base" | "br" | "col" | "embed" | "hr" | "img" | "input" | "link"
    | "meta" | "param" | "source" | "track" | "wbr" | "basefont" | "bgsound"
    | "frame" | "keygen" => true
    _ => false
  }
}

fn is_raw_text_tag(tag : String) -> Bool {
  match tag {
    "style" | "script" | "xmp" | "iframe" | "noembed" | "noframes" | "plaintext" =>
      true
    _ => false
  }
}

pub fn escape_text(s : String) -> String {
  let n = s.length()
  let mut need = false
  for i in 0..<n {
    let c = s[i].to_int()
    if c == 38 || c == 60 || c == 62 {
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
    if c == 38 || c == 60 || c == 62 {
      if i > start {
        sb.write_substring(s, start, i - start)
      }
      if c == 38 {
        sb.write_string("&amp;")
      } else if c == 60 {
        sb.write_string("&lt;")
      } else {
        sb.write_string("&gt;")
      }
      start = i + 1
    }
  }
  if start < n {
    sb.write_substring(s, start, n - start)
  }
  sb.to_string()
}

pub fn escape_attr(s : String) -> String {
  let n = s.length()
  let mut need = false
  for i in 0..<n {
    let c = s[i].to_int()
    if c == 38 || c == 34 || c == 60 || c == 62 {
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
    if c == 38 || c == 34 || c == 60 || c == 62 {
      if i > start {
        sb.write_substring(s, start, i - start)
      }
      if c == 38 {
        sb.write_string("&amp;")
      } else if c == 34 {
        sb.write_string("&quot;")
      } else if c == 60 {
        sb.write_string("&lt;")
      } else {
        sb.write_string("&gt;")
      }
      start = i + 1
    }
  }
  if start < n {
    sb.write_substring(s, start, n - start)
  }
  sb.to_string()
}

fn serialize_into(doc : Document, id : Int, sb : StringBuilder, raw : Bool) -> Unit {
  if id < 0 || id >= doc.nodes.length() {
    return
  }
  let n = doc.nodes[id]
  match n.kind {
    DocumentRoot => {
      let mut c = n.first_child
      while c != NO_NODE {
        serialize_into(doc, c, sb, false)
        c = doc.nodes[c].next_sibling
      }
    }
    Doctype => {
      sb.write_string("<!DOCTYPE ")
      sb.write_string(n.tag)
      let mut has_pub = false
      let mut has_sys = false
      let mut pub_id = ""
      let mut sys_id = ""
      for a in n.attrs {
        if a.name == "public" {
          has_pub = true
          pub_id = a.value
        } else if a.name == "system" {
          has_sys = true
          sys_id = a.value
        }
      }
      if has_pub {
        sb.write_string(" PUBLIC \"")
        sb.write_string(pub_id)
        sb.write_string("\"")
        sb.write_string(" \"")
        sb.write_string(if has_sys { sys_id } else { "" })
        sb.write_string("\"")
      } else if has_sys {
        sb.write_string(" SYSTEM \"")
        sb.write_string(sys_id)
        sb.write_string("\"")
      }
      sb.write_string(">")
    }
    Comment => {
      sb.write_string("<!--")
      sb.write_string(n.text)
      sb.write_string("-->")
    }
    Text => {
      if raw {
        sb.write_string(n.text)
      } else {
        sb.write_string(escape_text(n.text))
      }
    }
    Element => {
      sb.write_string("<")
      sb.write_string(n.tag)
      for a in n.attrs {
        sb.write_string(" ")
        sb.write_string(a.name)
        if !a.value.is_empty() {
          sb.write_string("=\"")
          sb.write_string(escape_attr(a.value))
          sb.write_string("\"")
        }
      }
      sb.write_string(">")
      let is_void = is_void_tag(n.tag)
      if is_void {
        return
      }
      if is_raw_text_tag(n.tag) {
        let mut c = n.first_child
        while c != NO_NODE {
          serialize_into(doc, c, sb, true)
          c = doc.nodes[c].next_sibling
        }
      } else {
        let mut c = n.first_child
        while c != NO_NODE {
          serialize_into(doc, c, sb, false)
          c = doc.nodes[c].next_sibling
        }
      }
      sb.write_string("</")
      sb.write_string(n.tag)
      sb.write_string(">")
    }
  }
}

// 序列化整个文档（DocumentRoot 的孩子们；不含合成根）。
pub fn Document::to_html(self : Document) -> String {
  let sb = StringBuilder()
  serialize_into(self, self.root, sb, false)
  sb.to_string()
}

// 序列化某个节点（含自身）。
pub fn Document::outer_html(self : Document, id : Int) -> String {
  let sb = StringBuilder()
  serialize_into(self, id, sb, false)
  sb.to_string()
}

// 序列化某个节点的子节点。
pub fn Document::inner_html(self : Document, id : Int) -> String {
  let sb = StringBuilder()
  if id >= 0 && id < self.nodes.length() {
    let mut c = self.nodes[id].first_child
    while c != NO_NODE {
      serialize_into(self, c, sb, false)
      c = self.nodes[c].next_sibling
    }
  }
  sb.to_string()
}

fn dump_into(doc : Document, id : Int, depth : Int, sb : StringBuilder) -> Unit {
  for _ in 0..<depth {
    sb.write_string("  ")
  }
  let n = doc.nodes[id]
  sb.write_string("#")
  sb.write_string(id.to_string())
  sb.write_string(" ")
  match n.kind {
    DocumentRoot => sb.write_string("#document\n")
    Doctype => {
      sb.write_string("<!DOCTYPE ")
      sb.write_string(n.tag)
      sb.write_string(">\n")
    }
    Comment => {
      sb.write_string("#comment \"")
      sb.write_string(n.text)
      sb.write_string("\"\n")
    }
    Text => {
      sb.write_string("#text \"")
      let t = n.text
      if t.length() > 80 {
        sb.write_string(t[:80].to_owned())
        sb.write_string("…")
      } else {
        sb.write_string(t)
      }
      sb.write_string("\"\n")
    }
    Element => {
      sb.write_string("<")
      sb.write_string(n.tag)
      for a in n.attrs {
        sb.write_string(" ")
        sb.write_string(a.name)
        sb.write_string("=\"")
        sb.write_string(a.value)
        sb.write_string("\"")
      }
      sb.write_string(">\n")
    }
  }
  let mut c = n.first_child
  while c != NO_NODE {
    dump_into(doc, c, depth + 1, sb)
    c = doc.nodes[c].next_sibling
  }
}

// 缩进树形调试输出（含节点 id/标签/属性/文本，供核对结构与测试）。
pub fn Document::dump(self : Document) -> String {
  let sb = StringBuilder()
  dump_into(self, self.root, 0, sb)
  sb.to_string()
}
