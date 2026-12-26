///|
fn test_span(
  name : String,
  span_id : String,
  parent_span_id : String,
  start_time : UInt64,
  end_time : UInt64,
) -> @moontrace.Span {
  test_span_with_trace(
    name, "00000000000000000000000000000001", span_id, parent_span_id, start_time,
    end_time,
  )
}

///|
fn test_span_with_trace(
  name : String,
  trace_id : String,
  span_id : String,
  parent_span_id : String,
  start_time : UInt64,
  end_time : UInt64,
) -> @moontrace.Span {
  @moontrace.Span::{
    name,
    fields: [],
    links: [],
    events: [],
    trace_id,
    span_id,
    parent_span_id,
    trace_flags: 0,
    trace_state: @moontrace.TraceState::empty(),
    kind: @moontrace.Internal,
    start_time,
    end_time,
    active: false,
    status: @moontrace.Unset,
    status_message: "",
    level: None,
    enabled: true,
  }
}

///|
test "fold spans uses self time for nested spans" {
  let root = test_span(
    "root",
    "0000000000000001",
    "",
    (10 : UInt64),
    (30 : UInt64),
  )
  let child = test_span(
    "child",
    "0000000000000002",
    root.span_id,
    (12 : UInt64),
    (17 : UInt64),
  )
  assert_eq(@flame.fold_spans([root, child]), "root 15\nroot;child 5")
}

///|
test "fold spans emits separate sibling stacks" {
  let root = test_span(
    "root",
    "0000000000000010",
    "",
    (0 : UInt64),
    (20 : UInt64),
  )
  let beta = test_span(
    "beta",
    "0000000000000011",
    root.span_id,
    (1 : UInt64),
    (4 : UInt64),
  )
  let alpha = test_span(
    "alpha",
    "0000000000000012",
    root.span_id,
    (5 : UInt64),
    (10 : UInt64),
  )
  assert_eq(
    @flame.fold_spans([root, beta, alpha]),
    "root 12\nroot;alpha 5\nroot;beta 3",
  )
}

///|
test "overlapping calls leave wall time for their parent in any completion order" {
  let root = test_span("request", "01", "", 0UL, 100UL)
  let model = test_span("model", "02", root.span_id, 0UL, 50UL)
  let search = test_span("search", "03", root.span_id, 30UL, 80UL)
  let expected = "request 20\nrequest;model 50\nrequest;search 50"
  let spans = [search, root, model]
  assert_eq(@flame.fold_spans(spans), expected)
  assert_eq(spans.map(s => s.name), ["search", "request", "model"])
  assert_eq(@flame.fold_spans([model, search, root]), expected)
  let output = []
  let exporter = @flame.flame_exporter(output=line => output.push(line))
  let observer = exporter.span_observer()
  for span in spans {
    (observer.on_closed)(span)
  }
  exporter.flush()
  assert_eq(output, [expected])
}

///|
test "only the part of each child inside its parent reduces parent time" {
  let root = test_span("root", "01", "", 10UL, 30UL)
  let spans = [
    root,
    test_span("late", "02", "01", 20UL, 36UL),
    test_span("outside", "03", "01", 30UL, 33UL),
    test_span("early", "04", "01", 5UL, 15UL),
    test_span("before", "05", "01", 1UL, 9UL),
    test_span("empty", "06", "01", 18UL, 18UL),
    test_span("reversed", "07", "01", 19UL, 16UL),
  ]
  assert_eq(
    @flame.fold_spans(spans),
    "root 5\nroot;before 8\nroot;early 10\nroot;late 16\nroot;outside 3",
  )
}

///|
test "nested sibling windows count once while repeated stacks still sum" {
  let root = test_span("root", "01", "", 0UL, 100UL)
  let wide = test_span("call", "02", "01", 10UL, 80UL)
  let inner = test_span("call", "03", "01", 20UL, 40UL)
  let last = test_span("call", "04", "01", 75UL, 95UL)
  let a = test_span("part", "05", "02", 20UL, 50UL)
  let b = test_span("part", "06", "02", 30UL, 60UL)
  // The wide call has 30 ms outside its two parts. The other calls add 40.
  assert_eq(
    @flame.fold_spans([b, inner, root, last, wide, a]),
    "root 15\nroot;call 70\nroot;call;part 60",
  )
}

///|
test "overlapping children stay with their trace even when an ancestor is missing" {
  let a = test_span_with_trace("a", "t1", "01", "missing", 0UL, 20UL)
  let left = test_span_with_trace("call", "t1", "02", "01", 0UL, 8UL)
  let right = test_span_with_trace("call", "t1", "03", "01", 3UL, 12UL)
  let b = test_span_with_trace("b", "t2", "01", "", 0UL, 20UL)
  let other = test_span_with_trace("call", "t2", "02", "01", 10UL, 15UL)
  let spans = [right, other, a, b, left]
  let expected = "a 8\na;call 17\nb 15\nb;call 5"
  assert_eq(@flame.fold_spans(spans), expected)
  assert_eq(@flame.fold_spans(spans.rev()), expected)
}

///|
test "following children into a cycle removes only the edges within the cycle" {
  let a = test_span("a", "01", "02", 0UL, 20UL)
  let b = test_span("b", "02", "03", 0UL, 20UL)
  let c = test_span("c", "03", "01", 0UL, 20UL)
  let call = test_span("call", "04", "01", 0UL, 12UL)
  let left = test_span("part", "05", "04", 0UL, 6UL)
  let right = test_span("part", "06", "04", 4UL, 9UL)
  let spans = [left, right, call, a, b, c]
  let expected = "a 8\na;call 3\na;call;part 11\nb 20\nc 20"
  assert_eq(@flame.fold_spans(spans), expected)
  assert_eq(@flame.fold_spans(spans.rev()), expected)
}

///|
test "wall coverage stays exact near the UInt64 limit" {
  let last = 0xffff_ffff_ffff_ffffUL
  let root = test_span("root", "01", "", last - 10UL, last)
  let a = test_span("a", "02", "01", last - 9UL, last - 5UL)
  let b = test_span("b", "03", "01", last - 7UL, last - 2UL)
  assert_eq(@flame.fold_spans([b, root, a]), "root 3\nroot;a 4\nroot;b 5")
}

///|
test "self time matches a count of uncovered milliseconds for every pair of small ranges" {
  let root = test_span("root", "01", "", 1UL, 6UL)
  let ranges = Array::makei(64, i => ((i / 8).to_uint64(), (i % 8).to_uint64()))
  for (a, b) in ranges {
    let left = test_span("call", "02", "01", a, b)
    for (c, d) in ranges {
      let right = test_span("call", "03", "01", c, d)
      // Count the siblings independently, then count ticks in neither one.
      let mut uncovered = 0
      let mut calls = 0
      for i in 0..<7 {
        let tick = i.to_uint64()
        let first = a <= tick && tick < b
        let second = c <= tick && tick < d
        if first {
          calls += 1
        }
        if second {
          calls += 1
        }
        if i >= 1 && i < 6 && !first && !second {
          uncovered += 1
        }
      }
      let expected = []
      if uncovered > 0 {
        expected.push("root \{uncovered}")
      }
      if calls > 0 {
        expected.push("root;call \{calls}")
      }
      assert_eq(@flame.fold_spans([right, root, left]), expected.join("\n"))
    }
  }
}

///|
test "fold spans collapses repeated identical stacks" {
  let root = test_span(
    "root",
    "0000000000000020",
    "",
    (0 : UInt64),
    (12 : UInt64),
  )
  let first = test_span(
    "repeat",
    "0000000000000021",
    root.span_id,
    (1 : UInt64),
    (3 : UInt64),
  )
  let second = test_span(
    "repeat",
    "0000000000000022",
    root.span_id,
    (4 : UInt64),
    (7 : UInt64),
  )
  assert_eq(@flame.fold_spans([root, first, second]), "root 7\nroot;repeat 5")
}

///|
test "fold spans treats missing parents as roots" {
  let orphan = test_span(
    "orphan",
    "0000000000000030",
    "0000000000000999",
    (10 : UInt64),
    (14 : UInt64),
  )
  assert_eq(@flame.fold_spans([orphan]), "orphan 4")
}

///|
test "fold spans treats self parent as root" {
  let self_parent = test_span(
    "self",
    "0000000000000080",
    "0000000000000080",
    (0 : UInt64),
    (10 : UInt64),
  )
  assert_eq(@flame.fold_spans([self_parent]), "self 10")
}

///|
test "fold spans keeps real children under self parent roots" {
  let self_parent = test_span(
    "self",
    "0000000000000080",
    "0000000000000080",
    (0 : UInt64),
    (10 : UInt64),
  )
  let child = test_span(
    "child",
    "0000000000000083",
    self_parent.span_id,
    (1 : UInt64),
    (4 : UInt64),
  )
  assert_eq(@flame.fold_spans([self_parent, child]), "self 7\nself;child 3")
}

///|
test "fold spans treats parent cycles as roots" {
  let a = test_span(
    "a",
    "0000000000000081",
    "0000000000000082",
    (0 : UInt64),
    (20 : UInt64),
  )
  let b = test_span(
    "b",
    "0000000000000082",
    a.span_id,
    (0 : UInt64),
    (5 : UInt64),
  )
  assert_eq(@flame.fold_spans([a, b]), "a 20\nb 5")
}

///|
test "fold spans keeps children under cyclic roots" {
  let a = test_span(
    "a",
    "0000000000000081",
    "0000000000000082",
    (0 : UInt64),
    (20 : UInt64),
  )
  let b = test_span(
    "b",
    "0000000000000082",
    a.span_id,
    (0 : UInt64),
    (5 : UInt64),
  )
  let c = test_span(
    "c",
    "0000000000000084",
    a.span_id,
    (2 : UInt64),
    (6 : UInt64),
  )
  assert_eq(@flame.fold_spans([a, b, c]), "a 16\na;c 4\nb 5")
}

///|
test "fold spans does not link parent ids across traces" {
  let trace_a = "0000000000000000000000000000000a"
  let trace_b = "0000000000000000000000000000000b"
  let parent_a = test_span_with_trace(
    "trace-a-parent",
    trace_a,
    "0000000000000100",
    "",
    (0 : UInt64),
    (10 : UInt64),
  )
  let cross_trace_child = test_span_with_trace(
    "cross-trace-child",
    trace_b,
    "0000000000000101",
    parent_a.span_id,
    (0 : UInt64),
    (4 : UInt64),
  )
  assert_eq(
    @flame.fold_spans([parent_a, cross_trace_child]),
    "cross-trace-child 4\ntrace-a-parent 10",
  )
}

///|
test "fold spans sanitizes frame delimiters and ascii whitespace" {
  let span = test_span(
    "a;b c\tline\nnext",
    "0000000000000040",
    "",
    (2 : UInt64),
    (8 : UInt64),
  )
  assert_eq(@flame.fold_spans([span]), "a_b_c_line_next 6")
}

///|
test "fold spans omits zero self time stacks" {
  let root = test_span(
    "root",
    "0000000000000050",
    "",
    (0 : UInt64),
    (5 : UInt64),
  )
  let child = test_span(
    "child",
    "0000000000000051",
    root.span_id,
    (0 : UInt64),
    (5 : UInt64),
  )
  assert_eq(@flame.fold_spans([root, child]), "root;child 5")
}

///|
test "flame exporter flush emits and clears collected spans" {
  let output : Array[String] = []
  let exp = @flame.flame_exporter(output=fn(s) { output.push(s) })
  let observer = exp.span_observer()
  (observer.on_closed)(
    test_span("flush", "0000000000000060", "", (100 : UInt64), (109 : UInt64)),
  )
  exp.flush()
  assert_eq(output.length(), 1)
  assert_eq(output[0], "flush 9")
  assert_eq(exp.spans.length(), 0)
  exp.flush()
  assert_eq(output.length(), 2)
  assert_eq(output[1], "")
}

///|
test "flame exporter reset clears without output" {
  let output : Array[String] = []
  let exp = @flame.flame_exporter(output=fn(s) { output.push(s) })
  let observer = exp.span_observer()
  (observer.on_closed)(
    test_span("reset", "0000000000000070", "", (200 : UInt64), (207 : UInt64)),
  )
  assert_eq(exp.spans.length(), 1)
  exp.reset()
  assert_eq(output.length(), 0)
  assert_eq(exp.spans.length(), 0)
}
