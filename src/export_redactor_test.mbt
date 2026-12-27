///|
fn export_test_parent() -> @moontrace.SpanContext {
  @moontrace.parse_span_context(
    "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    tracestate="vendor=PRIVATE_state",
  ).unwrap()
}

///|
test "both export paths suppress error text, nested fields and trace state at the sink" {
  let parent = export_test_parent()
  let redactor = @moontrace.export_redactor(
    policy=@moontrace.redaction_policy(placeholder="hidden"),
  )
  let logs : Array[@moontrace.Event] = []
  let raw : Array[@moontrace.Span] = []
  let safe : Array[@moontrace.Span] = []
  let fields = [
    @moontrace.field("auth_token", "PRIVATE_token"),
    @moontrace.field(
      "context",
      ([{ "Password": "PRIVATE_nested", "ok": "yes" }] : Json),
    ),
  ]
  @moontrace.with_trace_state(() => {
    @moontrace.set_min_level(Trace)
    @moontrace.set_subscriber(redactor.subscriber(e => logs.push(e)))
    let observers = @moontrace.compose_span_observers([
      @moontrace.completed_span_observer(
        redactor.completion_handler(s => safe.push(s)),
      ),
      @moontrace.completed_span_observer(s => raw.push(s)),
    ])
    @moontrace.set_span_completion_handler(observers.on_closed)
    let span = @moontrace.span_from_remote_context(parent, "checkout", fields~)
    span.enter()
    span.add_event("retry", fields~)
    span.link_context(parent, fields~)
    span.record_exception(Failure("PRIVATE_reason"), fields=[
      @moontrace.field("exception.stacktrace", "PRIVATE_stack"),
    ])
    span.exit()
  })
  assert_eq(logs.map(e => e.message), [
    "span.enter checkout", "span.exit checkout",
  ])
  for event in logs {
    assert_false(event.to_json().stringify().contains("PRIVATE"))
  }
  let s = safe[0]
  assert_false(s.to_json().stringify().contains("PRIVATE"))
  assert_true(s.trace_state.is_empty())
  assert_eq(s.links[0].trace_state, "")
  assert_eq(s.name, raw[0].name)
  assert_eq(s.status, @moontrace.SpanError)
  assert_eq(s.status_message, "hidden")
  assert_eq(s.kind, raw[0].kind)
  assert_eq(s.trace_id, raw[0].trace_id)
  assert_eq(s.span_id, raw[0].span_id)
  assert_eq(s.parent_span_id, raw[0].parent_span_id)
  assert_eq(s.trace_flags, raw[0].trace_flags)
  assert_eq(s.start_time, raw[0].start_time)
  assert_eq(s.end_time, raw[0].end_time)
  assert_eq(s.events.map(e => e.name), ["retry", "exception"])
  assert_eq(s.events[0].timestamp, raw[0].events[0].timestamp)
  assert_eq(s.links[0].span_id, raw[0].links[0].span_id)
  for attrs in [s.fields, s.events[0].fields, s.links[0].fields] {
    assert_eq(attrs[0].value, Json("hidden"))
    assert_eq(attrs[1].value, ([{ "Password": "hidden", "ok": "yes" }] : Json))
  }
  assert_true(raw[0].to_json().stringify().contains("PRIVATE_nested"))
  assert_true(raw[0].status_message.contains("PRIVATE_reason"))
  assert_eq(raw[0].trace_state.to_header(), "vendor=PRIVATE_state")
  assert_eq(raw[0].links[0].trace_state, "vendor=PRIVATE_state")
}

///|
test "lifecycle callbacks get separate protected arguments and dropped records stay hidden" {
  for mode in [@moontrace.Drop, @moontrace.Redact] {
    let redactor = @moontrace.export_redactor(
      policy=@moontrace.redaction_policy(mode~),
    )
    let received = []
    let spans : Array[@moontrace.Span] = []
    let records : Array[(@moontrace.Span, @moontrace.Field)] = []
    let links : Array[(@moontrace.Span, @moontrace.SpanLink)] = []
    let observer = redactor.observer(
      @moontrace.span_lifecycle_observer(
        on_created=s => {
          received.push("create")
          spans.push(s)
        },
        on_entered=s => {
          received.push("enter")
          spans.push(s)
        },
        on_recorded=(s, f) => {
          records.push((s, f))
          spans.push(s)
        },
        on_linked=(s, l) => {
          links.push((s, l))
          spans.push(s)
        },
        on_exited=s => {
          received.push("exit")
          spans.push(s)
        },
        on_closed=s => {
          received.push("close")
          spans.push(s)
        },
      ),
    )
    let s = @moontrace.span("test", fields=[
      @moontrace.field("token", "PRIVATE_seed"),
    ])
    @moontrace.with_trace_state(() => {
      @moontrace.set_span_observer(observer)
      let child = @moontrace.child_span(s, "child", fields=s.fields)
      child.enter()
      child.record("secret", "PRIVATE_field")
      child.record(
        "data",
        ([{ "password": "PRIVATE_nested", "x": "y" }] : Json),
      )
      child.link_context(export_test_parent(), fields=[
        @moontrace.field("api_token", "PRIVATE_link"),
        @moontrace.field("tags", ["one"]),
      ])
      child.exit()
      for current in spans {
        assert_false(current.to_json().stringify().contains("PRIVATE"))
      }
      assert_eq(received, ["create", "enter", "exit", "close"])
      assert_eq(links.length(), 2)
      let (linked, link) = links[1]
      assert_eq(link.trace_state, "")
      assert_false(link.to_json().stringify().contains("PRIVATE"))
      assert_eq(
        records.map(pair => pair.1.key),
        if mode == @moontrace.Drop {
          ["data"]
        } else {
          ["secret", "data"]
        },
      )
      for (_, f) in records {
        assert_false(f.value.stringify().contains("PRIVATE"))
      }
      link.fields.clear()
      let (recorded, field) = records.last().unwrap()
      if field.value is Array(items) {
        items.clear()
      }
      assert_true(!linked.links[0].fields.is_empty())
      assert_true(recorded.fields.last().unwrap().value is Array([Object(_)]))
      assert_true(child.fields.last().unwrap().value is Array([Object(_)]))
      assert_eq(child.links[0].fields.length(), 2)
    })
  }
}

///|
test "permitted counts require exact names and the final value must be a safe integer" {
  let key = "gen_ai.usage.input_tokens"
  let keys = [key]
  let policy = @moontrace.redaction_policy(allow=Some(["request"]), mode=Drop)
  let redactor = @moontrace.export_redactor(policy~, count_keys=keys)
  keys.push("api_token")
  policy.allow.unwrap().push("password")
  policy.deny.clear()
  let received : Array[@moontrace.Event] = []
  let send = redactor.subscriber(e => received.push(e))
  let allowed = [
    @moontrace.field(key, "PRIVATE_first"),
    @moontrace.field(
      "request",
      ({ "token": "PRIVATE_nested", "ok": "yes" } : Json),
    ),
    @moontrace.field(key, 42),
    @moontrace.field("api_token", 77),
    @moontrace.field("password", "PRIVATE_password"),
    @moontrace.field(key.to_upper(), 123),
  ]
  let event = redaction_sample_event(allowed)
  send(event)
  assert_eq(received[0].fields.map(f => f.key), ["request", key])
  assert_eq(received[0].fields[1].value, Json(42))
  assert_eq(received[0].fields[0].value, ({ "ok": "yes" } : Json))
  if received[0].fields[0].value is Object(obj) {
    obj.clear()
  }
  assert_true(event.fields[1].value.stringify().contains("PRIVATE_nested"))
  for n in [0.0, 9_007_199_254_740_991.0] {
    send(redaction_sample_event([@moontrace.field(key, n)]))
    assert_eq(received.last().unwrap().fields[0].value, Json(n))
  }
  let invalid : Array[Json] = [
    "42",
    -1,
    3.5,
    9_007_199_254_740_992.0,
    true,
    null,
    [1],
    { "n": 1 },
  ]
  for bad in invalid {
    let updated = @moontrace.fields([(key, Json(8)), (key, bad)])
    send(redaction_sample_event(updated))
    assert_true(received.last().unwrap().fields.is_empty())
    let s = @moontrace.span("call", fields=updated)
    let spans = []
    redactor.completion_handler(snapshot => spans.push(snapshot))(s)
    assert_true(spans[0].fields.is_empty())
  }
}

///|
test "templates render only filtered values and ordinary event redaction stays conservative" {
  let events : Array[@moontrace.Event] = []
  let keep = @moontrace.export_redactor(count_keys=["gen_ai.usage.input_tokens"])
  let full = @moontrace.export_redactor(strip_text=true)
  @moontrace.with_subscriber(
    @moontrace.compose([
      @moontrace.redact(e => events.push(e)),
      keep.subscriber(e => events.push(e)),
      full.subscriber(e => events.push(e)),
    ]),
    () => {
      @moontrace.log_template(
        Info,
        "count {gen_ai.usage.input_tokens}, token {api_token}",
        fields=[
          @moontrace.field("gen_ai.usage.input_tokens", 42),
          @moontrace.field("api_token", "PRIVATE_token"),
        ],
      )
    },
  )
  assert_eq(events.map(e => e.message), [
    "count [REDACTED], token [REDACTED]", "count 42, token [REDACTED]", "[REDACTED]",
  ])
  let masked = @moontrace.export_redactor(count_keys=["message_template"])
  masked.subscriber(e => events.push(e))(
    redaction_sample_event([
      @moontrace.field("message_template", "PRIVATE_literal"),
    ]),
  )
  for event in events {
    assert_false(event.to_json().stringify().contains("PRIVATE"))
  }
}

///|
test "deeply nested redaction uses a work list and isolates sibling subscribers" {
  let mut value : Json = { "token": "PRIVATE_leaf", "count": 1 }
  for _ in 0..<5000 {
    value = Json::array([Json::object(Map([("child", value)]))])
  }
  let fields = @moontrace.fields([("outer", value)])
  let redactor = @moontrace.export_redactor(
    policy=@moontrace.redaction_policy(mode=Drop),
  )
  let outputs = []
  redactor.subscriber(e => outputs.push(e.fields[0].value))(
    redaction_sample_event(fields),
  )
  redactor.completion_handler(s => outputs.push(s.fields[0].value))(
    @moontrace.span("test", fields~),
  )
  for output in outputs {
    let mut current = output
    for _ in 0..<5000 {
      guard current is Array([Object(m)]) else { fail("missing nested node") }
      current = m["child"]
    }
    assert_eq(current, ({ "count": 1 } : Json))
  }
}

///|
test "redaction before tail sampling keeps error decisions and log correlation" {
  let policy = @moontrace.redaction_policy(mode=Drop)
  let redactor = @moontrace.export_redactor(policy~, strip_text=true)
  let decisions : Array[@moontrace.TraceSummary] = []
  let spans : Array[@moontrace.Span] = []
  let logs : Array[@moontrace.Event] = []
  let tail = @moontrace.tail_sampler(
    @moontrace.completed_span_observer(s => spans.push(s)),
    policy=summary => {
      decisions.push(summary)
      summary.has_error
    },
  )
  @moontrace.with_trace_state(() => {
    @moontrace.set_min_level(Info)
    @moontrace.set_span_observer(redactor.observer(tail.observer()))
    @moontrace.set_subscriber(
      redactor.subscriber(tail.subscriber(e => logs.push(e))),
    )
    for keep in [false, true] {
      let span = @moontrace.span("PRIVATE_name")
      span.enter()
      span.info("PRIVATE_body", fields=[
        @moontrace.field("token", "PRIVATE_value"),
        @moontrace.field("code.file.path", "PRIVATE_path"),
      ])
      assert_true(logs.is_empty())
      if keep {
        span.record_error("PRIVATE_error")
      }
      span.exit()
    }
  })
  assert_eq(decisions.map(d => d.has_error), [false, true])
  for decision in decisions {
    assert_false(decision.spans[0].to_json().stringify().contains("PRIVATE"))
  }
  assert_eq(spans.length(), 1)
  assert_eq(logs.length(), 1)
  assert_eq(logs[0].trace_id().unwrap().to_string(), spans[0].trace_id)
  assert_false(logs[0].to_json().stringify().contains("PRIVATE"))
}
