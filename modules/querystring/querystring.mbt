///|
/// Pure MoonBit implementation of Node.js `node:querystring`.
/// Implements percent-encoding/decoding, `+` space handling, custom separators,
/// maxKeys limits, and JSON pair serialization without relying on JS Web globals
/// (`TextEncoder` / `TextDecoder`), so it is safe during Node.js early bootstrap.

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
/// Pure MoonBit UTF-8 encoder (avoids `moonbitlang/core/encoding/utf8` which
/// emits top-level `new TextEncoder()` under `--target js`).
fn utf8_encode(str : String) -> Array[Int] {
  let out : Array[Int] = []
  for c in str {
    let cp = c.to_int()
    if cp < 0x80 {
      out.push(cp)
    } else if cp < 0x800 {
      out.push(0xC0 | (cp >> 6))
      out.push(0x80 | (cp & 0x3F))
    } else if cp < 0x10000 {
      out.push(0xE0 | (cp >> 12))
      out.push(0x80 | ((cp >> 6) & 0x3F))
      out.push(0x80 | (cp & 0x3F))
    } else {
      out.push(0xF0 | (cp >> 18))
      out.push(0x80 | ((cp >> 12) & 0x3F))
      out.push(0x80 | ((cp >> 6) & 0x3F))
      out.push(0x80 | (cp & 0x3F))
    }
  }
  out
}

///|
/// Pure MoonBit RFC 3629 / WHATWG lossy UTF-8 decoder (avoids `new TextDecoder()`).
fn utf8_decode_lossy(bytes : Array[Int]) -> String {
  let buf = StringBuilder()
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
        if b1 >= 0x80 && b1 <= 0xBF {
          let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
          buf.write_char(Int::unsafe_to_char(cp))
          i += 2
          continue
        }
      }
      buf.write_char(Int::unsafe_to_char(0xFFFD))
      i += 1
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      if i + 2 < len {
        let b1 = bytes[i + 1] & 0xFF
        let b2 = bytes[i + 2] & 0xFF
        let b1_ok = if b0 == 0xE0 {
          b1 >= 0xA0 && b1 <= 0xBF
        } else if b0 == 0xED {
          b1 >= 0x80 && b1 <= 0x9F
        } else {
          b1 >= 0x80 && b1 <= 0xBF
        }
        if b1_ok && b2 >= 0x80 && b2 <= 0xBF {
          let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
          buf.write_char(Int::unsafe_to_char(cp))
          i += 3
          continue
        }
      }
      buf.write_char(Int::unsafe_to_char(0xFFFD))
      i += 1
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      if i + 3 < len {
        let b1 = bytes[i + 1] & 0xFF
        let b2 = bytes[i + 2] & 0xFF
        let b3 = bytes[i + 3] & 0xFF
        let b1_ok = if b0 == 0xF0 {
          b1 >= 0x90 && b1 <= 0xBF
        } else if b0 == 0xF4 {
          b1 >= 0x80 && b1 <= 0x8F
        } else {
          b1 >= 0x80 && b1 <= 0xBF
        }
        if b1_ok && b2 >= 0x80 && b2 <= 0xBF && b3 >= 0x80 && b3 <= 0xBF {
          let cp = ((b0 & 0x07) << 18) |
            ((b1 & 0x3F) << 12) |
            ((b2 & 0x3F) << 6) |
            (b3 & 0x3F)
          buf.write_char(Int::unsafe_to_char(cp))
          i += 4
          continue
        }
      }
      buf.write_char(Int::unsafe_to_char(0xFFFD))
      i += 1
    } else {
      buf.write_char(Int::unsafe_to_char(0xFFFD))
      i += 1
    }
  }
  buf.to_string()
}

///|
/// Percent-encode a string using Node.js `querystring.escape` rules (UTF-8).
#export_name("escape")
pub fn escape(str : String) -> String {
  let bytes = utf8_encode(str)
  let buf = StringBuilder()
  for i = 0; i < bytes.length(); i = i + 1 {
    let b = bytes[i]
    if is_no_escape(b) {
      buf.write_char(Int::unsafe_to_char(b))
    } else {
      buf.write_char('%')
      buf.write_char(hex_char((b >> 4) & 0x0F))
      buf.write_char(hex_char(b & 0x0F))
    }
  }
  buf.to_string()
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
/// Decode a percent-encoded query string component (with `+` -> space).
pub fn unescape(str : String) -> String {
  utf8_decode_lossy(unescape_bytes_int(str, true))
}

///|
/// JS interop export matching Node.js `querystring.unescape(s, decodeSpaces)`.
#export_name("unescape")
pub fn unescape_js(str : String, decode_spaces : Bool) -> String {
  utf8_decode_lossy(unescape_bytes_int(str, decode_spaces))
}

///|
fn find_substring(haystack : String, needle : String, start : Int) -> Int {
  let h : Array[Char] = []
  for c in haystack {
    h.push(c)
  }
  let n : Array[Char] = []
  for c in needle {
    n.push(c)
  }
  if n.length() == 0 {
    return start
  }
  if n.length() > h.length() {
    return -1
  }
  let limit = h.length() - n.length()
  let mut i = start
  while i <= limit {
    let mut matched = true
    for j = 0; j < n.length(); j = j + 1 {
      if h[i + j] != n[j] {
        matched = false
        break
      }
    }
    if matched {
      return i
    }
    i += 1
  }
  -1
}

///|
fn slice_chars(chars : Array[Char], start : Int, end : Int) -> String {
  let buf = StringBuilder()
  let mut i = start
  while i < end && i < chars.length() {
    buf.write_char(chars[i])
    i += 1
  }
  buf.to_string()
}

///|
/// Split a query string into raw `(key, value)` pairs using `sep`, `eq`, and `max_keys`.
/// When `max_keys <= 0`, no key count limit is enforced (matching Node.js).
pub fn parse_pairs(
  qs : String,
  sep : String,
  eq : String,
  max_keys : Int,
) -> Array[(String, String)] {
  let out : Array[(String, String)] = []
  if qs.length() == 0 {
    return out
  }
  let effective_sep = if sep.length() == 0 { "&" } else { sep }
  let effective_eq = if eq.length() == 0 { "=" } else { eq }
  let chars : Array[Char] = []
  for c in qs {
    chars.push(c)
  }
  let sep_len = effective_sep.length()
  let eq_len = effective_eq.length()
  let mut pos = 0
  while pos <= chars.length() {
    if max_keys > 0 && out.length() >= max_keys {
      break
    }
    let next_sep = find_substring(qs, effective_sep, pos)
    let part_end = if next_sep < 0 { chars.length() } else { next_sep }
    if part_end > pos {
      let part = slice_chars(chars, pos, part_end)
      let eq_idx = find_substring(part, effective_eq, 0)
      if eq_idx < 0 {
        out.push((unescape(part), ""))
      } else {
        let pchars : Array[Char] = []
        for c in part {
          pchars.push(c)
        }
        let k = slice_chars(pchars, 0, eq_idx)
        let v = slice_chars(pchars, eq_idx + eq_len, pchars.length())
        out.push((unescape(k), unescape(v)))
      }
    }
    if next_sep < 0 {
      break
    }
    pos = next_sep + sep_len
  }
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
