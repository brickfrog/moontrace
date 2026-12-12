///|
priv enum PendingCopy {
  Items(Array[Json], Array[Json])
  Members(Map[String, Json], Map[String, Json])
}

///|
/// Allocate each container before visiting its children. Even deeply nested
/// input uses a work list instead of the caller's stack. Only metric identity
/// needs sorted object keys. Snapshots retain the source's iteration order.
pub fn copy(value : Json, sort_keys~ : Bool = false) -> Json {
  match value {
    Array(_) | Object(_) => ()
    _ => return value
  }
  let pending : Array[PendingCopy] = []
  fn allocate(node : Json) -> Json {
    match node {
      Array(items) => {
        let out = Array(capacity=items.length())
        pending.push(Items(items, out))
        Json::array(out)
      }
      Object(members) => {
        let out = Map([])
        pending.push(Members(members, out))
        Json::object(out)
      }
      _ => node
    }
  }
  let root = allocate(value)
  while pending.pop() is Some(work) {
    match work {
      Items(items, out) =>
        for item in items {
          out.push(allocate(item))
        }
      Members(members, out) =>
        if sort_keys {
          let keys = members.keys().collect()
          keys.sort()
          for key in keys {
            out[key] = allocate(members[key])
          }
        } else {
          for key, child in members {
            out[key] = allocate(child)
          }
        }
    }
  }
  root
}
