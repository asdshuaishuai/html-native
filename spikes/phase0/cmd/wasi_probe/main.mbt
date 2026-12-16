// Proves that MoonBit --target wasm `println` lowers to wasi_snapshot_preview1.fd_write
// (not spectest / moonrun), so a Wasmtime host with inherited stdout sees it.
fn main {
  println("wasi_probe: stdout via wasi_snapshot_preview1.fd_write")
  println("wasi_probe: second line")
}
