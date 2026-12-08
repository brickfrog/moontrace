///|
pub(all) struct EventBuffer {
  mut events : Array[Event]
  capacity : Int32
  inner : (Event) -> Unit
}

///|
pub fn buffer(inner : (Event) -> Unit, capacity~ : Int32 = 10) -> EventBuffer {
  { events: [], capacity: if capacity < 1 { 1 } else { capacity }, inner, }
}

///|
pub fn EventBuffer::subscriber(self : EventBuffer) -> (Event) -> Unit {
  fn(event) {
    self.events.push(event.snapshot())
    if self.events.length() >= self.capacity {
      self.flush()
    }
  }
}

///|
pub fn EventBuffer::flush(self : EventBuffer) -> Unit {
  let events_to_flush = self.events
  self.events = []
  events_to_flush.each(fn(e) { (self.inner)(e) })
}

///|
pub fn EventBuffer::len(self : EventBuffer) -> Int32 {
  self.events.length()
}
