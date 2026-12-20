///|
/// Verify querystring escape/unescape match Node.js percent-encoding rules,
/// including multi-byte UTF-8, 4-byte Unicode (surrogate pairs in UTF-16),
/// and malformed percent-escapes / invalid UTF-8 byte sequences.
test "querystring escape and unescape handle ASCII, spaces, UTF-8, emoji, and broken escapes" {
  assert_eq(@querystring.escape("hello world!"), "hello%20world!")
  assert_eq(@querystring.escape("a=1&b=2"), "a%3D1%26b%3D2")
  assert_eq(@querystring.escape("日本語"), "%E6%97%A5%E6%9C%AC%E8%AA%9E")
  assert_eq(@querystring.escape("🚀"), "%F0%9F%9A%80")
  assert_eq(@querystring.unescape("hello+world%21"), "hello world!")
  assert_eq(@querystring.unescape("%E6%97%A5%E6%9C%AC%E8%AA%9E"), "日本語")
  assert_eq(@querystring.unescape("%F0%9F%9A%80"), "🚀")
  assert_eq(@querystring.unescape("bad%ZZesc"), "bad%ZZesc")
  assert_eq(@querystring.unescape("trail%2"), "trail%2")
  // Invalid UTF-8 byte sequence decodes lossily to U+FFFD
  assert_eq(@querystring.unescape("%FF"), "\u{FFFD}")
  // Raw bytes preservation for unescape_bytes
  let raw = @querystring.unescape_bytes("a+b%FF", true)
  assert_eq(raw.length(), 4)
  assert_eq(raw[0].to_int(), 0x61)
  assert_eq(raw[1].to_int(), 0x20)
  assert_eq(raw[2].to_int(), 0x62)
  assert_eq(raw[3].to_int(), 0xFF)
}

///|
/// Verify parse_pairs and stringify_pairs handle repeated keys, custom sep/eq, and max_keys.
test "querystring parse_pairs and stringify_pairs match Node.js behavior" {
  let pairs = @querystring.parse_pairs(
    "foo=bar&abc=xyz&abc=123&empty=",
    "&",
    "=",
    1000,
  )
  assert_eq(pairs, [
    ("foo", "bar"),
    ("abc", "xyz"),
    ("abc", "123"),
    ("empty", ""),
  ])

  let limited = @querystring.parse_pairs("a=1&b=2&c=3", "&", "=", 2)
  assert_eq(limited, [("a", "1"), ("b", "2")])

  let custom = @querystring.parse_pairs("k1:v1;k2:v2", ";", ":", 1000)
  assert_eq(custom, [("k1", "v1"), ("k2", "v2")])

  assert_eq(
    @querystring.stringify_pairs([("foo", "bar"), ("baz", "qux 1")], "&", "="),
    "foo=bar&baz=qux%201",
  )
}
