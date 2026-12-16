// Deliberate trap guest: used to verify host trap reporting + non-zero exit.
fn main {
  let a : FixedArray[Byte] = FixedArray::make(4, 0)
  a[100] = 1
}
