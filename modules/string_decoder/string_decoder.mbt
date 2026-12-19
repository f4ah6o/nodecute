///|
/// Pure MoonBit implementation of Node.js `node:string_decoder`.
/// Implements stateful streaming multi-byte boundary decoding for UTF-8,
/// UTF-16LE (including surrogate pairs), Base64, Base64URL, Latin1, ASCII,
/// and Hex without external C++ bindings.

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
fn hex_nibble(n : Int) -> Char {
  if n < 10 {
    Int::unsafe_to_char(0x30 + n)
  } else {
    Int::unsafe_to_char(0x61 + (n - 10))
  }
}

///|
fn hex_val(cp : Int) -> Int {
  if cp >= 0x30 && cp <= 0x39 {
    cp - 0x30
  } else if cp >= 0x41 && cp <= 0x46 {
    cp - 0x41 + 10
  } else if cp >= 0x61 && cp <= 0x66 {
    cp - 0x61 + 10
  } else {
    -1
  }
}

///|
fn bytes_to_hex(bytes : Array[Byte]) -> String {
  let buf = StringBuilder()
  for b in bytes {
    let v = b.to_int()
    buf.write_char(hex_nibble((v >> 4) & 0x0F))
    buf.write_char(hex_nibble(v & 0x0F))
  }
  buf.to_string()
}

///|
fn hex_to_bytes(hex : String) -> Array[Byte] {
  let out : Array[Byte] = []
  let mut hi = -1
  for c in hex {
    let v = hex_val(c.to_int())
    if v < 0 {
      continue
    }
    if hi < 0 {
      hi = v
    } else {
      out.push(((hi << 4) | v).to_byte())
      hi = -1
    }
  }
  out
}

///|
fn is_utf8_cont(b : Int) -> Bool {
  b >= 0x80 && b <= 0xBF
}

///|
fn push_slice(dst : Array[Byte], src : Array[Byte], start : Int) -> Unit {
  let mut i = start
  while i < src.length() {
    dst.push(src[i])
    i += 1
  }
}

///|
/// Decode UTF-8 byte stream following WHATWG / Node.js StringDecoder rules:
/// retain valid incomplete trailing byte prefixes across chunks, and replace
/// invalid sequences or truncated sequences at `end()` with U+FFFD.
fn decode_utf8(
  data : Array[Byte],
  is_end : Bool,
) -> (String, Array[Byte]) {
  let buf = StringBuilder()
  let pending : Array[Byte] = []
  let replacement = Int::unsafe_to_char(0xFFFD)
  let len = data.length()
  let mut i = 0
  while i < len {
    let b0 = data[i].to_int()
    if b0 < 0x80 {
      buf.write_char(Int::unsafe_to_char(b0))
      i += 1
    } else if b0 >= 0xC2 && b0 <= 0xDF {
      if i + 1 >= len {
        if is_end {
          buf.write_char(replacement)
          i = len
        } else {
          push_slice(pending, data, i)
          break
        }
      } else {
        let b1 = data[i + 1].to_int()
        if is_utf8_cont(b1) {
          let cp = ((b0 & 0x1F) << 6) | (b1 & 0x3F)
          buf.write_char(Int::unsafe_to_char(cp))
          i += 2
        } else {
          buf.write_char(replacement)
          i += 1
        }
      }
    } else if b0 >= 0xE0 && b0 <= 0xEF {
      let lo2 = if b0 == 0xE0 { 0xA0 } else { 0x80 }
      let hi2 = if b0 == 0xED { 0x9F } else { 0xBF }
      if i + 1 >= len {
        if is_end {
          buf.write_char(replacement)
          i = len
        } else {
          push_slice(pending, data, i)
          break
        }
      } else {
        let b1 = data[i + 1].to_int()
        if b1 < lo2 || b1 > hi2 {
          buf.write_char(replacement)
          i += 1
        } else if i + 2 >= len {
          if is_end {
            buf.write_char(replacement)
            i = len
          } else {
            push_slice(pending, data, i)
            break
          }
        } else {
          let b2 = data[i + 2].to_int()
          if is_utf8_cont(b2) {
            let cp = ((b0 & 0x0F) << 12) | ((b1 & 0x3F) << 6) | (b2 & 0x3F)
            buf.write_char(Int::unsafe_to_char(cp))
            i += 3
          } else {
            buf.write_char(replacement)
            i += 2
          }
        }
      }
    } else if b0 >= 0xF0 && b0 <= 0xF4 {
      let lo2 = if b0 == 0xF0 { 0x90 } else { 0x80 }
      let hi2 = if b0 == 0xF4 { 0x8F } else { 0xBF }
      if i + 1 >= len {
        if is_end {
          buf.write_char(replacement)
          i = len
        } else {
          push_slice(pending, data, i)
          break
        }
      } else {
        let b1 = data[i + 1].to_int()
        if b1 < lo2 || b1 > hi2 {
          buf.write_char(replacement)
          i += 1
        } else if i + 2 >= len {
          if is_end {
            buf.write_char(replacement)
            i = len
          } else {
            push_slice(pending, data, i)
            break
          }
        } else {
          let b2 = data[i + 2].to_int()
          if !is_utf8_cont(b2) {
            buf.write_char(replacement)
            i += 2
          } else if i + 3 >= len {
            if is_end {
              buf.write_char(replacement)
              i = len
            } else {
              push_slice(pending, data, i)
              break
            }
          } else {
            let b3 = data[i + 3].to_int()
            if is_utf8_cont(b3) {
              let cp =
                ((b0 & 0x07) << 18) |
                ((b1 & 0x3F) << 12) |
                ((b2 & 0x3F) << 6) |
                (b3 & 0x3F)
              buf.write_char(Int::unsafe_to_char(cp))
              i += 4
            } else {
              buf.write_char(replacement)
              i += 3
            }
          }
        }
      }
    } else {
      buf.write_char(replacement)
      i += 1
    }
  }
  (buf.to_string(), pending)
}

///|
fn write_utf16le_pairs(
  buf : StringBuilder,
  data : Array[Byte],
  start : Int,
  end : Int,
) -> Unit {
  let mut i = start
  while i + 1 < end {
    let cu = data[i].to_int() | (data[i + 1].to_int() << 8)
    if cu >= 0xD800 && cu <= 0xDBFF && i + 3 < end {
      let cu2 = data[i + 2].to_int() | (data[i + 3].to_int() << 8)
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
}

///|
/// Decode UTF-16LE byte stream matching Node.js StringDecoder's exact
/// `fillLast` + `utf16Text` + `utf16End` state machine:
/// - Completing a 1-byte pending odd byte (`lastTotal == 2`) emits the 2-byte
///   code unit immediately without re-buffering a high surrogate.
/// - Even-length remainders buffer a trailing high surrogate (`lastTotal == 4`),
///   which waits for 2 more bytes before flushing.
fn decode_utf16le_step(
  pending : Array[Byte],
  chunk : Array[Byte],
  is_end : Bool,
) -> (String, Array[Byte]) {
  let buf = StringBuilder()
  let next_pending : Array[Byte] = []
  let mut offset = 0
  let clen = chunk.length()

  if clen > 0 {
    let plen = pending.length()
    if plen == 1 {
      let cu = pending[0].to_int() | (chunk[0].to_int() << 8)
      buf.write_char(Int::unsafe_to_char(cu))
      offset = 1
    } else if plen == 2 {
      if clen < 2 {
        next_pending.push(pending[0])
        next_pending.push(pending[1])
        next_pending.push(chunk[0])
        if is_end {
          let cu = next_pending[0].to_int() | (next_pending[1].to_int() << 8)
          buf.write_char(Int::unsafe_to_char(cu))
          return (buf.to_string(), [])
        }
        return ("", next_pending)
      }
      let four : Array[Byte] = [pending[0], pending[1], chunk[0], chunk[1]]
      write_utf16le_pairs(buf, four, 0, 4)
      offset = 2
    } else if plen == 3 {
      let four : Array[Byte] = [pending[0], pending[1], pending[2], chunk[0]]
      write_utf16le_pairs(buf, four, 0, 4)
      offset = 1
    }

    let rem = clen - offset
    if rem > 0 {
      if rem % 2 == 1 {
        write_utf16le_pairs(buf, chunk, offset, clen - 1)
        if !is_end {
          next_pending.push(chunk[clen - 1])
        }
      } else {
        let last_cu = chunk[clen - 2].to_int() | (chunk[clen - 1].to_int() << 8)
        if !is_end && last_cu >= 0xD800 && last_cu <= 0xDBFF {
          write_utf16le_pairs(buf, chunk, offset, clen - 2)
          next_pending.push(chunk[clen - 2])
          next_pending.push(chunk[clen - 1])
        } else {
          write_utf16le_pairs(buf, chunk, offset, clen)
        }
      }
    }
    return (buf.to_string(), next_pending)
  }

  if is_end {
    let plen = pending.length()
    if plen >= 2 {
      write_utf16le_pairs(buf, pending, 0, plen - plen % 2)
    }
    return (buf.to_string(), [])
  }
  (buf.to_string(), pending)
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
/// Decode Base64 / Base64URL byte stream on 3-byte boundaries.
fn decode_base64(
  data : Array[Byte],
  is_url : Bool,
  is_end : Bool,
) -> (String, Array[Byte]) {
  let buf = StringBuilder()
  let pending : Array[Byte] = []
  let len = data.length()
  let full_len = len / 3 * 3
  let mut i = 0
  while i < full_len {
    let v =
      (data[i].to_int() << 16) |
      (data[i + 1].to_int() << 8) |
      data[i + 2].to_int()
    buf.write_char(base64_char((v >> 18) & 0x3F, is_url))
    buf.write_char(base64_char((v >> 12) & 0x3F, is_url))
    buf.write_char(base64_char((v >> 6) & 0x3F, is_url))
    buf.write_char(base64_char(v & 0x3F, is_url))
    i += 3
  }
  let rem = len - full_len
  if rem > 0 {
    if !is_end {
      push_slice(pending, data, full_len)
    } else if rem == 1 {
      let b0 = data[full_len].to_int()
      buf.write_char(base64_char(b0 >> 2, is_url))
      buf.write_char(base64_char((b0 & 0x03) << 4, is_url))
      if !is_url {
        buf.write_char('=')
        buf.write_char('=')
      }
    } else {
      let b0 = data[full_len].to_int()
      let b1 = data[full_len + 1].to_int()
      buf.write_char(base64_char(b0 >> 2, is_url))
      buf.write_char(base64_char(((b0 & 0x03) << 4) | (b1 >> 4), is_url))
      buf.write_char(base64_char((b1 & 0x0F) << 2, is_url))
      if !is_url {
        buf.write_char('=')
      }
    }
  }
  (buf.to_string(), pending)
}

///|
fn decode_latin1(data : Array[Byte]) -> String {
  let buf = StringBuilder()
  for b in data {
    buf.write_char(Int::unsafe_to_char(b.to_int()))
  }
  buf.to_string()
}

///|
fn decode_ascii(data : Array[Byte]) -> String {
  let buf = StringBuilder()
  for b in data {
    buf.write_char(Int::unsafe_to_char(b.to_int() & 0x7F))
  }
  buf.to_string()
}

///|
/// Stateless streaming decode step: combines `pending` with `chunk` and returns
/// `(decoded_string, next_pending_bytes)`.
pub fn decode_step(
  encoding : String,
  pending : Array[Byte],
  chunk : Array[Byte],
  is_end : Bool,
) -> (String, Array[Byte]) {
  if encoding == "utf16le" {
    return decode_utf16le_step(pending, chunk, is_end)
  }
  let data : Array[Byte] = []
  for b in pending {
    data.push(b)
  }
  for b in chunk {
    data.push(b)
  }
  if data.length() == 0 {
    return ("", [])
  }
  match encoding {
    "utf8" => decode_utf8(data, is_end)
    "base64" => decode_base64(data, false, is_end)
    "base64url" => decode_base64(data, true, is_end)
    "latin1" => (decode_latin1(data), [])
    "ascii" => (decode_ascii(data), [])
    "hex" => (bytes_to_hex(data), [])
    _ => decode_utf8(data, is_end)
  }
}

///|
/// Stateful MoonBit `StringDecoder` for native and JS package consumers.
pub struct StringDecoder {
  encoding : String
  mut pending : Array[Byte]
}

///|
pub fn StringDecoder::new(encoding : String) -> StringDecoder {
  let norm = normalize_encoding(encoding)
  let effective = if norm == "" { "utf8" } else { norm }
  { encoding: effective, pending: [] }
}

///|
pub fn StringDecoder::write(self : StringDecoder, chunk : Array[Byte]) -> String {
  let (text, next_pending) = decode_step(self.encoding, self.pending, chunk, false)
  self.pending = next_pending
  text
}

///|
pub fn StringDecoder::end(self : StringDecoder, chunk : Array[Byte]) -> String {
  let (text, next_pending) = decode_step(self.encoding, self.pending, chunk, true)
  self.pending = next_pending
  text
}

///|
/// Stateless JS interop entrypoint: accepts hex-encoded pending & chunk bytes
/// so JS `StringDecoder` instances remain GC-friendly with zero global state.
/// Returns a JSON array `[decodedText, nextPendingHex]`.
#export_name("decodeStepJson")
pub fn decode_step_json(
  encoding : String,
  pending_hex : String,
  chunk_hex : String,
  is_end : Bool,
) -> String {
  let pending = hex_to_bytes(pending_hex)
  let chunk = hex_to_bytes(chunk_hex)
  let (text, next_pending) = decode_step(encoding, pending, chunk, is_end)
  Json::array([Json::string(text), Json::string(bytes_to_hex(next_pending))]).stringify()
}
