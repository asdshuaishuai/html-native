// engine/html — 诊断类型
//
// 诊断不抛异常、不中断解析；offset 是源串 UTF-16 下标（近似字符位置）。
// 严重级别由 code 区分（`unterminated_*` / `duplicate_attr` / `stray_end_tag`
// / `include_*` 等），调用方可以按 code 前缀过滤。

pub struct Diagnostic {
  code : String
  message : String
  offset : Int
}

pub fn Diagnostic::new(code : String, message : String, offset : Int) -> Diagnostic {
  { code, message, offset }
}
