///|
/// Enqueue synchronously. No worker or async entry point is needed on Wasm GC.
fn main {
  let queue = @queue.queued(_ => (), capacity=1)
  @moontrace.set_min_level(Info)
  @moontrace.set_subscriber(queue.subscriber())
  @moontrace.info("accepted")
  @moontrace.info("dropped")
  assert_eq(queue.enqueued(), 1L)
  assert_eq(queue.dropped(), 1L)
}
