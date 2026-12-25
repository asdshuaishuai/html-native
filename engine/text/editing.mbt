// editing.mbt — 文本光标与按 Unicode 码点（scalar value）编辑（纯逻辑，native 可测）。
// 光标位置 pos 以码点下标计：0 <= pos <= 字符数（不是 UTF-8 字节数或 UTF-16 code unit 数）。

pub fn text_char_count(s : String) -> Int {
  let mut n = 0
  for _ in s { n += 1 }
  n
}

/// 返回前 pos 个码点组成的字符串（pos 自动夹紧到 [0, 字符数]）。
pub fn text_prefix_chars(s : String, pos : Int) -> String {
  let sb = StringBuilder()
  let mut i = 0
  for ch in s {
    if i >= pos { break }
    sb.write_char(ch)
    i += 1
  }
  sb.to_string()
}

/// 返回从 pos 开始的剩余码点字符串。
pub fn text_suffix_chars(s : String, pos : Int) -> String {
  let sb = StringBuilder()
  let mut i = 0
  for ch in s {
    if i >= pos { sb.write_char(ch) }
    i += 1
  }
  sb.to_string()
}

/// 在光标 pos 处插入文本 ins，返回 (新字符串, 新光标位置)。
pub fn edit_insert(s : String, pos : Int, ins : String) -> (String, Int) {
  let p = pos.max(0).min(text_char_count(s))
  let left = text_prefix_chars(s, p)
  let right = text_suffix_chars(s, p)
  let next = left + ins + right
  (next, p + text_char_count(ins))
}

/// Backspace：删除光标前一个码点，返回 (新字符串, 新光标位置)。
pub fn edit_backspace(s : String, pos : Int) -> (String, Int) {
  let p = pos.max(0).min(text_char_count(s))
  if p == 0 { return (s, 0) }
  (text_prefix_chars(s, p - 1) + text_suffix_chars(s, p), p - 1)
}

/// Delete：删除光标后一个码点，光标不动。
pub fn edit_delete(s : String, pos : Int) -> (String, Int) {
  let n = text_char_count(s)
  let p = pos.max(0).min(n)
  if p >= n { return (s, p) }
  (text_prefix_chars(s, p) + text_suffix_chars(s, p + 1), p)
}

pub fn edit_left(pos : Int) -> Int { (pos - 1).max(0) }
pub fn edit_right(pos : Int, len : Int) -> Int { (pos + 1).min(len) }

/// 常见 ASCII 文本折行（仅输入框单行用不到，textarea 多行光标按字符索引保持简单线性模型）。
pub fn key_is_text_nav(key : Int) -> Bool {
  // 4=BACKSPACE 5=DELETE 6=LEFT 7=RIGHT 10=HOME 11=END
  key == 4 || key == 5 || key == 6 || key == 7 || key == 10 || key == 11
}
