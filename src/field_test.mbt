///|
test "constructing a Field directly" {
  let f = @moontrace.Field::{ key: "name", value: Json("hello"), }
  assert_eq(f.key, "name")
  @debug.assert_eq(f.value, Json("hello"))
}

///|
test "fields() helper with mixed types" {
  let arr = @moontrace.fields([("count", Json(42)), ("active", Json(true))])
  assert_eq(arr.length(), 2)
  assert_eq(arr[0].key, "count")
  @debug.assert_eq(arr[0].value, Json(42))
  assert_eq(arr[1].key, "active")
  @debug.assert_eq(arr[1].value, Json(true))
}

///|
test "field() with string value" {
  let f = @moontrace.field("host", "localhost")
  assert_eq(f.key, "host")
  @debug.assert_eq(f.value, Json("localhost"))
}

///|
test "field() with int value" {
  let f = @moontrace.field("port", 8080)
  assert_eq(f.key, "port")
  @debug.assert_eq(f.value, Json(8080))
}

///|
test "field() with bool value" {
  let f = @moontrace.field("active", true)
  assert_eq(f.key, "active")
  @debug.assert_eq(f.value, Json(true))
}

///|
test "field() with double value" {
  let f = @moontrace.field("ratio", 0.75)
  assert_eq(f.key, "ratio")
  @debug.assert_eq(f.value, Json(0.75))
}

///|
test "field() in emit function" {
  let captured : Array[@moontrace.Event] = []
  @moontrace.set_subscriber(fn(e) { captured.push(e) })
  @moontrace.info("listening", fields=[
    @moontrace.field("port", 8080),
    @moontrace.field("host", "localhost"),
  ])
  @moontrace.clear_subscriber()
  assert_eq(captured[0].fields.length(), 2)
  assert_eq(captured[0].fields[0].key, "port")
  @debug.assert_eq(captured[0].fields[0].value, Json(8080))
  assert_eq(captured[0].fields[1].key, "host")
  @debug.assert_eq(captured[0].fields[1].value, Json("localhost"))
}

///|
test "fields_to_json converts fields to object json" {
  let json = @moontrace.fields_to_json(
    @moontrace.fields([("tool", Json("fork")), ("count", Json(2))]),
  )
  let str = json.stringify()
  assert_true(str.contains("\"tool\":\"fork\""))
  assert_true(str.contains("\"count\":2"))
}

///|
test "snapshots traverse deep arrays and objects without recursion" {
  let leaf : Json = ["before"]
  let mut value = leaf
  for _ in 0..<5_000 {
    value = Json::array([Json::object(Map([("node", value)]))])
  }
  let mut copied = @moontrace.field("deep", value).snapshot().value
  if leaf is Array(items) {
    items.push(Json("after"))
  }
  for _ in 0..<5_000 {
    guard copied is Array([Object(members)]) else { fail("missing nesting") }
    copied = members["node"]
  }
  assert_eq(copied, Json(["before"]))
}
