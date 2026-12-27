///|
/// Compress one already-encoded in-memory OTLP payload.
fn gzip_bytes(body : Bytes) -> Bytes {
  @gzip.compress(body)
}
