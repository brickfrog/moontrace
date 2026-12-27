///|
pub fn[T : ToJson] Span::record(self : Span, key : String, value : T) -> Unit {
  let recorded = field(key, value).snapshot()
  self.fields.push(recorded)
  notify_span_recorded(self, recorded)
}
