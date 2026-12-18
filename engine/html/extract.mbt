// engine/html — 从 DOM 提取样式源、外链与内联 style
//
// 调用链（lead 集成参考）:
//   1. `<style>` 块 → style_blocks(doc) → 解析为 CSSOM（@css.parse_stylesheet）
//   2. `<link rel="stylesheet" href>` → stylesheet_links(doc) → 调 loader 读
//      文件（或 href 指向 .css / HTML 片段）→ 解析为 CSSOM
//   3. `style="..."` 属性 → inline_styles(doc) / @style.compute_styles 会自动解析
//   资源引用（href/src）只保留原始字符串，不在这里做 fs/网络。

pub struct StyleBlock {
  node_id : Int
  text : String
  media : String?
}

pub(all) struct StyleLink {
  node_id : Int
  href : String
  media : String?
  rel : String
}

pub struct InlineStyle {
  node_id : Int
  style : String
}

pub fn style_blocks(doc : @dom.Document) -> Array[StyleBlock] {
  let out : Array[StyleBlock] = []
  for id in doc.elements() {
    if doc.tag(id) == "style" {
      out.push({
        node_id: id,
        text: doc.text_content(id),
        media: doc.get_attr(id, "media"),
      })
    }
  }
  out
}

fn rel_has_stylesheet(rel : String) -> Bool {
  let lower = ascii_lower(rel)
  let n = lower.length()
  let mut i = 0
  // 按 ASCII 空白切 token，找 "stylesheet"
  while i < n {
    while i < n && (lower[i].to_int() == 32 || lower[i].to_int() == 9 || lower[i].to_int() == 10 || lower[i].to_int() == 13) {
      i += 1
    }
    let start = i
    while i < n && !(lower[i].to_int() == 32 || lower[i].to_int() == 9 || lower[i].to_int() == 10 || lower[i].to_int() == 13) {
      i += 1
    }
    if i - start == 10 && lower[start:i].to_owned() == "stylesheet" {
      return true
    }
  }
  false
}

pub fn stylesheet_links(doc : @dom.Document) -> Array[StyleLink] {
  let out : Array[StyleLink] = []
  for id in doc.elements() {
    if doc.tag(id) == "link" {
      match doc.get_attr(id, "href") {
        Some(href) => {
          let rel = doc.attr(id, "rel")
          if rel_has_stylesheet(rel) {
            out.push({
              node_id: id,
              href,
              media: doc.get_attr(id, "media"),
              rel,
            })
          }
        }
        None => ()
      }
    }
  }
  out
}

pub fn inline_styles(doc : @dom.Document) -> Array[InlineStyle] {
  let out : Array[InlineStyle] = []
  for id in doc.elements() {
    match doc.get_attr(id, "style") {
      Some(s) => if !s.trim().is_empty() { out.push({ node_id: id, style: s }) }
      None => ()
    }
  }
  out
}
