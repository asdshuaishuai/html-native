// M3 system-bridge + raw TCP spike guest — MoonBit wasm32-wasi command module
// exercising hn:os ABI v0.4 (hn:os/system request + hn:os/net connect/read/
// write/close) plus hn:os/app.page + hn:os/diag.log used to drive/observe it.
name = "hn/spike-net"

version = "0.1.0"

preferred_target = "wasm"

license = "MIT"

description = "M3 spike guest for hn:os/system (sys://) and hn:os/net (raw TCP)"
