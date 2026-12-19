///|
/// Pure MoonBit implementation of Node.js `node:querystring`.
/// Implements percent-encoding/decoding, `+` space handling, custom separators,
/// maxKeys limits, and JSON pair serialization for zero-overhead JS interop.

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
/// Percent-encode a string using Node.js `querystring.escape` rules (UTF-8).
#export_name("escape")
pub fn escape(str : String) -> String {
  let bytes = @utf8.encode(str)
  let buf = StringBuilder()
  for i = 0; i < bytes.length(); i = i + 1 {
    let b = bytes[i].to_int()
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
/// Decode a percent-encoded string (treating `+` as space) into raw bytes.
pub fn unescape_bytes(str : String, decode_spaces : Bool) -> Bytes {
  let raw = @utf8.encode(str)
  let len = raw.length()
  let out : Array[Byte] = []
  let mut i = 0
  while i < len {
    let b = raw[i].to_int()
    if decode_spaces && b == 0x2B {
      out.push(b' ')
      i += 1
    } else if b == 0x25 && i + 2 < len {
      let hi = hex_val(raw[i + 1].to_int())
      let lo = hex_val(raw[i + 2].to_int())
      if hi >= 0 && lo >= 0 {
        out.push(((hi << 4) | lo).to_byte())
        i += 3
      } else {
        out.push(raw[i])
        i += 1
      }
    } else {
      out.push(raw[i])
      i += 1
    }
  }
  Bytes::from_array(out)
}

///|
/// Decode a percent-encoded query string component (with `+` -> space).
#export_name("unescape")
pub fn unescape(str : String) -> String {
  let bytes = unescape_bytes(str, true)
  @utf8.decode_lossy(bytes)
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
