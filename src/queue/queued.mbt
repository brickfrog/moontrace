///|
/// A bounded queue between synchronous logging and a slow async sink. Built by
/// `queued`.
pub struct QueuedSubscriber {
  priv sink : async (Array[@moontrace.Event]) -> Unit
  priv queue : @aqueue.Queue[@moontrace.Event]
  priv capacity : Int32
  priv mut waiting : Int32
  priv max_batch : Int32
  priv mut enqueued : Int64
  priv mut delivered : Int64
  priv mut failed : Int64
  priv mut dropped : Int64
  priv mut closing : Bool
  priv mut worker_running : Bool
  priv mut in_flight : Bool
}

///|
/// Wrap an async `sink` that receives batches of events.
///
/// `subscriber()` never blocks: it snapshots the event and its nested JSON, or drops
/// and counts it when `capacity` events are already waiting or the queue is
/// shutting down. Spawn `run()` in your task group to deliver batches of up to
/// `max_batch` events. `flush()` waits for every event accepted before the
/// call, and `shutdown()` stops intake, drains, and ends the worker. Both drain
/// in the calling task when no worker is running. A batch whose sink raises is
/// counted in `failed()` and the worker continues. Nonpositive sizes clamp to
/// one. No tasks are started by construction or logging.
pub fn queued(
  sink : async (Array[@moontrace.Event]) -> Unit,
  capacity~ : Int32 = 1024,
  max_batch~ : Int32 = 128,
) -> QueuedSubscriber {
  let capacity = capacity.max(1)
  {
    sink,
    queue: @aqueue.Queue(kind=Blocking(capacity)),
    capacity,
    waiting: 0,
    max_batch: max_batch.max(1),
    enqueued: 0L,
    delivered: 0L,
    failed: 0L,
    dropped: 0L,
    closing: false,
    worker_running: false,
    in_flight: false,
  }
}

///|
pub fn QueuedSubscriber::subscriber(
  self : QueuedSubscriber,
) -> (@moontrace.Event) -> Unit {
  event => {
    // Count accepted events until a consumer owns their batch, including
    // a direct handoff to a worker that has not resumed yet.
    if self.closing || self.waiting >= self.capacity {
      self.dropped += 1L
      return
    }
    let accepted = self.queue.try_put(event.snapshot()) catch { _ => false }
    if accepted {
      self.waiting += 1
      self.enqueued += 1L
    } else {
      self.dropped += 1L
    }
  }
}

///|
/// Events accepted into the queue.
pub fn QueuedSubscriber::enqueued(self : QueuedSubscriber) -> Int64 {
  self.enqueued
}

///|
/// Events handed to the sink in batches that completed.
pub fn QueuedSubscriber::delivered(self : QueuedSubscriber) -> Int64 {
  self.delivered
}

///|
/// Events in batches whose sink raised or was cancelled.
pub fn QueuedSubscriber::failed(self : QueuedSubscriber) -> Int64 {
  self.failed
}

///|
/// Events refused because the queue was full or shutting down.
pub fn QueuedSubscriber::dropped(self : QueuedSubscriber) -> Int64 {
  self.dropped
}

///|
fn QueuedSubscriber::settled(self : QueuedSubscriber) -> Int64 {
  self.delivered + self.failed
}

///|
fn QueuedSubscriber::take_batch(
  self : QueuedSubscriber,
  first : @moontrace.Event,
) -> Array[@moontrace.Event] {
  let batch = [first]
  while batch.length() < self.max_batch {
    let next = self.queue.try_get() catch { _ => None }
    match next {
      Some(event) => batch.push(event)
      None => break
    }
  }
  self.waiting -= batch.length()
  batch
}

///|
/// Deliver one batch, counting it as failed if the sink raises or the task is
/// cancelled during delivery. Deliveries are serialized across the worker and
/// draining callers, so batches reach the sink one at a time and in order.
async fn QueuedSubscriber::deliver(
  self : QueuedSubscriber,
  batch : Array[@moontrace.Event],
) -> Unit {
  self.in_flight = true
  let count = batch.length().to_int64()
  let mut settled = false
  defer {
    self.in_flight = false
    if !settled {
      self.failed += count
    }
  }
  (self.sink)(batch) catch {
    _ => {
      self.failed += count
      settled = true
      return
    }
  }
  self.delivered += count
  settled = true
}

///|
/// Deliver queued events until `shutdown()` closes the queue. Only one worker
/// may run at a time.
pub async fn QueuedSubscriber::run(self : QueuedSubscriber) -> Unit {
  if self.worker_running {
    fail("moontrace queued subscriber worker is already running")
  }
  self.worker_running = true
  defer {
    self.worker_running = false
  }
  // A caller-side flush may already own the sink. Wait before removing
  // anything so cancellation leaves the next batch available to another
  // consumer. worker_running prevents any new caller-side deliveries.
  while self.in_flight {
    @async.pause()
  }
  while true {
    let first = self.queue.get() catch {
      @aqueue.QueueAlreadyClosed => return
      err => raise err
    }
    self.deliver(self.take_batch(first))
    @async.pause()
  }
}

///|
/// Wait until every event accepted before this call is delivered or failed.
/// Without a worker, the calling task delivers queued batches itself, stopping
/// as soon as that target is settled even if producers keep logging. While a
/// worker runs or another task is delivering, it waits instead.
pub async fn QueuedSubscriber::flush(self : QueuedSubscriber) -> Unit {
  let target = self.enqueued
  while self.settled() < target {
    if self.worker_running || self.in_flight {
      @async.pause()
      continue
    }
    let next = self.queue.try_get() catch { _ => None }
    match next {
      Some(first) => self.deliver(self.take_batch(first))
      // Nothing is queued or in flight, so nothing else can settle the target.
      None => return
    }
  }
}

///|
/// Stop intake, deliver everything already accepted, and end the worker.
/// Safe to call more than once.
pub async fn QueuedSubscriber::shutdown(self : QueuedSubscriber) -> Unit {
  self.closing = true
  self.flush()
  self.queue.close()
  while self.worker_running {
    @async.pause()
  }
}
