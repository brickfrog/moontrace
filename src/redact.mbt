///|
#derive(Eq, Compare, Debug)
pub(all) enum RedactionMode {
  Redact
  Drop
}

///|
pub fn RedactionMode::to_string(self : RedactionMode) -> String {
  match self {
    Redact => "REDACT"
    Drop => "DROP"
  }
}

///|
pub impl Show for RedactionMode with fn output(self, logger) {
  logger.write_string(self.to_string())
}

///|
#derive(Debug)
pub(all) struct RedactionPolicy {
  deny : Array[String]
  allow : Array[String]?
  mode : RedactionMode
  placeholder : String
}

///|
pub fn redaction_policy(
  deny~ : Array[String] = ["password", "token", "secret"],
  allow~ : Array[String]? = None,
  mode~ : RedactionMode = Redact,
  placeholder~ : String = "[REDACTED]",
) -> RedactionPolicy {
  {
    deny: deny.copy(),
    allow: match allow {
      Some(allowed) => Some(allowed.copy())
      None => None
    },
    mode,
    placeholder,
  }
}

///|
pub fn default_redaction_policy() -> RedactionPolicy {
  redaction_policy()
}

///|
fn key_matches_allow(key : String, allow : Array[String]) -> Bool {
  let lower_key = key.to_lower()
  for allowed in allow {
    if lower_key == allowed.to_lower() {
      return true
    }
  }
  false
}

///|
fn key_matches_deny(key : String, deny : Array[String]) -> Bool {
  let lower_key = key.to_lower()
  for pattern in deny {
    let lower_pattern = pattern.to_lower()
    if lower_key.contains(lower_pattern) {
      return true
    }
  }
  false
}

///|
fn should_transform_field(key : String, policy : RedactionPolicy) -> Bool {
  match policy.allow {
    Some(allow) => !key_matches_allow(key, allow)
    None => key_matches_deny(key, policy.deny)
  }
}

///|
fn masked_text(policy : RedactionPolicy) -> String {
  match policy.mode {
    Redact => policy.placeholder
    Drop => ""
  }
}

///|
fn masked_value(policy : RedactionPolicy) -> Json? {
  match policy.mode {
    Redact => Some(Json(policy.placeholder))
    Drop => None
  }
}

///|
// Traverse only retained containers. A rejected object need not be copied.
fn redact_nested_json(
  value : Json,
  policy : RedactionPolicy,
  deny : (String) -> Bool,
) -> Json {
  @json_tree.copy(value, filter_member=(key, child) => {
    if deny(key) {
      masked_value(policy)
    } else {
      Some(child)
    }
  })
}

///|
fn redact_field(field : Field, policy : RedactionPolicy) -> Field? {
  if should_transform_field(field.key, policy) {
    masked_value(policy).map(value => { ..field, value, })
  } else if policy.allow is Some(_) {
    // The event-only allow-list passes the entire selected field.
    Some(field.snapshot())
  } else {
    let value = redact_nested_json(field.value, policy, key => {
      key_matches_deny(key, policy.deny)
    })
    Some({ ..field, value, })
  }
}

///|
// Read metadata before dropping keys, but interpolate only filtered fields.
fn redacted_message(
  event : Event,
  fields : Array[Field],
  policy : RedactionPolicy,
) -> String {
  if !event.fields.iter().any(f => f.key == "message_template") {
    return event.message
  }
  // A malformed or removed template must never restore the original body.
  if !should_transform_field("message_template", policy) {
    for f in fields.rev_iter() {
      if f.key == "message_template" && f.value is String(text) {
        return render_template(
          text,
          fields.filter(f => f.key != "message_template"),
        )
      }
    }
  }
  masked_text(policy)
}

///|
fn redact_event(event : Event, policy : RedactionPolicy) -> Event {
  let fields = event.fields.filter_map(f => redact_field(f, policy))
  { ..event, message: redacted_message(event, fields, policy), fields, }
}

///|
/// Apply the policy to fields and render templated messages from the result.
/// The last string `message_template` wins. If the metadata is present but
/// entirely malformed, suppress the message. Ordinary messages and template
/// literals must already be safe to log.
pub fn redact(
  inner : (Event) -> Unit,
  policy~ : RedactionPolicy = default_redaction_policy(),
) -> (Event) -> Unit {
  fn(event) { inner(redact_event(event, policy)) }
}
