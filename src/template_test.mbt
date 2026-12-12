///|
test "render_template substitutes fields and keeps unknown placeholders" {
  let fields = [
    @moontrace.field("user", "ann"),
    @moontrace.field("count", 3),
    @moontrace.field("tags", ["a", "b"]),
    @moontrace.field("user", "bob"),
  ]
  assert_eq(
    @moontrace.render_template(
      "{user} has {count} items {tags}; {missing} {} {{literal}} }}{", fields,
    ),
    "bob has 3 items [\"a\",\"b\"]; {missing} {} {literal} }{",
  )
  assert_eq(
    @moontrace.render_template("no placeholders", []),
    "no placeholders",
  )
  assert_eq(
    @moontrace.render_template("{a{b}", [@moontrace.field("b", 1)]),
    "{a1",
  )
}

///|
test "log_template renders the message and keeps a stable template field" {
  let span = @moontrace.span("op")
  let events = @test.capture(() => {
    @moontrace.log_template(@moontrace.Info, "user {id} logged in", fields=[
      @moontrace.field("id", 7),
      @moontrace.field("message_template", "spoofed"),
    ])
    @moontrace.log_template(
      @moontrace.Warn,
      "slow {ms}ms",
      fields=[@moontrace.field("ms", 900)],
      span~,
    )
  })
  assert_eq(events.map(e => e.message), ["user 7 logged in", "slow 900ms"])
  let templates = events.map(e => {
    let found = e.fields.filter(f => f.key == "message_template")
    assert_eq(found.length(), 1)
    found[0].value
  })
  assert_eq(templates, [Json("user {id} logged in"), Json("slow {ms}ms")])
  assert_true(events[1].fields.iter().any(f => f.key == "trace_id"))
  assert_eq(events[0].file, "src/template_test.mbt")
}

///|
test "log_template skips rendering when filtered" {
  let events = @test.capture(() => {
    @moontrace.set_min_level(@moontrace.Warn)
    @moontrace.log_template(@moontrace.Info, "hidden {x}", fields=[
      @moontrace.field("x", 1),
    ])
  })
  assert_eq(events.length(), 0)
}

///|
test "Logger::log_template uses bound fields for rendering" {
  let events = @test.capture(() => {
    let log = @moontrace.logger(fields=[@moontrace.field("job", "sync")])
    log.log_template(@moontrace.Info, "{job} handled {n}", fields=[
      @moontrace.field("n", 2),
    ])
    let quiet = log.with_min_level(@moontrace.Error_)
    quiet.log_template(@moontrace.Info, "dropped {job}")
  })
  assert_eq(events.map(e => e.message), ["sync handled 2"])
  assert_true(events[0].fields.iter().any(f => f.key == "job"))
}

///|
test "reloadable handles swap the target subscriber" {
  let first : Array[String] = []
  let second : Array[String] = []
  let handle = @moontrace.reloadable(e => first.push(e.message))
  let other : Array[String] = []
  @moontrace.with_subscriber(
    @moontrace.compose([handle.subscriber(), e => other.push(e.message)]),
    () => {
      @moontrace.info("a")
      handle.reload(e => second.push(e.message))
      @moontrace.info("b")
    },
  )
  assert_eq(first, ["a"])
  assert_eq(second, ["b"])
  assert_eq(other, ["a", "b"])
}

///|
test "redaction renders templates separately for each subscriber" {
  let raw : Array[@moontrace.Event] = []
  let masked : Array[@moontrace.Event] = []
  let dropped : Array[@moontrace.Event] = []
  @moontrace.with_subscriber(
    @moontrace.compose([
      e => raw.push(e),
      @moontrace.redact(
        e => masked.push(e),
        policy=@moontrace.redaction_policy(placeholder="***"),
      ),
      @moontrace.redact(
        e => dropped.push(e),
        policy=@moontrace.redaction_policy(mode=@moontrace.Drop),
      ),
    ]),
    () => {
      @moontrace.log_template(@moontrace.Info, "received {token}", fields=[
        @moontrace.field("token", "first"),
        @moontrace.field("token", "private-value"),
      ])
      let logger = @moontrace.logger(fields=[@moontrace.field("job", "sync")])
      logger.log_template(
        @moontrace.Info,
        "{job} {payload} {{literal}} {unknown}",
        fields=[
          @moontrace.field(
            "payload",
            ([{ "token": "secret-value", "ok": true }] : Json),
          ),
        ],
      )
      @moontrace.info("literal {token}", fields=[
        @moontrace.field("token", "private-value"),
      ])
    },
  )
  assert_eq(raw[0].message, "received private-value")
  assert_eq(masked[0].message, "received ***")
  assert_eq(dropped[0].message, "received {token}")
  assert_eq(
    masked[1].message,
    "sync [{\"token\":\"***\",\"ok\":true}] {literal} {unknown}",
  )
  assert_eq(dropped[1].message, "sync [{\"ok\":true}] {literal} {unknown}")
  assert_eq(masked[2].message, "literal {token}")
  for event in masked + dropped {
    assert_false(event.to_json().stringify().contains("private-value"))
    assert_false(event.to_json().stringify().contains("secret-value"))
  }
}

///|
test "redacting template metadata also suppresses the rendered body" {
  for mode in [@moontrace.Redact, @moontrace.Drop] {
    let policy = @moontrace.redaction_policy(allow=Some(["count"]), mode~)
    let events : Array[@moontrace.Event] = []
    @moontrace.with_subscriber(
      @moontrace.redact(e => events.push(e), policy~),
      () => {
        @moontrace.log_template(@moontrace.Info, "sensitive literal {count}", fields=[
          @moontrace.field("count", 1),
        ])
      },
    )
    assert_eq(
      events[0].message,
      if mode == @moontrace.Drop {
        ""
      } else {
        "[REDACTED]"
      },
    )
    assert_false(events[0].to_json().stringify().contains("sensitive literal"))
  }
}

///|
test "templates use effective global, logger and protected correlation fields" {
  let span = @moontrace.span("request")
  let messages : Array[String] = []
  @moontrace.with_subscriber(@moontrace.redact(e => messages.push(e.message)), () => {
    @moontrace.set_global_field("region", "east")
    let log = @moontrace.logger(span~, fields=[@moontrace.field("request", 1)])
    log.log_template(
      @moontrace.Info,
      "{region} {request} {trace_id} {message_template}",
      fields=[
        @moontrace.field("request", 2),
        @moontrace.field("trace_id", "spoofed"),
        @moontrace.field("message_template", "spoofed"),
      ],
    )
  })
  assert_eq(messages, ["east 2 \{span.trace_id} {message_template}"])
}

///|
test "a malformed duplicate template cannot restore an unredacted message" {
  let seen : Array[String] = []
  let redact = @moontrace.redact(e => seen.push(e.message))
  @moontrace.with_subscriber(
    @moontrace.map_events(redact, e => {
      e.fields.push(@moontrace.field("message_template", 0))
      Some(e)
    }),
    () => {
      @moontrace.log_template(@moontrace.Info, "received {token}", fields=[
        @moontrace.field("token", "private"),
      ])
    },
  )
  assert_eq(seen, ["received [REDACTED]"])
}

///|
test "malformed template metadata alone suppresses the original body" {
  for mode in [@moontrace.Redact, @moontrace.Drop] {
    let seen : Array[String] = []
    let redact = @moontrace.redact(
      e => seen.push(e.message),
      policy=@moontrace.redaction_policy(mode~),
    )
    @moontrace.with_subscriber(redact, () => {
      @moontrace.info("previously rendered private data", fields=[
        @moontrace.field("message_template", 0),
      ])
    })
    assert_eq(seen, [if mode == @moontrace.Redact { "[REDACTED]" } else { "" }])
  }
}
