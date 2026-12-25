// reload.mbt — 同进程/同窗口热更新辅助：按 id（优先）或 name 保留表单控件的当前值。

struct SavedField {
  tag : String
  dom_id : String
  name : String
  value : String
}

fn capture_form_values(doc : @dom.Document) -> Array[SavedField] {
  let out : Array[SavedField] = []
  for id in doc.elements() {
    if !doc.is_attached(id) { continue }
    let tag = doc.tag(id)
    if tag == "input" {
      let t = attr_str(doc, id, "type")
      if t == "checkbox" || t == "radio" { continue }
      out.push({ tag, dom_id: attr_str(doc, id, "id"), name: attr_str(doc, id, "name"), value: attr_str(doc, id, "value") })
    } else if tag == "textarea" {
      out.push({ tag, dom_id: attr_str(doc, id, "id"), name: attr_str(doc, id, "name"), value: doc.text_content(id) })
    } else if tag == "select" {
      let opts : Array[Int] = []
      for k in doc.children(id) {
        if doc.is_element(k) && doc.tag(k) == "option" { opts.push(k) }
      }
      let mut idx = 0
      for i, o in opts {
        if doc.has_attr(o, "selected") { idx = i; break }
      }
      out.push({ tag, dom_id: attr_str(doc, id, "id"), name: attr_str(doc, id, "name"), value: idx.to_string() })
    }
  }
  out
}

fn apply_saved_fields(doc : @dom.Document, saved : Array[SavedField]) -> Unit {
  let by_id : Map[String, String] = Map([])
  let by_name : Map[String, String] = Map([])
  for f in saved {
    if f.dom_id != "" { by_id.set(f.tag + "#" + f.dom_id, f.value) }
    if f.name != "" { by_name.set(f.tag + "@" + f.name, f.value) }
  }
  for id in doc.elements() {
    if !doc.is_attached(id) { continue }
    let tag = doc.tag(id)
    if tag != "input" && tag != "textarea" && tag != "select" { continue }
    let dom_id = attr_str(doc, id, "id")
    let name = attr_str(doc, id, "name")
    let v_opt = if dom_id != "" && by_id.contains(tag + "#" + dom_id) {
      by_id.get(tag + "#" + dom_id)
    } else if name != "" && by_name.contains(tag + "@" + name) {
      by_name.get(tag + "@" + name)
    } else {
      None
    }
    match v_opt {
      Some(val) => {
        if tag == "input" {
          doc.set_attr(id, "value", val)
        } else if tag == "textarea" {
          for k in doc.children(id) { doc.remove_subtree(k) }
          doc.append_text(id, val)
        } else {
          let mut want = 0
          for ch in val {
            let c = ch.to_int()
            if c >= 48 && c <= 57 { want = want * 10 + (c - 48) } else { break }
          }
          let opts : Array[Int] = []
          for k in doc.children(id) {
            if doc.is_element(k) && doc.tag(k) == "option" { opts.push(k) }
          }
          for j, o in opts {
            if j == want { doc.set_attr(o, "selected", "") } else { doc.remove_attr(o, "selected") }
          }
        }
      }
      None => ()
    }
  }
}
