///|
/// Convert the core millisecond clock to OTLP fixed64 nanoseconds. Clamp
/// completed intervals at their start if the wall clock moved backwards.
pub fn nanos(ms : UInt64, since~ : UInt64 = 0UL) -> UInt64 {
  let ordered = ms.max(since)
  if ordered > @uint64.MAX_VALUE / 1_000_000UL {
    @uint64.MAX_VALUE
  } else {
    ordered * 1_000_000UL
  }
}
