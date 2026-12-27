# brickfrog/moontrace

[![Tested with MoonBit](https://img.shields.io/badge/dynamic/regex?url=https%3A%2F%2Fraw.githubusercontent.com%2Fbrickfrog%2Fmoontrace%2Fmain%2F.github%2Fscripts%2Fsetup-moonbit.sh&search=MOONBIT_VERSION%3D%27%28%5B%5E%27%5D%2B%29%27&replace=%241&label=tested%20with%20MoonBit&color=blue)](https://github.com/brickfrog/moontrace/blob/main/.github/scripts/setup-moonbit.sh)

Structured tracing for MoonBit. Spans, structured fields, pluggable subscribers.

Inspired by Rust's [tracing](https://github.com/tokio-rs/tracing) crate and [loguru](https://github.com/Delgan/loguru)'s developer experience.

## Install

```
moon add brickfrog/moontrace
```

### Async compatibility

This branch uses the async runtime bundled with the compiler. It is tested
with MoonBit 1.0.0-rc3+59b6157b9. For queues, file subscribers and OTLP
transport, import `moonbitlang/core/async` in your application and migrate
any older standalone async dependencies together. An application using
`moonbitlang/async@0.22.5` and the bundled runtime can compile and then
abort when it suspends. See the [async migration guide](https://github.com/moonbitlang/core/blob/main/async/MIGRATION.md).

The native and JS HTTP clients use the bundled HTTP package. File output is
native only. On Wasm GC you can create spans, encode payloads and enqueue
synchronously. Running async workers requires a backend with an event loop.
Gzip uses the experimental core compression package internally.

## Quick Start

Add the packages used below to your application's `moon.pkg`:

```moonbit
import {
  "brickfrog/moontrace",
  "brickfrog/moontrace/console",
}
```

```moonbit
fn main {
  // One-liner setup with colored console output
  @console.initialize()

  // Structured events
  @moontrace.info("server started", fields=[@moontrace.field("port", 8080)])
  @moontrace.warn("slow query", fields=[@moontrace.field("ms", 250)])

  // Spans with duration tracking
  @moontrace.with_span("handle_request", fn() {
    @moontrace.info("processing")
  })
}
```

Output:

```
14:31:43.903 | INFO  | myapp — server started  port=8080
14:31:43.904 | WARN  | myapp — slow query  ms=250
14:31:43.904 | TRACE — span.enter handle_request
14:31:43.904 | INFO  | myapp — processing
14:31:43.904 | TRACE — span.exit handle_request  duration_ns=0
```

## Events

Fire-and-forget structured log entries at five levels:

```moonbit
@moontrace.trace("verbose detail")
@moontrace.debug("debugging info")
@moontrace.info("normal operation")
@moontrace.warn("something unexpected")
@moontrace.error("something broke")
```

Attach structured fields to any event:

```moonbit
@moontrace.info("request handled",
  fields=[
    @moontrace.field("method", "GET"),
    @moontrace.field("path", "/api/users"),
    @moontrace.field("status", 200),
  ])
```

The `field()` function uses MoonBit's `ToJson` trait dispatch — any type implementing `ToJson` works. For raw `Json` values, use `fields()` instead.

Message templates keep a stable form for grouping while rendering a readable
message, like Serilog:

```moonbit
@moontrace.log_template(
  @moontrace.Info,
  "user {user_id} logged in from {ip}",
  fields=[@moontrace.field("user_id", 7), @moontrace.field("ip", "10.0.0.1")],
)
// message: "user 7 logged in from 10.0.0.1"
// fields:  user_id=7 ip="10.0.0.1" message_template="user {user_id} logged in from {ip}"
```

`{key}` takes the last field with that key: strings as text, other values as
JSON. Unknown placeholders stay as written and `{{`/`}}` escape braces.
`log_template` accepts `span=` for correlation, `Logger::log_template` can
reference bound fields, and filters are checked before rendering. Both use
the effective event fields, including global context and protected span IDs.
The string field `message_template` is reserved for the original template.
Keep literal text safe to log. A `redact` subscriber masks or drops structured
substitutions when rendering its copy of the message.
`render_template(template, fields)` is the formatter on its own.

Public event and logger calls capture the caller package via `SourceLoc`,
available as `event.source`, plus the caller's `event.file` (relative to the
module root) and `event.line`. Internal span lifecycle events have an empty
source and file and a line of 0.
Plain event calls inside a span wrapper do not automatically acquire span IDs;
use span methods or a bound logger for correlation.

## Global Context

Set fields once, automatically included in every event:

```moonbit
@moontrace.set_global_field("service", "my-app")
@moontrace.set_global_field("version", "1.2.0")

@moontrace.info("started")  // automatically includes service and version fields
```

Explicit fields override global context on key collision.

```moonbit
@moontrace.remove_global_field("version")  // remove a single field
@moontrace.clear_global_fields()            // remove all
```

## Bound Loggers

Bind request fields once and pass the logger explicitly to the work that needs
those fields. `bind` derives a child without changing its parent; `in_span`
derives a logger that adds an existing span's correlation IDs.

```moonbit
let request = @moontrace.logger(fields=[@moontrace.field("request_id", "req-7")])
@moontrace.with_span_ctx("request", span => {
  let db = request.bind([@moontrace.field("component", "db")]).in_span(span)
  db.info("query complete", fields=[@moontrace.field("rows", 3)])
  request.info("request complete")
})
```

`logger(span=span, fields=[...])` can bind fields and a span together. Loggers
provide `trace`, `debug`, `info`, `warn`, `error`, and `event(level, message)`;
all accept optional per-event `fields` and preserve the emitting caller's
package for filtering and source metadata.

Field precedence is **global < parent < child < event**. Within each supplied
array, the last duplicate key wins; each key appears once, in the position of
its first occurrence. An associated span's `trace_id`, `span_id`, and
`parent_span_id` override all supplied values. Span fields are not copied into
log events, and binding does not enter, exit, or otherwise change a span.

Bound fields, including nested JSON arrays and objects, are copied at binding
and emission. Mutating caller arrays or captured event fields does not change
future bound fields. This isolation costs allocations for enabled events;
filtered events skip field copying. Global context, filters, and the subscriber
are read at emission time, so existing subscriber redaction still applies.

A logger can carry its own minimum level, set with `logger(min_level=...)` or
`with_min_level(level)`. It replaces the global and module filters for that
logger's events, so it can be more verbose than the global level (debug a single
request) or stricter (quiet one noisy component). `bind`, `in_span`, and
`with_min_level` children inherit it; loggers without one use the global and
module filters. `logger.enabled(level)` applies the same rule.

```moonbit
@moontrace.set_min_level(@moontrace.Warn)
let traced = @moontrace.logger(
  fields=[@moontrace.field("request_id", "req-8")],
  min_level=@moontrace.Debug,
)
traced.debug("emitted despite the global Warn level")
```

Pass the logger to async tasks explicitly. There is no implicit current span,
global field installation, or automatic task-local propagation. Keep the
parent logger when an uncorrelated logger is also needed.

`start_timer()` measures an operation and logs its duration, like winston's
profiling:

```moonbit
let timer = @moontrace.logger(fields=[@moontrace.field("job", "sync")]).start_timer()
// ... work ...
timer.done("sync finished", fields=[@moontrace.field("items", 3)])
// -> INFO "sync finished" job="sync" items=3 duration_ms=12
```

`done` takes `level=` and can be called more than once; `elapsed_ms()` reads
the timer without logging.

HTTP semantic-convention fields live in `brickfrog/moontrace/semconv`, so
backends recognize them without custom mapping:

```moonbit
let request = @semconv.http_server_request("GET", "/users/42", route="/users/{id}")
request.push(@semconv.http_response_status_code(200))
@moontrace.info("request handled", fields=request)
```

It also provides `http_request_method`, `http_route`, `url_path`, `url_scheme`,
`url_full`, `server_address`, and `user_agent_original`.

## Per-Module Filtering

Filter log levels by package:

```moonbit
@moontrace.set_module_filter("my/db/package", @moontrace.Debug)
@moontrace.set_module_filter("my/http/package", @moontrace.Warn)
```

Module names are extracted automatically from `SourceLoc` at each call site. No manual tagging needed. A package filter overrides the global minimum level for matching packages, so it can be more verbose or stricter than the default.

A filter also applies to subpackages: `my/app` matches `my/app` and `my/app/db`, but not `my/apple`. When several filters match, the longest package path wins, so `my/app=debug,my/app/db=warn` keeps `my/app/db` and its subpackages at Warn.

EnvFilter-style directives configure the same state from a string:

```moonbit
match @moontrace.set_filter_from_directives(
  "info,my/db/package=debug,my/http/package=warn",
) {
  Ok(_) => ()
  Err(err) => println(err)
}

match @moontrace.parse_env_filter("warn,my/queue/package=trace") {
  Ok(filter) => filter.apply()
  Err(err) => println(err)
}
```

`off` silences instead of setting a level, without adding a `Level` variant:
`info,my/noisy/dep=off` drops every event from that package (and its spans
created with `level=`), and a bare `off,my/app=debug` silences everything
except `my/app`. The longest matching package still wins, so a more specific
filter under a silenced package applies. In code, use
`@moontrace.silence_module("my/noisy/dep")` and `@moontrace.silence_all()`;
`set_min_level` turns a global `off` back on. `ParsedFilter` reports these as
`silenced_modules` and `default_off`.

`@moontrace.initialize_from_env()` reads `MOONTRACE_LOG` and changes filters only;
it does not install a subscriber. Missing or blank values leave existing filters
unchanged. For combined subscriber and filter setup, see [Application Startup](#application-startup):

```mbt
match @moontrace.initialize_from_env() {
  Ok(_) => ()
  Err(err) => println(err)
}
```

## Scoped State Guards

For tests or temporary overrides, wrap work in a synchronous scope:

```mbt
@moontrace.with_subscriber(collecting_subscriber, fn() {
  @moontrace.with_min_level(@moontrace.Debug, fn() {
    @moontrace.with_global_field("request_id", "abc", fn() {
      @moontrace.debug("captured only inside this scope")
    })
  })
})
```

`with_trace_state(fn() { ... })` snapshots the subscriber, span observer, global minimum level,
global context fields, and module filters, then restores them when the closure
returns or raises. The convenience helpers `with_subscriber`, `with_min_level`,
`with_global_field`, `with_global_fields`, and `with_module_filter` use the same
guard, so state changed inside nested scopes restores in LIFO order and does not
leak into later tests.

These guards are synchronous call-stack scopes only. They are not task-local
storage and do not propagate tracing state across async tasks.

## Spans

Spans track operations with enter/exit lifecycle, duration, and distributed tracing IDs:

```moonbit
let s = @moontrace.span("db_query")
  .with_field("table", "users")
  .with_field("limit", 100)
s.enter()
// ... do work ...
s.record("rows", 42)  // add fields after creation
s.exit()
// s.duration() returns elapsed milliseconds with the current runtime
```

Spans are single-use lifecycles: `exit()` closes a span, and later `enter()`/`exit()` calls on the same span are ignored. Create a new child span for repeated or nested work.

The legacy `duration_ns` field currently contains the same millisecond value as
`duration()`; its name does not imply a unit conversion.

You can reuse a field array across requests. Span creation, recording, events
and links each copy their input fields, including nested JSON. A sampler or
a subscriber handling a span's enter or exit log gets a separate copy.

Each lifecycle observer receives its own snapshot of the span, including nested
JSON. The separate field passed to `on_recorded` and the link passed to
`on_linked` are independent snapshots too.

For a sink that only consumes completed spans, install
`set_span_completion_handler(callback)`. Moontrace skips intermediate
snapshots and calls the handler with one isolated snapshot at close.
This replaces the current observer. Use `clear_span_observer()` to remove
either kind, or `with_trace_state` to restore it after a synchronous scope.
Keep `set_span_observer` for full lifecycle hooks, including tail sampling
and compositions that depend on span creation.

Every span gets auto-generated `trace_id` (32 hex chars) and `span_id` (16 hex chars).

### Span Levels

Pass `level=` to make a span verbose, like Rust's `debug_span!`. The level is
checked against the global and package filters for the caller's package, just
like an event:

```moonbit
@moontrace.set_filter_from_directives("info,my/app/db=debug") |> ignore
let query = @moontrace.span("db.query", level=@moontrace.Debug)
```

A span whose level is filtered out is disabled (`is_enabled()` is false). It
keeps its IDs and still propagates through `traceparent`, but emits no
`span.enter`/`span.exit` events and is not delivered to span observers or
exporters. A child of a disabled span records the nearest enabled ancestor as
its parent, so exported traces never point at a span that was not exported.
Spans without a level are always enabled. `span`, `child_span`,
`span_with_trace`, `span_from_remote_context`, the `with_span*` wrappers, and
the `span_async` helpers all accept `level`.

### Error Handling on Spans

```mbt
@moontrace.with_span_ctx("db_query", fn(s) {
  match run_query() {
    Ok(result) => s.set_status(@moontrace.Ok)
    Err(e) => s.record_error(e.to_string())  // sets SpanError + records error field
  }
})
```

`record_error` sets the span status to `SpanError`, records the error message as a field, and includes both in the span's exit event and JSON output.

For a raised `Error`, `record_exception` does the same and also adds an
`exception` span event with OpenTelemetry `exception.type` and
`exception.message` attributes, which tracing backends render on the span
timeline. `with_span`, `with_span_ctx`, `with_child_span`, and the
`span_async` wrappers use it for raised errors (async cancellation is still
recorded as `Cancelled` without an exception event).

```mbt
@moontrace.with_span_ctx("payment", fn(s) {
  charge_card() catch {
    err => {
      s.record_exception(err, fields=[@moontrace.field("retryable", false)])
      @moontrace.error("charge failed", fields=@moontrace.exception_fields(err))
    }
  }
})
```

The built-in `Failure` has exception type `Failure`. For other errors,
`exception.type` is the leading
identifier of the error's display string (`Broken(7)` gives `Broken`), or
`Error` when there is none; pass `type_name=` for a precise name. Stack traces
are not captured. `Span::add_event(name, fields=...)` records other span events,
such as retries or cache misses; events added after a span exits are ignored.

### Convenience Wrappers

`with_span`, `with_span_ctx`, and `with_child_span` accept callbacks that raise.
They record the error as `SpanError`, close the span, and propagate the original
error. Non-raising callbacks remain non-raising. Nested spans close from child
to parent as errors propagate. Let the wrapper close its span: if a callback
calls `exit()` early, a later error cannot update the already-delivered close
snapshot. The wrapper will not close the span a second time.

```moonbit
// Auto enter/exit
@moontrace.with_span("operation", fn() {
  @moontrace.info("inside span")
})

// Access the span inside the closure
@moontrace.with_span_ctx("operation", fn(span) {
  span.record("result", "ok")
})

// Nested spans with parent linking
@moontrace.with_span_ctx("parent_op", fn(parent) {
  @moontrace.with_child_span(parent, "child_op", fn(_child) {
    @moontrace.info("in child span")
  })
})
```

`with_child_span` propagates the parent's `trace_id` and sets `parent_span_id`, linking spans in a trace.

### Cross-Process Trace Correlation

For simple propagation, inject an existing trace ID:

```moonbit
let s = @moontrace.span_with_trace(
  "handle_request",
  "4bf92f3577b34da6a3ce929d0e0e4736",
)
```

For HTTP or RPC boundaries, parse and format W3C trace-context headers:

```moonbit
let incoming = "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01"
match @moontrace.parse_traceparent(incoming) {
  Ok(remote) => {
    let server = @moontrace.span_from_remote_context(
      remote,
      "handle_request",
      kind=@moontrace.Server,
    )
    match @moontrace.span_context_from_span(server) {
      Ok(local) => {
        let _outgoing = @moontrace.format_traceparent(local)
        ()
      }
      Err(_) => ()
    }
  }
  Err(err) => println(err)
}

match @moontrace.parse_tracestate("rojo=00f067aa0ba902b7,congo=t61rcWkgMzE") {
  Ok(state) => {
    let _header = @moontrace.format_tracestate(state)
    ()
  }
  Err(err) => println(err)
}
```

`SpanContext` keeps the remote trace ID, span ID, sampled flag, tracestate, and remote/local marker. `span_from_remote_context` creates a local child span while preserving the incoming sampled flag for downstream export.

Incoming `traceparent` and `tracestate` values are limited to 512 characters.
Serialized `tracestate` values may contain at most 32 non-empty members and must
not repeat a key. `parse_span_context` preserves a valid `traceparent` while
dropping malformed, oversized, or duplicate-key `tracestate`, matching its
partial-recovery behavior.

#### Header maps and baggage

`extract_headers` and `inject_headers` work on a `Map[String, String]` of
HTTP headers, matching names case-insensitively. They carry W3C trace context
and an immutable `Baggage` value, passed explicitly like `SpanContext`:

```moonbit
fn handle(incoming : Map[String, String]) -> Map[String, String] {
  let (remote, baggage) = @moontrace.extract_headers(incoming)
  let server = match remote {
    Some(ctx) => @moontrace.span_from_remote_context(ctx, "handle_request")
    None => @moontrace.span("handle_request", kind=@moontrace.Server)
  }
  let user = baggage.get("user.id")
  let outgoing : Map[String, String] = Map([])
  let _ = @moontrace.inject_span_headers(
    outgoing,
    server,
    baggage=baggage.set("tenant", "acme"),
  )
  ignore(user)
  outgoing
}
```

`extract_headers` never raises: a missing or invalid trace header gives `None`,
and `parse_baggage` skips malformed members. Baggage values are percent-encoded
on the wire, valid member properties (`;ttl=30`) are preserved, and at most 64
members and 8192 bytes are kept or written, the minimums W3C requires. Pass
`format=B3Single` or `format=B3Multi` to inject Zipkin B3 headers instead of
`traceparent`; `extract_headers` falls back to `b3` and then `X-B3-*` headers
when `traceparent` is absent. Injecting first removes any existing trace
headers of every format, so stale headers cannot win on extraction. A B3 context without a sampling decision is
treated as not sampled.

### Span Links

Parent/child spans model ownership. Links model causal edges that should not change the parent relationship, such as retries, queued work, or fan-in.

```moonbit
let enqueue = @moontrace.span("enqueue")
let retry = @moontrace.span("retry")

retry.link(enqueue, fields=[@moontrace.field("edge", "same trace")])
retry.follows_from(enqueue, fields=[@moontrace.field("reason", "retry")])

match @moontrace.parse_traceparent(
  "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
) {
  Ok(remote) => retry.link_context(remote, fields=[
    @moontrace.field("edge", "remote"),
  ])
  Err(_) => ()
}
```

Use `link_context` and `follows_from_context` when the related operation came from a remote `SpanContext`. OTLP export includes these span links separately from `parent_span_id`.

### Async Span Propagation

Pass spans or bound loggers explicitly across async boundaries. A synchronous
`with_span_ctx` callback cannot suspend; use the async wrappers below when work
needs to await. For example, pass an existing parent into an async function:

```mbt
pub async fn async_work(parent : @moontrace.Span) -> Unit {
  @span_async.with_child_span_async(parent, "async_step", child => {
    @async.pause()
    child.info("step complete")
  })
}
```

For async closures that should keep a span active across `@async.sleep`,
`@async.pause`, or task-group cancellation, use the optional
`brickfrog/moontrace/span_async` package. It intentionally avoids the package
name `async` so applications can still import `moonbitlang/core/async` as `@async`.

```mbt
pub async fn handle_request() -> Unit {
  @span_async.with_span_async("request", parent => {
    @async.sleep(1)
    @span_async.with_child_span_async(parent, "async_step", child => {
      child.record("phase", "load")
      @async.pause()
    })
  })
}
```

`with_span_async`, `with_child_span_async`, and `with_remote_span_async` enter
before the async closure runs and exit on return, error, or cancellation.
A raised error records an exception event and propagates to the caller.
Structured cancellation sets the span status to `SpanError` with the message
`Cancelled` and propagates after the span exits.

For incoming trace headers, parse them with `parse_span_context(traceparent,
tracestate=...)`, then pass the resulting context to
`@span_async.with_remote_span_async(context, "request", server => { ... })`.
The helper creates a local server span under the remote parent, preserving trace
ID, sampled flags, and tracestate. Optional `fields` and `kind` match
`span_from_remote_context`; header validation/fallback remains the caller's choice.
Bind a logger to `server` and pass it explicitly to child work. The helper does
not install global or task-local request context.

Run `moon run src/cmd/request_trace --target native` (or `--target js`) for a
synthetic request example. It checks two interleaved incoming contexts, outgoing
headers, request/child log correlation, a handled failure, and managed JSON drain.
It uses an in-process capture client and sends no network traffic.

## Subscribers

Subscribers receive events. Set one globally:

```moonbit
@moontrace.set_subscriber(fn(event) {
  println(event.format())
})
```

### Console Subscriber

Human-readable colored output with timestamps, source, and pipe separators:

```moonbit
@console.initialize()
// or with options:
@moontrace.set_subscriber(@console.subscriber(
  min_level=@moontrace.Info,
  color=true,
))
```

Output:

```
14:31:43.903 | INFO  | server — UDS server listening  path=".choir/server.sock"
14:31:44.012 | WARN  | poller — retry  attempt=3 max=5
14:31:44.500 | ERROR | handler — delivery failed  target="leaf-1" exit_code=2
```

Pass `location=true` to `@console.subscriber`, `@console.initialize`, or
`@console.initialize_from_env` to add each event's `file:line` after the
package:

```
14:31:43.903 | INFO  | server | src/server/main.mbt:42 — UDS server listening  path=".choir/server.sock"
```

For local development, `pretty=true` writes each field on its own indented line
(and the location on an `at` line when `location=true`):

```
14:31:43.903 | ERROR | server — request failed
    at src/server/main.mbt:42
    path: /api/users
    status: 503
```

`format=fn(event) { ... }` replaces the built-in layout entirely, and the
color, timestamp, location, and pretty options are then not used.

To print spans as they close, like Rust's `FmtSpan::CLOSE`, install
`@console.span_observer()`. Use `min_duration_ms` to skip fast spans:

```moonbit
@moontrace.set_span_observer(@console.span_observer(min_duration_ms=5UL))
```

```
14:31:44.012 | SPAN  | db.query — closed  duration_ms=12 status=ERROR status_message="timeout" table="users"
```

Human-readable formatting keeps each event on one physical record, except in
pretty mode. C0/C1
control codes in event messages, field keys, and trace-context diagnostics are
rendered visibly (`\\n`, `\\r`, `\\t`, or `\\u{001b}`-style escapes). Printable
Unicode is preserved. The JSON subscriber remains governed by JSON string
escaping and is unchanged.

### Application Startup

Use `@console.initialize_from_env()` for application startup. It installs a
console subscriber using `eprintln` and defaults to Info. `MOONTRACE_LOG` sets
the global and package filters using the directives described above.

```moonbit
fn main {
  match @console.initialize_from_env() {
    Ok(_) => ()
    Err(err) => {
      eprintln(err)
      return
    }
  }
  @moontrace.info("ready")
}
```

Missing or blank `MOONTRACE_LOG` selects Info with no package overrides.
Successful setup replaces the subscriber and existing filters. Invalid
filters return `Err` before changing any tracing state. Package overrides can
be more verbose than the global level. Use `env_var="MY_APP_LOG"` to choose a
different environment variable.

Color defaults to automatic: stderr must be a terminal, `NO_COLOR` must be
unset or empty, and `TERM` must not be `dumb`. Explicit `color=true` or
`color=false` overrides automatic detection and these environment variables.
A custom `output=fn(line) { ... }` defaults to plain text unless color is
explicitly enabled.

Native and Node.js output goes to stderr. On wasm-gc, the current MoonBit
runtime routes `eprintln` to stdout and automatic color is disabled; pass a
custom output callback when the host provides a separate error stream.
The existing `@console.initialize()` defaults and the core
`@moontrace.initialize_from_env()` filter-only helper are unchanged.

### JSON Subscriber

Machine-readable JSON output:

```moonbit
@json.initialize()
// or with options:
@moontrace.set_subscriber(@json.subscriber(min_level=@moontrace.Warn))
```

Each record has `level`, `message`, `timestamp`, `source`, and `fields`, plus
`file` and `line` when the event has a call-site location.

Options reshape records for log shippers that expect flat, ISO-timestamped JSON:

```moonbit
@json.initialize(
  timestamp=Rfc3339,    // "2026-03-28T14:31:43.903Z" instead of epoch ms
  flatten=true,         // fields become top-level keys
  trace_ids=true,       // span trace_id/span_id become top-level keys
  keys=@json.json_keys(timestamp="@timestamp", level="log.level"),
)
```

When flattened, a field whose key is already taken by a top-level key or a
different field is prefixed with `fields.` until it is unique, so no value is
dropped. `@json.event_json(event, ...)` builds the same record as a
`Json` value; with default options it equals `event.to_json()`.
`@moontrace.format_timestamp_rfc3339` is available for custom formats.

### logfmt Subscriber

`brickfrog/moontrace/logfmt` writes one logfmt line per event, which Loki,
Logstash, and Heroku parse natively:

```moonbit
@logfmt.initialize(min_level=@moontrace.Info)
```

```
ts=2026-03-28T14:31:43.903Z level=info msg="server started" source=brickfrog/choir caller=src/server/main.mbt:42 port=8080
```

Levels are lowercase. `source` and `caller` are omitted when unknown. String
fields are written as text and other JSON values in compact JSON. Values are
quoted when empty or containing spaces, `=`, `"`, or control characters. Fields
named `ts`, `level`, `msg`, `source`, or `caller` are written as `fields.<key>`.
`format_timestamp=...` replaces the RFC 3339 timestamp, and
`@logfmt.format_event(event)` returns a single line.

### OTLP Export

Convert events and completed spans to OpenTelemetry-compatible JSON:

```moonbit
let resource = @otlp.resource(
  service_name="checkout-api",
  service_version="1.2.3",
)
let scope = @otlp.instrumentation_scope(
  name="checkout-worker",
  version="0.12.0",
)
let exp = @otlp.exporter(
  log_output=fn(_json) { () },
  span_output=fn(_json) { () },
  capacity=100,
  resource~,
  scope~,
)
@moontrace.set_subscriber(exp.subscriber())
@moontrace.set_span_completion_handler(exp.span_observer().on_closed)

let s = @moontrace.span("operation")
s.enter()
// ... work ...
s.exit()
exp.shutdown()  // stop accepting new events, then flush buffered records
```

`span_observer()` captures completed spans when they close, without parsing `span.enter` / `span.exit` trace messages or calling `add_span` manually. Manual `add_span(@otlp.span_to_otlp(s))` remains available for spans collected outside the global observer path. The OTLP package handles format conversion, resource attributes, instrumentation scope metadata, span flags, links, and span events such as recorded exceptions. Nested JSON field values become OTLP `arrayValue` and `kvlistValue` attributes rather than strings. Conversion applies OpenTelemetry's limits: at most 128 attributes, events, and links per item by default, with the rest dropped and reported as `droppedAttributesCount`, `droppedEventsCount`, and `droppedLinksCount`. Pass `limits=@otlp.otlp_limits(attribute_count=..., attribute_value_length=..., ...)` to `span_to_otlp` or `event_to_log_record` to tighten them; `attribute_value_length` truncates long strings, including strings nested in arrays and objects. Keys keep their original names. Log records carry the event's call site as `code.file.path` and `code.line.number` attributes.

Log, span, span-event, and span-link attributes keep the last value for a key
in its first position. Limits count distinct keys. Updating a recorded attribute
uses its existing slot, including when the attribute limit has been reached.

For OTLP/HTTP export, use `brickfrog/moontrace/otlp/transport`. The transport package is async, provides a default HTTP client, accepts injected `OtlpHttpClient` implementations, and handles retry classification and backoff:

```mbt
pub async fn export_batch(
  spans : Array[@otlp.OtlpSpan],
  resource : @otlp.Resource,
  scope : @otlp.InstrumentationScope,
) -> Unit {
  let client = @transport.async_http_client(timeout_ms=5000)
  let tx = @transport.transport(client, "http://collector:4318")
  match tx.export_spans(spans, resource~, scope~) {
    Ok(outcome) =>
      if !outcome.success {
        println("OTLP export failed after \{outcome.attempts} attempts")
      }
    Err(err) => println(err)
  }
  tx.shutdown()
  client.shutdown()
}
```

`export_spans` and `export_logs` send OTLP/HTTP JSON by default. Pass
`encoder=ProtobufEncoder` to `transport(...)` for `application/x-protobuf`
bodies, and `compression=GzipCompression` to gzip every request with
`Content-Encoding: gzip`; protobuf partial-success replies are parsed with
`parse_protobuf_export_response`. Binary bodies go through
`OtlpHttpClient::post_bytes`. `AsyncHttpClient` implements it, and the trait's
default forwards UTF-8 bodies to `post`, so a custom client that only
implements `post` keeps working for uncompressed JSON and returns a
non-retryable `Request` error for binary bodies.

The default HTTP client streams response bodies and retains at most 64 KiB.
Larger responses return `Request("HTTP response body exceeds 65536 bytes")` and
are not retried. Successful and error response bodies within the limit remain
available through `HttpResponse.body`; injected clients keep the same public
interface.

The transport retries network errors, timeouts, and HTTP 429, 502, 503, and
504. It honors `Retry-After` in seconds or as an
[HTTP date](https://www.rfc-editor.org/rfc/rfc9110.html#section-5.6.7).
Zero and past dates yield immediately. A delay over five minutes ends the
batch with `success=false`, the original status, and `retry_class=Retryable`.
`parse_retry_after_ms` exposes the full delay up to the largest `Int32`,
so injected clients can preserve the same distinction.

Without a valid hint, retries pick a random delay in the upper half of a
window that starts at `base_backoff_ms`, doubles after each failure, and
stops growing at five minutes. Set `base_backoff_ms=0` for a cooperative
yield. Wrap the export in `@async.with_timeout` for a shorter overall deadline.

Event, span, and metric clocks use milliseconds. OTLP conversion scales
them to nanoseconds once and saturates at the largest `UInt64`. When the
wall clock moves backwards, completed spans and cumulative metric points
end no earlier than their start. An unset span end stays zero. Directly
constructed `OtlpLogRecord` and `OtlpSpan` values already use nanoseconds.

When parsed JSON retains the original digits of an integer, both encoders
preserve its exact value through the signed 64-bit range. Digits already
lost in a `Double` cannot be recovered. String fields stay strings, including
IDs and values produced by the `Int64` implementation of `ToJson`.

`event_to_log_record` also sets the log record's top-level `trace_id` and
`span_id` from span-associated events, so backends can link logs to traces.
Only valid W3C IDs are promoted; other events leave both empty, and the
encoders omit empty IDs. The correlation fields remain as attributes too.

Successful HTTP responses are parsed as OTLP JSON. Empty/whitespace-only bodies
are accepted for compatibility; malformed nonempty responses return a
non-retryable `Request` error. A partial rejection sets `ExportOutcome.success`
to `false`, with a `NonRetryable` classification and counts/message in `error`.
The batch is never retried after partial success, including warning-only replies.
Use `export_json_report`, `export_spans_report`, or `export_logs_report` to receive
an `ExportReport` containing the existing `outcome` plus optional structured
`partial_success` (`rejected_spans`, `rejected_log_records`, `error_message`).
Zero rejected counts remain successful; report methods retain collector warnings.
`parse_export_response` also exposes the parser independently. Counts accept
nonnegative int64 JSON numbers or decimal strings, including exponent notation;
quoted counts retain int64 precision, while bare numbers follow ProtoJSON Double
coercion. Unknown fields are ignored. Existing export method signatures remain unchanged.

For timed delivery with bounded buffering, use
`@transport.managed_json_exporter(tx)`. Its synchronous subscriber and completed
span observer drop new batches under pressure; `run()` is owned by your task
group. Async `flush()` provides a terminal-outcome barrier, and `shutdown()` closes
intake and drains accepted work plus final partial batches. Inspect `stats()`,
`last_report()`, and `last_error()` for delivery, rejection, and drop outcomes.
See [managed OTLP usage and cancellation semantics](docs/managed-otlp.md), or run
`moon run src/cmd/managed_json --target native` for a self-contained synthetic example.

#### Configuration from `OTEL_*` variables

`@otlp.otel_config_from_env()` reads the standard OpenTelemetry SDK variables,
and `@otlp.parse_otel_config(lookup)` does the same from any lookup function.
Invalid values are ignored with a message in `config.warnings`, as the
specification requires, so startup never fails on a bad variable:

```moonbit
let config = @otlp.otel_config_from_env()
config.warnings.each(warning => eprintln("otel: \{warning}"))
@moontrace.set_span_sampler(config.span_sampler())
let client = @transport.async_http_client(timeout_ms=config.timeout_ms)
let tx = @transport.transport_from_otel_config(client, config)
let exporter = @transport.managed_exporter_from_otel_config(tx, config)
```

| Variable | Used for |
| --- | --- |
| `OTEL_SERVICE_NAME`, `OTEL_RESOURCE_ATTRIBUTES` | `config.resource()`, layered over `@otlp.default_resource()` |
| `OTEL_EXPORTER_OTLP_ENDPOINT` | Base URL; `/v1/traces` and `/v1/logs` are appended |
| `OTEL_EXPORTER_OTLP_TRACES_ENDPOINT`, `OTEL_EXPORTER_OTLP_LOGS_ENDPOINT` | Full per-signal URLs, used as given |
| `OTEL_EXPORTER_OTLP_HEADERS`, `OTEL_EXPORTER_OTLP_TIMEOUT` | Request headers and client timeout |
| `OTEL_TRACES_SAMPLER`, `OTEL_TRACES_SAMPLER_ARG` | `config.span_sampler()` |
| `OTEL_BSP_SCHEDULE_DELAY`, `OTEL_BSP_MAX_QUEUE_SIZE`, `OTEL_BSP_MAX_EXPORT_BATCH_SIZE` | Managed exporter flush interval, queued-record cap, and batch size |
| `OTEL_METRIC_EXPORT_INTERVAL`, `OTEL_METRIC_EXPORT_TIMEOUT` | `metric_reader_from_otel_config` export interval and per-export timeout |
| `OTEL_SDK_DISABLED` | `config.disabled`; `span_sampler()` samples nothing and the configured exporter accepts nothing |

`transport_from_otel_config` applies `OTEL_EXPORTER_OTLP_PROTOCOL` (protobuf by
default, as the specification requires; `http/json` selects JSON) and
`OTEL_EXPORTER_OTLP_COMPRESSION`, and the managed exporter follows both. `@otlp.default_resource()` provides
`service.name` (default `unknown_service`) and the `telemetry.sdk.*` attributes
the resource specification requires, and `Resource::merge` layers resources with
later attributes winning.

### Subscriber Composition

To swap one subscriber at runtime without reinstalling the rest, wrap it in a
reload handle:

```moonbit
let output = @moontrace.reloadable(@console.subscriber())
@moontrace.set_subscriber(@moontrace.compose([output.subscriber(), @json.subscriber()]))
// Later, e.g. on SIGHUP or a config change:
output.reload(@console.subscriber(min_level=@moontrace.Warn))
```

Route events to multiple subscribers:

```moonbit
@moontrace.set_subscriber(@moontrace.compose([
  @console.subscriber(min_level=@moontrace.Info),
  @json.subscriber(min_level=@moontrace.Debug),
]))
```

Filter events for any subscriber:

```moonbit
@moontrace.set_subscriber(
  @moontrace.with_filter(@json.subscriber(), @moontrace.Warn)
)
```

Each subscriber can also have its own package directives, predicate, transform,
or computed fields. These wrappers only affect the subscriber they wrap:

```moonbit
let file_filter = match @moontrace.parse_env_filter("info,my/app/db=trace") {
  Ok(filter) => filter
  Err(err) => abort(err.to_string())
}
@moontrace.set_subscriber(@moontrace.compose([
  @moontrace.with_directives(@json.subscriber(), file_filter),
  @moontrace.filter_events(@console.subscriber(), e => e.level >= @moontrace.Warn),
]))

let enriched = @moontrace.enrich(@json.subscriber(), _ => [
  @moontrace.field("host", "web-1"),
])
let renamed = @moontrace.map_events(@json.subscriber(), e => {
  Some({ ..e, message: "[api] " + e.message })
})
```

- `with_directives(inner, filter)` applies a `ParsedFilter` to one subscriber
  using the same longest-prefix package rule as global filters. Global filters
  run first, so it can only narrow what that subscriber receives.
- `filter_events(inner, predicate)` forwards matching events.
- `map_events(inner, transform)` rewrites an event, or drops it with `None`.
- `enrich(inner, compute)` adds per-event computed fields; the event's own
  fields win on key collisions, as with global fields.

Unlike `intercept`, which observes events, these can change or drop what the
wrapped subscriber sees. Place `redact` innermost so it also covers fields added
by `enrich` or `map_events`.

### Utility Subscribers

```mbt
// No-op (for benchmarks/testing)
@moontrace.set_subscriber(@moontrace.noop())

// Intercept (run a side-effect before the main subscriber)
@moontrace.set_subscriber(@moontrace.intercept(
  main_subscriber,
  fn(e) { metrics.increment(e.level.to_string()) },
))
```

### Testing

`brickfrog/moontrace/test` captures events and span lifecycle for assertions.
`@test.capture(fn)` runs a closure with a fresh capturing subscriber and
returns its events. Captured fields include a snapshot of nested arrays and
objects at emission time. `TestSubscriber` adds query-based assertions such as
`assert_event`, `assert_no_event`, and `assert_events_ordered`:

```moonbit
let events = @test.capture(() => @moontrace.warn("disk low"))
assert_eq(events.length(), 1)

let capture = @test.test_subscriber()
capture.with_install(() => @moontrace.info("ok"))
capture.assert_no_event(@test.event_with_level(@moontrace.Error_))
```

### Buffered Subscriber

Batch events and flush on demand or at capacity:

```moonbit
let buf = @moontrace.buffer(@json.subscriber(), capacity=100)
@moontrace.set_subscriber(buf.subscriber())
// ... events are batched ...
buf.flush()  // send all buffered events
```

### Sampling and Redaction

Sampling and redaction are subscriber wrappers. They compose with console, JSON, OTLP, buffers, and fan-out:

```moonbit
let policy = @moontrace.redaction_policy(
  deny=["password", "authorization", "token"],
  placeholder="[redacted]",
)
let redacted = @moontrace.redact(@json.subscriber(), policy~)
let ratio = @moontrace.ratio_sampler(redacted, 0.10)
let limited = @moontrace.rate_limiter_ms(
  ratio.subscriber(),
  100,
  1_000UL,
)
let traced = @moontrace.trace_sampler(limited.subscriber(), 0.25)

@moontrace.set_subscriber(traced.subscriber())
```

`ratio_sampler`, `rate_limiter_ms`, `burst_sampler_ms`, and `trace_sampler` each expose `subscriber()`, `kept()`, and `dropped()`. `burst_sampler_ms(inner, first, thereafter, window_ms)` keeps the first `first` events per level and message in each window, then every `thereafter`-th. `breadcrumbs(inner, capacity=50)` holds recent events below Error and forwards them only when an error arrives, giving each error its lead-up context. `should_sample_trace(trace_id, ratio)` is available when you need the deterministic trace sampling decision without installing a subscriber.

`Event::trace_id()` returns the validated ID used by trace sampling, tail
sampling, and OTLP log correlation. The last `trace_id` field wins. An invalid
or non-string final value clears correlation, and uncorrelated events pass
through both samplers.

Spans are sampled when they are created. The default sampler samples root spans, and child spans follow their parent. To sample a fraction of new traces while honoring incoming decisions:

```moonbit
@moontrace.set_span_sampler(
  @moontrace.parent_based_sampler(@moontrace.trace_id_ratio_sampler(0.25)),
)
```

Unsampled spans keep their IDs and propagate the cleared sampled flag through `traceparent`, but span observers and the OTLP and flame exporters do not receive them. `always_on_sampler`, `always_off_sampler`, and `span_sampler(fn(input) { ... })` cover the other cases, and `with_span_sampler` scopes the choice. The span sampler and `trace_sampler` use the same trace-ID hash, so the same ratio keeps the same traces.

`redact(inner, policy?)` builds a redacted copy of the event for that subscriber. The default policy redacts fields whose names contain `password`, `token`, or `secret`; `redaction_policy(...)` can switch between replacing values and dropping fields.

For `log_template(Info, "received {token}", ...)`, the default redactor
delivers `received [REDACTED]`. Drop mode removes the field and leaves the
unresolved `{token}` in the message. A string `message_template` field tells
the redactor to render from the sanitized event fields. With duplicate metadata,
the last string template wins. If metadata exists but none of it is a string,
the redactor suppresses the body using the policy's placeholder or an empty
string in drop mode. A policy that masks the template field replaces the
entire message with the placeholder. Dropping the field produces an empty
message. Keep the template field until redaction has
run. If a transform removes it earlier, the redactor receives an ordinary
message and any previously interpolated values stay in that text.
Plain messages and template literals pass through as text, so keep credentials
in structured fields.

With `redact`, deny-list policies also filter keys inside nested objects
and arrays. An allow list passes selected top-level fields whole. This
wrapper affects only events delivered to that subscriber.

### Filtering both logs and spans

Use one `export_redactor` on both paths before buffering. For example, a
close-only OTLP exporter can filter each span and log independently.

```moonbit
let sink = @otlp.exporter()
let filter = @moontrace.export_redactor()
@moontrace.set_subscriber(filter.subscriber(sink.subscriber()))
@moontrace.set_span_completion_handler(
  filter.completion_handler(sink.span_observer().on_closed),
)
```

This filters span attributes, event fields, link fields and nested JSON.
It also protects recorded error text and removes trace state from exported
copies. Names and ordinary log text remain visible by default. Use
`strip_text=true` to suppress them. The [redaction guide](docs/redaction.md)
shows how to preserve selected numeric token counts and how to wrap a full
lifecycle observer before tail sampling.

`tail_sampler(observer, policy=tail_policy(...))` buffers whole traces and keeps them only if they errored, ran slowly, or match a custom policy.

See [docs/sampling.md](docs/sampling.md) for the sampling model.

### Span Metrics

`brickfrog/moontrace/metrics` derives request rate, error, and duration (RED)
metrics from completed spans without new instrumentation:

```moonbit
let metrics = @metrics.span_metrics()
@moontrace.set_span_completion_handler(metrics.observer().on_closed)
// ... later, e.g. from a /metrics handler:
for series in metrics.snapshot() {
  println(series.to_json().stringify())
}
```

Each series is keyed by span name and kind and holds `count`, `errors`
(spans closed with `SpanError`), duration sum, min, and max, and a histogram
over OpenTelemetry's default bounds (pass `buckets_ms=` to change them). Bounds
are inclusive upper limits in milliseconds, with a final overflow bucket. Only
spans delivered to observers count: unsampled spans are excluded, and so are
spans created with `level=` whose level is filtered out (see Span Levels).
Event filters don't otherwise apply, so spans without a level are always
counted even when their `span.enter`/`span.exit` events are filtered. Combine
with exporters through `compose_span_observers`.

`span_metrics(max_series=2000)` retains up to 2,000 name/kind pairs by default.
Use stable span names such as `GET /users/{id}`. At capacity, existing series
continue accumulating and each span for another pair increments `dropped()`.
`reset()` clears the series and the drop count.

### Metric Instruments

For explicit metrics, create instruments from a meter and export them as OTLP:

```moonbit
let meter = @metrics.meter(name="checkout", version="1.2.3")
let requests = meter.counter("http.server.requests", unit="1")
let in_flight = meter.up_down_counter("http.server.active_requests")
let latency = meter.histogram("http.server.duration", unit="ms")

in_flight.add(1.0)
requests.add(1.0, attributes=[@moontrace.field("http.route", "/cart")])
latency.record(42.0, attributes=[@moontrace.field("http.route", "/cart")])
in_flight.add(-1.0)

// Export on a timer with a periodic reader (see below), or once (async):
// tx.export_metrics(meter, resource=@otlp.resource(service_name="checkout"))
let payload = meter.to_otlp_json(resource=@otlp.resource(service_name="checkout"))
```

Each instrument retains the first 2,000 distinct attribute sets by default.
Object member order is ignored at every depth when identifying a series.
Array order matters.
`meter(max_series=...)` sets the limit per instrument. A nonpositive limit
disables retention. Keep attribute values bounded, for example by using route
templates and keeping request IDs in trace fields. After the limit is reached,
a measurement for another set increments the instrument's `dropped()` count.
Existing series keep accumulating across collections.

`OtlpHttpTransport::export_metrics(meter)` collects and sends to the
transport's `metrics_path` (`/v1/metrics`, or `OTEL_EXPORTER_OTLP_METRICS_ENDPOINT`
through `transport_from_otel_config`) in the transport's JSON or protobuf
encoding and compression; `export_metrics_report` adds partial-success details
including `rejected_data_points`. `to_otlp_json` and
`OtlpEncoder::encode_metrics` build the payload directly.

`periodic_metric_reader(tx, [meter], interval_ms?, timeout_ms?)` exports on a
timer. Run `reader.run()` in your task group; `flush()` exports now and
`shutdown()` stops the timer and exports a final time. Each meter is one
request; meters without data points are skipped, and `stats()`,
`last_report()`, and `last_error()` report outcomes. The reader leaves the
transport open, so it can share one with the managed exporter.
`metric_reader_from_otel_config(tx, [meter], config)` reads
`OTEL_METRIC_EXPORT_INTERVAL` (default 60 s) and `OTEL_METRIC_EXPORT_TIMEOUT`
(default 30 s):

```mbt
pub async fn run_with_metrics(meter : @metrics.Meter) -> Unit {
  let config = @otlp.otel_config_from_env()
  let client = @transport.async_http_client(timeout_ms=config.timeout_ms)
  let tx = @transport.transport_from_otel_config(client, config)
  let reader = @transport.metric_reader_from_otel_config(tx, [meter], config)
  @async.with_task_group(group => {
    group.spawn_bg(() => reader.run())
    // ... application work ...
    ignore(reader.shutdown())
  })
}
```

Each distinct attribute set (order-insensitive) is a separate series.
Aggregation is cumulative from the meter's creation. Counters ignore negative
values. Histograms use OpenTelemetry's default bounds unless `bounds=` is
given, and track count, sum, min, and max. `collect()` retains the local
sum. OTLP export omits a histogram point's sum if any recorded value was
negative, even when the total is positive.

### Telemetry Events

`brickfrog/moontrace/telemetry` lets libraries publish measurements without
choosing a logging or metrics policy, like Elixir's `:telemetry`. Libraries
emit named events; applications attach handlers:

```moonbit
// In a library:
@telemetry.execute("my_db.query", { "rows": 12.0 }, metadata={ "table": Json("users") })
let user = @telemetry.span("my_db.transaction", () => "ok")

// In the application:
let _ = @telemetry.attach("log-queries", "my_db.query", event => {
  @moontrace.debug("query", fields=[
    @moontrace.field("rows", event.measurements.get("rows").unwrap_or(0.0)),
  ])
})
```

`span(name, f)` emits `<name>.start`, then `<name>.stop` with `duration_ms`,
or `<name>.exception` with the error in `metadata["error"]` before re-raising.
Handlers receive their own copies of measurements and metadata and run in
attachment order. With nothing attached, `execute` only looks up handlers.
`attach_many`, `detach`, `handler_ids`, and the scoped `with_handler` manage
registration.

### Flame Export

`brickfrog/moontrace/flame` observes completed spans and writes folded stacks
weighted by self time in milliseconds. For each parent it subtracts the time
covered by its direct children, counting any overlap once. Parallel children
keep their individual weights. Identical stacks are summed.

```mbt
let flame = @flame.flame_exporter(output=fn(folded) { println(folded) })
@moontrace.set_span_completion_handler(flame.span_observer().on_closed)

@moontrace.with_span_ctx("request", parent => {
  @moontrace.with_child_span(parent, "db query", _child => ())
})

flame.flush()
@moontrace.clear_span_observer()
```

See [docs/flame.md](docs/flame.md) for rendering with `inferno-flamegraph` or `flamegraph.pl`.

### File Subscriber

`brickfrog/moontrace/file` provides a native-only buffered JSONL file subscriber. The synchronous subscriber enqueues without blocking the logging call site; an async worker drains, rotates, optionally gzips rotated files, and tracks written/dropped counts. Rotation is by size, or with `rotate_every=Daily` / `Hourly` by UTC period into date-stamped archives, with `max_age_ms` and `max_files` retention.

On Unix, files newly created by the subscriber request owner-only `0600`
permissions. Existing file modes are left unchanged.

```mbt
pub async fn install_file_subscriber() -> Unit {
  let files = @file.file_subscriber(
    "logs/moontrace.jsonl",
    max_size_bytes=10 * 1024 * 1024,
    max_files=5,
    gzip=true,
  )

  @moontrace.set_subscriber(files.subscriber())
  @async.with_task_group(group => {
    group.spawn_bg(() => files.run())
    @moontrace.info("service started")
    files.flush()
    files.shutdown()
  })
}
```

See [docs/file.md](docs/file.md) for worker ownership, rotation, retention, and native-target behavior.

### Queued Subscriber

`brickfrog/moontrace/queue` puts a bounded queue in front of any slow async
sink, so logging stays synchronous and non-blocking:

```mbt
pub async fn ship_logs(send : async (Array[@moontrace.Event]) -> Unit) -> Unit {
  let q = @queue.queued(send, capacity=1024, max_batch=128)
  @moontrace.set_subscriber(q.subscriber())
  @async.with_task_group(group => {
    group.spawn_bg(() => q.run())
    @moontrace.info("service started")
    q.shutdown()
  })
}
```

`subscriber()` snapshots the field array and its nested JSON before returning.
The sink sees the values as they were at enqueue time. The synchronous event
buffer, breadcrumbs, and tail sampler also snapshot events they hold for later
delivery. A full or closing queue counts each refused event as a drop before
copying its fields. `run()` delivers batches of up to `max_batch` events. A
batch whose sink raises or is cancelled counts toward `failed()`. Cancelling
a worker while a caller is flushing leaves waiting batches in the queue.
`flush()` waits for everything accepted so far, and `shutdown()` also stops
intake and ends the worker. Both drain in the calling task when no worker
is running. `enqueued()`, `delivered()`, `failed()`, and `dropped()`
report totals.

## Performance

Set a global minimum level to skip event allocation entirely:

```moonbit
@moontrace.set_min_level(@moontrace.Info)
// trace() and debug() calls now short-circuit before allocating Event
```

Call arguments are evaluated before filtering, so a filtered-out call still builds
its message and fields. Guard expensive ones with `enabled`, which checks the
installed subscriber and the global and module filters for the caller's package:

```moonbit
if @moontrace.enabled(@moontrace.Debug) {
  @moontrace.debug("cache state", fields=[@moontrace.field("entries", dump_cache())])
}
```

Global context fields use a fast path — zero allocation overhead when no context is set.

## Serialization

Events, spans, and fields all support JSON serialization:

```mbt
let event_json = event.to_json().stringify()
let span_json = span.to_json().stringify()
```

Span JSON includes trace_id, span_id, parent_span_id, status, duration, and links.

Human-readable formatting uses pipe-separated columns:

```mbt
let plain = event.format()           // no color
let colored = event.format(color=true) // ANSI colored
```

`Event` and `Span` implement `Show` for `println` and string interpolation:

```mbt
println(event)       // human-readable output
let s = "\{span}"    // string interpolation works
```

## Architecture

```
@moontrace           # core — what libraries depend on
@moontrace/json      # JSON subscriber (structured output)
@moontrace/console   # console subscriber (colored, human-readable)
@moontrace/otlp      # OpenTelemetry JSON format conversion
@moontrace/otlp/transport # async OTLP HTTP JSON transport
@moontrace/test      # test subscriber and assertion helpers
@moontrace/span_async # async span wrappers
@moontrace/flame     # folded-stack flamegraph export
@moontrace/file      # native buffered JSONL file subscriber
```

Libraries instrument with `@moontrace`. Applications choose subscribers.

## Contributing

Contributions are welcome. Please:

1. `moon fmt` before committing
2. `moon test --target native` must pass
3. Run `moon info && moon fmt` if you change public APIs (updates `.mbti` files)
4. Add tests for new features

See [AGENTS.md](AGENTS.md) for the pinned toolchain, repository conventions, and
validation guidance. When installed, the pre-commit hook runs `moon fmt` and
`moon check --target native` automatically.

### Development

```sh
git clone https://github.com/brickfrog/moontrace
cd moontrace
git config core.hooksPath .githooks
moon test --target native
```

## License

Apache-2.0
