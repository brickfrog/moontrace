///|
struct RetryClient {
  bodies : Array[String]
}

///|
impl @transport.OtlpHttpClient for RetryClient with fn post(
  self,
  _url,
  body,
  _headers,
) {
  self.bodies.push(body)
  Ok({
    status_code: if self.bodies.length() == 1 {
      503
    } else {
      200
    },
    body: "{}",
    retry_after_ms: None,
  })
}

///|
async fn main {
  @async.with_timeout(3000, () => {
    @async.sleep(1)
    let client = RetryClient::{ bodies: [], }
    let tx = @transport.transport(
      client,
      "http://synthetic.invalid",
      max_retries=1,
      base_backoff_ms=2,
    )
    // Queue one completed span and overflow a second before starting the
    // drain. Retrying must reuse the first payload and finish on core/async.
    let exporter = @transport.managed_json_exporter(
      tx,
      batch_size=1,
      queue_capacity=1,
    )
    @moontrace.with_trace_state(() => {
      @moontrace.set_span_completion_handler(exporter.span_observer().on_closed)
      @moontrace.with_span_ctx("accepted", s => s.record("attempt", 1))
      @moontrace.with_span("overflow", () => ())
    })
    assert_true(client.bodies.is_empty())
    let stats = exporter.shutdown()
    assert_eq(stats.delivered_batches, 1L)
    assert_eq(stats.dropped_records, 1L)
    assert_eq(stats.pending_bytes, 0)
    assert_eq(client.bodies.length(), 2)
    assert_eq(client.bodies[0], client.bodies[1])
    assert_true(client.bodies[0].contains("accepted"))
    assert_false(client.bodies[0].contains("overflow"))
    assert_eq(exporter.last_report().unwrap().outcome.attempts, 2)
    println("retry completed")
  })
}
