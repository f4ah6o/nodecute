///|
/// Verify encoding normalization matches Node.js StringDecoder aliases.
test "normalize_encoding maps Node.js aliases and rejects unknown encodings" {
  assert_eq(@string_decoder.normalize_encoding(""), "utf8")
  assert_eq(@string_decoder.normalize_encoding("utf8"), "utf8")
  assert_eq(@string_decoder.normalize_encoding("UTF-8"), "utf8")
  assert_eq(@string_decoder.normalize_encoding("ucs2"), "utf16le")
  assert_eq(@string_decoder.normalize_encoding("UCS-2"), "utf16le")
  assert_eq(@string_decoder.normalize_encoding("utf-16le"), "utf16le")
  assert_eq(@string_decoder.normalize_encoding("binary"), "latin1")
  assert_eq(@string_decoder.normalize_encoding("ASCII"), "ascii")
  assert_eq(@string_decoder.normalize_encoding("base64"), "base64")
  assert_eq(@string_decoder.normalize_encoding("base64url"), "base64url")
  assert_eq(@string_decoder.normalize_encoding("hex"), "hex")
  assert_eq(@string_decoder.normalize_encoding("shift_jis"), "")
}

///|
/// Verify UTF-8 streaming decodes 2-, 3-, and 4-byte characters split across chunks,
/// maintains upstream lastNeed/lastTotal/lastChar, and handles invalid boundaries.
test "string_decoder utf8 handles split multibyte, state fields, and invalid boundaries" {
  let dec = @string_decoder.StringDecoder::new("utf8")
  // Euro sign '€' = E2 82 AC split across 3 chunks
  assert_eq(dec.write([b'\xE2']), "")
  assert_eq(dec.last_need(), 2)
  assert_eq(dec.last_total(), 3)
  assert_eq(dec.last_char()[0], b'\xE2')
  assert_eq(dec.write([b'\x82']), "")
  assert_eq(dec.last_need(), 1)
  assert_eq(dec.last_total(), 3)
  assert_eq(dec.last_char()[1], b'\x82')
  assert_eq(dec.write([b'\xAC']), "€")
  assert_eq(dec.last_need(), 0)
  assert_eq(dec.last_total(), 0)

  // 4-byte emoji '😀' = F0 9F 98 80 split 1 byte at a time
  assert_eq(dec.write([b'\xF0']), "")
  assert_eq(dec.last_need(), 3)
  assert_eq(dec.last_total(), 4)
  assert_eq(dec.write([b'\x9F']), "")
  assert_eq(dec.last_need(), 2)
  assert_eq(dec.write([b'\x98']), "")
  assert_eq(dec.last_need(), 1)
  assert_eq(dec.write([b'\x80']), "😀")
  assert_eq(dec.last_need(), 0)

  // Invalid boundary: truncated E2 82 followed by ASCII 'A' (0x41)
  // Upstream flushes [E2, 82] as single U+FFFD and decodes 'A' cleanly.
  assert_eq(dec.write([b'\xE2', b'\x82']), "")
  assert_eq(dec.write([b'\x41']), "\u{FFFD}A")

  // Truncated 3-byte Japanese char '日' = E6 97 A5 flushed on end()
  assert_eq(dec.write([b'\xE6', b'\x97']), "")
  assert_eq(dec.end([]), "\u{FFFD}")
  assert_eq(dec.last_need(), 0)
  assert_eq(dec.last_total(), 0)
}

///|
/// Verify text(buf, offset) resets pending state before decoding slice, matching upstream.
test "string_decoder text resets pending state and slices from offset" {
  let dec = @string_decoder.StringDecoder::new("utf8")
  assert_eq(dec.write([b'\xE2']), "")
  assert_eq(dec.last_need(), 2)
  // text() discards the pending 0xE2 and decodes from offset 2 ("hi")
  assert_eq(dec.text([b'\x78', b'\x79', b'\x68', b'\x69'], 2), "hi")
  assert_eq(dec.last_need(), 0)
  assert_eq(dec.last_total(), 0)
}

///|
/// Verify UTF-16LE streaming buffers odd trailing bytes and surrogate pairs.
test "string_decoder utf16le handles odd bytes, surrogate pairs, and state fields" {
  let dec = @string_decoder.StringDecoder::new("utf16le")
  // 'A' = 0x41 0x00 split across chunks
  assert_eq(dec.write([b'\x41']), "")
  assert_eq(dec.last_need(), 1)
  assert_eq(dec.last_total(), 2)
  assert_eq(dec.write([b'\x00']), "A")
  assert_eq(dec.last_need(), 0)

  // '日' (U+65E5) = E5 65 split across chunks
  assert_eq(dec.write([b'\xE5']), "")
  assert_eq(dec.write([b'\x65']), "日")

  // '😀' (U+1F600) = D83D DE00 in UTF-16LE: 3D D8 00 DE
  let hi = dec.write([b'\x3D', b'\xD8'])
  assert_eq(hi, "")
  assert_eq(dec.last_need(), 2)
  assert_eq(dec.last_total(), 4)
  let lo = dec.write([b'\x00', b'\xDE'])
  assert_eq(lo, "😀")
  assert_eq(dec.last_need(), 0)

  // Trailing single byte is truncated on end() matching Node.js
  assert_eq(dec.end([b'\x61']), "")
}

///|
/// Verify Base64, Base64URL, Latin1, ASCII, and Hex streaming behavior.
test "string_decoder base64, base64url, latin1, ascii, and hex match Node.js" {
  let b64 = @string_decoder.StringDecoder::new("base64")
  assert_eq(b64.write([b'\x61']), "")
  assert_eq(b64.last_need(), 2)
  assert_eq(b64.last_total(), 3)
  assert_eq(b64.write([b'\x62']), "")
  assert_eq(b64.last_need(), 1)
  assert_eq(b64.write([b'\x63']), "YWJj")
  assert_eq(b64.write([b'\x64']), "")
  assert_eq(b64.end([]), "ZA==")

  let b64u = @string_decoder.StringDecoder::new("base64url")
  assert_eq(b64u.write([b'\xFB', b'\xFF']), "")
  assert_eq(b64u.end([]), "-_8")

  let asc = @string_decoder.StringDecoder::new("ascii")
  assert_eq(asc.write([b'\xC1', b'\x42']), "AB")

  let lat = @string_decoder.StringDecoder::new("latin1")
  assert_eq(lat.write([b'\xE9']), "é")

  let hx = @string_decoder.StringDecoder::new("hex")
  assert_eq(hx.write([b'\x0F', b'\xAB']), "0fab")
}
