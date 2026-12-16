// engine/html — `<include src>` 源码级展开（解析前处理）
//
// 取舍：与 C99 引擎同口径 — 解析**之前**把被引文件内容原样拼进源文本，
// 所以被 include 的内容与手写在同一位置完全等价（元素 / <style> / 嵌套
// include / <hn-scene> / <meta name="hn-*> 都自然生效），解析器对 include 零特例。
// 代价：被引片段不是独立解析的 DOM 子树（不需要"片段包装"），但 include
// 展开失败的位置只能是注释占位；且 loader 要由调用方注入（纯逻辑包不碰 fs）。
//
// 路径规则（与 C99 一致）:
//   * src 相对**包含它的文件**所在目录解析；绝对 src（以 '/' 开头）相对应用根。
//   * 词法归一化：消化 `//`、`.`、`..`（`..` 越过根则停在根）；不碰 OS。
//   * 环检测：当前展开链（active stack）中出现同一归一化路径 → 注释占位。
//   * 深度上限默认 8（根文档 = 0），文件配额默认 128 次 include。
//   * 失败（缺失/环/超深/超配额）一律替换为 `<!--include <kind>: <src>-->`
//     注释并记 Diagnostic，不中断整页解析。
//   * 注释内的 `<include>` 不展开；无 src 属性的 `<include>` 整个丢弃。
//   * `<include src="...">` 自闭合与否都支持（`>` 结束或 `/>`）。

pub struct IncludeResult {
  text : String
  files : Array[String]
  errors : Array[Diagnostic]
}

fn starts_with(s : String, pos : Int, lit : String) -> Bool {
  let n = s.length()
  let m = lit.length()
  if pos + m > n {
    return false
  }
  let mut k = 0
  while k < m {
    if s[pos + k] != lit[k] {
      return false
    }
    k += 1
  }
  true
}

fn find_ci(s : String, from : Int, lit : String) -> Int {
  let n = s.length()
  let m = lit.length()
  let mut i = from
  while i + m <= n {
    if starts_with_ci(s, i, lit) {
      return i
    }
    i += 1
  }
  -1
}

// 词法归一化拼接：base_dir + "/" + src（绝对 src 不拼），消化 ./ ../ //
pub fn normalize_path(base_dir : String, src : String) -> String {
  let is_abs = src.length() > 0 && src[0].to_int() == 47
  let joined = if is_abs {
    src
  } else if base_dir.is_empty() {
    src
  } else {
    base_dir + "/" + src
  }
  let segs : Array[String] = []
  let n = joined.length()
  let mut i = 0
  while i <= n {
    let start = i
    while i < n && joined[i].to_int() != 47 {
      i += 1
    }
    let seg = joined[start:i].to_owned()
    if seg == "" || seg == "." {
      // skip
    } else if seg == ".." {
      if segs.length() > 0 {
        let _ = segs.pop()
      }
    } else {
      segs.push(seg)
    }
    i += 1
  }
  let sb = StringBuilder()
  for k, seg in segs {
    if k > 0 {
      sb.write_string("/")
    }
    sb.write_string(seg)
  }
  sb.to_string()
}

fn dir_of(path : String) -> String {
  let mut i = path.length() - 1
  while i >= 0 {
    if path[i].to_int() == 47 {
      return path[:i].to_owned()
    }
    i -= 1
  }
  ""
}

fn is_ws_cu2(c : Int) -> Bool {
  c == 32 || c == 9 || c == 10 || c == 13 || c == 12
}

// 从 `<include` 处解析属性，返回 (src?, '>' 之后的位置)。找不到 '>' 返回 None。
fn parse_include_tag(s : String, start : Int) -> (String?, Int)? {
  let n = s.length()
  let mut i = start + 8
  let mut src : String? = None
  while i < n {
    while i < n && is_ws_cu2(s[i].to_int()) {
      i += 1
    }
    if i >= n {
      return None
    }
    let c = s[i].to_int()
    if c == 62 {
      return Some((src, i + 1))
    }
    if c == 47 {
      i += 1
      continue
    }
    // 属性名
    let astart = i
    while i < n {
      let cc = s[i].to_int()
      if is_ws_cu2(cc) || cc == 61 || cc == 62 || cc == 47 {
        break
      }
      i += 1
    }
    let aname = ascii_lower(s[astart:i].to_owned())
    while i < n && is_ws_cu2(s[i].to_int()) {
      i += 1
    }
    let mut aval = ""
    if i < n && s[i].to_int() == 61 {
      i += 1
      while i < n && is_ws_cu2(s[i].to_int()) {
        i += 1
      }
      if i < n {
        let q = s[i].to_int()
        if q == 34 || q == 39 {
          i += 1
          let vs = i
          while i < n && s[i].to_int() != q {
            i += 1
          }
          aval = s[vs:i].to_owned()
          if i < n {
            i += 1
          }
        } else {
          let vs = i
          while i < n {
            let vc = s[i].to_int()
            if is_ws_cu2(vc) || vc == 62 {
              break
            }
            i += 1
          }
          aval = s[vs:i].to_owned()
        }
      }
    }
    if aname == "src" && src is None {
      src = Some(aval)
    }
  }
  None
}

priv struct IncState {
  out : StringBuilder
  files : Array[String]
  errors : Array[Diagnostic]
  active : Array[String]
  mut budget : Int
  max_depth : Int
  load : (String) -> String?
}

fn IncState::diag(self : IncState, code : String, message : String, offset : Int) -> Unit {
  self.errors.push(Diagnostic::new(code, message, offset))
}

fn inc_expand(st : IncState, s : String, base : String, depth : Int) -> Unit {
  let n = s.length()
  let mut p = 0
  while p < n {
    // 找下一个 '<'
    let mut i = p
    while i < n && s[i].to_int() != 60 {
      i += 1
    }
    if i >= n {
      st.out.write_substring(s, p, n - p)
      return
    }
    if i > p {
      st.out.write_substring(s, p, i - p)
    }
    // 注释原样保留（注释里的 include 不展开）
    if starts_with(s, i, "<!--") {
      let close = find_sub(s, i + 4, "-->")
      if close >= 0 {
        let stop = close + 3
        st.out.write_substring(s, i, stop - i)
        p = stop
      } else {
        st.out.write_substring(s, i, n - i)
        return
      }
      continue
    }
    if starts_with_ci(s, i, "<include") &&
      (i + 8 >= n ||
        is_ws_cu2(s[i + 8].to_int()) ||
        s[i + 8].to_int() == 62 ||
        s[i + 8].to_int() == 47) {
      match parse_include_tag(s, i) {
        None => {
          // 未闭合的 `<include`：余下原样
          st.out.write_substring(s, i, n - i)
          return
        }
        Some((src_opt, next_pos)) => {
          p = next_pos
          match src_opt {
            None => () // 无 src：整个标签丢弃
            Some(src) => {
              let path = normalize_path(base, src)
              if st.budget <= 0 {
                st.diag(
                  "include_budget",
                  "include file budget exhausted: " + src,
                  i,
                )
                st.out.write_string("<!--include budget: ")
                st.out.write_string(src)
                st.out.write_string("-->")
              } else {
                st.budget -= 1
                let mut cyc = false
                for a in st.active {
                  if a == path {
                    cyc = true
                    break
                  }
                }
                if cyc {
                  st.diag("include_cycle", "include cycle: " + src + " -> " + path, i)
                  st.out.write_string("<!--include cycle: ")
                  st.out.write_string(src)
                  st.out.write_string("-->")
                } else if depth + 1 > st.max_depth {
                  st.diag(
                    "include_too_deep",
                    "include depth > " + st.max_depth.to_string() + ": " + src,
                    i,
                  )
                  st.out.write_string("<!--include too deep: ")
                  st.out.write_string(src)
                  st.out.write_string("-->")
                } else {
                  match (st.load)(path) {
                    None => {
                      st.diag(
                        "include_missing",
                        "include file not found: " + src + " (resolved: " + path + ")",
                        i,
                      )
                      st.out.write_string("<!--include missing: ")
                      st.out.write_string(src)
                      st.out.write_string("-->")
                    }
                    Some(content) => {
                      st.files.push(path)
                      st.active.push(path)
                      inc_expand(st, content, dir_of(path), depth + 1)
                      let _ = st.active.pop()
                    }
                  }
                }
              }
            }
          }
        }
      }
      continue
    }
    // 其它 '<' 原样输出，继续扫描（后续 include 仍可命中）
    st.out.write_string("<")
    p = i + 1
  }
}

pub fn expand_includes(
  source : String,
  load : (String) -> String?,
  base_dir? : String = "",
  max_depth? : Int = 8,
  max_files? : Int = 128,
) -> IncludeResult {
  // 快路径：不含 `<include` 直接返回原文（零拷贝）
  if find_ci(source, 0, "<include") < 0 {
    return { text: source, files: [], errors: [] }
  }
  let st = IncState::{
    out: StringBuilder(),
    files: [],
    errors: [],
    active: [],
    budget: max_files,
    max_depth,
    load,
  }
  inc_expand(st, source, base_dir, 0)
  { text: st.out.to_string(), files: st.files, errors: st.errors }
}
