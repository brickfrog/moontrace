///|
pub(all) struct FlameExporter {
  mut spans : Array[@moontrace.Span]
  output : (String) -> Unit
}

///|
pub fn flame_exporter(
  output~ : (String) -> Unit = fn(s) { println(s) },
) -> FlameExporter {
  { spans: [], output, }
}

///|
pub fn FlameExporter::span_observer(
  self : FlameExporter,
) -> @moontrace.SpanLifecycleObserver {
  @moontrace.completed_span_observer(fn(span) { self.spans.push(span) })
}

///|
pub fn FlameExporter::flush(self : FlameExporter) -> Unit {
  let folded = fold_spans(self.spans)
  self.spans = []
  (self.output)(folded)
}

///|
pub fn FlameExporter::reset(self : FlameExporter) -> Unit {
  self.spans = []
}

///|
/// Fold completed spans into stacks weighted by self time in milliseconds.
/// A parent excludes the union of its direct children's time inside it.
/// Concurrent children retain their own weights, so the sum across stacks
/// can exceed the elapsed time of the trace.
pub fn fold_spans(spans : Array[@moontrace.Span]) -> String {
  let parents = parent_indices(spans)
  let children : Map[Int32, Array[@moontrace.Span]] = Map([])
  for i, span in spans {
    if parents[i] is Some(parent) {
      children.get_or_init(parent, () => []).push(span)
    }
  }
  let folded_weights : Map[String, UInt64] = Map([])
  for i, span in spans {
    let self_time = match children.get(i) {
      Some(direct) => self_time_ms(span, direct)
      None => span.duration()
    }
    if self_time > 0UL {
      add_weight(folded_weights, stack_string(i, spans, parents), self_time)
    }
  }
  let lines : Array[String] = []
  folded_weights.each(fn(stack, value) { lines.push("\{stack} \{value}") })
  lines.sort_by(fn(a, b) { a.lexical_compare(b) })
  lines.join("\n")
}

///|
// The child list is local to this fold. Sort it without changing the input
// order, then subtract only the part each child adds to the covered time.
fn self_time_ms(
  parent : @moontrace.Span,
  children : Array[@moontrace.Span],
) -> UInt64 {
  children.sort_by_key(child => child.start_time)
  let mut remaining = parent.duration()
  let mut covered_until = parent.start_time
  for child in children {
    let start = child.start_time.max(covered_until)
    let end = child.end_time.min(parent.end_time)
    if start < end {
      remaining -= end - start
      covered_until = end
    }
  }
  remaining
}

///|
fn add_weight(
  weights : Map[String, UInt64],
  key : String,
  value : UInt64,
) -> Unit {
  weights.set(key, weights.get_or_default(key, (0 : UInt64)) + value)
}

///|
// Resolve each edge once for both timing and stack names. Spans with missing
// parents become roots. A cycle makes each of its members a root, but
// children leading into the cycle still belong to their immediate parents.
fn parent_indices(spans : Array[@moontrace.Span]) -> Array[Int32?] {
  let by_id : Map[(String, String), Int32] = Map([])
  for i, span in spans {
    by_id.set((span.trace_id, span.span_id), i)
  }
  let parents = spans.map(span => {
    if span.parent_span_id.is_empty() {
      None
    } else {
      by_id.get((span.trace_id, span.parent_span_id))
    }
  })
  // Mark each path with its starting index. Revisiting our own mark closes
  // a cycle. A mark from an earlier walk means the path is already resolved.
  let seen_from = Array::make(spans.length(), -1)
  for start in 0..<spans.length() {
    let mut i = start
    while parents[i] is Some(parent) {
      if seen_from[i] == start {
        while parents[i] is Some(next) {
          parents[i] = None
          i = next
        }
        break
      }
      if seen_from[i] != -1 {
        break
      }
      seen_from[i] = start
      i = parent
    }
  }
  parents
}

///|
fn stack_string(
  index : Int32,
  spans : Array[@moontrace.Span],
  parents : Array[Int32?],
) -> String {
  let frames = [sanitize_frame_name(spans[index].name)]
  let mut i = index
  while parents[i] is Some(parent) {
    frames.push(sanitize_frame_name(spans[parent].name))
    i = parent
  }
  frames.rev_in_place()
  frames.join(";")
}

///|
fn sanitize_frame_name(name : String) -> String {
  let buf = StringBuilder()
  name
  .iter()
  .each(fn(ch) {
    if ch == ';' || ch.is_ascii_whitespace() {
      buf.write_char('_')
    } else {
      buf.write_char(ch)
    }
  })
  buf.to_string()
}
