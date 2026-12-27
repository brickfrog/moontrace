///|
#cfg(target="native")
async fn with_response_server(
  requests : Ref[Int32],
  body_started? : @aqueue.Queue[Unit],
  f : async (String) -> Unit,
) -> Unit {
  @async.with_task_group(group => {
    let server = @http.Server(@socket.Addr::parse("127.0.0.1:0"))
    group.add_defer(() => server.close())
    group.spawn_bg(no_wait=true, () => {
      server.run_forever((request, conn) => {
        requests.val += 1
        ignore(conn.drop_all())
        // Deliberately cased to match neither `Retry-After` nor `retry-after`:
        // header lookup must be case-insensitive.
        match request.path {
          "/exhausted" =>
            conn.send_response(503, "Unavailable", extra_headers={
              "Retry-after": "301",
            })
          "/past" =>
            conn.send_response(503, "Unavailable", extra_headers={
              "Retry-after": "Sun, 06 Nov 1994 08:49:37 GMT",
            })
          _ =>
            conn.send_response(200, "OK", extra_headers={ "Retry-after": "2" })
        }
        match request.path {
          "/partial" =>
            conn.text.write(
              "{\"partialSuccess\":{\"rejectedSpans\":\"2\",\"errorMessage\":\"synthetic rejection\"}}",
            )
          "/small" => conn.text.write("small response")
          "/exact" => conn.text.write("x".repeat(64 * 1024))
          "/oversized" => conn.text.write("x".repeat(64 * 1024 + 1))
          "/slow" => {
            conn.text.write("partial")
            conn.flush_partial_data()
            match body_started {
              Some(ready) => {
                ready.put(())
                @async.sleep(10_000)
              }
              None => @async.sleep(100)
            }
            conn.text.write("too late")
          }
          _ => conn.text.write("unknown path")
        }
      })
    })
    f("http://127.0.0.1:\{server.local_addr().port}")
  })
}

///|
#cfg(target="native")
fn expect_http_response(
  result : Result[@transport.HttpResponse, @transport.TransportError],
) -> @transport.HttpResponse {
  match result {
    Ok(response) => response
    Err(err) => abort("expected HTTP response, got \{err}")
  }
}

///|
#cfg(target="native")
async test "async HTTP client preserves bounded response bodies" {
  @async.with_timeout(2000, () => {
    let requests : Ref[Int32] = Ref(0)
    with_response_server(requests, endpoint => {
      let client = @transport.async_http_client(timeout_ms=1000)
      let small = expect_http_response(
        client.post(endpoint + "/small", "{}", @transport.default_headers()),
      )
      assert_eq(small.status_code, 200)
      assert_eq(small.body, "small response")
      assert_true(small.retry_after_ms == Some(2000))
      let exact = expect_http_response(
        client.post(endpoint + "/exact", "{}", @transport.default_headers()),
      )
      assert_eq(exact.body.length(), 64 * 1024)
      assert_eq(requests.val, 2)
    })
  })
}

///|
#cfg(target="native")
async test "async HTTP client rejects oversized response and remains usable" {
  @async.with_timeout(2000, () => {
    let requests : Ref[Int32] = Ref(0)
    with_response_server(requests, endpoint => {
      let client = @transport.async_http_client(timeout_ms=1000)
      match
        client.post(endpoint + "/oversized", "{}", @transport.default_headers()) {
        Err(@transport.Request(message)) =>
          assert_eq(message, "HTTP response body exceeds 65536 bytes")
        Err(err) => abort("unexpected transport error: \{err}")
        Ok(_) => abort("expected oversized response to fail")
      }
      let response = expect_http_response(
        client.post(endpoint + "/small", "{}", @transport.default_headers()),
      )
      assert_eq(response.body, "small response")
      assert_eq(requests.val, 2)
    })
  })
}

///|
#cfg(target="native")
async test "oversized OTLP response is non-retryable" {
  @async.with_timeout(2000, () => {
    let requests : Ref[Int32] = Ref(0)
    with_response_server(requests, endpoint => {
      let client = @transport.async_http_client(timeout_ms=1000)
      let tx = @transport.transport(
        client,
        endpoint,
        traces_path="/oversized",
        max_retries=3,
        base_backoff_ms=0,
      )
      match tx.export_json(endpoint + "/oversized", "{}") {
        Err(@transport.Request(message)) =>
          assert_eq(message, "HTTP response body exceeds 65536 bytes")
        Err(err) => abort("unexpected transport error: \{err}")
        Ok(_) => abort("expected oversized response to fail")
      }
      assert_eq(requests.val, 1)
    })
  })
}

///|
#cfg(target="native")
async test "response body read obeys HTTP client timeout" {
  @async.with_timeout(2000, () => {
    let requests : Ref[Int32] = Ref(0)
    with_response_server(requests, endpoint => {
      let client = @transport.async_http_client(timeout_ms=25)
      match
        client.post(endpoint + "/slow", "{}", @transport.default_headers()) {
        Err(@transport.Timeout(message)) =>
          assert_eq(message, "HTTP request timed out after 25ms")
        Err(err) => abort("unexpected transport error: \{err}")
        Ok(_) => abort("expected body read timeout")
      }
      assert_eq(requests.val, 1)
    })
  })
}

///|
#cfg(target="native")
async test "HTTP consumer receives collector partial rejection exactly once" {
  @async.with_timeout(2000, () => {
    let requests = Ref(0)
    with_response_server(requests, endpoint => {
      let tx = @transport.transport(
        @transport.async_http_client(),
        endpoint,
        traces_path="/partial",
        base_backoff_ms=0,
      )
      match tx.export_spans_report([]) {
        Ok(report) => {
          assert_false(report.outcome.success)
          assert_eq(report.outcome.attempts, 1)
          assert_eq(report.partial_success.unwrap().rejected_spans, 2L)
          assert_eq(
            report.partial_success.unwrap().error_message,
            "synthetic rejection",
          )
        }
        Err(error) => abort(error.to_string())
      }
      assert_eq(requests.val, 1)
    })
  })
}

///|
#cfg(target="native")
async test "malformed URLs and unsupported schemes are terminal request errors" {
  let client = @transport.async_http_client()
  defer client.shutdown()
  for url in ["missing-scheme", "ftp://synthetic.invalid"] {
    match client.post(url, "{}", {}) {
      Err(@transport.Request(_)) => ()
      _ => abort("invalid URI must not be retried")
    }
  }
}

///|
#cfg(target="native")
async test "HTTP client parses dates and never shortens a long server delay" {
  @async.with_timeout(2000, () => {
    let requests = Ref(0)
    with_response_server(requests, endpoint => {
      let client = @transport.async_http_client()
      let response = expect_http_response(
        client.post(endpoint + "/past", "{}", {}),
      )
      assert_eq(response.retry_after_ms, Some(0))
      let tx = @transport.transport(
        client,
        endpoint,
        max_retries=3,
        base_backoff_ms=0,
      )
      let outcome = unwrap_outcome(
        tx.export_json(endpoint + "/exhausted", "{}"),
      )
      assert_false(outcome.success)
      assert_eq(outcome.attempts, 1)
      assert_eq(outcome.status_code, Some(503))
      assert_retry_class(outcome.retry_class, @transport.Retryable)
      assert_eq(requests.val, 2)
    })
  })
}

///|
#cfg(target="native")
async test "caller cancellation during a response read stops retries and allows reuse" {
  @async.with_timeout(3000, () => {
    let requests = Ref(0)
    let ready = @aqueue.Queue(kind=Blocking(1))
    with_response_server(requests, body_started=ready, endpoint => {
      let client = @transport.async_http_client()
      defer client.shutdown()
      let tx = @transport.transport(client, endpoint, base_backoff_ms=0)
      @async.with_task_group(group => {
        let task = group.spawn(() => tx.export_json(endpoint + "/slow", "{}"))
        ignore(ready.get())
        task.cancel()
        try task.wait() catch {
          @async.WaitedTaskAlreadyCancelled => ()
          error => raise error
        } noraise {
          _ => fail("expected caller cancellation")
        }
      })
      assert_eq(requests.val, 1)
      let next = expect_http_response(
        client.post(endpoint + "/small", "{}", {}),
      )
      assert_eq(next.body, "small response")
      assert_eq(requests.val, 2)
    })
  })
}
