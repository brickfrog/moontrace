///|
// Both payloads go through the real subscriber and completion handler before
// either encoder runs. No network or model provider is needed.
test "only permitted usage and correlation survive in OTLP logs and spans" {
  let input = "gen_ai.usage.input_tokens"
  let output = "gen_ai.usage.output_tokens"
  let cached = "gen_ai.usage.cache_read.input_tokens"
  let redactor = @moontrace.export_redactor(
    policy=@moontrace.redaction_policy(
      allow=Some(["trace_id", "span_id", "parent_span_id"]),
      mode=Drop,
    ),
    count_keys=[input, output, cached],
    strip_text=true,
  )
  let sink = @otlp.exporter()
  let parent = @moontrace.parse_span_context(
    "00-4bf92f3577b34da6a3ce929d0e0e4736-00f067aa0ba902b7-01",
    tracestate="vendor=PRIVATE_state",
  ).unwrap()
  let fields = @moontrace.fields([
    ("gen_ai.input.messages", [{ "content": "PRIVATE_prompt" }]),
    ("gen_ai.output.messages", ["PRIVATE_output"]),
    ("gen_ai.tool.call.arguments", { "user": "PRIVATE_tool" }),
    ("message_template", "PRIVATE_template"),
    ("api_token", "PRIVATE_token"),
    (input, 42),
    (output, 12),
    (cached, 30),
  ])
  let original = @moontrace.with_trace_state(() => {
    @moontrace.set_min_level(Info)
    @moontrace.set_subscriber(redactor.subscriber(sink.subscriber()))
    @moontrace.set_span_completion_handler(
      redactor.completion_handler(sink.span_observer().on_closed),
    )
    let s = @moontrace.span_from_remote_context(
      parent,
      "PRIVATE_operation",
      fields~,
      kind=Client,
    )
    s.enter()
    s.info("PRIVATE_log", fields~)
    s.add_event("PRIVATE_name", fields=[
      @moontrace.field(input, 6),
      @moontrace.field(input, "PRIVATE_invalid"),
      @moontrace.field("body", "PRIVATE_text"),
    ])
    s.link_context(parent, fields=[@moontrace.field("url", "PRIVATE_link")])
    s.record_error("PRIVATE_error")
    s.exit()
    s
  })
  assert_true(original.to_json().stringify().contains("PRIVATE_prompt"))
  assert_eq(original.status_message, "PRIVATE_error")
  assert_eq(original.links[0].trace_state, "vendor=PRIVATE_state")
  assert_eq(sink.spans.length(), 1)
  assert_eq(sink.log_records.length(), 1)
  let span = sink.spans[0]
  let log = sink.log_records[0]
  assert_eq(log.body, "")
  assert_eq(log.trace_id, original.trace_id)
  assert_eq(log.span_id, original.span_id)
  assert_eq(log.attributes.map(a => a.key), [
    input, output, cached, "trace_id", "span_id", "parent_span_id",
  ])
  assert_eq(span.attributes.map(a => a.key), [input, output, cached])
  assert_eq(span.name, "span")
  assert_eq(span.events[0].name, "event")
  assert_true(span.events[0].attributes.is_empty())
  assert_eq(span.links[0].trace_state, "")
  assert_eq(span.links[0].span_id, parent.span_id.to_string())
  assert_true(span.links[0].attributes.is_empty())
  assert_eq(span.status_code, 2)
  assert_eq(span.status_message, "")
  for encoder in [@transport.json_encoder(), @transport.protobuf_encoder()] {
    let logs = unwrap_payload(encoder.encode_logs(sink.log_records))
    let traces = unwrap_payload(encoder.encode_spans(sink.spans))
    for payload in [logs, traces] {
      assert_eq(payload.body.find(b"PRIVATE"), None)
      assert_eq(payload.body.find(b"code.file.path"), None)
    }
    match encoder {
      JsonEncoder => {
        assert_eq(
          parse_payload_json(logs),
          @otlp.wrap_log_records(sink.log_records),
        )
        assert_eq(parse_payload_json(traces), @otlp.wrap_spans(sink.spans))
        for payload in [logs, traces] {
          let text = decode_payload_body(payload)
          for count in ["42", "12", "30"] {
            assert_true(text.contains("\"intValue\":\"" + count + "\""))
          }
        }
      }
      ProtobufEncoder => {
        let a = decode_logs_request(logs.body).resource_logs[0].scope_logs[0].log_records[0]
        let b = decode_trace_request(traces.body).resource_spans[0].scope_spans[0].spans[0]
        assert_eq(a.trace_id, bytes_from_hex(original.trace_id))
        assert_eq(a.trace_id, b.trace_id)
        assert_eq(a.span_id, bytes_from_hex(original.span_id))
        assert_eq(a.span_id, b.span_id)
        assert_eq(b.status.code, 2U)
        assert_eq(b.status.message, "")
        for attrs in [a.attributes, b.attributes] {
          assert_int_value(find_attribute(attrs, input), 42L)
          assert_int_value(find_attribute(attrs, output), 12L)
          assert_int_value(find_attribute(attrs, cached), 30L)
        }
      }
    }
  }
}
