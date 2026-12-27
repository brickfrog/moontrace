# Filtering exported logs and spans

A subscriber receives log events. A completion handler or lifecycle observer
receives spans independently. Wrap both paths **before** the first buffer
that should contain only filtered data. The example uses `brickfrog/moontrace`
and `brickfrog/moontrace/otlp`. It sends no network requests.

## Keep counts without recording model content

Use fixed field names from trusted instrumentation. The application chooses
which numeric counters to retain. This example keeps two token totals and
the cached portion of the input. It also keeps the correlation fields that
`span.info` supplies. Set the level to `Info` to skip trace-level lifecycle
logs.

```moonbit
let sink = @otlp.exporter()
let filter = @moontrace.export_redactor(
  policy=@moontrace.redaction_policy(
    allow=Some(["trace_id", "span_id", "parent_span_id"]),
    mode=Drop,
  ),
  count_keys=[
    "gen_ai.usage.input_tokens",
    "gen_ai.usage.output_tokens",
    "gen_ai.usage.cache_read.input_tokens",
  ],
  strip_text=true,
)
@moontrace.with_trace_state(() => {
  @moontrace.set_min_level(Info)
  @moontrace.set_subscriber(filter.subscriber(sink.subscriber()))
  @moontrace.set_span_completion_handler(
    filter.completion_handler(sink.span_observer().on_closed),
  )
  let usage = [
    @moontrace.field("gen_ai.usage.input_tokens", 42),
    @moontrace.field("gen_ai.usage.output_tokens", 12),
    @moontrace.field("gen_ai.usage.cache_read.input_tokens", 30),
  ]
  @moontrace.with_span_ctx("inference", fields=usage, span => {
    span.info("usage", fields=usage)
  })
})
sink.shutdown()
```

A count key is an explicit exception to the field policy for that exact,
case-sensitive key at the top level of a field list. It accepts only integer
JSON numbers from 0 through 9,007,199,254,740,991. The last occurrence wins.
A final string, fraction, negative or out-of-range value gets masked or dropped
even if an earlier value was valid. A missing count stays absent. The
exception never applies to an object member nested inside another field.

## What the filter covers

- The constructor copies the policy and count keys. The default deny list
  matches `password`, `token` and `secret` anywhere in a key, ignoring case.
  Use a narrow allow list and `Drop` for untrusted content. A top-level
  allow list selects fields by exact name, ignoring case. Nested objects
  inside retained fields still undergo deny-list filtering, including
  objects in arrays.
- The filter always protects `error`, `status_message`, `exception.message`,
  `exception.stacktrace`, `trace_state` and `tracestate` fields. It masks or
  clears span status text and clears trace state on the span and links.
  It preserves status codes, times, kinds, trace flags and structural IDs.
- By default, use safe span names, event names, log bodies and template
  literals. Templates render from filtered fields. With `strip_text=true`,
  the filter uses the names `span` and `event`, clears log call sites, and
  suppresses log bodies, templates, `code.file.path` and `code.line.number`.
  The field policy still controls other values.
- `Redact` retains rejected keys with the configured placeholder. `Drop`
  removes them. Field names, IDs and placeholders must themselves be safe.
  Accept IDs only from trusted sources. A syntactically valid ID can carry data.

Redaction affects the wrapped destination. Source spans, other subscribers,
resource attributes, instrumentation scopes and metrics have separate data
paths. Avoid recording sensitive data in the first place. The wire tests in
[export_redaction_test.mbt](../src/otlp/transport/export_redaction_test.mbt)
exercise both OTLP encoders with synthetic data.

## Filter before tail sampling

Tail sampling needs creation and close callbacks, so use the full observer.
Keep `trace_id` on events so they remain associated with pending traces.
A dropped field suppresses that field's `on_recorded` callback. A callback
sees each accepted update as it happens. Use the close-only handler when
only the final value should leave the application.

```moonbit
let sink = @otlp.exporter()
let filter = @moontrace.export_redactor()
let tail = @moontrace.tail_sampler(sink.span_observer())
@moontrace.with_trace_state(() => {
  @moontrace.set_min_level(Info)
  @moontrace.set_span_observer(filter.observer(tail.observer()))
  @moontrace.set_subscriber(filter.subscriber(tail.subscriber(sink.subscriber())))
  @moontrace.with_span_ctx("request", span => {
    span.info("retry", fields=[@moontrace.field("attempt", 2)])
    span.record_error("timeout")
  })
})
tail.flush()
sink.shutdown()
```

Install the wrappers before creating spans. The synchronous scope restores
global tracing configuration on exit. Pass explicit spans or loggers to
concurrent tasks.
