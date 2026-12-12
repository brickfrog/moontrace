///|
#warnings("-deprecated")
test "default sampler clocks and initial windows use the correct scale" {
  let before = @env.now()
  let ms = rate_limiter_ms(_ => (), 1, 1_000UL)
  let burst_ms = burst_sampler_ms(_ => (), 1, 0, 1_000UL)
  let ns = rate_limiter(_ => (), 1, 1_000_000_000UL)
  let burst_ns = burst_sampler(_ => (), 1, 0, 1_000_000_000UL)
  let ms_readings = [
    ms.limiter.window_start,
    (ms.limiter.clock)(),
    burst_ms.window_start,
    (burst_ms.clock)(),
  ]
  let ns_readings = [
    ns.window_start,
    (ns.clock)(),
    burst_ns.window_start,
    (burst_ns.clock)(),
  ]
  let after = @env.now()
  assert_eq([ms.limiter.window_ns, burst_ms.window], [1_000UL, 1_000UL])
  assert_eq([ns.window_ns, burst_ns.window], [1_000_000_000UL, 1_000_000_000UL])
  for reading in ms_readings {
    assert_true(before <= reading && reading <= after)
  }
  for reading in ns_readings {
    assert_true(
      before * 1_000_000UL <= reading && reading <= after * 1_000_000UL,
    )
  }
}
