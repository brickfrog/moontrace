///|
#derive(Eq, Compare, Debug)
pub(all) enum SpanLinkKind {
  SpanLinked
  SpanFollowsFrom
  SpanChildOf
}

///|
#derive(Debug)
pub(all) struct SpanLink {
  trace_id : String
  span_id : String
  kind : SpanLinkKind
  fields : Array[Field]
  trace_state : String
}

///|
pub(all) struct SpanLifecycleObserver {
  on_created : (Span) -> Unit
  on_entered : (Span) -> Unit
  on_recorded : (Span, Field) -> Unit
  on_exited : (Span) -> Unit
  on_closed : (Span) -> Unit
  on_linked : (Span, SpanLink) -> Unit
}

///|
priv enum InstalledObserver {
  Lifecycle(SpanLifecycleObserver)
  Completion((Span) -> Unit)
}

///|
let global_span_observer : Ref[InstalledObserver?] = { val: None, }

///|
fn span_snapshot(span : Span) -> Span {
  {
    name: span.name,
    fields: span.fields.map(Field::snapshot),
    links: span.links.map(fn(link) { link_snapshot(link) }),
    events: span.events.map(event => {
      ..event,
      fields: event.fields.map(Field::snapshot),
    }),
    trace_id: span.trace_id,
    span_id: span.span_id,
    parent_span_id: span.parent_span_id,
    trace_flags: span.trace_flags,
    trace_state: copy_trace_state(span.trace_state),
    kind: span.kind,
    start_time: span.start_time,
    end_time: span.end_time,
    active: span.active,
    status: span.status,
    status_message: span.status_message,
    level: span.level,
    enabled: span.enabled,
  }
}

///|
fn link_snapshot(link : SpanLink) -> SpanLink {
  {
    trace_id: link.trace_id,
    span_id: link.span_id,
    kind: link.kind,
    fields: link.fields.map(Field::snapshot),
    trace_state: link.trace_state,
  }
}

///|
pub fn span_lifecycle_observer(
  on_created~ : (Span) -> Unit = fn(_span : Span) {  },
  on_entered~ : (Span) -> Unit = fn(_span : Span) {  },
  on_recorded~ : (Span, Field) -> Unit = fn(_span : Span, _field : Field) {  },
  on_exited~ : (Span) -> Unit = fn(_span : Span) {  },
  on_closed~ : (Span) -> Unit = fn(_span : Span) {  },
  on_linked~ : (Span, SpanLink) -> Unit = fn(_span : Span, _link : SpanLink) {

  },
) -> SpanLifecycleObserver {
  { on_created, on_entered, on_recorded, on_exited, on_closed, on_linked, }
}

///|
pub fn completed_span_observer(
  on_completed : (Span) -> Unit,
) -> SpanLifecycleObserver {
  span_lifecycle_observer(on_closed=on_completed)
}

///|
pub fn compose_span_observers(
  observers : Array[SpanLifecycleObserver],
) -> SpanLifecycleObserver {
  span_lifecycle_observer(
    on_created=fn(span) {
      observers.each(fn(observer) { (observer.on_created)(span_snapshot(span)) })
    },
    on_entered=fn(span) {
      observers.each(fn(observer) { (observer.on_entered)(span_snapshot(span)) })
    },
    on_recorded=fn(span, field) {
      observers.each(fn(observer) {
        (observer.on_recorded)(span_snapshot(span), field.snapshot())
      })
    },
    on_exited=fn(span) {
      observers.each(fn(observer) { (observer.on_exited)(span_snapshot(span)) })
    },
    on_closed=fn(span) {
      observers.each(fn(observer) { (observer.on_closed)(span_snapshot(span)) })
    },
    on_linked=fn(span, link) {
      observers.each(fn(observer) {
        (observer.on_linked)(span_snapshot(span), link_snapshot(link))
      })
    },
  )
}

///|
pub fn set_span_observer(observer : SpanLifecycleObserver) -> Unit {
  global_span_observer.val = Some(Lifecycle(observer))
}

///|
/// Replace the current observer with a completion handler. Only sampled,
/// enabled spans are delivered. This takes one isolated snapshot at close
/// and skips snapshots for earlier lifecycle events. Use `set_span_observer`
/// for observers that also track creation, recording or other callbacks.
pub fn set_span_completion_handler(on_completed : (Span) -> Unit) -> Unit {
  global_span_observer.val = Some(Completion(on_completed))
}

///|
/// Remove the installed lifecycle observer or completion handler.
pub fn clear_span_observer() -> Unit {
  global_span_observer.val = None
}

///|
pub fn span_link(
  target : Span,
  kind~ : SpanLinkKind = SpanLinked,
  fields~ : Array[Field] = [],
) -> SpanLink {
  {
    trace_id: target.trace_id,
    span_id: target.span_id,
    kind,
    fields: fields.map(Field::snapshot),
    trace_state: "",
  }
}

///|
pub fn span_link_from_context(
  ctx : SpanContext,
  kind~ : SpanLinkKind = SpanLinked,
  fields~ : Array[Field] = [],
) -> SpanLink {
  {
    trace_id: ctx.trace_id,
    span_id: ctx.span_id,
    kind,
    fields: fields.map(Field::snapshot),
    trace_state: ctx.trace_state.to_header(),
  }
}

///|
pub fn Span::link(
  self : Span,
  target : Span,
  fields~ : Array[Field] = [],
) -> Unit {
  let link = span_link(target, fields~)
  self.links.push(link)
  notify_span_linked(self, link)
}

///|
pub fn Span::follows_from(
  self : Span,
  target : Span,
  fields~ : Array[Field] = [],
) -> Unit {
  let link = span_link(target, kind=SpanFollowsFrom, fields~)
  self.links.push(link)
  notify_span_linked(self, link)
}

///|
pub fn Span::link_context(
  self : Span,
  ctx : SpanContext,
  fields~ : Array[Field] = [],
) -> Unit {
  let link = span_link_from_context(ctx, fields~)
  self.links.push(link)
  notify_span_linked(self, link)
}

///|
pub fn Span::follows_from_context(
  self : Span,
  ctx : SpanContext,
  fields~ : Array[Field] = [],
) -> Unit {
  let link = span_link_from_context(ctx, kind=SpanFollowsFrom, fields~)
  self.links.push(link)
  notify_span_linked(self, link)
}

///|
pub impl Show for SpanLinkKind with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
pub fn SpanLinkKind::to_string(self : SpanLinkKind) -> String {
  match self {
    SpanLinked => "LINK"
    SpanFollowsFrom => "FOLLOWS_FROM"
    SpanChildOf => "CHILD_OF"
  }
}

///|
pub fn SpanLinkKind::to_json(self : SpanLinkKind) -> Json {
  Json(self.to_string())
}

///|
pub fn SpanLink::to_json(self : SpanLink) -> Json {
  let m : Map[String, Json] = Map([])
  m.set("trace_id", Json(self.trace_id))
  m.set("span_id", Json(self.span_id))
  m.set("kind", self.kind.to_json())
  m.set("fields", fields_to_json(self.fields))
  if !self.trace_state.is_empty() {
    m.set("trace_state", Json(self.trace_state))
  }
  Json(m)
}

///|
/// The installed observer, if `span` should be observed. Unsampled spans and
/// spans disabled by their level are not delivered to observers.
fn observer_for(span : Span) -> InstalledObserver? {
  let observer = global_span_observer.val
  if observer is Some(_) && span.enabled && span.is_sampled() {
    observer
  } else {
    None
  }
}

///|
fn notify_span_created(span : Span) -> Unit {
  match observer_for(span) {
    Some(Lifecycle(observer)) => (observer.on_created)(span_snapshot(span))
    _ => ()
  }
}

///|
fn notify_span_entered(span : Span) -> Unit {
  match observer_for(span) {
    Some(Lifecycle(observer)) => (observer.on_entered)(span_snapshot(span))
    _ => ()
  }
}

///|
fn notify_span_recorded(span : Span, field : Field) -> Unit {
  match observer_for(span) {
    Some(Lifecycle(observer)) =>
      (observer.on_recorded)(span_snapshot(span), field.snapshot())
    _ => ()
  }
}

///|
fn notify_span_exited(span : Span) -> Unit {
  match observer_for(span) {
    Some(Lifecycle(observer)) => (observer.on_exited)(span_snapshot(span))
    _ => ()
  }
}

///|
fn notify_span_closed(span : Span) -> Unit {
  match observer_for(span) {
    Some(Lifecycle(observer)) => (observer.on_closed)(span_snapshot(span))
    Some(Completion(handler)) => handler(span_snapshot(span))
    None => ()
  }
}

///|
fn notify_span_linked(span : Span, link : SpanLink) -> Unit {
  match observer_for(span) {
    Some(Lifecycle(observer)) =>
      (observer.on_linked)(span_snapshot(span), link_snapshot(link))
    _ => ()
  }
}
