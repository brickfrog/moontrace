///|
let http_months : FixedArray[StringView] = [
  "Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec",
]

///|
let http_days : FixedArray[StringView] = [
  "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun",
]

///|
let http_long_days : FixedArray[StringView] = [
  "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday",
]

///|
/// Days since Monday 1 January 0001 in the proleptic Gregorian calendar.
fn http_year_start(year : Int32) -> Int32 {
  let y = year - 1
  365 * y + y / 4 - y / 100 + y / 400
}

///|
fn http_month_length(year : Int32, month : Int32) -> Int32 {
  match month {
    2 =>
      if year % 4 == 0 && (year % 100 != 0 || year % 400 == 0) {
        29
      } else {
        28
      }
    4 | 6 | 9 | 11 => 30
    _ => 31
  }
}

///|
/// RFC 9110 §5.6.7 uses a rolling century for RFC 850 dates. Resolve the
/// exact 50-year boundary using the UTC month, day and time, including Feb 29.
fn http_expand_year(
  yy : Int32,
  month : Int32,
  day : Int32,
  seconds : Int32,
  now_ms : Int64,
) -> Int32 {
  let ms_per_day = 86_400_000L
  let time = (now_ms % ms_per_day + ms_per_day) % ms_per_day
  let today = ((now_ms - time) / ms_per_day).to_int() + http_year_start(1970)
  let mut lo = 1
  let mut hi = 10_000
  while lo + 1 < hi {
    let mid = (lo + hi) / 2
    if http_year_start(mid) <= today {
      lo = mid
    } else {
      hi = mid
    }
  }
  let ceiling = lo + 50
  let candidate = ceiling / 100 * 100 + yy
  if candidate != ceiling {
    return if candidate > ceiling { candidate - 100 } else { candidate }
  }
  let mut m = 1
  let mut d = today - http_year_start(lo) + 1
  while m < 12 && d > http_month_length(lo, m) {
    d -= http_month_length(lo, m)
    m += 1
  }
  d = d.min(http_month_length(ceiling, m))
  if month > m ||
    (month == m && (day > d || (day == d && seconds.to_int64() * 1000L > time))) {
    candidate - 100
  } else {
    candidate
  }
}

///|
/// HTTP-date permits IMF-fixdate and two obsolete forms, RFC 850 and
/// asctime. All three use case-sensitive English names and UTC.
fn http_date_ms(text : StringView, now_ms : Int64) -> Int64? {
  guard text.length() >= 24 && text.length() <= 33 else { return None }
  let (weekday, dd, mon, yyyy, clock, short_year) = match
    text.split(" ").collect() {
    [w, day, month, year, time, "GMT"] => {
      guard w.strip_suffix(",") is Some(name) else { return None }
      guard day.length() == 2 else { return None }
      (http_days.search(name), day, month, year, time, false)
    }
    [w, date, time, "GMT"] => {
      guard w.strip_suffix(",") is Some(name) else { return None }
      guard date.split("-").collect() is [day, month, year] && day.length() == 2 else {
        return None
      }
      (http_long_days.search(name), day, month, year, time, true)
    }
    [w, month, "", day, time, year] if day.length() == 1 =>
      (http_days.search(w), day, month, year, time, false)
    [w, month, day, time, year] if day.length() == 2 =>
      (http_days.search(w), day, month, year, time, false)
    _ => return None
  }
  guard weekday is Some(weekday) && http_months.search(mon) is Some(index) else {
    return None
  }
  let month = index + 1
  guard yyyy.length() == (if short_year { 2 } else { 4 }) &&
    http_decimal(yyyy) is Some(raw) &&
    http_decimal(dd) is Some(day) else {
    return None
  }
  guard clock.split(":").collect() is [h, m, s] &&
    h.length() == 2 &&
    m.length() == 2 &&
    s.length() == 2 &&
    http_decimal(h) is Some(hour) &&
    http_decimal(m) is Some(minute) &&
    http_decimal(s) is Some(second) else {
    return None
  }
  guard hour <= 23 &&
    minute <= 59 &&
    (second <= 59 || (second == 60 && hour == 23 && minute == 59)) else {
    return None
  }
  let seconds = hour * 3600 + minute * 60 + second
  let year = if short_year {
    http_expand_year(raw, month, day, seconds, now_ms)
  } else {
    raw
  }
  guard year >= 1 && day >= 1 && day <= http_month_length(year, month) else {
    return None
  }
  let mut ordinal = http_year_start(year) + day - 1
  for m in 1..<month {
    ordinal += http_month_length(year, m)
  }
  guard ordinal % 7 == weekday else { return None }
  let days = (ordinal - http_year_start(1970)).to_int64()
  Some(days * 86_400_000L + seconds.to_int64() * 1000L)
}
