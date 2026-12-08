///|
test "buffer collects events" {
  let output : Array[String] = []
  let buf = @moontrace.buffer(fn(e : @moontrace.Event) {
    output.push(e.message)
  })
  @moontrace.set_subscriber(buf.subscriber())
  @moontrace.info("one")
  @moontrace.info("two")
  assert_eq(buf.len(), 2)
  assert_eq(output.length(), 0)
  @moontrace.clear_subscriber()
}

///|
test "buffer auto-flushes at capacity" {
  let output : Array[String] = []
  let buf = @moontrace.buffer(
    fn(e : @moontrace.Event) { output.push(e.message) },
    capacity=2,
  )
  @moontrace.set_subscriber(buf.subscriber())
  @moontrace.info("one")
  @moontrace.info("two")
  assert_eq(output.length(), 2)
  assert_eq(output[0], "one")
  assert_eq(output[1], "two")
  assert_eq(buf.len(), 0)
  @moontrace.clear_subscriber()
}

///|
test "buffer clamps capacity below 1 to 1" {
  let output : Array[String] = []
  let buf = @moontrace.buffer(
    fn(e : @moontrace.Event) { output.push(e.message) },
    capacity=-5,
  )
  @moontrace.set_subscriber(buf.subscriber())
  assert_eq(buf.len(), 0)
  @moontrace.info("single")
  // capacity=1, so auto-flushes immediately
  assert_eq(output.length(), 1)
  assert_eq(output[0], "single")
  assert_eq(buf.len(), 0)
  @moontrace.clear_subscriber()
}

///|
test "buffer manual flush" {
  let output : Array[String] = []
  let buf = @moontrace.buffer(fn(e : @moontrace.Event) {
    output.push(e.message)
  })
  @moontrace.set_subscriber(buf.subscriber())
  @moontrace.info("hello")
  assert_eq(output.length(), 0)
  buf.flush()
  assert_eq(output.length(), 1)
  assert_eq(output[0], "hello")
  @moontrace.clear_subscriber()
}

///|
test "buffer, breadcrumbs and tail sampling preserve nested fields until delivery" {
  let seen : Array[Json] = []
  let capture = (e : @moontrace.Event) => {
    seen.push(e.fields.filter(f => f.key == "tags")[0].value)
  }
  let buffer = @moontrace.buffer(capture)
  let crumbs = @moontrace.breadcrumbs(capture)
  let (tail, _) = tail_fixture(policy=_ => true)
  @moontrace.with_trace_state(() => {
    @moontrace.set_min_level(@moontrace.Info)
    @moontrace.set_subscriber(
      @moontrace.compose([
        buffer.subscriber(),
        crumbs.subscriber(),
        tail.subscriber(capture),
      ]),
    )
    @moontrace.set_span_observer(tail.observer())
    let span = @moontrace.span("held")
    span.enter()
    let tags : Json = ["before"]
    span.info("held", fields=[@moontrace.field("tags", tags)])
    if tags is Array(items) {
      items.push(Json("after"))
    }
    span.exit()
    buffer.flush()
    crumbs.flush()
  })
  assert_eq(seen, [Json(["before"]), Json(["before"]), Json(["before"])])
}
