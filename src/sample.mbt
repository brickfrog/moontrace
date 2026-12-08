///|
fn sampling_seed() -> Bytes {
  let t = @env.now()
  let constants : Array[UInt64] = [
    0x243f6a8885a308d3UL, 0x13198a2e03707344UL, 0xa4093822299f31d0UL, 0x082efa98ec4e6c89UL,
  ]
  let arr : Array[Byte] = Array::make(32, b'\x00')
  for seg in 0..<4 {
    let v = t ^ constants[seg]
    for i in 0..<8 {
      arr[seg * 8 + i] = (v >> ((7 - i) * 8)).to_byte()
    }
  }
  Bytes::from_array(arr[:])
}

///|
let sampling_rng : @random.Rand = @random.Rand::chacha8(seed=sampling_seed())

///|
fn default_sampling_rand() -> Double {
  sampling_rng.double()
}

///|
fn clamp_sampling_ratio(ratio : Double) -> Double {
  match (ratio <= 0.0, ratio >= 1.0) {
    (true, _) => 0.0
    (_, true) => 1.0
    _ => ratio
  }
}

///|
fn keep_by_ratio(ratio : Double, rand : () -> Double) -> Bool {
  let ratio = clamp_sampling_ratio(ratio)
  match (ratio <= 0.0, ratio >= 1.0) {
    (true, _) => false
    (_, true) => true
    _ => rand() < ratio
  }
}

///|
pub(all) struct RatioSampler {
  inner : (Event) -> Unit
  ratio : Double
  rand : () -> Double
  mut kept : Int32
  mut dropped : Int32
}

///|
pub fn ratio_sampler(
  inner : (Event) -> Unit,
  ratio : Double,
  rand~ : () -> Double = default_sampling_rand,
) -> RatioSampler {
  { inner, ratio: clamp_sampling_ratio(ratio), rand, kept: 0, dropped: 0, }
}

///|
pub fn RatioSampler::subscriber(self : RatioSampler) -> (Event) -> Unit {
  fn(event) {
    match keep_by_ratio(self.ratio, self.rand) {
      true => {
        self.kept = self.kept + 1
        (self.inner)(event)
      }
      false => self.dropped = self.dropped + 1
    }
  }
}

///|
pub fn RatioSampler::kept(self : RatioSampler) -> Int32 {
  self.kept
}

///|
pub fn RatioSampler::dropped(self : RatioSampler) -> Int32 {
  self.dropped
}

///|
pub(all) struct RateLimiter {
  inner : (Event) -> Unit
  limit : Int32
  window_ns : UInt64
  clock : () -> UInt64
  mut window_start : UInt64
  mut count : Int32
  mut kept : Int32
  mut dropped : Int32
}

///|
/// A fixed-window rate limiter with a millisecond clock.
pub struct RateLimiterMs {
  priv limiter : RateLimiter
}

///|
/// Keep at most `limit` events per fixed window. Both `window_ms` and
/// readings from `clock` use milliseconds. A zero window lasts one millisecond.
pub fn rate_limiter_ms(
  inner : (Event) -> Unit,
  limit : Int32,
  window_ms : UInt64,
  clock~ : () -> UInt64 = @env.now,
) -> RateLimiterMs {
  { limiter: rate_limiter_ticks(inner, limit, window_ms, clock), }
}

///|
pub fn RateLimiterMs::subscriber(self : RateLimiterMs) -> (Event) -> Unit {
  self.limiter.subscriber()
}

///|
pub fn RateLimiterMs::kept(self : RateLimiterMs) -> Int32 {
  self.limiter.kept()
}

///|
pub fn RateLimiterMs::dropped(self : RateLimiterMs) -> Int32 {
  self.limiter.dropped()
}

///|
/// Compare windows directly in the clock's units, preserving the full UInt64
/// range. Only the legacy nanosecond constructor exposes the raw state.
fn rate_limiter_ticks(
  inner : (Event) -> Unit,
  limit : Int32,
  window : UInt64,
  clock : () -> UInt64,
) -> RateLimiter {
  {
    inner,
    limit: limit.max(0),
    window_ns: window.max(1UL),
    clock,
    window_start: clock(),
    count: 0,
    kept: 0,
    dropped: 0,
  }
}

///|
fn should_reset_window(
  now : UInt64,
  window_start : UInt64,
  window : UInt64,
) -> Bool {
  match now >= window_start {
    true => now - window_start >= window
    false => false
  }
}

///|
pub fn RateLimiter::subscriber(self : RateLimiter) -> (Event) -> Unit {
  fn(event) {
    let now = (self.clock)()
    match should_reset_window(now, self.window_start, self.window_ns) {
      true => {
        self.window_start = now
        self.count = 0
      }
      false => ()
    }
    match self.count < self.limit {
      true => {
        self.count = self.count + 1
        self.kept = self.kept + 1
        (self.inner)(event)
      }
      false => self.dropped = self.dropped + 1
    }
  }
}

///|
pub fn RateLimiter::kept(self : RateLimiter) -> Int32 {
  self.kept
}

///|
pub fn RateLimiter::dropped(self : RateLimiter) -> Int32 {
  self.dropped
}

///|
fn trace_id_hash(trace_id : String) -> UInt64 {
  let mut hash = 14695981039346656037UL
  for i in 0..<trace_id.length() {
    hash = hash ^ trace_id.code_unit_at(i).to_int().to_uint64()
    hash = hash * 1099511628211UL
  }
  hash
}

///|
fn trace_id_unit(trace_id : String) -> Double {
  let hash = trace_id_hash(trace_id)
  (hash << 11 >> 11).to_double() / (1UL << 53).to_double()
}

///|
pub fn should_sample_trace(trace_id : String, ratio : Double) -> Bool {
  let ratio = clamp_sampling_ratio(ratio)
  match (ratio <= 0.0, ratio >= 1.0) {
    (true, _) => false
    (_, true) => true
    _ => trace_id_unit(trace_id) < ratio
  }
}

///|
pub fn sample_trace_decision(
  parent_flags : TraceFlags?,
  trace_id : String,
  ratio : Double,
) -> Bool {
  match parent_flags {
    Some(flags) => flags.is_sampled()
    None => should_sample_trace(trace_id, ratio)
  }
}

///|
fn trace_id_field(event : Event) -> String? {
  for field in event.fields {
    if field.key == "trace_id" {
      match field.value {
        String(trace_id) => return Some(trace_id)
        _ => ()
      }
    }
  }
  None
}

///|
pub(all) struct TraceSampler {
  inner : (Event) -> Unit
  ratio : Double
  mut kept : Int32
  mut dropped : Int32
}

///|
pub fn trace_sampler(inner : (Event) -> Unit, ratio : Double) -> TraceSampler {
  { inner, ratio: clamp_sampling_ratio(ratio), kept: 0, dropped: 0, }
}

///|
pub fn TraceSampler::subscriber(self : TraceSampler) -> (Event) -> Unit {
  fn(event) {
    match trace_id_field(event) {
      Some(trace_id) =>
        match should_sample_trace(trace_id, self.ratio) {
          true => {
            self.kept = self.kept + 1
            (self.inner)(event)
          }
          false => self.dropped = self.dropped + 1
        }
      None => {
        self.kept = self.kept + 1
        (self.inner)(event)
      }
    }
  }
}

///|
pub fn TraceSampler::kept(self : TraceSampler) -> Int32 {
  self.kept
}

///|
pub fn TraceSampler::dropped(self : TraceSampler) -> Int32 {
  self.dropped
}
