///|
/// Verify querystring escape/unescape match Node.js percent-encoding rules,
/// including multi-byte UTF-8, 4-byte Unicode (surrogate pairs in UTF-16),
/// WHATWG maximal-subpart invalid UTF-8 fallback, and lone surrogate detection.
test "querystring escape and unescape handle ASCII, spaces, UTF-8, emoji, and broken escapes" {
  assert_eq(@querystring.escape("hello world!"), "hello%20world!")
  assert_eq(@querystring.escape("a=1&b=2"), "a%3D1%26b%3D2")
  assert_eq(@querystring.escape("日本語"), "%E6%97%A5%E6%9C%AC%E8%AA%9E")
  assert_eq(@querystring.escape("🚀"), "%F0%9F%9A%80")
  assert_false(@querystring.has_lone_surrogate("hello 🚀 日本語"))
  assert_eq(@querystring.unescape("hello+world%21"), "hello world!")
  assert_eq(@querystring.unescape("%E6%97%A5%E6%9C%AC%E8%AA%9E"), "日本語")
  assert_eq(@querystring.unescape("%F0%9F%9A%80"), "🚀")
  assert_eq(@querystring.unescape("bad%ZZesc"), "bad%ZZesc")
  assert_eq(@querystring.unescape("trail%2"), "trail%2")
  // qsUnescape leaves '+' untouched when decodeURIComponent succeeds
  assert_eq(@querystring.unescape_js("a+b%20c", true), "a+b c")
  // qsUnescape falls back to unescapeBuffer when percent-encoding is malformed
  assert_eq(@querystring.unescape_js("a+b%ZZ", true), "a b%ZZ")
  assert_eq(@querystring.unescape_js("a+b%ZZ", false), "a+b%ZZ")
  // WHATWG maximal subpart: E2 82 41 => single U+FFFD + 'A' (not two U+FFFD)
  assert_eq(@querystring.unescape("%E2%82%41"), "\u{FFFD}A")
  // WHATWG maximal subpart: F0 9F 98 41 => single U+FFFD + 'A'
  assert_eq(@querystring.unescape("%F0%9F%98%41"), "\u{FFFD}A")
  // Invalid UTF-8 single byte decodes lossily to U+FFFD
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
/// Verify parse_pairs handles repeated keys, surrogate-pair separators,
/// empty segments counting toward maxKeys, unlimited maxKeys <= 0, and O(N) scaling.
test "querystring parse_pairs handles Unicode separators, maxKeys, and large inputs" {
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

  // Empty segments between separators count toward maxKeys (matching Node.js)
  let empty_limited = @querystring.parse_pairs("&&a=1&b=2", "&", "=", 3)
  assert_eq(empty_limited, [("a", "1")])
  let all_empty_limited = @querystring.parse_pairs("&&&a=1", "&", "=", 2)
  assert_eq(all_empty_limited, [])

  // max_keys <= 0 means unlimited
  let unlimited = @querystring.parse_pairs("a=1&b=2&c=3", "&", "=", 0)
  assert_eq(unlimited, [("a", "1"), ("b", "2"), ("c", "3")])

  // Surrogate-pair emoji separators & values
  let emoji_pairs = @querystring.parse_pairs(
    "k1🎯v1🚀k2🎯日本語🚀emoji🎯🎉",
    "🚀",
    "🎯",
    1000,
  )
  assert_eq(emoji_pairs, [
    ("k1", "v1"),
    ("k2", "日本語"),
    ("emoji", "🎉"),
  ])

  let custom = @querystring.parse_pairs("k1:v1;k2:v2", ";", ":", 1000)
  assert_eq(custom, [("k1", "v1"), ("k2", "v2")])

  // O(N) scaling sanity: 2000 pairs
  let big_buf = StringBuilder()
  for i = 0; i < 2000; i = i + 1 {
    if i > 0 {
      big_buf.write_char('&')
    }
    big_buf.write_string("k")
    big_buf.write_string(i.to_string())
    big_buf.write_string("=v")
    big_buf.write_string(i.to_string())
  }
  let big_pairs = @querystring.parse_pairs(big_buf.to_string(), "&", "=", 0)
  assert_eq(big_pairs.length(), 2000)
  assert_eq(big_pairs[0], ("k0", "v0"))
  assert_eq(big_pairs[1999], ("k1999", "v1999"))

  assert_eq(
    @querystring.stringify_pairs([("foo", "bar"), ("baz", "qux 1")], "&", "="),
    "foo=bar&baz=qux%201",
  )
}
