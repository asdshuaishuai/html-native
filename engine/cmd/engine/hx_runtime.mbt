// hx_runtime.mbt — M3：sys:// / HTTP fetch + hx-* 运行时（DOM 换入后重排重绘）
// 纯逻辑（URL/HTTP/hx 扫描/换入）在 engine/net、engine/hx；本文件只做 host FFI + 事件整合。

fn bytes_to_string(b : Bytes) -> String {
  @utf8.decode_lossy(b)
}

// manifest <meta name="hn-system" content="deny|host,uptime,store,...|*"> 的 sys:// 路由权限。
// 未声明 = 全允许（对齐 C99 示例/旧行为）；"deny"/"none" = 全部拒绝；逗号列表 = 仅允许这些路由前缀。
let hx_system_allow : Ref[Array[String]] = { val: [] }
let hx_kv_deny : Ref[Bool] = { val: false }
let hx_clipboard_deny : Ref[Bool] = { val: false }
let hx_notify_deny : Ref[Bool] = { val: false }

pub fn set_cap_gate(kind : String, spec : String) -> Unit {
  let deny = spec.trim().to_lower() == "deny" || spec.trim().to_lower() == "none"
  match kind {
    "kv" => hx_kv_deny.val = deny
    "clipboard" => hx_clipboard_deny.val = deny
    "notify" => hx_notify_deny.val = deny
    _ => ()
  }
}

pub fn set_system_allow(spec : String) -> Unit {
  let arr : Array[String] = []
  for part in spec.split(",") {
    let p = part.trim().to_owned().to_lower()
    if p != "" {
      arr.push(p)
    }
  }
  hx_system_allow.val = arr
  // 同步给 host 强制（host 默认 deny all，直到收到策略；空/未声明 = "*" 兼容 C99 示例）。
  let hs = if spec.trim() == "" { "*" } else { spec.trim().to_owned() }
  let sb = to_byte_array(hs)
  let _ = system_set_policy(sb, sb.length())
}

pub fn set_system_allow_token(spec : String, token : String) -> Unit {
  let arr : Array[String] = []
  for part in spec.split(",") {
    let p = part.trim().to_owned().to_lower()
    if p != "" {
      arr.push(p)
    }
  }
  hx_system_allow.val = arr
  let hs = if spec.trim() == "" { "*" } else { spec.trim().to_owned() }
  let sb = to_byte_array(hs)
  let tb = to_byte_array(token)
  let _ = system_set_policy_token(sb, sb.length(), tb, tb.length())
}

fn system_route_allowed(url : String) -> Bool {
  if hx_system_allow.val.length() == 0 {
    return true
  }
  let rest = if url.length() > 6 { url[6:].to_owned() } else { "" }
  let mut end = rest.length()
  let mut i = 0
  while i < rest.length() {
    let c = rest[i].to_int()
    if c == 63 || c == 47 {
      end = i
      break
    }
    i += 1
  }
  let route = rest[0:end].to_lower()
  // 独立能力开关（manifest hn-kv / hn-clipboard / hn-notify；默认允许；deny/none 拒绝）。
  if hx_kv_deny.val && route.has_prefix("store") {
    log_str("hx: sys route not allowed by manifest hn-kv: " + url)
    return false
  }
  if hx_clipboard_deny.val && route.has_prefix("clipboard") {
    log_str("hx: sys route not allowed by manifest hn-clipboard: " + url)
    return false
  }
  if hx_notify_deny.val && route.has_prefix("notify") {
    log_str("hx: sys route not allowed by manifest hn-notify: " + url)
    return false
  }
  for a in hx_system_allow.val {
    if a == "*" {
      return true
    }
    if a == "deny" || a == "none" {
      return false
    }
    if route == a || route.has_prefix(a + "/") || a.has_prefix(route + "/") {
      return true
    }
  }
  false
}

fn system_fetch(url : String, body : String) -> String? {
  if !system_route_allowed(url) {
    log_str("hx: sys route not allowed by manifest hn-system: " + url)
    return None
  }
  let ub = to_byte_array(url)
  let bb = to_byte_array(body)
  let mut cap = 16384
  let mut attempt = 0
  while attempt < 5 {
    let out : FixedArray[Byte] = FixedArray::make(cap, 0)
    let n = system_request(ub, ub.length(), bb, bb.length(), out, cap)
    if n < 0 {
      log_str("hx: sys request failed rc=" + n.to_string() + " url=" + url)
      return None
    }
    if n <= cap {
      let b : FixedArray[Byte] = FixedArray::make(n, 0)
      for i = 0; i < n; i = i + 1 {
        b[i] = out[i]
      }
      return Some(bytes_to_string(Bytes::from_array(b)))
    }
    cap = n + 1
    attempt += 1
  }
  None
}

// manifest <meta name="hn-net" content="127.0.0.1,localhost"> 声明的引擎侧主机白名单
// （空/未声明 = 引擎不额外限制，由 host --allow-host 强制；"*" = 引擎不限制）。
let hx_net_allow : Ref[Array[String]] = { val: [] }

pub fn set_net_allow(spec : String) -> Unit {
  let arr : Array[String] = []
  for part in spec.split(",") {
    let p = part.trim().to_owned().to_lower()
    if p != "" {
      arr.push(p)
    }
  }
  hx_net_allow.val = arr
}

fn net_host_allowed(host : String) -> Bool {
  if hx_net_allow.val.length() == 0 {
    return true
  }
  for a in hx_net_allow.val {
    if a == "*" || a == host.to_lower() {
      return true
    }
  }
  false
}

fn resolve_location(base : @net.Url, loc : String) -> String? {
  let l = loc.trim().to_owned()
  if l == "" {
    return None
  }
  if l.has_prefix("http://") {
    return Some(l)
  }
  if l.has_prefix("//") {
    return Some("http://" + l[2:].to_owned())
  }
  if l.has_prefix("/") {
    let hostport = if base.port != 80 { base.host + ":" + base.port.to_string() } else { base.host }
    return Some("http://" + hostport + l)
  }
  if l.has_prefix("https://") || l.contains("://") {
    return None
  }
  // 相对路径：基于 base.path 的目录
  let hostport = if base.port != 80 { base.host + ":" + base.port.to_string() } else { base.host }
  let q = match base.path.find("?") { Some(i) => i; None => base.path.length() }
  let p0 = base.path[0:q].to_owned()
  let mut slash = -1
  let mut i = 0
  while i < p0.length() {
    if p0[i].to_int() == 47 { slash = i }
    i += 1
  }
  let dir = if slash >= 0 { p0[0:slash + 1].to_owned() } else { "/" }
  Some("http://" + hostport + dir + l)
}

// HTTP keep-alive 连接池（key = scheme://host:port；仅复用 keep_alive 响应）。
let http_pool : Map[String, Int32] = Map([])

fn bytes_of(arr : Array[Byte]) -> Bytes {
  let b : FixedArray[Byte] = FixedArray::make(arr.length(), 0)
  for i = 0; i < arr.length(); i = i + 1 {
    b[i] = arr[i]
  }
  Bytes::from_array(b)
}

fn gunzip_body(b : Bytes) -> Bytes? {
  let src : FixedArray[Byte] = FixedArray::make(b.length(), 0)
  for i = 0; i < b.length(); i = i + 1 {
    src[i] = b[i]
  }
  let out : FixedArray[Byte] = FixedArray::make(4 * 1024 * 1024, 0)
  let n = net_gunzip(src, src.length(), out, out.length())
  if n <= 0 {
    return None
  }
  Some(Bytes::from_array(out[0:n]))
}

fn http_fetch(url : String, method : String, body : String, headers : Array[(String, String)]) -> String? {
  let mut cur_url = url
  let mut cur_method = method
  let mut cur_body = body
  let mut hops = 0
  while true {
    match @net.parse_url(cur_url) {
      Some(u) => {
        if !net_host_allowed(u.host) {
          log_str("hx: host not allowed by manifest hn-net: " + u.host)
          return None
        }
        let req = @net.build_request_conn(cur_method, u, cur_body, headers, true)
        let rb = to_byte_array(req)
        let hb = to_byte_array(u.host)
        let secure = cur_url.length() >= 8 && cur_url[0:8].to_string() == "https://"
        let pkey = (if secure { "https" } else { "http" }) + "://" + u.host + ":" + u.port.to_string()
        let mut fd = match http_pool.get(pkey) {
          Some(f) => f
          None => 0
        }
        if fd > 0 {
          log_str("hx: reuse keep-alive fd=" + fd.to_string() + " " + pkey)
        } else {
          fd = if secure { net_tls_connect(hb, hb.length(), u.port) } else { net_connect(hb, hb.length(), u.port) }
          if fd <= 0 {
            log_str("hx: net.connect failed rc=" + fd.to_string() + " host=" + u.host + " port=" + u.port.to_string())
            return None
          }
        }
        let mut off = 0
        let mut write_ok = true
        while off < rb.length() {
          let rem = rb.length() - off
          let chunk : FixedArray[Byte] = FixedArray::make(rem, 0)
          for k = 0; k < rem; k = k + 1 {
            chunk[k] = rb[off + k]
          }
          let n = net_write(fd, chunk, rem)
          if n <= 0 {
            write_ok = false
            break
          }
          off += n
        }
        if !write_ok {
          net_close(fd)
          http_pool.remove(pkey)
          log_str("hx: net.write failed url=" + cur_url)
          return None
        }
        let resp : Array[Byte] = []
        let rbuf : FixedArray[Byte] = FixedArray::make(8192, 0)
        let mut total = 0
        let mut stopped = false
        let mut early : @net.HttpResponse? = None
        while !stopped {
          let n = net_read(fd, rbuf, 8192)
          if n > 0 {
            if total + n > 10 * 1024 * 1024 {
              stopped = true
              break
            }
            for i = 0; i < n; i = i + 1 {
              resp.push(rbuf[i])
            }
            total += n
            // 有长度帧（Content-Length/chunked）时，读够即可停止，保留连接供复用。
            if @net.response_has_length(bytes_of(resp)) {
              match @net.parse_response(bytes_of(resp)) {
                Some(rr) => { early = Some(rr); stopped = true }
                None => ()
              }
            }
          } else {
            stopped = true
          }
        }
        if resp.length() == 0 {
          net_close(fd)
          http_pool.remove(pkey)
          log_str("hx: empty http response url=" + cur_url)
          return None
        }
        let raw : FixedArray[Byte] = FixedArray::make(resp.length(), 0)
        for i = 0; i < resp.length(); i = i + 1 {
          raw[i] = resp[i]
        }
        let parsed = match early { Some(e) => Some(e); None => @net.parse_response(Bytes::from_array(raw)) }
        match parsed {
          Some(r) => {
            if r.keep_alive {
              http_pool.set(pkey, fd)
            } else {
              net_close(fd)
              http_pool.remove(pkey)
            }
            if r.status == 301 || r.status == 302 || r.status == 303 || r.status == 307 || r.status == 308 {
              match @net.header(r, "location") {
                Some(loc) => {
                  if hops >= 3 {
                    log_str("hx: too many redirects url=" + url)
                    return None
                  }
                  match resolve_location(u, loc) {
                    Some(next) => {
                      log_str("hx: redirect " + r.status.to_string() + " " + cur_url + " -> " + next)
                      if r.status == 303 {
                        cur_method = "GET"
                        cur_body = ""
                      }
                      cur_url = next
                      hops += 1
                      continue
                    }
                    None => {
                      log_str("hx: bad redirect location: " + loc)
                      return None
                    }
                  }
                }
                None => {
                  log_str("hx: redirect without location url=" + cur_url)
                  return None
                }
              }
            }
            if r.status >= 400 {
              log_str("hx: http " + r.status.to_string() + " url=" + cur_url)
              return None
            }
            log_str("hx: http " + r.status.to_string() + " " + cur_method + " " + cur_url + " bytes=" + r.body.length().to_string())
            // Content-Encoding: gzip → host zlib 解压（≤4MiB）
            match @net.header(r, "content-encoding") {
              Some(ce) =>
                if ce.to_lower().contains("gzip") {
                  match gunzip_body(r.body) {
                    Some(dec) => return Some(@utf8.decode_lossy(dec))
                    None => {
                      log_str("hx: gzip decode failed url=" + cur_url)
                      return None
                    }
                  }
                }
              None => ()
            }
            return Some(@net.body_text(r))
          }
          None => {
            log_str("hx: bad http response url=" + cur_url)
            return None
          }
        }
      }
      None => {
        log_str("hx: unsupported url " + cur_url)
        return None
      }
    }
  }
  None
}

pub fn hx_fetch(url : String, method : String, body : String, headers : Array[(String, String)]) -> String? {
  if url.length() >= 6 && url[0:6].to_string() == "sys://" {
    system_fetch(url, body)
  } else if url.length() >= 7 && url[0:7].to_string() == "http://" {
    http_fetch(url, method, body, headers)
  } else if url.length() >= 8 && url[0:8].to_string() == "https://" {
    http_fetch(url, method, body, headers)
  } else {
    log_str("hx: fetch unsupported scheme: \"" + url + "\"")
    None
  }
}

fn carrier_url(doc : @dom.Document, node : Int) -> String {
  match doc.get_attr(node, "hx-post") {
    Some(v) => if v != "" { return v }
    None => ()
  }
  match doc.get_attr(node, "hx-get") {
    Some(v) => v
    None => ""
  }
}

fn append_submitter_param(doc : @dom.Document, from_node : Int, form : String, scoped : Bool) -> String {
  if !scoped || from_node < 0 { return form }
  let b = @hx.find_submit_button(doc, from_node)
  if b < 0 || doc.has_attr(b, "disabled") { return form }
  let nm = match doc.get_attr(b, "name") { Some(v) => v; None => "" }
  if nm == "" { return form }
  let val = match doc.get_attr(b, "value") { Some(v) => v; None => "" }
  let pair = @hx.url_encode(nm) + "=" + @hx.url_encode(val)
  if form == "" { pair } else { form + "&" + pair }
}

fn form_scope_root(doc : @dom.Document, carrier : Int, from_node : Int) -> Int {
  if doc.tag(carrier) == "form" { return carrier }
  if from_node >= 0 {
    let f_anc = @hx.find_form_ancestor(doc, from_node)
    if f_anc >= 0 {
      let mut p_anc = doc.parent(f_anc)
      while p_anc >= 0 {
        if p_anc == carrier { return f_anc }
        p_anc = doc.parent(p_anc)
      }
    }
  }
  -1
}

fn hx_perform_node(doc : @dom.Document, carrier : Int, from_node? : Int = -1) -> Bool {
  let url0 = carrier_url(doc, carrier)
  if url0 == "" {
    return false
  }
  let is_post = match doc.get_attr(carrier, "hx-post") {
    Some(v) => v != ""
    None => false
  }
  let method = if is_post { "POST" } else { "GET" }
  let f_root = form_scope_root(doc, carrier, from_node)
  let form_base = if f_root >= 0 { @hx.form_encode_from(doc, f_root) } else { @hx.form_encode(doc) }
  let mut form = append_submitter_param(doc, from_node, form_base, f_root >= 0)
  // hx-vals：JSON 对象，编码为额外表单字段（GET 拼 query / POST 拼 body）。
  match doc.get_attr(carrier, "hx-vals") {
    Some(v) => {
      match @hx.parse_json_object(v) {
        Some(kvs) => {
          for (k, vv) in kvs {
            if form != "" { form = form + "&" }
            form = form + @hx.url_encode(k) + "=" + @hx.url_encode(vv)
          }
        }
        None => log_str("hx: bad hx-vals JSON: " + v)
      }
    }
    None => ()
  }
  // hx-headers：JSON 对象 → 自定义请求头（仅 http://）。
  let headers : Array[(String, String)] = []
  match doc.get_attr(carrier, "hx-headers") {
    Some(v) => {
      match @hx.parse_json_object(v) {
        Some(kvs) => for (k, vv) in kvs { headers.push((k, vv)) }
        None => log_str("hx: bad hx-headers JSON: " + v)
      }
    }
    None => ()
  }
  let req_url = if is_post { url0 } else { @hx.join_query(url0, form) }
  let body = if is_post { form } else { "" }
  let target_attr = match doc.get_attr(carrier, "hx-target") { Some(v) => v; None => "" }
  let swap_attr = match doc.get_attr(carrier, "hx-swap") { Some(v) => v; None => "" }
  let target = @hx.resolve_target(doc, carrier, target_attr)
  if target < 0 {
    log_str("hx: target not found: " + target_attr + " carrier=" + carrier.to_string())
    return false
  }
  let mode = @hx.swap_mode(swap_attr)
  let frag = match hx_fetch(req_url, method, body, headers) {
    Some(f) => f
    None => return false
  }
  let ok = @hx.apply_swap(doc, target, mode, frag)
  let txt = if mode == @hx.SWAP_OUTER { "" } else { doc.text_content(target) }
  log_str("hx: " + method + " " + req_url + " target=" + target.to_string() + " swap=" + mode.to_string() + " ok=" + ok.to_string() + " text=\"" + txt + "\"")
  ok
}

/// 启动时执行 hx-trigger="load"：快照一次（同 C99 run_load_actions，不重复触发自身）。
pub fn hx_run_load(doc : @dom.Document) -> Bool {
  let mut changed = false
  let carriers = @hx.scan(doc)
  for c in carriers {
    if c.load {
      let url = carrier_url(doc, c.node)
      let is_http = (url.length() >= 7 && url[0:7].to_string() == "http://") || (url.length() >= 8 && url[0:8].to_string() == "https://")
      if hx_interactive.val && is_http {
        let _ = hx_every_start(doc, c.node)
      } else if hx_perform_node(doc, c.node) {
        changed = true
      }
    }
  }
  changed
}

/// 表单 input/change 事件触发 hx：若焦点元素或其祖先绑定了 hx-trigger="input"/"change" 则执行请求。
pub fn hx_event_trigger(doc : @dom.Document, node : Int, kind : String) -> Bool {
  if node < 0 || !doc.is_attached(node) { return false }
  let carrier = @hx.find_event_carrier(doc, node, kind)
  if carrier < 0 { return false }
  let url = carrier_url(doc, carrier)
  if url == "" { return false }
  let is_http = (url.has_prefix("http://") || url.has_prefix("https://"))
  if hx_interactive.val && is_http {
    let _ = hx_every_start(doc, carrier)
    return false
  }
  return hx_perform_node(doc, carrier)
}

/// 点击命中：找最近 hx 载体；仅当 trigger 含 click（或默认 click）才执行。
pub fn hx_click_trigger(doc : @dom.Document, hit : Int) -> Bool {
  if hit < 0 {
    return false
  }
  let carrier = @hx.find_carrier(doc, hit)
  if carrier < 0 {
    return false
  }
  let carriers = @hx.scan(doc)
  for c in carriers {
    if c.node == carrier {
      if c.click || (c.submit_event && @hx.is_submit_button(doc, hit)) {
        let url = carrier_url(doc, carrier)
        let is_http = (url.length() >= 7 && url[0:7].to_string() == "http://") || (url.length() >= 8 && url[0:8].to_string() == "https://")
        if hx_interactive.val && is_http {
          let _ = hx_every_start(doc, carrier, from_node=hit)
          return false
        }
        return hx_perform_node(doc, carrier, from_node=hit)
      }
      return false
    }
  }
  false
}


struct HxEveryJob {
  carrier : Int
  url : String
  method : String
  body : String
  headers : Array[(String, String)]
  target : Int
  mode : Int
  fd : Int
  buf : Array[Byte]
  hops : Int
}

let hx_jobs : Ref[Array[HxEveryJob]] = { val: [] }
let hx_interactive : Ref[Bool] = { val: false }

pub fn set_hx_interactive(v : Bool) -> Unit { hx_interactive.val = v }

fn hx_every_parts(doc : @dom.Document, carrier : Int, from_node : Int) -> (String, String, String, Array[(String, String)], Int, Int)? {
  let url0 = carrier_url(doc, carrier)
  if url0 == "" { return None }
  let is_post = match doc.get_attr(carrier, "hx-post") { Some(v) => v != ""; None => false }
  let method = if is_post { "POST" } else { "GET" }
  let f_root = form_scope_root(doc, carrier, from_node)
  let form_base = if f_root >= 0 { @hx.form_encode_from(doc, f_root) } else { @hx.form_encode(doc) }
  let mut form = append_submitter_param(doc, from_node, form_base, f_root >= 0)
  match doc.get_attr(carrier, "hx-vals") {
    Some(v) => match @hx.parse_json_object(v) {
      Some(kvs) => for (k, vv) in kvs {
        if form != "" { form = form + "&" }
        form = form + @hx.url_encode(k) + "=" + @hx.url_encode(vv)
      }
      None => ()
    }
    None => ()
  }
  let headers : Array[(String, String)] = []
  match doc.get_attr(carrier, "hx-headers") {
    Some(v) => match @hx.parse_json_object(v) {
      Some(kvs) => for (k, vv) in kvs { headers.push((k, vv)) }
      None => ()
    }
    None => ()
  }
  let req_url = if is_post { url0 } else { @hx.join_query(url0, form) }
  let body = if is_post { form } else { "" }
  let target_attr = match doc.get_attr(carrier, "hx-target") { Some(v) => v; None => "" }
  let swap_attr = match doc.get_attr(carrier, "hx-swap") { Some(v) => v; None => "" }
  let target = @hx.resolve_target(doc, carrier, target_attr)
  if target < 0 { return None }
  let mode = @hx.swap_mode(swap_attr)
  Some((req_url, method, body, headers, target, mode))
}

fn hx_every_open(job : HxEveryJob) -> HxEveryJob? {
  match @net.parse_url(job.url) {
    Some(u) => {
      if !net_host_allowed(u.host) {
        log_str("hx: host not allowed by manifest hn-net: " + u.host)
        return None
      }
      let req = @net.build_request_conn(job.method, u, job.body, job.headers, true)
      let rb = to_byte_array(req)
      let hb = to_byte_array(u.host)
      let secure = job.url.length() >= 8 && job.url[0:8].to_string() == "https://"
      let fd = if secure { net_tls_connect(hb, hb.length(), u.port) } else { net_connect(hb, hb.length(), u.port) }
      if fd <= 0 {
        log_str("hx: net.connect failed rc=" + fd.to_string() + " host=" + u.host)
        return None
      }
      let mut off = 0
      while off < rb.length() {
        let rem = rb.length() - off
        let chunk : FixedArray[Byte] = FixedArray::make(rem, 0)
        for k = 0; k < rem; k = k + 1 { chunk[k] = rb[off + k] }
        let n = net_write(fd, chunk, rem)
        if n <= 0 { net_close(fd); log_str("hx: net.write failed url=" + job.url); return None }
        off += n
      }
      Some({ ..job, fd, buf: [] })
    }
    None => { log_str("hx: unsupported url " + job.url); None }
  }
}

fn hx_every_start(doc : @dom.Document, carrier : Int, from_node? : Int = -1) -> Bool {
  match hx_every_parts(doc, carrier, from_node) {
    Some((url, method, body, headers, target, mode)) => {
      let job : HxEveryJob = { carrier, url, method, body, headers, target, mode, fd: 0, buf: [], hops: 0 }
      match hx_every_open(job) {
        Some(opened) => { hx_jobs.val.push(opened); true }
        None => false
      }
    }
    None => false
  }
}

/// 轮询所有异步 hx job（非阻塞读）；完成时应用 swap；返回是否有 DOM 变化。
fn hx_poll_jobs(doc : @dom.Document) -> Bool {
  let jobs = hx_jobs.val
  if jobs.length() == 0 { return false }
  let remaining : Array[HxEveryJob] = []
  let mut changed = false
  for job in jobs {
    let rbuf : FixedArray[Byte] = FixedArray::make(8192, 0)
    let n = net_read_nb(job.fd, rbuf, 8192)
    if n == 0 {
      remaining.push(job)
      continue
    }
    if n < 0 && n != -5 {
      net_close(job.fd)
      log_str("hx: net.read failed url=" + job.url)
      continue
    }
    let buf = job.buf
    if n > 0 {
      if buf.length() + n > 10 * 1024 * 1024 {
        net_close(job.fd); continue
      }
      for i = 0; i < n; i = i + 1 { buf.push(rbuf[i]) }
    }
    let raw = bytes_of(buf)
    let mut parsed : @net.HttpResponse? = None
    if @net.response_has_length(raw) {
      parsed = @net.parse_response(raw)
    } else if n == -5 {
      parsed = @net.parse_response(raw)
    }
    match parsed {
      None => {
        if n == -5 {
          net_close(job.fd)
          log_str("hx: bad http response url=" + job.url)
        } else {
          remaining.push({ ..job, buf })
        }
      }
      Some(r) => {
        net_close(job.fd)
        if r.status == 301 || r.status == 302 || r.status == 303 || r.status == 307 || r.status == 308 {
          match @net.header(r, "location") {
            Some(loc) => match resolve_location(@net.parse_url(job.url).unwrap(), loc) {
              Some(next) => {
                if job.hops >= 3 {
                  log_str("hx: too many redirects url=" + job.url)
                } else {
                  let mut m = job.method
                  let mut b = job.body
                  if r.status == 303 { m = "GET"; b = "" }
                  let nj : HxEveryJob = { ..job, url: next, method: m, body: b, hops: job.hops + 1, buf: [], fd: 0 }
                  match hx_every_open(nj) {
                    Some(opened) => { remaining.push(opened); log_str("hx: redirect " + r.status.to_string() + " " + job.url + " -> " + next) }
                    None => ()
                  }
                }
              }
              None => log_str("hx: bad redirect location: " + loc)
            }
            None => log_str("hx: redirect without location url=" + job.url)
          }
          continue
        }
        if r.status >= 400 {
          log_str("hx: http " + r.status.to_string() + " url=" + job.url)
          continue
        }
        log_str("hx: http " + r.status.to_string() + " " + job.method + " " + job.url + " bytes=" + r.body.length().to_string())
        let mut body_bytes = r.body
        match @net.header(r, "content-encoding") {
          Some(ce) => if ce.to_lower().contains("gzip") {
            match gunzip_body(r.body) {
              Some(dec) => body_bytes = dec
              None => { log_str("hx: gzip decode failed url=" + job.url); continue }
            }
          }
          None => ()
        }
        let frag = @utf8.decode_lossy(body_bytes)
        let ok = @hx.apply_swap(doc, job.target, job.mode, frag)
        let txt = if job.mode == @hx.SWAP_OUTER { "" } else { doc.text_content(job.target) }
        log_str("hx: " + job.method + " " + job.url + " target=" + job.target.to_string() + " swap=" + job.mode.to_string() + " ok=" + ok.to_string() + " text=\"" + txt + "\"")
        if ok { changed = true }
      }
    }
  }
  hx_jobs.val = remaining
  changed
}

/// 交互循环里处理 hx-trigger="every"：HTTP/HTTPS 走非阻塞 job（read_nb 轮询）；sys:// 保持同步。
pub fn hx_run_every(doc : @dom.Document, now_ms : Int64, due : Map[Int, Int64]) -> (Bool, Int64) {
  let mut changed = hx_poll_jobs(doc)
  let carriers = @hx.scan(doc)
  let mut next_due : Int64 = 0
  let pending = hx_jobs.val.length() > 0
  if pending {
    next_due = now_ms + 5
  }
  for c in carriers {
    if c.every_ms > 0 {
      let period = Int64::from_int(c.every_ms)
      match due.get(c.node) {
        Some(t) => {
          if now_ms >= t {
            if !pending {
              let url = carrier_url(doc, c.node)
              let is_http = (url.length() >= 7 && url[0:7].to_string() == "http://") || (url.length() >= 8 && url[0:8].to_string() == "https://")
              if is_http {
                let _ = hx_every_start(doc, c.node)
                if next_due == 0 || now_ms + 5 < next_due { next_due = now_ms + 5 }
              } else if hx_perform_node(doc, c.node) {
                changed = true
              }
              let nt = now_ms + period
              due.set(c.node, nt)
              if next_due == 0 || nt < next_due { next_due = nt }
            }
          } else if next_due == 0 || t < next_due {
            next_due = t
          }
        }
        None => {
          let t = now_ms + period
          due.set(c.node, t)
          if next_due == 0 || t < next_due { next_due = t }
        }
      }
    }
  }
  (changed, next_due)
}


/// 把 DOM 文本快照发布给 host（daemon text op）：首行 body，随后每个带 id 元素一行 `id\ttext`。
pub fn publish_dom_text(doc : @dom.Document) -> Unit {
  let sb = StringBuilder()
  sb.write_string("body\t")
  sb.write_string(sanitize_text(doc.text_content(doc.body)))
  sb.write_string("\n")
  for id in doc.elements() {
    match doc.get_attr(id, "id") {
      Some(v) =>
        if v != "" {
          sb.write_string(v)
          sb.write_string("\t")
          sb.write_string(sanitize_text(doc.text_content(id)))
          sb.write_string("\n")
        }
      None => ()
    }
  }
  let s = sb.to_string()
  if s.length() > 200000 {
    return
  }
  let b = to_byte_array(s)
  let _ = app_publish_text(b, b.length())
}

pub fn publish_dom_values(doc : @dom.Document) -> Unit {
  let sb = StringBuilder()
  for id in doc.elements() {
    match doc.get_attr(id, "id") {
      Some(v) =>
        if v != "" {
          let tag = doc.tag(id)
          if tag == "input" || tag == "textarea" || tag == "select" {
            let mut val = ""
            if tag == "input" {
              val = attr_str(doc, id, "value")
            } else if tag == "textarea" {
              let t = doc.text_content(id)
              val = if t != "" { t } else { attr_str(doc, id, "value") }
            } else {
              let mut opt = -1
              for k in doc.children(id) {
                if doc.is_element(k) && doc.tag(k) == "option" {
                  if opt < 0 { opt = k }
                  if doc.has_attr(k, "selected") { opt = k; break }
                }
              }
              if opt >= 0 {
                val = match doc.get_attr(opt, "value") { Some(x) => x; None => doc.text_content(opt) }
              }
            }
            sb.write_string(v)
            sb.write_string("\t")
            sb.write_string(sanitize_text(val))
            sb.write_string("\t")
            sb.write_string(if doc.has_attr(id, "checked") { "1" } else { "0" })
            sb.write_string("\n")
          }
        }
      None => ()
    }
  }
  let s = sb.to_string()
  if s.length() > 200000 { return }
  let b = to_byte_array(s)
  let _ = app_publish_values(b, b.length())
}

fn sanitize_text(s : String) -> String {
  let sb = StringBuilder()
  for ch in s {
    let c = ch.to_int()
    if c == 10 || c == 13 || c == 9 {
      sb.write_char(' ')
    } else {
      sb.write_char(ch)
    }
  }
  sb.to_string()
}


/// 发布 DOM 轮廓（daemon dom op）：每行 `tag#id`（无 id 只 tag；最多 1000 个元素）。
pub fn publish_dom_outline(doc : @dom.Document) -> Unit {
  let sb = StringBuilder()
  let mut count = 0
  for id in doc.elements() {
    if count >= 1000 {
      break
    }
    sb.write_string(doc.tag(id))
    match doc.get_attr(id, "id") {
      Some(v) =>
        if v != "" {
          sb.write_string("#")
          sb.write_string(v)
        }
      None => ()
    }
    sb.write_string("\n")
    count += 1
  }
  let s = sb.to_string()
  let b = to_byte_array(s)
  let _ = app_publish_dom(b, b.length())
}

/// 热更新换页前清理未完成的 HTTP job 与权限门，防止旧请求写进新 DOM。
pub fn reset_for_reload() -> Unit {
  for job in hx_jobs.val {
    net_close(job.fd)
  }
  hx_jobs.val = []
  set_system_allow("*")
  hx_kv_deny.val = false
  hx_clipboard_deny.val = false
  hx_notify_deny.val = false
}

/// Enter 提交指定载体（不受 hx-trigger 是否含 click 限制，原生 Enter 提交语义）。
pub fn hx_perform_submit(doc : @dom.Document, carrier : Int, from_node? : Int = -1) -> Bool {
  if carrier < 0 || !doc.is_attached(carrier) { return false }
  let url = carrier_url(doc, carrier)
  if url == "" { return false }
  if hx_interactive.val && (url.has_prefix("http://") || url.has_prefix("https://")) {
    let _ = hx_every_start(doc, carrier, from_node=from_node)
    return false
  }
  hx_perform_node(doc, carrier, from_node=from_node)
}
