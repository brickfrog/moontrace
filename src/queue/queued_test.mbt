///|
fn queue_event(
  message : String,
  fields~ : Array[@moontrace.Field] = [],
) -> @moontrace.Event {
  @moontrace.Event::{
    level: @moontrace.Info,
    message,
    fields,
    timestamp: 0UL,
    source: "brickfrog/moontrace/queue",
    file: "",
    line: 0,
  }
}

///|
async test "flush drains in the calling task without a worker" {
  let batches : Array[Array[String]] = []
  let q = @queue.queued(
    batch => batches.push(batch.map(e => e.message)),
    max_batch=2,
  )
  let sub = q.subscriber()
  for i in 0..<5 {
    sub(queue_event("e\{i}"))
  }
  assert_eq(batches.length(), 0)
  q.flush()
  assert_eq(batches, [["e0", "e1"], ["e2", "e3"], ["e4"]])
  assert_eq(q.enqueued(), 5L)
  assert_eq(q.delivered(), 5L)
}

///|
async test "full queue drops and counts newest events" {
  let seen : Array[String] = []
  let q = @queue.queued(
    batch => batch.each(e => seen.push(e.message)),
    capacity=2,
  )
  let sub = q.subscriber()
  for i in 0..<4 {
    sub(queue_event("e\{i}"))
  }
  assert_eq(q.dropped(), 2L)
  q.shutdown()
  assert_eq(seen, ["e0", "e1"])
}

///|
async test "worker delivers to an async sink and shutdown ends it" {
  @async.with_task_group(group => {
    let seen : Array[String] = []
    let q = @queue.queued(batch => {
      @async.sleep(1)
      batch.each(e => seen.push(e.message))
    })
    group.spawn_bg(() => q.run())
    let sub = q.subscriber()
    sub(queue_event("a"))
    sub(queue_event("b"))
    q.flush()
    assert_eq(seen, ["a", "b"])
    sub(queue_event("c"))
    q.shutdown()
    assert_eq(seen, ["a", "b", "c"])
    sub(queue_event("late"))
    assert_eq(q.dropped(), 1L)
    assert_eq(q.delivered(), 3L)
  })
}

///|
async test "a raising sink counts the batch as failed and the worker continues" {
  @async.with_task_group(group => {
    let seen : Array[String] = []
    let q = @queue.queued(
      batch => {
        if batch[0].message == "bad" {
          fail("sink failure")
        }
        batch.each(e => seen.push(e.message))
      },
      max_batch=1,
    )
    group.spawn_bg(() => q.run())
    let sub = q.subscriber()
    sub(queue_event("bad"))
    sub(queue_event("good"))
    q.shutdown()
    assert_eq(q.failed(), 1L)
    assert_eq(q.delivered(), 1L)
    assert_eq(seen, ["good"])
  })
}

///|
async test "queued events keep a copy of their fields" {
  let seen : Array[Json] = []
  let q = @queue.queued(batch => {
    batch.each(e => seen.push(@moontrace.fields_to_json(e.fields)))
  })
  let tags : Json = ["before"]
  let payload = Map([("tags", tags)])
  let fields = [@moontrace.field("payload", Json(payload))]
  q.subscriber()(queue_event("m", fields~))
  fields.push(@moontrace.field("late", 2))
  payload["extra"] = Json(true)
  if tags is Array(items) {
    items.push(Json("after"))
  }
  q.flush()
  assert_eq(seen, [{ "payload": { "tags": ["before"] } }])
}

///|
async test "only one worker may run" {
  let q = @queue.queued(_ => ())
  let rejected = Ref(false)
  @async.with_task_group(group => {
    group.spawn_bg(() => q.run())
    @async.pause()
    q.run() catch {
      _ => rejected.val = true
    }
    q.shutdown()
  })
  assert_true(rejected.val)
}

///|
async test "shutdown waits for another task's in-flight caller-side delivery" {
  let delivered : Array[String] = []
  let q = @queue.queued(
    batch => {
      @async.sleep(20)
      batch.each(e => delivered.push(e.message))
    },
    max_batch=1,
  )
  let sub = q.subscriber()
  sub(queue_event("a"))
  @async.with_task_group(group => {
    group.spawn_bg(() => q.flush())
    @async.pause()
    // The flush task now holds "a" in its suspended sink call.
    q.shutdown()
    assert_eq(delivered, ["a"])
    assert_eq(q.delivered(), 1L)
  })
}

///|
async test "flush stops at its target while producers keep logging" {
  let q_ref : Ref[@queue.QueuedSubscriber?] = Ref(None)
  let q = @queue.queued(
    batch => {
      @async.pause()
      // Each delivery produces another event, so the queue never empties.
      if q_ref.val is Some(q) && batch[0].message.length() < 20 {
        q.subscriber()(queue_event(batch[0].message + "+"))
      }
    },
    max_batch=1,
  )
  q_ref.val = Some(q)
  q.subscriber()(queue_event("seed"))
  @async.with_timeout(1000, () => q.flush())
  assert_true(q.delivered() >= 1L)
  assert_true(q.enqueued() > q.delivered())
}

///|
test "a saturated queue refuses a deeply nested event" {
  let q = @queue.queued(_ => (), capacity=1)
  let sub = q.subscriber()
  sub(queue_event("first"))
  let mut x = Json(1)
  for _ in 0..<10_000 {
    x = Json([x])
  }
  sub(queue_event("dropped", fields=[@moontrace.field("x", x)]))
  assert_eq(q.dropped(), 1L)
}

///|
async test "cancelling a worker during a caller flush leaves the next batch queued" {
  @async.with_timeout(1000, () => {
    let seen : Array[String] = []
    let finish = Ref(false)
    let q = @queue.queued(
      batch => {
        seen.push(batch[0].message)
        while !finish.val {
          @async.pause()
        }
      },
      max_batch=1,
    )
    q.subscriber()(queue_event("a"))
    @async.with_task_group(group => {
      group.spawn_bg(() => q.flush())
      while seen.is_empty() {
        @async.pause()
      }
      q.subscriber()(queue_event("b"))
      let worker = group.spawn(() => q.run())
      @async.pause()
      worker.cancel()
      worker.wait() catch {
        @async.WaitedTaskAlreadyCancelled => ()
        error => raise error
      }
      finish.val = true
      q.shutdown()
    })
    assert_eq(seen, ["a", "b"])
    assert_eq((q.enqueued(), q.delivered(), q.failed()), (2L, 2L, 0L))
  })
}

///|
async test "cancellation inside the sink settles only its batch and restores capacity" {
  @async.with_timeout(1000, () => {
    let seen : Array[String] = []
    let q = @queue.queued(
      batch => {
        seen.push(batch[0].message)
        if batch[0].message == "active" {
          @async.sleep(10_000)
        }
      },
      capacity=1,
      max_batch=1,
    )
    let send = q.subscriber()
    @async.with_task_group(group => {
      let worker = group.spawn(() => q.run())
      @async.pause()
      send(queue_event("active"))
      while seen.is_empty() {
        @async.pause()
      }
      send(queue_event("waiting"))
      send(queue_event("full"))
      worker.cancel()
      worker.wait() catch {
        @async.WaitedTaskAlreadyCancelled => ()
        error => raise error
      }
      q.flush()
      send(queue_event("after flush"))
      q.shutdown()
    })
    assert_eq(seen, ["active", "waiting", "after flush"])
    assert_eq(
      (q.enqueued(), q.delivered(), q.failed(), q.dropped()),
      (3L, 2L, 1L, 1L),
    )
  })
}
