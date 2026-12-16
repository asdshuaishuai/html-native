// MoonBit native entry for the Phase 0 hn host.
// The wasm runtime + hn:os implementation lives in ../hn_host.c (C shim,
// wasmtime C API + libpng); this module only provides the executable entry.
name = "hn/host"

version = "0.1.0"

preferred_target = "native"

license = "MIT"

description = "MoonBit native entry for the hn Phase 0 thin host (Wasmtime C shim)"
