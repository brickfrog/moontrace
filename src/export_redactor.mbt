///|
/// A per-destination filter for events and spans. Install it before a buffer
/// or exporter, on each path that destination consumes.
struct ExportRedactor {
  policy : RedactionPolicy
  count_keys : Map[String, Bool]
  strip_text : Bool
}

///|
/// Snapshot the field policy. In addition to its rules, hide error and
/// exception text and remove trace state. With `strip_text`, also suppress
/// log bodies, templates, call sites, span names and span event names.
///
/// `count_keys` explicitly permits exact top-level keys even if the policy
/// would hide them. Only nonnegative, safe integer JSON numbers pass. For
/// duplicates only the last value is considered. Keep keys and IDs trusted.
pub fn export_redactor(
  policy~ : RedactionPolicy = default_redaction_policy(),
  count_keys~ : ArrayView[String] = [],
  strip_text~ : Bool = false,
) -> ExportRedactor {
  let keys = Map([])
  for key in count_keys {
    keys[key] = true
  }
  {
    policy: redaction_policy(
      deny=policy.deny,
      allow=policy.allow,
      mode=policy.mode,
      placeholder=policy.placeholder,
    ),
    count_keys: keys,
    strip_text,
  }
}

///|
// A recorded error is duplicated on the span, exception event and exit log.
fn ExportRedactor::protected_key(self : ExportRedactor, key : String) -> Bool {
  match key.to_lower() {
    "error"
    | "status_message"
    | "exception.message"
    | "exception.stacktrace"
    | "trace_state"
    | "tracestate" => true
    "message_template" | "code.file.path" | "code.line.number" =>
      self.strip_text
    _ => false
  }
}

///|
fn ExportRedactor::filter_field(self : ExportRedactor, f : Field) -> Field? {
  let policy = self.policy
  let value = if self.protected_key(f.key) {
    masked_value(policy)
  } else if self.count_keys.contains(f.key) {
    // Rebuild the number. Never forward a caller's JSON text representation.
    match f.value {
      Number(n, ..) if n >= 0.0 &&
        n <= 9_007_199_254_740_991.0 &&
        n.floor() == n => Some(Json(n))
      _ => masked_value(policy)
    }
  } else if should_transform_field(f.key, policy) {
    masked_value(policy)
  } else {
    Some(
      redact_nested_json(f.value, policy, key => {
        self.protected_key(key) || key_matches_deny(key, policy.deny)
      }),
    )
  }
  value.map(v => { ..f, value: v, })
}

///|
fn ExportRedactor::filter_fields(
  self : ExportRedactor,
  fields : Array[Field],
) -> Array[Field] {
  if self.count_keys.is_empty() {
    return fields.filter_map(f => self.filter_field(f))
  }
  // In drop mode an invalid update must not resurrect an earlier count.
  let last = Map([])
  for i, f in fields {
    if self.count_keys.contains(f.key) {
      last[f.key] = i
    }
  }
  let kept = []
  for i, f in fields {
    if last.get(f.key) is Some(index) && index != i {
      continue
    }
    if self.filter_field(f) is Some(field) {
      kept.push(field)
    }
  }
  kept
}

///|
/// Wrap a log subscriber. Plain log bodies and template literals must be
/// safe to export unless `strip_text` was selected.
pub fn ExportRedactor::subscriber(
  self : ExportRedactor,
  inner : (Event) -> Unit,
) -> (Event) -> Unit {
  event => {
    let fields = self.filter_fields(event.fields)
    if self.strip_text {
      inner({
        ..event,
        message: masked_text(self.policy),
        source: "",
        file: "",
        line: 0,
        fields,
      })
    } else {
      inner({
        ..event,
        message: redacted_message(event, fields, self.policy),
        fields,
      })
    }
  }
}

///|
fn ExportRedactor::filter_link(
  self : ExportRedactor,
  link : SpanLink,
) -> SpanLink {
  { ..link, fields: self.filter_fields(link.fields), trace_state: "", }
}

///|
fn ExportRedactor::filter_span(self : ExportRedactor, span : Span) -> Span {
  {
    ..span,
    name: if self.strip_text {
      "span"
    } else {
      span.name
    },
    fields: self.filter_fields(span.fields),
    status_message: if span.status_message.is_empty() {
      ""
    } else {
      masked_text(self.policy)
    },
    trace_state: TraceState::empty(),
    links: span.links.map(link => self.filter_link(link)),
    events: span.events.map(event => {
      ..event,
      name: if self.strip_text {
        "event"
      } else {
        event.name
      },
      fields: self.filter_fields(event.fields),
    }),
  }
}

///|
/// Wrap a close-only sink for `set_span_completion_handler`. Timing,
/// status code, sampling flags and correlation IDs are retained.
pub fn ExportRedactor::completion_handler(
  self : ExportRedactor,
  inner : (Span) -> Unit,
) -> (Span) -> Unit {
  span => inner(self.filter_span(span))
}

///|
/// Wrap a lifecycle observer, including the separate field and link arguments.
/// A dropped field suppresses its recorded callback.
pub fn ExportRedactor::observer(
  self : ExportRedactor,
  inner : SpanLifecycleObserver,
) -> SpanLifecycleObserver {
  span_lifecycle_observer(
    on_created=s => (inner.on_created)(self.filter_span(s)),
    on_entered=s => (inner.on_entered)(self.filter_span(s)),
    on_recorded=(s, f) => {
      if self.filter_field(f) is Some(field) {
        (inner.on_recorded)(self.filter_span(s), field)
      }
    },
    on_linked=(s, link) => {
      (inner.on_linked)(self.filter_span(s), self.filter_link(link))
    },
    on_exited=s => (inner.on_exited)(self.filter_span(s)),
    on_closed=self.completion_handler(inner.on_closed),
  )
}
