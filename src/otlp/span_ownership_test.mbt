///|
test "a filtered error cannot enter the next completed span through reused fields" {
  let common = [@moontrace.field("service", "demo")]
  let completed : Array[@otlp.OtlpSpan] = []
  @moontrace.with_trace_state(() => {
    @moontrace.set_min_level(Info)
    @moontrace.set_span_completion_handler(s => {
      completed.push(@otlp.span_to_otlp(s))
    })
    let filtered = @moontrace.span("first", fields=common, level=Debug)
    filtered.enter()
    filtered.record_error("first request only")
    filtered.exit()
    let next = @moontrace.span("next", fields=common)
    next.enter()
    next.exit()
  })
  assert_eq(completed.length(), 1)
  assert_eq(completed[0].name, "next")
  assert_eq(completed[0].attributes.map(a => a.key), ["service"])
}
