// M1 window/event spike guest — MoonBit wasm32-wasi command module exercising
// the hn:os ABI v0.2 (app.interactive / window.* / event.next) plus the
// Phase 0 imports it still needs (page/width/height/log/present/now_ms).
name = "hn/spike-window"

version = "0.1.0"

preferred_target = "wasm"

license = "MIT"

description = "M1 window/event spike guest for hn:os ABI v0.2 (event.next + native window)"
