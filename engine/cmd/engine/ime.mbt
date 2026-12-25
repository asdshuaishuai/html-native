// ime.mbt — IME 组合态输入支持（ADR-002 Phase 1）：
// 区分“已确认文本”（写回 value 属性）与“未上屏组合文本 marked”（仅在绘制时拼接预览并画下划线）。

pub const EV_IME : Int = 12

let ime_marked_text : Ref[String] = { val: "" }
let ime_target_node : Ref[Int] = { val: -1 }

/// 处理 IME 组合事件：
/// - mode 0 (setMarkedText)：更新当前聚焦输入框的组合预览串；空串表示结束组合；
/// - mode 1 (insertText)：上屏提交文本 text 到 value 光标处，清空组合预览；
/// - mode 2 (unmarkText)：结束组合，若还有未提交组合串则按原文保留并入 value（与 AppKit unmark 语义对齐）。
/// 返回是否修改了已确认 value（需 publish_dom_values）。
fn ime_handle_event(doc : @dom.Document, focused : Int, mode : Int, text : String) -> Bool {
  if focused < 0 || !doc.is_attached(focused) {
    ime_marked_text.val = ""
    ime_target_node.val = -1
    return false
  }
  let tag = doc.tag(focused)
  if tag != "input" && tag != "textarea" {
    if mode == 0 { ime_marked_text.val = "" }
    return false
  }
  if mode == 0 {
    ime_marked_text.val = text
    ime_target_node.val = focused
    return false
  }
  if mode == 2 {
    // unmarkText: AppKit 提交当前 marked 文本并清除标记。
    let commit_str = if ime_marked_text.val != "" { ime_marked_text.val } else { text }
    ime_marked_text.val = ""
    ime_target_node.val = -1
    if commit_str == "" { return false }
    return insert_confirmed_text(doc, focused, commit_str)
  }
  // mode == 1: insertText 提交（仅 text；如果 marked 非空先由系统替换 marked 再提交）
  ime_marked_text.val = ""
  ime_target_node.val = focused
  if text == "" { return false }
  insert_confirmed_text(doc, focused, text)
}

fn insert_confirmed_text(doc : @dom.Document, focused : Int, text : String) -> Bool {
  if text_cursor_node.val != focused {
    text_cursor_node.val = focused
    text_cursor_pos.val = @text.text_char_count(field_text_of(doc, focused))
  }
  let cur = field_text_of(doc, focused)
  let (nv, np) = @text.edit_insert(cur, text_cursor_pos.val, text)
  text_cursor_pos.val = np
  if doc.tag(focused) == "input" {
    doc.set_attr(focused, "value", nv)
  } else {
    for k in doc.children(focused) { doc.remove_subtree(k) }
    doc.append_text(focused, nv)
  }
  publish_dom_values(doc)
  log_str("ime: commit value=" + nv + " cursor=" + np.to_string())
  true
}

/// 绘制时用于拼接预览的文本：若焦点在输入框且 marked 非空，返回 (显示文本, 光标位置, 组合串长度)。
fn preview_text_with_ime(doc : @dom.Document, node : Int, base_txt : String) -> (String, Int, Int) {
  if ime_target_node.val == node && ime_marked_text.val != "" {
    let mlen = @text.text_char_count(ime_marked_text.val)
    let base_c = @text.text_char_count(base_txt)
    let cp = if node == focused_node_guess() { text_cursor_pos.val.min(base_c) } else { base_c }
    let left = @text.text_prefix_chars(base_txt, cp)
    let right = @text.text_suffix_chars(base_txt, cp)
    return (left + ime_marked_text.val + right, cp + mlen, mlen)
  }
  (base_txt, text_cursor_pos.val.min(@text.text_char_count(base_txt)).max(0), 0)
}

fn focused_node_guess() -> Int {
  ime_target_node.val
}
