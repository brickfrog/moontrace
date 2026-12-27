///|
#derive(Debug)
pub(all) struct Event {
  level : Level
  message : String
  fields : Array[Field]
  timestamp : UInt64
  source : String
  file : String
  line : Int32
}

///|
/// Copy an event for deferred delivery, including nested JSON in its fields.
pub fn Event::snapshot(self : Event) -> Event {
  { ..self, fields: self.fields.map(Field::snapshot), }
}

///|
/// The last `trace_id` field determines correlation for sampling and OTLP.
/// A missing, non-string, or invalid final value means no trace.
pub fn Event::trace_id(self : Event) -> TraceId? {
  for field in self.fields.rev_iter() {
    if field.key == "trace_id" {
      guard field.value is String(id) else { return None }
      return match TraceId::parse(id) {
        Ok(value) => Some(value)
        Err(_) => None
      }
    }
  }
  None
}

///|
let global_subscriber : Ref[((Event) -> Unit)?] = { val: None, }

///|
let global_min_level : Ref[Level] = { val: Trace, }

///|
/// Set by `silence_all` (the `off` directive); cleared by `set_min_level`.
let global_off : Ref[Bool] = { val: false, }

///|
/// The global threshold, or `None` when everything is silenced.
fn global_default_level() -> Level? {
  if global_off.val {
    None
  } else {
    Some(global_min_level.val)
  }
}

///|
/// Silence everything by default, like the `off` directive. Package filters
/// can still enable specific packages. `set_min_level` undoes this.
pub fn silence_all() -> Unit {
  global_off.val = true
}

///|
pub fn set_min_level(level : Level) -> Unit {
  global_min_level.val = level
  global_off.val = false
}

///|
pub fn get_min_level() -> Level {
  global_min_level.val
}

///|
pub fn set_subscriber(f : (Event) -> Unit) -> Unit {
  global_subscriber.val = Some(f)
}

///|
pub fn clear_subscriber() -> Unit {
  global_subscriber.val = None
}

///|
fn merge_fields(fields : Array[Field]) -> Array[Field] {
  if global_context.val.is_empty() {
    fields
  } else {
    let explicit_keys : Map[String, Bool] = Map([])
    fields.each(fn(f) { explicit_keys.set(f.key, true) })
    let merged : Array[Field] = []
    global_context.val.each(fn(k, v) {
      if !explicit_keys.contains(k) {
        merged.push({ key: k, value: v, })
      }
    })
    fields.each(fn(f) { merged.push(f) })
    merged
  }
}

///|
fn dispatch(event : Event) -> Unit {
  match global_subscriber.val {
    Some(f) => f(event)
    None => ()
  }
}

///|
// Materialize the lifecycle snapshot only when a subscriber will receive it.
fn emit(level : Level, msg : String, fields : () -> Array[Field]) -> Unit {
  if global_off.val || level < global_min_level.val {
    return
  }
  match global_subscriber.val {
    Some(f) =>
      f(Event::{
        level,
        message: msg,
        fields: merge_fields(fields()),
        timestamp: @env.now(),
        source: "",
        file: "",
        line: 0,
      })
    None => ()
  }
}

///|
fn emit_with_loc(
  level : Level,
  msg : String,
  fields : Array[Field],
  loc : SourceLoc,
) -> Unit {
  let source = extract_package(loc)
  if !should_log_module(source, level) {
    return
  }
  dispatch_from_source(level, msg, fields, source, loc)
}

///|
/// Build and dispatch an event that has already passed filtering.
fn dispatch_from_source(
  level : Level,
  msg : String,
  fields : Array[Field],
  source : String,
  loc : SourceLoc,
  span? : Span,
  templated~ : Bool = false,
) -> Unit {
  let (file, line) = extract_file_line(loc)
  let fields = match span {
    Some(span) => merge_fields(span_event_fields(span, fields))
    None => merge_fields(fields)
  }
  let (message, fields) = if templated {
    let inputs = fields.filter(f => f.key != "message_template")
    let message = render_template(msg, inputs)
    inputs.push(field("message_template", msg))
    (message, inputs)
  } else {
    (msg, fields)
  }
  dispatch(Event::{
    level,
    message,
    fields,
    timestamp: @env.now(),
    source,
    file,
    line,
  })
}

///|
fn is_span_correlation_field(key : String) -> Bool {
  key == "trace_id" || key == "span_id" || key == "parent_span_id"
}

///|
fn span_event_fields(span : Span, fields : Array[Field]) -> Array[Field] {
  let merged : Array[Field] = []
  fields.each(fn(field) {
    if !is_span_correlation_field(field.key) {
      merged.push(field)
    }
  })
  merged.push({ key: "trace_id", value: Json(span.trace_id), })
  merged.push({ key: "span_id", value: Json(span.span_id), })
  merged.push({ key: "parent_span_id", value: Json(span.parent_span_id), })
  merged
}

///|
fn emit_in_span_with_loc(
  span : Span,
  level : Level,
  msg : String,
  fields : Array[Field],
  loc : SourceLoc,
) -> Unit {
  let source = extract_package(loc)
  if !should_log_module(source, level) {
    return
  }
  dispatch_from_source(level, msg, fields, source, loc, span~)
}

///|
#callsite(autofill(loc))
pub fn event_in_span(
  span : Span,
  level : Level,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(span, level, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn trace_in_span(
  span : Span,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(span, Trace, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn debug_in_span(
  span : Span,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(span, Debug, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn info_in_span(
  span : Span,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(span, Info, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn warn_in_span(
  span : Span,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(span, Warn, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn error_in_span(
  span : Span,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(span, Error_, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn Span::event(
  self : Span,
  level : Level,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(self, level, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn Span::trace(
  self : Span,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(self, Trace, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn Span::debug(
  self : Span,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(self, Debug, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn Span::info(
  self : Span,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(self, Info, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn Span::warn(
  self : Span,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(self, Warn, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn Span::error(
  self : Span,
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_in_span_with_loc(self, Error_, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn info(
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_with_loc(Info, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn warn(
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_with_loc(Warn, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn error(
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_with_loc(Error_, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn debug(
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_with_loc(Debug, msg, fields, loc)
}

///|
#callsite(autofill(loc))
pub fn trace(
  msg : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  emit_with_loc(Trace, msg, fields, loc)
}

///|
pub fn Event::to_json(self : Event) -> Json {
  let m : Map[String, Json] = Map([])
  m.set("level", self.level.to_json())
  m.set("message", Json(self.message))
  m.set("timestamp", Json(self.timestamp))
  m.set("source", Json(self.source))
  if !self.file.is_empty() {
    m.set("file", Json(self.file))
    m.set("line", Json(self.line))
  }
  m.set("fields", fields_to_json(self.fields))
  Json(m)
}
