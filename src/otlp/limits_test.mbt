///|
fn limited_span() -> @moontrace.Span {
  let span = @moontrace.span("op", fields=[
    @moontrace.field("a", "1234567890"),
    @moontrace.field("b", ["long-value", "x"]),
    @moontrace.field("c", 3),
  ])
  span.add_event("e1", fields=[
    @moontrace.field("k1", 1),
    @moontrace.field("k2", 2),
  ])
  span.add_event("e2")
  span.add_event("e3")
  let other = @moontrace.span("other")
  span.link(other, fields=[@moontrace.field("l1", 1), @moontrace.field("l2", 2)])
  span.follows_from(other)
  span
}

///|
test "default limits keep everything and report no drops" {
  let otlp = @otlp.span_to_otlp(limited_span())
  assert_eq(otlp.attributes.length(), 3)
  assert_eq(otlp.events.length(), 3)
  assert_eq(otlp.links.length(), 2)
  assert_eq(otlp.dropped_attributes_count, 0)
  assert_eq(otlp.dropped_events_count, 0)
  assert_eq(otlp.dropped_links_count, 0)
  let json = otlp.to_json().stringify()
  assert_false(json.contains("dropped"))
}

///|
test "span limits drop extra items, count them, and truncate strings" {
  let limits = @otlp.otlp_limits(
    attribute_count=1,
    attribute_value_length=4,
    event_count=1,
    link_count=1,
  )
  let otlp = @otlp.span_to_otlp(limited_span(), limits~)
  assert_eq(otlp.attributes.map(a => a.key), ["a"])
  assert_true(otlp.attributes[0].value is StringVal("1234"))
  assert_eq(otlp.dropped_attributes_count, 2)
  assert_eq(otlp.events.map(e => e.name), ["e1"])
  assert_eq(otlp.dropped_events_count, 2)
  assert_eq(otlp.events[0].attributes.length(), 1)
  assert_eq(otlp.events[0].dropped_attributes_count, 1)
  assert_eq(otlp.links.length(), 1)
  assert_eq(otlp.dropped_links_count, 1)
  assert_eq(otlp.links[0].dropped_attributes_count, 1)
  let json = otlp.to_json().stringify()
  assert_true(json.contains("\"droppedAttributesCount\":2"))
  assert_true(json.contains("\"droppedEventsCount\":2"))
  assert_true(json.contains("\"droppedLinksCount\":1"))
}

///|
test "value length limits truncate strings inside arrays" {
  let limits = @otlp.otlp_limits(attribute_value_length=4)
  let otlp = @otlp.span_to_otlp(limited_span(), limits~)
  match otlp.attributes[1].value {
    ArrayVal(items) => {
      assert_true(items[0] is StringVal("long"))
      assert_true(items[1] is StringVal("x"))
    }
    _ => fail("expected an array value")
  }
  assert_true(otlp.attributes[2].value is IntVal(3L))
}

///|
test "log record limits apply to attributes" {
  let event = @moontrace.Event::{
    level: @moontrace.Info,
    message: "m",
    fields: [@moontrace.field("x", "abcdef"), @moontrace.field("y", 1)],
    timestamp: 0UL,
    source: "",
    file: "src/app.mbt",
    line: 1,
  }
  let record = @otlp.event_to_log_record(
    event,
    limits=@otlp.otlp_limits(attribute_count=1, attribute_value_length=2),
  )
  assert_eq(record.attributes.map(a => a.key), ["x"])
  assert_true(record.attributes[0].value is StringVal("ab"))
  // y, code.file.path, and code.line.number were dropped.
  assert_eq(record.dropped_attributes_count, 3)
  assert_true(
    record.to_json().stringify().contains("\"droppedAttributesCount\":3"),
  )
  assert_eq(@otlp.otlp_limits(attribute_count=-5).attribute_count, 0)
}

///|
test "value length limits count characters, not UTF-16 code units" {
  let span = @moontrace.span("op", fields=[
    @moontrace.field("emoji", "😀😀"),
    @moontrace.field("mixed", "a😀b😀c"),
  ])
  let otlp = @otlp.span_to_otlp(
    span,
    limits=@otlp.otlp_limits(attribute_value_length=3),
  )
  assert_true(otlp.attributes[0].value is StringVal("😀😀"))
  assert_true(otlp.attributes[1].value is StringVal("a😀b"))
}

///|
test "attribute limits keep the latest value at each key's first position" {
  let fields = [
    @moontrace.field("phase", "start"),
    @moontrace.field("other", 1),
  ]
  let span = @moontrace.span("work", fields~)
  span.record("phase", "done")
  span.add_event("transition", fields=span.fields)
  span.link(@moontrace.span("related"), fields=span.fields)
  let event = @moontrace.Event::{
    level: @moontrace.Info,
    message: "",
    fields: span.fields,
    timestamp: 0UL,
    source: "",
    file: "",
    line: 0,
  }
  for limit in [0, 1, 2, 10] {
    let limits = @otlp.otlp_limits(attribute_count=limit)
    let converted = @otlp.span_to_otlp(span, limits~)
    let log = @otlp.event_to_log_record(event, limits~)
    for
      (attributes, dropped) in [
        (converted.attributes, converted.dropped_attributes_count),
        (
          converted.events[0].attributes,
          converted.events[0].dropped_attributes_count,
        ),
        (
          converted.links[0].attributes,
          converted.links[0].dropped_attributes_count,
        ),
        (log.attributes, log.dropped_attributes_count),
      ] {
      assert_eq(
        attributes.map(a => a.key),
        ["phase", "other"][:limit.min(2)].to_owned(),
      )
      assert_eq(dropped, 2 - limit.min(2))
      if limit > 0 {
        assert_true(attributes[0].value is StringVal("done"))
      }
    }
  }
}

///|
test "value limits descend through arrays and objects without truncating keys" {
  let span = @moontrace.span("op", fields=[
    @moontrace.field("nested", ([{ "key": "abcdefg" }] : Json)),
  ])
  let out = @otlp.span_to_otlp(
    span,
    limits=@otlp.otlp_limits(attribute_value_length=2),
  )
  guard out.attributes[0].value is ArrayVal([KvlistVal([entry])]) else {
    fail("expected an array containing a key-value list")
  }
  assert_eq(entry.key, "key")
  assert_true(entry.value is StringVal("ab"))
}
