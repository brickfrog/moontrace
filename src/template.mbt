///|
/// Render a message template by replacing `{key}` with the value of the field
/// named `key`; the last field with that key wins. String values are inserted
/// as text and other values as compact JSON. Placeholders without a matching
/// field, and empty `{}`, are left as written. `{{` and `}}` produce literal
/// braces.
pub fn render_template(template : String, fields : Array[Field]) -> String {
  let values : Map[String, Json] = Map([])
  fields.each(field => values.set(field.key, field.value))
  let chars = template.to_array()
  let buf = StringBuilder()
  let mut i = 0
  while i < chars.length() {
    let ch = chars[i]
    if ch == '{' && i + 1 < chars.length() && chars[i + 1] == '{' {
      buf.write_char('{')
      i += 2
    } else if ch == '}' && i + 1 < chars.length() && chars[i + 1] == '}' {
      buf.write_char('}')
      i += 2
    } else if ch == '{' {
      let mut close = i + 1
      while close < chars.length() && chars[close] != '}' && chars[close] != '{' {
        close += 1
      }
      if close < chars.length() && chars[close] == '}' && close > i + 1 {
        let key = String::from_array(chars[i + 1:close])
        match values.get(key) {
          Some(String(text)) => buf.write_string(text)
          Some(value) => buf.write_string(value.stringify())
          None => buf.write_string("{" + key + "}")
        }
        i = close + 1
      } else {
        buf.write_char(ch)
        i += 1
      }
    } else {
      buf.write_char(ch)
      i += 1
    }
  }
  buf.to_string()
}

///|
/// Render `template` with the effective event fields after filtering and
/// span correlation. Keep the original in the reserved `message_template`
/// field for grouping and per-subscriber redaction. Keep literal text safe
/// to log and supply sensitive values through field placeholders.
#callsite(autofill(loc))
pub fn log_template(
  level : Level,
  template : String,
  fields~ : Array[Field] = [],
  span? : Span,
  loc~ : SourceLoc,
) -> Unit {
  let source = extract_package(loc)
  if !should_log_module(source, level) {
    return
  }
  dispatch_from_source(
    level,
    template,
    fields,
    source,
    loc,
    span?,
    templated=true,
  )
}

///|
/// Emit a templated event through the logger; see `log_template`. Bound
/// fields are available to the template, and the logger's level rules apply
/// before rendering.
#callsite(autofill(loc))
pub fn Logger::log_template(
  self : Logger,
  level : Level,
  template : String,
  fields~ : Array[Field] = [],
  loc~ : SourceLoc,
) -> Unit {
  let source = extract_package(loc)
  if self.admits(level, source) {
    dispatch_from_source(
      level,
      template,
      merge_logger_fields(self.bound_fields, fields),
      source,
      loc,
      span?=self.associated_span,
      templated=true,
    )
  }
}
