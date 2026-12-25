// popover.mbt — HTML Popover API（popover / popovertarget）无 JS 声明式支持。
//
// 打开状态用 DOM `open` 属性表示（天然触发 dom_version 变化使样式/布局缓存正确失效）。
// 支持 popovertarget（action: show/hide/toggle）、auto 互斥、外部点击 light dismiss（manual 豁免）与 Esc 关闭。

fn is_popover_elem(doc : @dom.Document, node : Int) -> Bool {
  doc.is_element(node) && doc.has_attr(node, "popover")
}

fn popover_open(doc : @dom.Document, node : Int) -> Bool {
  is_popover_elem(doc, node) && doc.has_attr(node, "open")
}

fn popover_is_manual(doc : @dom.Document, node : Int) -> Bool {
  attr_str(doc, node, "popover").trim().to_lower() == "manual"
}

fn popover_close(doc : @dom.Document, node : Int) -> Unit {
  if doc.has_attr(node, "open") {
    doc.remove_attr(node, "open")
    log_str("popover: close id=" + attr_str(doc, node, "id"))
  }
}

fn popover_open_it(doc : @dom.Document, node : Int) -> Unit {
  if !popover_is_manual(doc, node) {
    for id in doc.elements() {
      if id != node && popover_open(doc, id) && !popover_is_manual(doc, id) {
        popover_close(doc, id)
      }
    }
  }
  if !doc.has_attr(node, "open") {
    doc.set_attr(node, "open", "")
    log_str("popover: open id=" + attr_str(doc, node, "id"))
  }
}

fn pop_in_subtree(doc : @dom.Document, node : Int, root : Int) -> Bool {
  let mut cur = node
  while cur >= 0 && doc.is_element(cur) {
    if cur == root { return true }
    cur = doc.parent(cur)
  }
  false
}

/// 点击事件中的 Popover 处理：返回 (consumed, dom_changed)。
/// - 命中 popovertarget 按钮：按 popovertargetaction 或 toggle 切换目标 popover，consumed=true（阻止后续普通按钮分支二次处理）。
/// - 未命中按钮：对已打开的 non-manual popover 做外部点击 light dismiss（命中 popover 内部时不关闭）。
fn handle_popover_click(doc : @dom.Document, hit : Int) -> (Bool, Bool) {
  if hit < 0 || !doc.is_attached(hit) { return (false, false) }
  let mut cur = hit
  while cur >= 0 && doc.is_element(cur) {
    if doc.has_attr(cur, "popovertarget") {
      let tgt_id = attr_str(doc, cur, "popovertarget")
      let act = attr_str(doc, cur, "popovertargetaction").trim().to_lower()
      match doc.by_id(tgt_id) {
        Some(pop) => {
          if is_popover_elem(doc, pop) {
            let is_open = popover_open(doc, pop)
            let next_open = if act == "show" { true } else if act == "hide" { false } else { !is_open }
            if next_open { popover_open_it(doc, pop) } else { popover_close(doc, pop) }
            return (true, true)
          }
        }
        None => ()
      }
      return (true, false)
    }
    cur = doc.parent(cur)
  }
  // Light dismiss for auto popovers
  let mut changed = false
  for id in doc.elements() {
    if popover_open(doc, id) && !popover_is_manual(doc, id) {
      if !pop_in_subtree(doc, hit, id) {
        popover_close(doc, id)
        changed = true
      }
    }
  }
  (false, changed)
}

fn handle_popover_escape(doc : @dom.Document) -> Bool {
  let mut changed = false
  for id in doc.elements() {
    if popover_open(doc, id) && !popover_is_manual(doc, id) {
      popover_close(doc, id)
      changed = true
    }
  }
  changed
}
