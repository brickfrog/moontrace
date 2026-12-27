///|
test "recording fields on one span leaves shared defaults and siblings alone" {
  let parent = @moontrace.span("parent")
  let remote = match
    @moontrace.parse_traceparent(
      "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    ) {
    Ok(ctx) => ctx
    Err(_) => abort("invalid test context")
  }
  let constructors : Array[(Array[@moontrace.Field]) -> @moontrace.Span] = [
    fields => @moontrace.span("root", fields~),
    fields => @moontrace.span_with_trace("custom", parent.trace_id, fields~),
    fields => @moontrace.child_span(parent, "child", fields~),
    fields => @moontrace.span_from_remote_context(remote, "server", fields~),
  ]
  for create in constructors {
    let common = [@moontrace.field("service", "demo")]
    let a = create(common)
    let b = create(common)
    a.record("request_id", "a")
    a.record_error("only on a")
    assert_eq(a.fields.length(), 3)
    assert_eq(b.fields.map(f => f.key), ["service"])
    assert_eq(common.length(), 1)
  }
}

///|
test "a span owns nested values in its initial fields" {
  let common = @moontrace.fields([
    ("config", Json(Map([("region", Json(["east"]))]))),
  ])
  let a = @moontrace.span("a", fields=common)
  let b = @moontrace.span("b", fields=common)
  match common[0].value {
    Object(obj) => obj["region"] = Json(["west"])
    _ => abort("expected object")
  }
  assert_eq(a.fields[0].value, Json(Map([("region", Json(["east"]))])))
  match a.fields[0].value {
    Object(obj) => obj.clear()
    _ => abort("expected object")
  }
  assert_eq(b.fields[0].value, Json(Map([("region", Json(["east"]))])))
}

///|
test "record, span events and links take independent snapshots of nested JSON" {
  let target = @moontrace.span("target")
  let ctx = match @moontrace.span_context_from_span(target) {
    Ok(context) => context
    Err(_) => abort("expected a valid context")
  }
  let values = @moontrace.fields([("tags", Json(["input"]))])
  let span = @moontrace.span("work")
  span.record("tags", values[0].value)
  span.add_event("checkpoint", fields=values)
  span.link(target, fields=values)
  span.link_context(ctx, fields=values)
  if values[0].value is Array(tags) {
    tags.push(Json("later"))
  }
  assert_eq(span.fields[0].value, Json(["input"]))
  assert_eq(span.events[0].fields[0].value, Json(["input"]))
  if span.events[0].fields[0].value is Array(tags) {
    tags.clear()
  }
  assert_eq(span.fields[0].value, Json(["input"]))
  assert_eq(span.links[0].fields[0].value, Json(["input"]))
  assert_eq(span.links[1].fields[0].value, Json(["input"]))
}

///|
test "sampler and lifecycle log subscribers cannot edit a span's nested values" {
  @moontrace.with_trace_state(() => {
    let common = [@moontrace.field("tags", ["original"])]
    let seen : Array[String] = []
    @moontrace.set_min_level(Trace)
    @moontrace.set_span_sampler(
      @moontrace.span_sampler(input => {
        if input.fields[0].value is Array(tags) {
          tags.push(Json("sampler"))
        }
        true
      }),
    )
    @moontrace.set_subscriber(event => {
      seen.push(event.message)
      if event.fields[0].value is Array(tags) {
        tags.push(Json("subscriber"))
      }
    })
    let closed : Array[@moontrace.Span] = []
    @moontrace.set_span_completion_handler(span => closed.push(span))
    let span = @moontrace.span("work", fields=common)
    span.enter()
    span.exit()
    assert_eq(seen, ["span.enter work", "span.exit work"])
    assert_eq(common[0].value, Json(["original"]))
    assert_eq(span.fields[0].value, Json(["original"]))
    assert_eq(closed[0].fields[0].value, Json(["original"]))
  })
}
