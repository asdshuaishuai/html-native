// MoonBit native entry for the Phase 0 thin host.
//
// The host logic (Wasmtime C API, WASI, hn:os imports, PNG output) is the
// shared C implementation in ../hn_host.c, compiled into this executable via
// `native-stub` (shim.c includes it with HN_HOST_NO_MAIN). MoonBit owns the
// process entry and exit code; argv is read from the OS in the C shim.

extern "C" fn hn_host_entry() -> Int32 = "hn_host_entry"

fn main {
  let rc = hn_host_entry()
  if rc != 0 {
    @env.exit(rc)
  }
}
