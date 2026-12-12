///|
fn tail_fixture(
  policy~ : (@moontrace.TraceSummary) -> Bool = @moontrace.tail_policy(),
  max_traces~ : Int32 = 1000,
  max_spans_per_trace~ : Int32 = 1000,
  clock~ : () -> UInt64 = () => 0UL,
) -> (@moontrace.TailSampler, Array[String]) {
  let delivered : Array[String] = []
  let sampler = @moontrace.tail_sampler(
    @moontrace.completed_span_observer(span => delivered.push(span.name)),
    policy~,
    max_traces~,
    max_spans_per_trace~,
    trace_timeout_ms=1000UL,
    clock~,
  )
  (sampler, delivered)
}

///|
test "error traces are kept after every span closes; clean traces are dropped" {
  let (sampler, delivered) = tail_fixture()
  @moontrace.with_trace_state(() => {
    @moontrace.set_span_observer(sampler.observer())
    let root = @moontrace.span("root")
    root.enter()
    let child = @moontrace.child_span(root, "child")
    child.enter()
    child.record_error("boom")
    child.exit()
    assert_eq(delivered, [])
    assert_eq(sampler.pending(), 1)
    root.exit()
    let clean = @moontrace.span("clean")
    clean.enter()
    clean.exit()
  })
  assert_eq(delivered, ["child", "root"])
  assert_eq(sampler.kept(), 1L)
  assert_eq(sampler.dropped(), 1L)
  assert_eq(sampler.pending(), 0)
  assert_eq(sampler.forced(), 0L)
}

///|
test "events wait for their trace's decision" {
  let (sampler, _) = tail_fixture(policy=summary => {
    summary.spans.iter().any(s => s.name == "keep")
  })
  let events : Array[String] = []
  @moontrace.with_trace_state(() => {
    // Lifecycle events have no trace_id and would pass straight through.
    @moontrace.set_min_level(@moontrace.Info)
    @moontrace.set_subscriber(sampler.subscriber(e => events.push(e.message)))
    @moontrace.set_span_observer(sampler.observer())
    let kept = @moontrace.span("keep")
    kept.enter()
    kept.info("inside kept")
    let dropped = @moontrace.span("drop")
    dropped.enter()
    dropped.info("inside dropped")
    @moontrace.info("untraced")
    assert_eq(events, ["untraced"])
    dropped.exit()
    kept.exit()
    kept.info("after kept")
    dropped.info("after dropped")
  })
  assert_eq(events, ["untraced", "inside kept", "after kept"])
}

///|
test "memory bounds force early decisions" {
  let (sampler, delivered) = tail_fixture(
    policy=_ => true,
    max_traces=2,
    max_spans_per_trace=2,
  )
  let seen : Array[Bool] = []
  @moontrace.with_trace_state(() => {
    @moontrace.set_span_observer(sampler.observer())
    let a = @moontrace.span("a")
    let _b = @moontrace.span("b")
    let _c = @moontrace.span("c")
    // Creating a third pending trace evicted the oldest, "a", with no spans.
    assert_eq(sampler.pending(), 2)
    assert_eq(sampler.forced(), 1L)
    a.enter()
    let root = @moontrace.span("big")
    root.enter()
    for i in 0..<2 {
      let child = @moontrace.child_span(root, "child\{i}")
      child.enter()
      child.exit()
    }
    seen.push(delivered.contains("child1"))
  })
  // The span limit decided "big" early, before its root closed.
  assert_eq(seen, [true])
}

///|
test "timeouts and flush decide unfinished traces" {
  let now = Ref(0UL)
  let summaries : Array[Bool] = []
  let (sampler, _) = tail_fixture(
    policy=summary => {
      summaries.push(summary.forced)
      true
    },
    clock=() => now.val,
  )
  @moontrace.with_trace_state(() => {
    @moontrace.set_span_observer(sampler.observer())
    let orphan = @moontrace.span("orphan")
    orphan.enter()
    now.val = 1500UL
    // Any callback checks timeouts.
    let _other = @moontrace.span("other")
    assert_eq(summaries, [true])
    sampler.flush()
  })
  assert_eq(summaries, [true, true])
  assert_eq(sampler.pending(), 0)
  assert_eq(sampler.forced(), 2L)
}

///|
test "tail_policy keeps errors, slow traces, and a ratio" {
  let summary = (has_error : Bool, ms : UInt64) => @moontrace.TraceSummary::{
    trace_id: "ffffffffffffffffffffffffffffffff",
    spans: [],
    has_error,
    max_duration_ms: ms,
    forced: false,
  }
  let default = @moontrace.tail_policy()
  assert_true(default(summary(true, 0UL)))
  assert_false(default(summary(false, 10_000UL)))
  let slow = @moontrace.tail_policy(min_duration_ms=500UL, keep_errors=false)
  assert_true(slow(summary(false, 500UL)))
  assert_false(slow(summary(true, 10UL)))
  assert_true(@moontrace.tail_policy(ratio=1.0)(summary(false, 0UL)))
}

///|
test "the per-trace event buffer is bounded" {
  let forced : Array[Bool] = []
  let sampler = @moontrace.tail_sampler(
    @moontrace.completed_span_observer(_ => ()),
    policy=summary => {
      forced.push(summary.forced)
      true
    },
    max_events_per_trace=3,
  )
  let events : Array[String] = []
  @moontrace.with_trace_state(() => {
    @moontrace.set_min_level(@moontrace.Info)
    @moontrace.set_subscriber(sampler.subscriber(e => events.push(e.message)))
    @moontrace.set_span_observer(sampler.observer())
    let busy = @moontrace.span("busy")
    busy.enter()
    for i in 0..<5 {
      busy.info("e\{i}")
    }
    // The third event forced a keep decision; later events pass straight on.
    busy.exit()
    assert_eq(forced, [true])
    assert_eq(events, ["e0", "e1", "e2", "e3", "e4"])
  })
}

///|
test "reopened traces keep their newest decision" {
  let decisions : Array[String] = []
  let sampler = @moontrace.tail_sampler(
    @moontrace.completed_span_observer(_ => ()),
    policy=summary => {
      decisions.push(summary.spans[0].name)
      summary.spans[0].name == "first"
    },
    max_traces=1,
  )
  let events : Array[String] = []
  @moontrace.with_trace_state(() => {
    @moontrace.set_min_level(@moontrace.Info)
    @moontrace.set_subscriber(sampler.subscriber(e => events.push(e.message)))
    @moontrace.set_span_observer(sampler.observer())
    let first = @moontrace.span("first")
    first.enter()
    first.exit()
    // A late span reopens the trace; this time it is dropped.
    let late = @moontrace.child_span(first, "late")
    late.enter()
    late.exit()
    late.info("after drop")
  })
  assert_eq(decisions, ["first", "late"])
  assert_eq(events, [])
}

///|
test "policies see span snapshots, not the replayed spans" {
  let delivered : Array[@moontrace.Span] = []
  let sampler = @moontrace.tail_sampler(
    @moontrace.completed_span_observer(span => delivered.push(span)),
    policy=summary => {
      summary.spans[0].set_status(@moontrace.SpanError)
      summary.spans[0].fields.push(@moontrace.field("policy", true))
      true
    },
  )
  @moontrace.with_trace_state(() => {
    @moontrace.set_span_observer(sampler.observer())
    let span = @moontrace.span("op")
    span.enter()
    span.exit()
  })
  assert_eq(delivered.length(), 1)
  assert_eq(delivered[0].status, @moontrace.Unset)
  assert_eq(delivered[0].fields.length(), 0)
}

///|
test "a forced drop survives a subsequent error at close" {
  let seen : Array[String] = []
  let tail = @moontrace.tail_sampler(
    @moontrace.completed_span_observer(s => seen.push(s.name)),
    max_events_per_trace=1,
  )
  @moontrace.with_trace_state(() => {
    @moontrace.set_span_observer(tail.observer())
    @moontrace.set_min_level(@moontrace.Info)
    @moontrace.set_subscriber(tail.subscriber(_ => ()))
    let s = @moontrace.span("late")
    s.enter()
    s.info("force a decision")
    assert_eq(tail.dropped(), 1L)
    s.record_error("failure")
    s.exit()
  })
  assert_eq((tail.kept(), tail.dropped(), seen), (0L, 1L, []))
}

///|
test "each buffered event keeps its original subscriber and redaction policy" {
  let (tail, _) = tail_fixture(policy=_ => true)
  let a : Array[String] = []
  let b : Array[String] = []
  let first = tail.subscriber(@moontrace.redact(e => a.push(e.message)))
  @moontrace.with_trace_state(() => {
    @moontrace.set_min_level(@moontrace.Info)
    @moontrace.set_span_observer(tail.observer())
    @moontrace.set_subscriber(first)
    let s = @moontrace.span("send")
    s.enter()
    @moontrace.log_template(@moontrace.Info, "{token}", span=s, fields=[
      @moontrace.field("token", "private"),
    ])
    @moontrace.set_subscriber(tail.subscriber(e => b.push(e.message)))
    s.info("second")
    s.exit()
  })
  assert_eq((a, b), (["[REDACTED]"], ["second"]))
}

///|
test "a forced keep includes later children until all open spans close" {
  let (tail, delivered) = tail_fixture(policy=summary => summary.forced)
  @moontrace.with_trace_state(() => {
    @moontrace.set_span_observer(tail.observer())
    let root = @moontrace.span("root")
    root.enter()
    tail.flush()
    let child = @moontrace.child_span(root, "child")
    child.enter()
    root.exit()
    child.exit()
    let late = @moontrace.child_span(root, "late")
    late.enter()
    late.exit()
  })
  assert_eq(delivered, ["root", "child"])
  assert_eq((tail.kept(), tail.dropped(), tail.forced()), (1L, 1L, 1L))
}

///|
test "evicting a forced decision cannot reopen the trace on close" {
  let (tail, delivered) = tail_fixture(max_traces=1)
  @moontrace.with_trace_state(() => {
    @moontrace.set_span_observer(tail.observer())
    let root = @moontrace.span("late error")
    root.enter()
    tail.flush()
    let other = @moontrace.span("other")
    other.enter()
    other.exit()
    root.record_error("too late")
    root.exit()
  })
  assert_eq((tail.kept(), tail.dropped(), delivered), (0L, 2L, []))
}

///|
test "invalid final trace IDs bypass a pending trace" {
  let (tail, _) = tail_fixture()
  let seen : Array[String] = []
  @moontrace.with_trace_state(() => {
    @moontrace.set_min_level(@moontrace.Info)
    @moontrace.set_span_observer(tail.observer())
    @moontrace.set_subscriber(tail.subscriber(e => seen.push(e.message)))
    let root = @moontrace.span("drop")
    root.enter()
    for value in [Json(0), Json("invalid")] {
      @moontrace.info("outside", fields=[
        @moontrace.field("trace_id", root.trace_id),
        @moontrace.field("trace_id", value),
      ])
    }
    root.exit()
  })
  assert_eq(seen, ["outside", "outside"])
}
