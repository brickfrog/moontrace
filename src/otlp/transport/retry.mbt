///|
/// A delay above the local wait budget exhausts this batch's retry loop.
const MAX_RETRY_WAIT_MS : Int32 = 300_000

///|
/// Parse Retry-After as delay-seconds or an HTTP-date, relative to UTC now.
/// Past dates request immediate retry. The result saturates at Int32 maximum
/// so callers can distinguish long delays from missing or invalid headers.
pub fn parse_retry_after_ms(headers : Map[String, String]) -> Int32? {
  for name, value in headers {
    if name.to_lower() == "retry-after" {
      return parse_retry_after_value_ms(value)
    }
  }
  None
}

///|
fn parse_retry_after_value_ms(
  value : String,
  now_ms~ : Int64 = @env.now().reinterpret_as_int64(),
) -> Int32? {
  let text = value.trim(chars=" \t")
  guard !text.is_empty() else { return None }
  if text is ['0'..<='9', ..] {
    guard http_decimal(text) is Some(seconds) else { return None }
    return Some(
      (seconds.to_int64() * 1000L).min(@int.MAX_VALUE.to_int64()).to_int(),
    )
  }
  guard http_date_ms(text, now_ms) is Some(date) else { return None }
  Some((date - now_ms).clamp(min=0L, max=@int.MAX_VALUE.to_int64()).to_int())
}

///|
/// Continue validating all digits even after saturation. A very long delay
/// followed by junk is an invalid hint.
fn http_decimal(text : StringView) -> Int32? {
  guard !text.is_empty() else { return None }
  let mut value = 0L
  for c in text {
    guard c >= '0' && c <= '9' else { return None }
    value = (value * 10L + (c.to_int() - 48).to_int64()).min(
      @int.MAX_VALUE.to_int64(),
    )
  }
  Some(value.to_int())
}

///|
/// Use the server's valid delay unchanged. Otherwise choose uniformly in
/// the upper half of a capped exponential window. The draw's bound is exclusive.
fn retry_delay_ms(
  retry_after_ms : Int32?,
  base_backoff_ms : Int32,
  attempts : Int32,
  draw~ : (Int32) -> Int32 = limit => @random.int32(limit~),
) -> Int32 {
  if retry_after_ms is Some(ms) && ms >= 0 {
    return ms
  }
  guard base_backoff_ms > 0 else { return 0 }
  let mut window = base_backoff_ms.min(MAX_RETRY_WAIT_MS)
  for _ in 1..<attempts {
    if window == MAX_RETRY_WAIT_MS {
      break
    }
    window = (window * 2).min(MAX_RETRY_WAIT_MS)
  }
  window - draw(window / 2 + 1)
}
