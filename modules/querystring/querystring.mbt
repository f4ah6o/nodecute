///|
/// Pure MoonBit implementation of Node.js `node:querystring`.
/// Implements percent-encoding/decoding, `+` space handling, custom separators
/// (including multi-code-unit / surrogate-pair Unicode separators), `maxKeys`
/// limits, WHATWG maximal-subpart UTF-8 fallback, and O(N) single-pass parsing
/// without relying on JS Web globals (`TextEncoder` / `TextDecoder`), so it is
/// safe during Node.js early bootstrap.

fn is_no_escape(b : Int) -> Bool {
  // Matches Node.js querystring.escape noEscape table:
  // A-Z, a-z, 0-9, ! ' ( ) * - . _ ~
  (b >= 0x41 && b <= 0x5A) ||
  (b >= 0x61 && b <= 0x7A) ||
  (b >= 0x30 && b <= 0x39) ||
  b == 0x21 ||
  b == 0x27 ||
  b == 0x28 ||
  b == 0x29 ||
  b == 0x2A ||
  b == 0x2D ||
  b == 0x2E ||
  b == 0x5F ||
  b == 0x7E
}

///|
fn hex_char(n : Int) -> Char {
  if n < 10 {
    Int::unsafe_to_char(0x30 + n)
  } else {
    Int::unsafe_to_char(0x41 + (n - 10))
  }
}

///|
fn hex_val(b : Int) -> Int {
  if b >= 0x30 && b <= 0x39 {
    b - 0x30
  } else if b >= 0x41 && b <= 0x46 {
    b - 0x41 + 10
  } else if b >= 0x61 && b <= 0x66 {
    b - 0x61 + 10
  } else {
    -1
  }
}

///|
fn is_utf8_cont(b : Int) -> Bool {
  b >= 0x80 && b <= 0xBF
}

///|
/// Check whether a UTF-16 string contains a lone surrogate (`0xD800..0xDFFF`).
/// Node.js `querystring.escape` throws `ERR_INVALID_URI` on lone surrogates.
#export_name("hasLoneSurrogate")
pub fn has_lone_surrogate(str : String) -> Bool {
  let len = str.length()
  let mut i = 0
  while i < len {
    let cu = str[i].to_int()
    if cu >= 0xD800 && cu <= 0xDBFF {
      if i + 1 < len {
        let lo = str[i + 1].to_int()
        if lo >= 0xDC00 && lo <= 0xDFFF {
          i += 2
          continue
        }
      }
      return true
    } else if cu >= 0xDC00 && cu <= 0xDFFF {
      return true
    }
    i += 1
  }
  false
}

///|
fn write_percent_byte(buf : StringBuilder, b : Int) -> Unit {
  buf.write_char('%')
  buf.write_char(hex_char((b >> 4) & 0x0F))
  buf.write_char(hex_char(b & 0x0F))
}

///|
/// Pure MoonBit UTF-8 encoder operating on UTF-16 code units (avoids
/// `moonbitlang/core/encoding/utf8` which emits top-level `new TextEncoder()`).
fn utf8_encode(str : String) -> Array[Int] {
  let out : Array[Int] = []
  let len = str.length()
  let mut i = 0
  while i < len {
    let cu = str[i].to_int()
    if cu < 0x80 {
      out.push(cu)
      i += 1
    } else if cu < 0x800 {
      out.push(0xC0 | (cu >> 6))
      out.push(0x80 | (cu & 0x3F))
      i += 1
    } else if cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len {
      let lo = str[i + 1].to_int()
      if lo >= 0xDC00 && lo <= 0xDFFF {
        let cp = 0x10000 + ((cu - 0xD800) << 10) + (lo - 0xDC00)
        out.push(0xF0 | (cp >> 18))
        out.push(0x80 | ((cp >> 12) & 0x3F))
        out.push(0x80 | ((cp >> 6) & 0x3F))
        out.push(0x80 | (cp & 0x3F))
        i += 2
      } else {
        // Lone high surrogate -> U+FFFD
        out.push(0xEF)
        out.push(0xBF)
        out.push(0xBD)
        i += 1
      }
    } else if cu >= 0xD800 && cu <= 0xDFFF {
      // Lone surrogate -> U+FFFD
      out.push(0xEF)
      out.push(0xBF)
      out.push(0xBD)
      i += 1
    } else {
      out.push(0xE0 | (cu >> 12))
      out.push(0x80 | ((cu >> 6) & 0x3F))
      out.push(0x80 | (cu & 0x3F))
      i += 1
    }
  }
  out
}

///|
/// Pure MoonBit WHATWG / RFC 3629 lossy UTF-8 decoder with maximal-subpart
/// replacement semantics (matches V8 / Node.js `Buffer.toString('utf8')`).
fn utf8_decode_lossy(bytes : Array[Int]) -> String {
  let buf = StringBuilder()
  let replacement = Int::unsafe_to_char(0xFFFD)
  let len = bytes.length()
  let mut i = 0
  while i < len {
    let b0 = bytes[i] & 0xFF
    if b0 < 0x80 {
      buf.write_char(Int::unsafe_to_char(b0))
      i += 1
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 < len {
        let b1 = bytes[i + 1] & 0xFF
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
      if i + 1 < len {
        let b1 = bytes[i + 1] & 0xFF
        if b1 >= lo1 && b1 <= hi1 {
          if i + 2 < len {
            let b2 = bytes[i + 2] & 0xFF
            if is_utf8_cont(b2) {
              let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
              buf.write_char(Int::unsafe_to_char(cp))
              i += 3
              continue
            }
          }
          // Maximal subpart: consume valid 2-byte prefix [b0, b1] as one U+FFFD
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
      if i + 1 < len {
        let b1 = bytes[i + 1] & 0xFF
        if b1 >= lo1 && b1 <= hi1 {
          if i + 2 < len {
            let b2 = bytes[i + 2] & 0xFF
            if is_utf8_cont(b2) {
              if i + 3 < len {
                let b3 = bytes[i + 3] & 0xFF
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
              // Maximal subpart: consume [b0, b1, b2] as one U+FFFD
              buf.write_char(replacement)
              i += 3
              continue
            }
          }
          // Maximal subpart: consume [b0, b1] as one U+FFFD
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
/// Percent-encode a string using Node.js `querystring.escape` rules (UTF-8)
/// in a single O(N) pass over UTF-16 code units.
#export_name("escape")
pub fn escape(str : String) -> String {
  let buf = StringBuilder()
  let len = str.length()
  let mut i = 0
  while i < len {
    let cu = str[i].to_int()
    if cu < 0x80 {
      if is_no_escape(cu) {
        buf.write_char(Int::unsafe_to_char(cu))
      } else {
        write_percent_byte(buf, cu)
      }
      i += 1
    } else if cu < 0x800 {
      write_percent_byte(buf, 0xC0 | (cu >> 6))
      write_percent_byte(buf, 0x80 | (cu & 0x3F))
      i += 1
    } else if cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len {
      let lo = str[i + 1].to_int()
      if lo >= 0xDC00 && lo <= 0xDFFF {
        let cp = 0x10000 + ((cu - 0xD800) << 10) + (lo - 0xDC00)
        write_percent_byte(buf, 0xF0 | (cp >> 18))
        write_percent_byte(buf, 0x80 | ((cp >> 12) & 0x3F))
        write_percent_byte(buf, 0x80 | ((cp >> 6) & 0x3F))
        write_percent_byte(buf, 0x80 | (cp & 0x3F))
        i += 2
      } else {
        write_percent_byte(buf, 0xEF)
        write_percent_byte(buf, 0xBF)
        write_percent_byte(buf, 0xBD)
        i += 1
      }
    } else if cu >= 0xD800 && cu <= 0xDFFF {
      write_percent_byte(buf, 0xEF)
      write_percent_byte(buf, 0xBF)
      write_percent_byte(buf, 0xBD)
      i += 1
    } else {
      write_percent_byte(buf, 0xE0 | (cu >> 12))
      write_percent_byte(buf, 0x80 | ((cu >> 6) & 0x3F))
      write_percent_byte(buf, 0x80 | (cu & 0x3F))
      i += 1
    }
  }
  buf.to_string()
}

///|
fn read_percent_byte(str : String, pos : Int) -> Int {
  if pos + 2 >= str.length() || str[pos].to_int() != 0x25 {
    return -1
  }
  let hi = hex_val(str[pos + 1].to_int())
  let lo = hex_val(str[pos + 2].to_int())
  if hi < 0 || lo < 0 {
    return -1
  }
  (hi << 4) | lo
}

///|
/// Strict ECMAScript `decodeURIComponent` equivalent in Pure MoonBit.
/// Returns `None` on malformed `%` escapes or invalid UTF-8 byte sequences so
/// `unescape_js` falls back to `unescapeBuffer` just like Node.js `qsUnescape`.
fn try_decode_uri_component(str : String) -> String? {
  let len = str.length()
  let mut has_percent = false
  for i = 0; i < len; i = i + 1 {
    if str[i].to_int() == 0x25 {
      has_percent = true
      break
    }
  }
  if !has_percent {
    return Some(str)
  }

  let buf = StringBuilder()
  let mut i = 0
  while i < len {
    let cu = str[i].to_int()
    if cu != 0x25 {
      if cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len {
        let lo = str[i + 1].to_int()
        if lo >= 0xDC00 && lo <= 0xDFFF {
          let cp = 0x10000 + ((cu - 0xD800) << 10) + (lo - 0xDC00)
          buf.write_char(Int::unsafe_to_char(cp))
          i += 2
          continue
        }
      }
      buf.write_char(Int::unsafe_to_char(cu))
      i += 1
      continue
    }

    let b0 = read_percent_byte(str, i)
    if b0 < 0 {
      return None
    }
    if b0 < 0x80 {
      buf.write_char(Int::unsafe_to_char(b0))
      i += 3
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      let b1 = read_percent_byte(str, i + 3)
      if b1 < 0 || !is_utf8_cont(b1) {
        return None
      }
      let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
      buf.write_char(Int::unsafe_to_char(cp))
      i += 6
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      let b1 = read_percent_byte(str, i + 3)
      let b2 = read_percent_byte(str, i + 6)
      let lo1 = if b0 == 0xE0 { 0xA0 } else { 0x80 }
      let hi1 = if b0 == 0xED { 0x9F } else { 0xBF }
      if b1 < lo1 || b1 > hi1 || b2 < 0 || !is_utf8_cont(b2) {
        return None
      }
      let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
      buf.write_char(Int::unsafe_to_char(cp))
      i += 9
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      let b1 = read_percent_byte(str, i + 3)
      let b2 = read_percent_byte(str, i + 6)
      let b3 = read_percent_byte(str, i + 9)
      let lo1 = if b0 == 0xF0 { 0x90 } else { 0x80 }
      let hi1 = if b0 == 0xF4 { 0x8F } else { 0xBF }
      if b1 < lo1 ||
        b1 > hi1 ||
        b2 < 0 ||
        !is_utf8_cont(b2) ||
        b3 < 0 ||
        !is_utf8_cont(b3) {
        return None
      }
      let cp = ((b0 & 0x07) << 18) |
        ((b1 & 0x3F) << 12) |
        ((b2 & 0x3F) << 6) |
        (b3 & 0x3F)
      buf.write_char(Int::unsafe_to_char(cp))
      i += 12
    } else {
      return None
    }
  }
  Some(buf.to_string())
}

///|
/// Node.js `querystring.unescapeBuffer(s, decodeSpaces)` operates on UTF-16
/// code units, decoding `%XX` hex pairs and `+` (when `decodeSpaces`) and
/// storing each literal code unit truncated to its low 8 bits (`c & 0xFF`).
fn unescape_buffer_units(str : String, decode_spaces : Bool) -> Array[Int] {
  let len = str.length()
  let out : Array[Int] = []
  let mut i = 0
  while i < len {
    let c = str[i].to_int()
    if decode_spaces && c == 0x2B {
      out.push(0x20)
      i += 1
    } else if c == 0x25 && i + 2 < len {
      let hi = hex_val(str[i + 1].to_int())
      let lo = hex_val(str[i + 2].to_int())
      if hi >= 0 && lo >= 0 {
        out.push((hi << 4) | lo)
        i += 3
      } else {
        out.push(c & 0xFF)
        i += 1
      }
    } else {
      out.push(c & 0xFF)
      i += 1
    }
  }
  out
}

///|
fn unescape_bytes_int(str : String, decode_spaces : Bool) -> Array[Int] {
  let raw = utf8_encode(str)
  let len = raw.length()
  let out : Array[Int] = []
  let mut i = 0
  while i < len {
    let b = raw[i]
    if decode_spaces && b == 0x2B {
      out.push(0x20)
      i += 1
    } else if b == 0x25 && i + 2 < len {
      let hi = hex_val(raw[i + 1])
      let lo = hex_val(raw[i + 2])
      if hi >= 0 && lo >= 0 {
        out.push((hi << 4) | lo)
        i += 3
      } else {
        out.push(b)
        i += 1
      }
    } else {
      out.push(b)
      i += 1
    }
  }
  out
}

///|
/// Decode a percent-encoded string (treating `+` as space) into raw bytes.
pub fn unescape_bytes(str : String, decode_spaces : Bool) -> Bytes {
  let ints = unescape_bytes_int(str, decode_spaces)
  let out : Array[Byte] = []
  for b in ints {
    out.push(b.to_byte())
  }
  Bytes::from_array(out)
}

///|
/// JS interop export returning raw decoded byte values (`0..255`) matching
/// Node.js `querystring.unescapeBuffer`.
#export_name("unescapeBytes")
pub fn unescape_bytes_js(str : String, decode_spaces : Bool) -> FixedArray[Int] {
  FixedArray::from_array(unescape_buffer_units(str, decode_spaces))
}

///|
/// JS interop export matching Node.js `querystring.unescape(s, decodeSpaces)`:
/// tries strict `decodeURIComponent(s)` first (leaving `+` untouched if valid),
/// and falls back to `unescapeBuffer(s, decodeSpaces).toString('utf8')` on error.
#export_name("unescape")
pub fn unescape_js(str : String, decode_spaces : Bool) -> String {
  match try_decode_uri_component(str) {
    Some(decoded) => decoded
    None => utf8_decode_lossy(unescape_buffer_units(str, decode_spaces))
  }
}

///|
/// Decode a query-string component (converting `+` to `' '` before decoding,
/// matching how `querystring.parse` decodes keys and values).
pub fn unescape(str : String) -> String {
  let len = str.length()
  let mut has_plus = false
  for i = 0; i < len; i = i + 1 {
    if str[i].to_int() == 0x2B {
      has_plus = true
      break
    }
  }
  let normalized = if has_plus {
    let buf = StringBuilder()
    let mut i = 0
    while i < len {
      let cu = str[i].to_int()
      if cu == 0x2B {
        buf.write_char(' ')
        i += 1
      } else if cu >= 0xD800 && cu <= 0xDBFF && i + 1 < len {
        let lo = str[i + 1].to_int()
        if lo >= 0xDC00 && lo <= 0xDFFF {
          let cp = 0x10000 + ((cu - 0xD800) << 10) + (lo - 0xDC00)
          buf.write_char(Int::unsafe_to_char(cp))
          i += 2
        } else {
          buf.write_char(Int::unsafe_to_char(cu))
          i += 1
        }
      } else {
        buf.write_char(Int::unsafe_to_char(cu))
        i += 1
      }
    }
    buf.to_string()
  } else {
    str
  }
  unescape_js(normalized, true)
}

///|
fn slice_utf16(str : String, start : Int, end : Int) -> String {
  if start >= end {
    return ""
  }
  str.unsafe_substring(start~, end~)
}

///|
/// Single-pass O(N) query string parser operating directly on UTF-16 code units,
/// matching upstream Node.js `lib/querystring.js` semantics for:
/// - multi-code-unit / surrogate-pair `sep` and `eq`
/// - `max_keys <= 0` (unlimited) vs `max_keys > 0` (including empty segments)
/// - `+` -> `' '` conversion and malformed `%` fallback
pub fn parse_pairs(
  qs : String,
  sep : String,
  eq : String,
  max_keys : Int,
) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  let len = qs.length()
  if len == 0 {
    return out
  }
  let effective_sep = if sep.length() == 0 { "&" } else { sep }
  let effective_eq = if eq.length() == 0 { "=" } else { eq }
  let sep_len = effective_sep.length()
  let eq_len = effective_eq.length()
  let mut pairs = if max_keys > 0 { max_keys } else { -1 }

  let mut last_pos = 0
  let mut sep_idx = 0
  let mut eq_idx = 0
  let key_buf = StringBuilder()
  let val_buf = StringBuilder()
  let mut key_has_data = false
  let mut key_encoded = false
  let mut val_encoded = false
  let mut encode_check = 0

  for i = 0; i < len; i = i + 1 {
    let code = qs[i].to_int()
    if code == effective_sep[sep_idx].to_int() {
      sep_idx += 1
      if sep_idx == sep_len {
        let seg_end = i - sep_idx + 1
        if eq_idx < eq_len {
          if last_pos < seg_end {
            key_buf.write_string(slice_utf16(qs, last_pos, seg_end))
            key_has_data = true
          } else if !key_has_data {
            pairs -= 1
            if pairs == 0 {
              return out
            }
            last_pos = i + 1
            sep_idx = 0
            eq_idx = 0
            encode_check = 0
            continue
          }
        } else if last_pos < seg_end {
          val_buf.write_string(slice_utf16(qs, last_pos, seg_end))
        }

        let raw_k = key_buf.to_string()
        let raw_v = val_buf.to_string()
        let k = if raw_k.length() > 0 && key_encoded {
          unescape_js(raw_k, true)
        } else {
          raw_k
        }
        let v = if raw_v.length() > 0 && val_encoded {
          unescape_js(raw_v, true)
        } else {
          raw_v
        }
        out.push((k, v))

        pairs -= 1
        if pairs == 0 {
          return out
        }
        key_buf.reset()
        val_buf.reset()
        key_has_data = false
        key_encoded = false
        val_encoded = false
        encode_check = 0
        last_pos = i + 1
        sep_idx = 0
        eq_idx = 0
      }
    } else {
      sep_idx = 0
      if eq_idx < eq_len {
        if code == effective_eq[eq_idx].to_int() {
          eq_idx += 1
          if eq_idx == eq_len {
            let eq_start = i - eq_idx + 1
            if last_pos < eq_start {
              key_buf.write_string(slice_utf16(qs, last_pos, eq_start))
              key_has_data = true
            }
            encode_check = 0
            last_pos = i + 1
          }
          continue
        } else {
          eq_idx = 0
          if !key_encoded {
            if code == 0x25 {
              encode_check = 1
              continue
            } else if encode_check > 0 {
              if hex_val(code) >= 0 {
                encode_check += 1
                if encode_check == 3 {
                  key_encoded = true
                }
                continue
              } else {
                encode_check = 0
              }
            }
          }
        }
        if code == 0x2B {
          if last_pos < i {
            key_buf.write_string(slice_utf16(qs, last_pos, i))
          }
          key_buf.write_char(' ')
          key_has_data = true
          last_pos = i + 1
        }
        continue
      }

      if code == 0x2B {
        if last_pos < i {
          val_buf.write_string(slice_utf16(qs, last_pos, i))
        }
        val_buf.write_char(' ')
        last_pos = i + 1
      } else if !val_encoded {
        if code == 0x25 {
          encode_check = 1
        } else if encode_check > 0 {
          if hex_val(code) >= 0 {
            encode_check += 1
            if encode_check == 3 {
              val_encoded = true
            }
          } else {
            encode_check = 0
          }
        }
      }
    }
  }

  if last_pos < len {
    if eq_idx < eq_len {
      key_buf.write_string(slice_utf16(qs, last_pos, len))
      key_has_data = true
    } else if sep_idx < sep_len {
      val_buf.write_string(slice_utf16(qs, last_pos, len))
    }
  } else if eq_idx == 0 && !key_has_data {
    return out
  }

  let raw_k = key_buf.to_string()
  let raw_v = val_buf.to_string()
  let k = if raw_k.length() > 0 && key_encoded {
    unescape_js(raw_k, true)
  } else {
    raw_k
  }
  let v = if raw_v.length() > 0 && val_encoded {
    unescape_js(raw_v, true)
  } else {
    raw_v
  }
  out.push((k, v))
  out
}

///|
/// Parse a query string and emit a JSON array of `[key, value]` tuples for JS interop.
#export_name("parsePairsJson")
pub fn parse_pairs_json(
  qs : String,
  sep : String,
  eq : String,
  max_keys : Int,
) -> String {
  let pairs = parse_pairs(qs, sep, eq, max_keys)
  let arr : Array[Json] = []
  for pair in pairs {
    let (k, v) = pair
    arr.push(Json::array([Json::string(k), Json::string(v)]))
  }
  Json::array(arr).stringify()
}

///|
/// Serialize an array of `(key, value)` pairs into a query string.
pub fn stringify_pairs(
  pairs : Array[(String, String)],
  sep : String,
  eq : String,
) -> String {
  let effective_sep = if sep.length() == 0 { "&" } else { sep }
  let effective_eq = if eq.length() == 0 { "=" } else { eq }
  let parts : Array[String] = []
  for pair in pairs {
    let (k, v) = pair
    parts.push(escape(k) + effective_eq + escape(v))
  }
  parts.join(effective_sep)
}
