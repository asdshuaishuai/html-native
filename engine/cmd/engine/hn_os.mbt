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
