///|
/// Verify RFC 3492 Punycode encode/decode vectors and IDNA toASCII/toUnicode.
test "punycode encode and decode match RFC 3492 and Node.js" {
  assert_eq(@punycode.encode("mañana"), "maana-pta")
  assert_eq(@punycode.decode("maana-pta"), "mañana")
  assert_eq(@punycode.encode("☃-⌘"), "--dqo34k")
  assert_eq(@punycode.decode("--dqo34k"), "☃-⌘")
  assert_eq(@punycode.encode("日本語"), "wgv71a119e")
  assert_eq(@punycode.decode("wgv71a119e"), "日本語")
  assert_eq(@punycode.encode("abc"), "abc-")
  assert_eq(@punycode.decode("abc-"), "abc")
  assert_eq(@punycode.encode(""), "")
  assert_eq(@punycode.decode(""), "")
}

///|
/// Verify toASCII and toUnicode handle IDN domains, CJK dots, and email local parts.
test "punycode to_ascii and to_unicode handle domains and emails" {
  assert_eq(@punycode.to_ascii("mañana.com"), "xn--maana-pta.com")
  assert_eq(@punycode.to_unicode("xn--maana-pta.com"), "mañana.com")
  assert_eq(@punycode.to_ascii("☃-⌘.com"), "xn----dqo34k.com")
  assert_eq(@punycode.to_unicode("xn----dqo34k.com"), "☃-⌘.com")
  assert_eq(@punycode.to_ascii("日本語.jp"), "xn--wgv71a119e.jp")
  assert_eq(@punycode.to_unicode("XN--WGV71A119E.jp"), "日本語.jp")
  assert_eq(@punycode.to_ascii("user@mañana.com"), "user@xn--maana-pta.com")
  assert_eq(@punycode.to_unicode("user@xn--maana-pta.com"), "user@mañana.com")
  assert_eq(@punycode.to_ascii("example.com"), "example.com")
}
