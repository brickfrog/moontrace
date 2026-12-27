///|
struct RetryClient {
  mut attempts : Int32
}

///|
impl @transport.OtlpHttpClient for RetryClient with fn post(
  self,
  _url,
  _body,
  _headers,
) {
  self.attempts += 1
  Ok({
    status_code: if self.attempts == 1 {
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
    let client = RetryClient::{ attempts: 0, }
    let tx = @transport.transport(
      client,
      "http://synthetic.invalid",
      max_retries=1,
      base_backoff_ms=2,
    )
    guard tx.export_json("http://synthetic.invalid/v1/traces", "{}") is Ok(r) else {
      abort("transport error")
    }
    assert_eq(client.attempts, 2)
    assert_true(r.success)
    assert_eq(r.attempts, 2)
    println("retry completed")
  })
}
