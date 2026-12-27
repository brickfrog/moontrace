///|
priv enum PendingCopy {
  Items(Array[Json], Array[Json])
  Members(Map[String, Json], Map[String, Json])
}

///|
/// Allocate each container before visiting its children. Even deeply nested
/// input uses a work list instead of the caller's stack. Only metric identity
/// needs sorted object keys. Snapshots retain the source's iteration order.
/// `filter_member` can replace or omit each object member before its subtree
/// is visited. Array elements retain their positions.
pub fn copy(
  value : Json,
  sort_keys~ : Bool = false,
  filter_member? : (String, Json) -> Json?,
) -> Json {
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
  fn add(out : Map[String, Json], key : String, value : Json) -> Unit {
    match filter_member {
      None => out[key] = allocate(value)
      Some(filter) =>
        if filter(key, value) is Some(v) {
          out[key] = allocate(v)
        }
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
            add(out, key, members[key])
          }
        } else {
          for key, child in members {
            add(out, key, child)
          }
        }
    }
  }
  root
}
