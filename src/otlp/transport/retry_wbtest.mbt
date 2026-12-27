///|
test "HTTP dates resolve relative to the supplied millisecond clock" {
  let now_ms = 784111740250L // 1994-11-06 08:49:00.250 UTC
  for
    (value, expected) in [
      ("Sun, 06 Nov 1994 08:49:37 GMT", Some(36750)),
      ("Sunday, 06-Nov-94 08:49:37 GMT", Some(36750)),
      ("Sun Nov  6 08:49:37 1994", Some(36750)),
      ("Sun Nov 06 08:49:37 1994", Some(36750)),
      ("Sun, 06 Nov 1994 08:49:00 GMT", Some(0)),
      ("Mon, 07 Nov 1994 08:49:37 GMT", Some(86436750)),
      ("Tue, 29 Feb 2000 00:00:00 GMT", Some(2147483647)),
      ("Sun, 06 Nov 1994 08:49:37 UTC", None),
      ("Sun, 06 Nov 1994 08:49:37 GMT junk", None),
      ("Mon, 06 Nov 1994 08:49:37 GMT", None),
      ("Sun, 06 Nov 1994 08:49:60 GMT", None),
      ("Sun, 06 Nov 1994 24:00:00 GMT", None),
      ("Sun, 06 Nov 1994 08:60:00 GMT", None),
      ("Sun, 06 Nov 1994 8:49:37 GMT", None),
      ("Sun, 6 Nov 1994 08:49:37 GMT", None),
      ("Sun, 06 nov 1994 08:49:37 GMT", None),
      ("Sun, 31 Feb 1994 08:49:37 GMT", None),
      ("Mon, 29 Feb 2100 00:00:00 GMT", None),
      ("Mon, 01 Jan 0000 00:00:00 GMT", None),
      ("Sun Nov 6 08:49:37 1994", None),
      ("Sun, 06 Nov 1994 08:４9:37 GMT", None),
    ] {
    assert_eq(parse_retry_after_value_ms(value, now_ms~), expected)
  }
  assert_eq(
    parse_retry_after_value_ms(
      "Sat, 31 Dec 2016 23:59:60 GMT",
      now_ms=1483228799000L,
    ),
    Some(1000),
  )
}

///|
test "RFC 850 uses the most recent century beyond exactly fifty years" {
  let now = 1772712000000L // 2026-03-05 12:00:00 UTC
  assert_eq(
    http_date_ms("Thursday, 05-Mar-76 12:00:00 GMT", now),
    Some(3350635200000L),
  )
  assert_eq(
    http_date_ms("Friday, 05-Mar-76 12:00:01 GMT", now),
    Some(194875201000L),
  )
  assert_eq(http_date_ms("Thursday, 05-Mar-76 12:00:01 GMT", now), None)
}

///|
test "equal jitter respects its window, the cap and exact server hints" {
  for
    (base, attempt, cap) in [
      (-1, 1, 0),
      (0, 2147483647, 0),
      (1, 1, 1),
      (3, 1, 3),
      (100, 1, 100),
      (100, 2, 200),
      (100, 3, 400),
      (100, 2147483647, 300000),
      (149999, 2, 299998),
      (150001, 2, 300000),
      (2147483647, 1, 300000),
    ] {
    assert_eq(retry_delay_ms(None, base, attempt, draw=_ => 0), cap)
    assert_eq(
      retry_delay_ms(None, base, attempt, draw=limit => limit - 1),
      (cap + 1) / 2,
    )
  }
  for delay in [0, 11, 300000] {
    assert_eq(
      retry_delay_ms(Some(delay), 100, 2, draw=_ => abort("unexpected jitter")),
      delay,
    )
  }
  assert_eq(retry_delay_ms(Some(-1), 100, 2, draw=_ => 0), 200)
}
