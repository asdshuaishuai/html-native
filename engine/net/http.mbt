// engine/net — M3 HTTP/1.1 客户端数据层（纯逻辑，native 可测）。
// 仅 http://；请求带 Connection: close，引擎一次性读到 EOF 后 parse_response。
// 契约见 engine/README.md "hn:os ABI v0.4"。

pub(all) struct Url {
  host : String
  port : Int
  path : String
}

pub(all) struct HttpResponse {
  status : Int
  headers : Array[(String, String)]
  body : Bytes
  keep_alive : Bool
}

fn is_digit(c : Int) -> Bool {
  c >= 48 && c <= 57
}

fn lower_ascii(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c >= 65 && c <= 90 {
      sb.write_char((c + 32).unsafe_to_char())
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}

pub fn parse_url(url : String) -> Url? {
  let n = url.length()
  if n < 8 {
    return None
  }
  let secure = if n >= 8 && url[0:8].to_string() == "https://" {
    true
  } else if url[0:7].to_string() == "http://" {
    false
  } else {
    return None
  }
  let rest = if secure { url[8:].to_owned() } else { url[7:].to_owned() }
  let mut host_end = rest.length()
  let mut i = 0
  while i < rest.length() {
    let c = rest[i].to_int()
    if c == 47 || c == 63 || c == 35 {
      host_end = i
      break
    }
    i += 1
  }
  let hostport = rest[0:host_end].to_owned()
  if hostport == "" || hostport.contains("@") {
    return None
  }
  let mut path = if host_end < rest.length() {
    let p = rest[host_end:].to_owned()
    if p[0].to_int() == 63 { "/" + p } else { p }
  } else {
    "/"
  }
  let hash = path.find("#")
  match hash {
    Some(hi) => path = path[0:hi].to_owned()
    None => ()
  }
  if path == "" {
    path = "/"
  }
  // port（支持 IPv6 字面量 [::1]:port）
  let mut host = hostport
  let mut port = if secure { 443 } else { 80 }
  if hostport.length() > 0 && hostport[0].to_int() == 91 {
    let mut close = -1
    let mut bi = 1
    while bi < hostport.length() {
      if hostport[bi].to_int() == 93 {
        close = bi
        break
      }
      bi += 1
    }
    if close < 0 {
      return None
    }
    host = hostport[1:close].to_owned()
    let after = hostport[close + 1:].to_owned()
    if after != "" {
      if after[0].to_int() != 58 {
        return None
      }
      let ps = after[1:].to_owned()
      if ps == "" {
        return None
      }
      let mut v = 0
      for ch in ps {
        let c = ch.to_int()
        if !is_digit(c) {
          return None
        }
        v = v * 10 + (c - 48)
        if v > 65535 {
          return None
        }
      }
      if v <= 0 {
        return None
      }
      port = v
    }
  } else {
    // 只有 1 个 ':' 时视为 host:port（多冒号拒绝；IPv6 必须加方括号）
    let mut colon : Int? = None
    let mut ncolon = 0
    let mut ci = 0
    while ci < hostport.length() {
      if hostport[ci].to_int() == 58 {
        ncolon += 1
        colon = Some(ci)
      }
      ci += 1
    }
    if ncolon > 1 {
      return None
    }
    match colon {
      Some(ci) => {
        host = hostport[0:ci].to_owned()
        let ps = hostport[ci + 1:].to_owned()
        if ps == "" {
          return None
        }
        let mut v = 0
        for ch in ps {
          let c = ch.to_int()
          if !is_digit(c) {
            return None
          }
          v = v * 10 + (c - 48)
          if v > 65535 {
            return None
          }
        }
        if v <= 0 {
          return None
        }
        port = v
      }
      None => ()
    }
  }
  if host == "" {
    return None
  }
  Some({ host: lower_ascii(host), port, path })
}

pub fn build_request(method : String, url : Url, body : String) -> String {
  build_request_with_headers(method, url, body, [])
}

pub fn build_request_with_headers(
  method : String,
  url : Url,
  body : String,
  headers : Array[(String, String)],
) -> String {
  build_request_conn(method, url, body, headers, false)
}

pub fn build_request_conn(
  method : String,
  url : Url,
  body : String,
  headers : Array[(String, String)],
  keep_alive : Bool,
) -> String {
  let m = if method == "" { "GET" } else { method.to_upper() }
  let sb = StringBuilder()
  sb.write_string(m)
  sb.write_string(" ")
  sb.write_string(url.path)
  sb.write_string(" HTTP/1.1\r\nHost: ")
  if url.host.contains(":") {
    sb.write_string("[")
    sb.write_string(url.host)
    sb.write_string("]")
  } else {
    sb.write_string(url.host)
  }
  if url.port != 80 {
    sb.write_string(":")
    sb.write_string(url.port.to_string())
  }
  if keep_alive {
    sb.write_string("\r\nConnection: keep-alive\r\nUser-Agent: hn-engine/0.1\r\n")
  } else {
    sb.write_string("\r\nConnection: close\r\nUser-Agent: hn-engine/0.1\r\n")
  }
  for (hk, hv) in headers {
    // 防止 header 注入：跳过含 CR/LF 的键值
    if hk != "" && !hk.contains("\r") && !hk.contains("\n") && !hv.contains("\r") && !hv.contains("\n") {
      sb.write_string(hk)
      sb.write_string(": ")
      sb.write_string(hv)
      sb.write_string("\r\n")
    }
  }
  let has_body = m != "GET" && m != "HEAD"
  let blen = @utf8.encode(body).length()
  if has_body {
    sb.write_string("Content-Type: application/x-www-form-urlencoded\r\nContent-Length: ")
    sb.write_string(blen.to_string())
    sb.write_string("\r\n")
  }
  sb.write_string("\r\n")
  if has_body {
    sb.write_string(body)
  }
  sb.to_string()
}

pub fn header(resp : HttpResponse, name : String) -> String? {
  let want = lower_ascii(name)
  for (k, v) in resp.headers {
    if lower_ascii(k) == want {
      return Some(v)
    }
  }
  None
}

pub fn body_text(resp : HttpResponse) -> String {
  @utf8.decode_lossy(resp.body)
}

/// 响应是否有明确长度帧（Content-Length 或 chunked）；否则需读到 EOF（Connection: close）。
pub fn response_has_length(raw : Bytes) -> Bool {
  let sep = @utf8.encode("\r\n\r\n")
  let hdr_end = bytes_index(raw, 0, sep)
  if hdr_end < 0 {
    return false
  }
  let hb : FixedArray[Byte] = FixedArray::make(hdr_end, 0)
  for i = 0; i < hdr_end; i = i + 1 {
    hb[i] = raw[i]
  }
  let head = lower_ascii(@utf8.decode_lossy(Bytes::from_array(hb)))
  head.contains("content-length:") || head.contains("transfer-encoding:") && head.contains("chunked")
}

fn bytes_index(b : Bytes, from : Int, needle : Bytes) -> Int {
  let nb = needle.length()
  let n = b.length()
  if nb == 0 {
    return from
  }
  let mut i = from
  while i + nb <= n {
    let mut ok = true
    let mut j = 0
    while j < nb {
      if b[i + j].to_int() != needle[j].to_int() {
        ok = false
        break
      }
      j += 1
    }
    if ok {
      return i
    }
    i += 1
  }
  -1
}

/// 解析完整 HTTP 响应（Connection: close 读到 EOF）；支持 Content-Length / Transfer-Encoding: chunked。
pub fn parse_response(raw : Bytes) -> HttpResponse? {
  let n = raw.length()
  if n < 12 {
    return None
  }
  let sep = @utf8.encode("\r\n\r\n")
  let hdr_end = bytes_index(raw, 0, sep)
  if hdr_end < 0 || hdr_end + 4 > n {
    return None
  }
  // 头部按字节解码（头部是 ASCII/UTF-8）
  let hb : FixedArray[Byte] = FixedArray::make(hdr_end, 0)
  for i = 0; i < hdr_end; i = i + 1 {
    hb[i] = raw[i]
  }
  let head = @utf8.decode_lossy(Bytes::from_array(hb))
  let lines : Array[String] = []
  for lv in head.split("\r\n") {
    lines.push(lv.to_owned())
  }
  if lines.length() == 0 {
    return None
  }
  let status_line = lines[0]
  let parts : Array[String] = []
  for pv in status_line.split(" ") {
    parts.push(pv.to_owned())
  }
  if parts.length() < 2 {
    return None
  }
  if parts[0] != "HTTP/1.1" && parts[0] != "HTTP/1.0" {
    return None
  }
  let mut status = 0
  let ps = parts[1]
  if ps.length() != 3 {
    return None
  }
  let mut si = 0
  while si < 3 {
    let c = ps[si].to_int()
    if !is_digit(c) {
      return None
    }
    status = status * 10 + (c - 48)
    si += 1
  }
  if status < 100 || status > 599 {
    return None
  }
  let headers : Array[(String, String)] = []
  let mut i = 1
  while i < lines.length() {
    let ln = lines[i]
    if ln != "" {
      match ln.find(":") {
        Some(ci) => {
          let k = ln[0:ci].trim().to_owned()
          let v = ln[ci + 1:].trim().to_owned()
          headers.push((k, v))
        }
        None => ()
      }
    }
    i += 1
  }
  let body_start = hdr_end + 4
  let mut body_len = n - body_start
  let mut chunked = false
  for (k, v) in headers {
    if lower_ascii(k) == "transfer-encoding" && lower_ascii(v).contains("chunked") {
      chunked = true
    }
  }
  if !chunked {
    for (k, v) in headers {
      if lower_ascii(k) == "content-length" {
        let mut cl = 0
        let mut any = false
        for ch in v {
          let c = ch.to_int()
          if c == 32 || c == 9 { continue }
          if !is_digit(c) {
            return None
          }
          cl = cl * 10 + (c - 48)
          any = true
        }
        if !any {
          return None
        }
        if cl > n - body_start {
          return None
        }
        body_len = cl
      }
    }
  }
  let mut conn_close = false
  let mut conn_keep = false
  for (k, v) in headers {
    if lower_ascii(k) == "connection" {
      let lv = lower_ascii(v)
      if lv.contains("close") { conn_close = true }
      if lv.contains("keep-alive") { conn_keep = true }
    }
  }
  let http11 = parts[0] == "HTTP/1.1"
  let keep_alive = if http11 { !conn_close } else { conn_keep && !conn_close }
  let body : Bytes = if chunked {
    // 简单 chunked 解码（chunk-size[;ext]\r\n data \r\n ... 0\r\n\r\n）
    let out : Array[Byte] = []
    let mut p = body_start
    let mut ok = true
    while true {
      if p >= n {
        ok = false
        break
      }
      // read size line
      let mut e = p
      while e + 1 < n && !(raw[e].to_int() == 13 && raw[e + 1].to_int() == 10) {
        e += 1
      }
      if e + 1 >= n {
        ok = false
        break
      }
      let sb = StringBuilder()
      let mut q = p
      while q < e {
        let c = raw[q].to_int()
        if c == 59 { break } // ';'
        sb.write_char(c.unsafe_to_char())
        q += 1
      }
      let szs = sb.to_string().trim().to_owned()
      let mut sz = 0
      let mut valid = szs.length() > 0
      for ch in szs {
        let c = ch.to_int()
        let d = if c >= 48 && c <= 57 {
          c - 48
        } else if c >= 65 && c <= 70 {
          c - 55
        } else if c >= 97 && c <= 102 {
          c - 87
        } else {
          -1
        }
        if d < 0 {
          valid = false
          break
        }
        sz = sz * 16 + d
      }
      if !valid {
        ok = false
        break
      }
      p = e + 2
      if sz == 0 {
        break
      }
      if p + sz > n {
        ok = false
        break
      }
      for k = 0; k < sz; k = k + 1 {
        out.push(raw[p + k])
      }
      p += sz
      if p + 1 < n && raw[p].to_int() == 13 && raw[p + 1].to_int() == 10 {
        p += 2
      }
    }
    if !ok {
      return None
    }
    let arr : FixedArray[Byte] = FixedArray::make(out.length(), 0)
    for k = 0; k < out.length(); k = k + 1 {
      arr[k] = out[k]
    }
    Bytes::from_array(arr)
  } else {
    let arr : FixedArray[Byte] = FixedArray::make(body_len, 0)
    for k = 0; k < body_len; k = k + 1 {
      arr[k] = raw[body_start + k]
    }
    Bytes::from_array(arr)
  }
  Some({ status, headers, body, keep_alive })
}
