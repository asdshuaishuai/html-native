/// Phase 0 `hn:os` FFI：与 `engine/README.md` 的 ABI 一致。
/// wasm 目标下 FixedArray[Byte] 经 #borrow 传入线性内存地址（i32），
/// host 通过 memory export 直接读写；不要用 @env/core async。

#unsafe_skip_stub_check
#borrow(out)
pub fn app_page(out : FixedArray[Byte], cap : Int32) -> Int32 = "hn:os/app" "page"

#unsafe_skip_stub_check
#borrow(name, out)
pub fn app_asset(name : FixedArray[Byte], name_len : Int32, out : FixedArray[Byte], cap : Int32) -> Int32 = "hn:os/app" "asset"

#unsafe_skip_stub_check
pub fn viewport_width() -> Int32 = "hn:os/app" "width"

#unsafe_skip_stub_check
pub fn viewport_height() -> Int32 = "hn:os/app" "height"

#unsafe_skip_stub_check
#borrow(buf)
pub fn diag_log(buf : FixedArray[Byte], len : Int32) -> Unit = "hn:os/diag" "log"

#unsafe_skip_stub_check
#borrow(pixels)
pub fn frame_present(width : Int32, height : Int32, pixels : FixedArray[Byte], len : Int32) -> Int32 = "hn:os/frame" "present"

#unsafe_skip_stub_check
pub fn now_ms() -> Int64 = "hn:os/time" "now_ms"

#unsafe_skip_stub_check
pub fn event_poll(timeout_ms : Int32) -> Int32 = "hn:os/event" "poll"

// ---------------- ABI v0.2（M1：窗口 / 事件循环）----------------

#unsafe_skip_stub_check
pub fn app_interactive() -> Int32 = "hn:os/app" "interactive"

#unsafe_skip_stub_check
#borrow(title)
pub fn window_open(
  title : FixedArray[Byte],
  title_len : Int32,
  width : Int32,
  height : Int32,
  flags : Int32,
  x : Int32,
  y : Int32,
) -> Int32 = "hn:os/window" "open"

#unsafe_skip_stub_check
#borrow(title)
pub fn window_set_title(title : FixedArray[Byte], title_len : Int32) -> Unit = "hn:os/window" "set_title"

#unsafe_skip_stub_check
pub fn window_set_click_through(on : Int32) -> Unit = "hn:os/window" "set_click_through"

#unsafe_skip_stub_check
pub fn window_cursor(kind : Int32) -> Unit = "hn:os/window" "cursor"

#unsafe_skip_stub_check
pub fn window_close() -> Unit = "hn:os/window" "close"

#unsafe_skip_stub_check
#borrow(out)
pub fn event_next(out : FixedArray[Byte], cap : Int32, timeout_ms : Int32) -> Int32 = "hn:os/event" "next"


// ---------------- ABI v0.3（M2：宿主文本服务；契约见 engine/README.md）----------------

#unsafe_skip_stub_check
pub fn text_available() -> Int32 = "hn:os/text" "available"

#unsafe_skip_stub_check
#borrow(text, family, out)
pub fn text_shape(
  text : FixedArray[Byte],
  text_len : Int32,
  family : FixedArray[Byte],
  family_len : Int32,
  size_q8 : Int32,
  weight : Int32,
  italic : Int32,
  out : FixedArray[Byte],
  out_cap : Int32,
) -> Int32 = "hn:os/text" "shape"

#unsafe_skip_stub_check
#borrow(out)
pub fn text_raster_glyph(
  font_id : Int32,
  glyph_id : Int32,
  size_q8 : Int32,
  out : FixedArray[Byte],
  out_cap : Int32,
) -> Int32 = "hn:os/text" "raster_glyph"


#unsafe_skip_stub_check
#borrow(out)
pub fn app_sidecar_css(out : FixedArray[Byte], cap : Int32) -> Int32 = "hn:os/app" "sidecar_css"

// ---------------- ABI v0.4（M3：sys:// 系统桥 + 原始 TCP；契约见 engine/README.md）----------------

#unsafe_skip_stub_check
#borrow(url, body, out)
pub fn system_request(
  url : FixedArray[Byte],
  url_len : Int32,
  body : FixedArray[Byte],
  body_len : Int32,
  out : FixedArray[Byte],
  out_cap : Int32,
) -> Int32 = "hn:os/system" "request"

#unsafe_skip_stub_check
#borrow(host)
pub fn net_connect(host : FixedArray[Byte], host_len : Int32, port : Int32) -> Int32 = "hn:os/net" "connect"

#unsafe_skip_stub_check
#borrow(host)
pub fn net_tls_connect(host : FixedArray[Byte], host_len : Int32, port : Int32) -> Int32 = "hn:os/net" "tls_connect"

#unsafe_skip_stub_check
#borrow(out)
pub fn net_read(fd : Int32, out : FixedArray[Byte], cap : Int32) -> Int32 = "hn:os/net" "read"

#unsafe_skip_stub_check
#borrow(out)
pub fn net_read_nb(fd : Int32, out : FixedArray[Byte], cap : Int32) -> Int32 = "hn:os/net" "read_nb"

#unsafe_skip_stub_check
#borrow(data)
pub fn net_write(fd : Int32, data : FixedArray[Byte], len : Int32) -> Int32 = "hn:os/net" "write"

#unsafe_skip_stub_check
pub fn net_close(fd : Int32) -> Unit = "hn:os/net" "close"

#unsafe_skip_stub_check
#borrow(spec)
pub fn system_set_policy(spec : FixedArray[Byte], spec_len : Int32) -> Int32 = "hn:os/system" "set_policy"

#unsafe_skip_stub_check
#borrow(spec, token)
pub fn system_set_policy_token(spec : FixedArray[Byte], spec_len : Int32, token : FixedArray[Byte], token_len : Int32) -> Int32 = "hn:os/system" "set_policy_token"

#unsafe_skip_stub_check
#borrow(data)
pub fn app_publish_text(data : FixedArray[Byte], len : Int32) -> Int32 = "hn:os/app" "publish_text"

#unsafe_skip_stub_check
#borrow(data)
pub fn app_publish_dom(data : FixedArray[Byte], len : Int32) -> Int32 = "hn:os/app" "publish_dom"

#unsafe_skip_stub_check
#borrow(data)
pub fn app_publish_dump(data : FixedArray[Byte], len : Int32) -> Int32 = "hn:os/app" "publish_dump"

#unsafe_skip_stub_check
#borrow(data, out)
pub fn net_gunzip(data : FixedArray[Byte], len : Int32, out : FixedArray[Byte], cap : Int32) -> Int32 = "hn:os/net" "gunzip"

#unsafe_skip_stub_check
#borrow(data)
pub fn app_publish_title(data : FixedArray[Byte], len : Int32) -> Int32 = "hn:os/app" "publish_title"

#unsafe_skip_stub_check
#borrow(data)
pub fn app_publish_values(data : FixedArray[Byte], len : Int32) -> Int32 = "hn:os/app" "publish_values"

#unsafe_skip_stub_check
pub fn app_reload_ack(ok : Int32) -> Int32 = "hn:os/app" "reload_ack"

#unsafe_skip_stub_check
pub fn window_caret_rect(x : Int32, y : Int32, w : Int32, h : Int32) -> Int32 = "hn:os/window" "caret_rect"

#unsafe_skip_stub_check
#borrow(pat, text)
pub fn regex_match(pat : FixedArray[Byte], pat_len : Int32, text : FixedArray[Byte], text_len : Int32) -> Int32 = "hn:os/util" "regex_match"
