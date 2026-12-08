///|
#derive(Debug)
pub(all) struct Field {
  key : String
  value : Json
}

///|
pub fn fields_to_json(fields : Array[Field]) -> Json {
  let m : Map[String, Json] = Map([])
  fields.each(fn(f) { m.set(f.key, f.value) })
  Json(m)
}

///|
pub fn[T : ToJson] field(key : String, value : T) -> Field {
  { key, value: value.to_json(), }
}

///|
pub fn fields(pairs : Array[(String, Json)]) -> Array[Field] {
  pairs.map(fn(pair) { { key: pair.0, value: pair.1, } })
}

///|
fn snapshot_json(value : Json) -> Json {
  match value {
    Array(values) => Json(values.map(snapshot_json))
    Object(values) => {
      let result : Map[String, Json] = Map([])
      values.each(fn(key, value) { result.set(key, snapshot_json(value)) })
      Json(result)
    }
    _ => value
  }
}

///|
/// Copy this field, including every nested JSON object and array.
pub fn Field::snapshot(self : Field) -> Field {
  { ..self, value: snapshot_json(self.value), }
}
