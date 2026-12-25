/// 页面与资源读取（hn:os/app.page / asset），带缓冲扩容重试。
/// 约定见 engine/README.md：返回完整长度；out_cap 不足时只拷贝前缀。

fn load_page() -> String {
  let mut cap = 16384
  let mut attempt = 0
  while attempt < 4 {
    let buf : FixedArray[Byte] = FixedArray::make(cap, 0)
    let n = app_page(buf, cap)
    if n < 0 {
      return ""
    }
    if n <= cap {
      return @utf8.decode_lossy(Bytes::from_array(buf[:n]))
    }
    cap = n + 1
    attempt += 1
  }
  ""
}

/// 读取 app 根下资源；失败返回 None。name 为相对路径（UTF-8）。
fn load_asset(name : String) -> Bytes? {
  // 字体文件通常 >2MB；直接以大缓冲起步，避免 32KB→2.3MB 的二次全量读盘拷贝。
  let initial_cap = if name.has_prefix("@default-") || name.to_lower().ends_with(".ttf") ||
    name.to_lower().ends_with(".otf") || name.to_lower().ends_with(".ttc") { 4 * 1024 * 1024 } else { 32768 }
  let name_bytes = @utf8.encode(name)
  let nb : FixedArray[Byte] = FixedArray::make(name_bytes.length(), 0)
  for i = 0; i < name_bytes.length(); i = i + 1 {
    nb[i] = name_bytes[i]
  }
  let mut cap = initial_cap
  let mut attempt = 0
  while attempt < 5 {
    let buf : FixedArray[Byte] = FixedArray::make(cap, 0)
    let n = app_asset(nb, nb.length(), buf, cap)
    if n < 0 {
      return None
    }
    if n <= cap {
      return Some(Bytes::from_array(buf[:n]))
    }
    cap = n + 1
    attempt += 1
  }
  None
}

fn log_str(s : String) -> Unit {
  let bytes = @utf8.encode(s)
  let arr : FixedArray[Byte] = FixedArray::make(bytes.length(), 0)
  for i = 0; i < bytes.length(); i = i + 1 {
    arr[i] = bytes[i]
  }
  diag_log(arr, bytes.length())
}


/// 读取与页面同名的 sidecar `.css`（宿主 `hn:os/app sidecar_css`）；不存在返回 None。
fn load_sidecar_css() -> String? {
  let mut cap = 32768
  let mut attempt = 0
  while attempt < 5 {
    let buf : FixedArray[Byte] = FixedArray::make(cap, 0)
    let n = app_sidecar_css(buf, cap)
    if n < 0 {
      return None
    }
    if n <= cap {
      return Some(@utf8.decode_lossy(Bytes::from_array(buf[:n])))
    }
    cap = n + 1
    attempt += 1
  }
  None
}
