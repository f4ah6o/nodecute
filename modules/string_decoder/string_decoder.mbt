///|
/// Pure MoonBit implementation of Node.js `node:string_decoder`.
/// Mirrors upstream `src/string_decoder.cc` + `lib/string_decoder.js` state
/// layout (`[incomplete0..3, missingBytes, bufferedBytes, encodingId]`) and
/// operates directly on `FixedArray[Byte]` / `Bytes` (`Uint8Array` under
/// `--target js`) with zero Hex/JSON conversion overhead.

let k_missing_bytes : Int = 4

///|
let k_buffered_bytes : Int = 5

///|
let k_encoding_field : Int = 6

///|
let k_state_size : Int = 7

///|
let k_enc_utf8 : Int = 0

///|
let k_enc_utf16le : Int = 1

///|
let k_enc_base64 : Int = 2

///|
let k_enc_base64url : Int = 3

///|
let k_enc_latin1 : Int = 4

///|
let k_enc_ascii : Int = 5

///|
let k_enc_hex : Int = 6

///|
fn ascii_lower(s : String) -> String {
  let buf = StringBuilder()
  for c in s {
    let cp = c.to_int()
    if cp >= 0x41 && cp <= 0x5A {
      buf.write_char(Int::unsafe_to_char(cp + 32))
    } else {
      buf.write_char(c)
    }
  }
  buf.to_string()
}

///|
/// Normalize a Node.js encoding alias to its canonical StringDecoder name.
/// Returns `""` for unknown encodings so the JS adapter throws ERR_UNKNOWN_ENCODING.
#export_name("normalizeEncoding")
pub fn normalize_encoding(encoding : String) -> String {
  let lower = ascii_lower(encoding)
  match lower {
    "" | "utf8" | "utf-8" => "utf8"
    "ucs2" | "ucs-2" | "utf16le" | "utf-16le" => "utf16le"
    "latin1" | "binary" => "latin1"
    "ascii" => "ascii"
    "base64" => "base64"
    "base64url" => "base64url"
    "hex" => "hex"
    _ => ""
  }
}

///|
/// Map a normalized encoding name to its numeric state field ID.
#export_name("encodingId")
pub fn encoding_id(norm : String) -> Int {
  match norm {
    "utf8" => k_enc_utf8
    "utf16le" => k_enc_utf16le
    "base64" => k_enc_base64
    "base64url" => k_enc_base64url
    "latin1" => k_enc_latin1
    "ascii" => k_enc_ascii
    "hex" => k_enc_hex
    _ => -1
  }
}

///|
fn is_utf8_cont(b : Int) -> Bool {
  b >= 0x80 && b <= 0xBF
}

///|
fn hex_nibble(n : Int) -> Char {
  if n < 10 {
    Int::unsafe_to_char(0x30 + n)
  } else {
    Int::unsafe_to_char(0x61 + (n - 10))
  }
}

///|
fn base64_char(idx : Int, is_url : Bool) -> Char {
  if idx < 26 {
    Int::unsafe_to_char(0x41 + idx)
  } else if idx < 52 {
    Int::unsafe_to_char(0x61 + (idx - 26))
  } else if idx < 62 {
    Int::unsafe_to_char(0x30 + (idx - 52))
  } else if idx == 62 {
    if is_url { '-' } else { '+' }
  } else {
    if is_url { '_' } else { '/' }
  }
}

///|
/// WHATWG maximal-subpart UTF-8 decoder over a byte slice `(start, len)`.
/// Matches V8's `v8::String::NewFromUtf8` / `simdutf` U+FFFD replacement rules.
fn decode_utf8_slice(
  get_byte : (Int) -> Int,
  start : Int,
  len : Int,
) -> String {
  let buf = StringBuilder()
  let replacement = Int::unsafe_to_char(0xFFFD)
  let end = start + len
  let mut i = start
  while i < end {
    let b0 = get_byte(i)
    if b0 < 0x80 {
      buf.write_char(Int::unsafe_to_char(b0))
      i += 1
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 < end {
        let b1 = get_byte(i + 1)
        if is_utf8_cont(b1) {
          let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
          buf.write_char(Int::unsafe_to_char(cp))
          i += 2
          continue
        }
      }
      buf.write_char(replacement)
      i += 1
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      let lo1 = if b0 == 0xE0 { 0xA0 } else { 0x80 }
      let hi1 = if b0 == 0xED { 0x9F } else { 0xBF }
      if i + 1 < end {
        let b1 = get_byte(i + 1)
        if b1 >= lo1 && b1 <= hi1 {
          if i + 2 < end {
            let b2 = get_byte(i + 2)
            if is_utf8_cont(b2) {
              let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
              buf.write_char(Int::unsafe_to_char(cp))
              i += 3
              continue
            }
          }
          buf.write_char(replacement)
          i += 2
          continue
        }
      }
      buf.write_char(replacement)
      i += 1
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      let lo1 = if b0 == 0xF0 { 0x90 } else { 0x80 }
      let hi1 = if b0 == 0xF4 { 0x8F } else { 0xBF }
      if i + 1 < end {
        let b1 = get_byte(i + 1)
        if b1 >= lo1 && b1 <= hi1 {
          if i + 2 < end {
            let b2 = get_byte(i + 2)
            if is_utf8_cont(b2) {
              if i + 3 < end {
                let b3 = get_byte(i + 3)
                if is_utf8_cont(b3) {
                  let cp = ((b0 & 0x07) << 18) |
                    ((b1 & 0x3F) << 12) |
                    ((b2 & 0x3F) << 6) |
                    (b3 & 0x3F)
                  buf.write_char(Int::unsafe_to_char(cp))
                  i += 4
                  continue
                }
              }
              buf.write_char(replacement)
              i += 3
              continue
            }
          }
          buf.write_char(replacement)
          i += 2
          continue
        }
      }
      buf.write_char(replacement)
      i += 1
    } else {
      buf.write_char(replacement)
      i += 1
    }
  }
  buf.to_string()
}

///|
fn decode_utf16le_slice(
  get_byte : (Int) -> Int,
  start : Int,
  len : Int,
) -> String {
  let buf = StringBuilder()
  let end = start + len
  let mut i = start
  while i + 1 < end {
    let cu = get_byte(i) | (get_byte(i + 1) << 8)
    if cu >= 0xD800 && cu <= 0xDBFF && i + 3 < end {
      let cu2 = get_byte(i + 2) | (get_byte(i + 3) << 8)
      if cu2 >= 0xDC00 && cu2 <= 0xDFFF {
        let cp = 0x10000 + ((cu - 0xD800) << 10) + (cu2 - 0xDC00)
        buf.write_char(Int::unsafe_to_char(cp))
        i += 4
        continue
      }
    }
    buf.write_char(Int::unsafe_to_char(cu))
    i += 2
  }
  buf.to_string()
}

///|
fn decode_base64_slice(
  get_byte : (Int) -> Int,
  start : Int,
  len : Int,
  is_url : Bool,
) -> String {
  let buf = StringBuilder()
  let full = len / 3 * 3
  let mut i = start
  let full_end = start + full
  while i < full_end {
    let v = (get_byte(i) << 16) | (get_byte(i + 1) << 8) | get_byte(i + 2)
    buf.write_char(base64_char((v >> 18) & 0x3F, is_url))
    buf.write_char(base64_char((v >> 12) & 0x3F, is_url))
    buf.write_char(base64_char((v >> 6) & 0x3F, is_url))
    buf.write_char(base64_char(v & 0x3F, is_url))
    i += 3
  }
  let rem = len - full
  if rem == 1 {
    let b0 = get_byte(full_end)
    buf.write_char(base64_char(b0 >> 2, is_url))
    buf.write_char(base64_char((b0 & 0x03) << 4, is_url))
    if !is_url {
      buf.write_char('=')
      buf.write_char('=')
    }
  } else if rem == 2 {
    let b0 = get_byte(full_end)
    let b1 = get_byte(full_end + 1)
    buf.write_char(base64_char(b0 >> 2, is_url))
    buf.write_char(base64_char(((b0 & 0x03) << 4) | (b1 >> 4), is_url))
    buf.write_char(base64_char((b1 & 0x0F) << 2, is_url))
    if !is_url {
      buf.write_char('=')
    }
  }
  buf.to_string()
}

///|
fn decode_latin1_slice(
  get_byte : (Int) -> Int,
  start : Int,
  len : Int,
) -> String {
  let buf = StringBuilder()
  for i = start; i < start + len; i = i + 1 {
    buf.write_char(Int::unsafe_to_char(get_byte(i)))
  }
  buf.to_string()
}

///|
fn decode_ascii_slice(
  get_byte : (Int) -> Int,
  start : Int,
  len : Int,
) -> String {
  let buf = StringBuilder()
  for i = start; i < start + len; i = i + 1 {
    buf.write_char(Int::unsafe_to_char(get_byte(i) & 0x7F))
  }
  buf.to_string()
}

///|
fn decode_hex_slice(
  get_byte : (Int) -> Int,
  start : Int,
  len : Int,
) -> String {
  let buf = StringBuilder()
  for i = start; i < start + len; i = i + 1 {
    let v = get_byte(i)
    buf.write_char(hex_nibble((v >> 4) & 0x0F))
    buf.write_char(hex_nibble(v & 0x0F))
  }
  buf.to_string()
}

///|
fn make_string_slice(
  enc : Int,
  get_byte : (Int) -> Int,
  start : Int,
  len : Int,
) -> String {
  if len <= 0 {
    return ""
  }
  if enc == k_enc_utf8 {
    decode_utf8_slice(get_byte, start, len)
  } else if enc == k_enc_utf16le {
    decode_utf16le_slice(get_byte, start, len)
  } else if enc == k_enc_base64 {
    decode_base64_slice(get_byte, start, len, false)
  } else if enc == k_enc_base64url {
    decode_base64_slice(get_byte, start, len, true)
  } else if enc == k_enc_latin1 {
    decode_latin1_slice(get_byte, start, len)
  } else if enc == k_enc_ascii {
    decode_ascii_slice(get_byte, start, len)
  } else if enc == k_enc_hex {
    decode_hex_slice(get_byte, start, len)
  } else {
    decode_utf8_slice(get_byte, start, len)
  }
}

///|
/// Direct-byte streaming decode matching upstream `StringDecoder::DecodeData`
/// (`src/string_decoder.cc`). Mutates `state` in place (bytes `0..3` =
/// `lastChar`, byte `4` = `lastNeed`, byte `5` = `bufferedBytes`, byte `6` =
/// `encodingId`).
#export_name("decodeBytes")
pub fn decode_bytes(state : FixedArray[Byte], chunk : Bytes) -> String {
  let enc = state[k_encoding_field].to_int()
  let mut nread = chunk.length()
  if nread == 0 {
    return ""
  }
  if enc == k_enc_latin1 || enc == k_enc_ascii || enc == k_enc_hex {
    return make_string_slice(enc, fn(idx) { chunk[idx].to_int() }, 0, nread)
  }

  let mut offset = 0
  let mut missing = state[k_missing_bytes].to_int()
  let mut buffered = state[k_buffered_bytes].to_int()
  let mut prepend = ""

  if missing > 0 {
    if enc == k_enc_utf8 {
      // Align with upstream src/string_decoder.cc lines 80-93:
      // if a non-continuation byte arrives before missing_bytes completes,
      // flush the incomplete buffer as-is and treat the unexpected byte as
      // the start of a new sequence.
      let limit = if nread < missing { nread } else { missing }
      for i = 0; i < limit; i = i + 1 {
        if (chunk[offset + i].to_int() & 0xC0) != 0x80 {
          for j = 0; j < i; j = j + 1 {
            state[buffered + j] = chunk[offset + j]
          }
          buffered += i
          missing = 0
          offset += i
          nread -= i
          break
        }
      }
    }

    let found = if nread < missing { nread } else { missing }
    for j = 0; j < found; j = j + 1 {
      state[buffered + j] = chunk[offset + j]
    }
    offset += found
    nread -= found
    missing -= found
    buffered += found

    if missing == 0 {
      prepend = make_string_slice(
        enc,
        fn(idx) { state[idx].to_int() },
        0,
        buffered,
      )
      buffered = 0
    }
  }

  if nread == 0 {
    state[k_missing_bytes] = missing.to_byte()
    state[k_buffered_bytes] = buffered.to_byte()
    return prepend
  }

  // No pending character left; inspect trailing bytes of the remaining chunk.
  if enc == k_enc_utf8 && (chunk[offset + nread - 1].to_int() & 0x80) != 0 {
    // Exact port of upstream src/string_decoder.cc lines 140-184.
    let mut i = offset + nread - 1
    while true {
      buffered += 1
      let b = chunk[i].to_int()
      if (b & 0xC0) == 0x80 {
        if buffered >= 4 || i == offset {
          buffered = 0
          break
        }
      } else {
        if (b & 0xE0) == 0xC0 {
          missing = 2
        } else if (b & 0xF0) == 0xE0 {
          missing = 3
        } else if (b & 0xF8) == 0xF0 {
          missing = 4
        } else {
          buffered = 0
          break
        }
        if buffered >= missing {
          missing = 0
          buffered = 0
        }
        missing -= buffered
        break
      }
      i -= 1
    }
  } else if enc == k_enc_utf16le {
    if nread % 2 == 1 {
      buffered = 1
      missing = 1
    } else if (chunk[offset + nread - 1].to_int() & 0xFC) == 0xD8 {
      buffered = 2
      missing = 2
    }
  } else if enc == k_enc_base64 || enc == k_enc_base64url {
    buffered = nread % 3
    if buffered > 0 {
      missing = 3 - buffered
    }
  }

  if buffered > 0 {
    nread -= buffered
    for j = 0; j < buffered; j = j + 1 {
      state[j] = chunk[offset + nread + j]
    }
  }

  state[k_missing_bytes] = missing.to_byte()
  state[k_buffered_bytes] = buffered.to_byte()

  let body = if nread > 0 {
    make_string_slice(enc, fn(idx) { chunk[idx].to_int() }, offset, nread)
  } else {
    ""
  }
  if prepend.length() == 0 {
    body
  } else if body.length() == 0 {
    prepend
  } else {
    prepend + body
  }
}

///|
/// Direct-byte flush matching upstream `StringDecoder::FlushData`
/// (`src/string_decoder.cc`).
#export_name("flushBytes")
pub fn flush_bytes(state : FixedArray[Byte]) -> String {
  let enc = state[k_encoding_field].to_int()
  let mut missing = state[k_missing_bytes].to_int()
  let mut buffered = state[k_buffered_bytes].to_int()
  if enc == k_enc_utf16le && buffered % 2 == 1 {
    missing -= 1
    buffered -= 1
  }
  if buffered == 0 {
    state[k_missing_bytes] = missing.to_byte()
    state[k_buffered_bytes] = 0
    return ""
  }
  let ret = make_string_slice(enc, fn(idx) { state[idx].to_int() }, 0, buffered)
  state[k_missing_bytes] = 0
  state[k_buffered_bytes] = 0
  ret
}

///|
/// Stateful Pure MoonBit `StringDecoder` for native and JS package consumers.
pub struct StringDecoder {
  encoding : String
  state : FixedArray[Byte]
}

///|
pub fn StringDecoder::new(encoding : String) -> StringDecoder {
  let norm = normalize_encoding(encoding)
  let effective = if norm == "" { "utf8" } else { norm }
  let state : FixedArray[Byte] = FixedArray::make(k_state_size, b'\x00')
  state[k_encoding_field] = encoding_id(effective).to_byte()
  { encoding: effective, state }
}

///|
pub fn StringDecoder::write(self : StringDecoder, chunk : Array[Byte]) -> String {
  decode_bytes(self.state, Bytes::from_array(chunk))
}

///|
pub fn StringDecoder::end(self : StringDecoder, chunk : Array[Byte]) -> String {
  let ret = if chunk.length() > 0 { self.write(chunk) } else { "" }
  if self.state[k_buffered_bytes].to_int() > 0 {
    ret + flush_bytes(self.state)
  } else {
    ret
  }
}

///|
/// Mirrors upstream `StringDecoder.prototype.text(buf, offset)`: resets pending
/// state (`lastNeed = 0`, `bufferedBytes = 0`) and decodes `chunk[offset..]`.
pub fn StringDecoder::text(
  self : StringDecoder,
  chunk : Array[Byte],
  offset : Int,
) -> String {
  self.state[k_missing_bytes] = 0
  self.state[k_buffered_bytes] = 0
  let start = if offset < 0 { 0 } else if offset > chunk.length() { chunk.length() } else { offset }
  let sliced : Array[Byte] = []
  for i = start; i < chunk.length(); i = i + 1 {
    sliced.push(chunk[i])
  }
  self.write(sliced)
}

///|
pub fn StringDecoder::last_need(self : StringDecoder) -> Int {
  self.state[k_missing_bytes].to_int()
}

///|
pub fn StringDecoder::last_total(self : StringDecoder) -> Int {
  self.state[k_buffered_bytes].to_int() + self.state[k_missing_bytes].to_int()
}

///|
pub fn StringDecoder::last_char(self : StringDecoder) -> Array[Byte] {
  [self.state[0], self.state[1], self.state[2], self.state[3]]
}
