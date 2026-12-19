///|
/// Pure MoonBit implementation of RFC 3492 Punycode for Node.js `node:punycode`.
/// Compiles cleanly on both `--target native` and `--target js` (CJS).

let base : Int = 36

///|
let tmin : Int = 1

///|
let tmax : Int = 26

///|
let skew : Int = 38

///|
let damp : Int = 700

///|
let initial_bias : Int = 72

///|
let initial_n : Int = 128

///|
let max_int : Int = 2147483647

///|
/// Convert a MoonBit UTF-16 string into an array of Unicode scalar code points.
pub fn ucs2_decode(input : String) -> Array[Int] {
  let out : Array[Int] = []
  for c in input {
    out.push(c.to_int())
  }
  out
}

///|
/// Convert an array of Unicode scalar code points into a MoonBit string.
pub fn ucs2_encode(codepoints : Array[Int]) -> String {
  let buf = StringBuilder()
  for cp in codepoints {
    if cp >= 0 && cp <= 0x10FFFF {
      buf.write_char(Int::unsafe_to_char(cp))
    }
  }
  buf.to_string()
}

///|
fn basic_to_digit(code_point : Int) -> Int {
  if code_point >= 0x30 && code_point < 0x3A {
    26 + (code_point - 0x30)
  } else if code_point >= 0x41 && code_point < 0x5B {
    code_point - 0x41
  } else if code_point >= 0x61 && code_point < 0x7B {
    code_point - 0x61
  } else {
    base
  }
}

///|
fn digit_to_basic(digit : Int) -> Char {
  let cp = digit + 22 + (if digit < 26 { 75 } else { 0 })
  Int::unsafe_to_char(cp)
}

///|
fn adapt(delta_in : Int, num_points : Int, first_time : Bool) -> Int {
  let mut delta = if first_time { delta_in / damp } else { delta_in >> 1 }
  delta += delta / num_points
  let mut k = 0
  let threshold = ((base - tmin) * tmax) >> 1
  while delta > threshold {
    delta = delta / (base - tmin)
    k += base
  }
  k + (base - tmin + 1) * delta / (delta + skew)
}

///|
/// Encode a Unicode string into its Punycode ASCII representation (RFC 3492).
#export_name("encode")
pub fn encode(input : String) -> String {
  let codepoints = ucs2_decode(input)
  let input_length = codepoints.length()
  let out = StringBuilder()

  let mut n = initial_n
  let mut delta = 0
  let mut bias = initial_bias

  for cp in codepoints {
    if cp < 0x80 {
      out.write_char(Int::unsafe_to_char(cp))
    }
  }

  let basic_length = out.to_string().length()
  let mut handled_cp_count = basic_length
  if basic_length > 0 {
    out.write_char('-')
  }

  while handled_cp_count < input_length {
    let mut m = max_int
    for cp in codepoints {
      if cp >= n && cp < m {
        m = cp
      }
    }
    let handled_plus_one = handled_cp_count + 1
    delta += (m - n) * handled_plus_one
    n = m

    for cp in codepoints {
      if cp < n {
        delta += 1
      } else if cp == n {
        let mut q = delta
        let mut k = base
        while true {
          let t = if k <= bias {
            tmin
          } else if k >= bias + tmax {
            tmax
          } else {
            k - bias
          }
          if q < t {
            break
          }
          let q_minus_t = q - t
          let base_minus_t = base - t
          out.write_char(digit_to_basic(t + q_minus_t % base_minus_t))
          q = q_minus_t / base_minus_t
          k += base
        }
        out.write_char(digit_to_basic(q))
        bias = adapt(delta, handled_plus_one, handled_cp_count == basic_length)
        delta = 0
        handled_cp_count += 1
      }
    }
    delta += 1
    n += 1
  }

  out.to_string()
}

///|
/// Decode a Punycode ASCII string into a Unicode string (RFC 3492).
/// Returns an empty string on malformed input; the JS wrapper validates and
/// throws RangeError matching Node.js semantics when needed.
#export_name("decode")
pub fn decode(input : String) -> String {
  let codes = ucs2_decode(input)
  let input_length = codes.length()
  let output : Array[Int] = []

  let mut basic = -1
  for i = 0; i < input_length; i = i + 1 {
    if codes[i] == 0x2D {
      basic = i
    }
  }
  let basic_end = if basic < 0 { 0 } else { basic }

  for j = 0; j < basic_end; j = j + 1 {
    if codes[j] >= 0x80 {
      return ""
    }
    output.push(codes[j])
  }

  let mut i = 0
  let mut n = initial_n
  let mut bias = initial_bias
  let mut index = if basic_end > 0 { basic_end + 1 } else { 0 }

  while index < input_length {
    let oldi = i
    let mut w = 1
    let mut k = base
    while true {
      if index >= input_length {
        return ""
      }
      let digit = basic_to_digit(codes[index])
      index += 1
      if digit >= base {
        return ""
      }
      if digit > (max_int - i) / w {
        return ""
      }
      i += digit * w
      let t = if k <= bias {
        tmin
      } else if k >= bias + tmax {
        tmax
      } else {
        k - bias
      }
      if digit < t {
        break
      }
      let base_minus_t = base - t
      if w > max_int / base_minus_t {
        return ""
      }
      w *= base_minus_t
      k += base
    }

    let out_len = output.length() + 1
    bias = adapt(i - oldi, out_len, oldi == 0)
    if i / out_len > max_int - n {
      return ""
    }
    n += i / out_len
    i = i % out_len

    // Insert n at position i
    output.push(0)
    let mut pos = output.length() - 1
    while pos > i {
      output[pos] = output[pos - 1]
      pos -= 1
    }
    output[i] = n
    i += 1
  }

  ucs2_encode(output)
}

///|
fn is_non_ascii(s : String) -> Bool {
  for c in s {
    if c.to_int() >= 0x80 {
      return true
    }
  }
  false
}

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
fn is_label_separator(cp : Int) -> Bool {
  cp == 0x2E || cp == 0x3002 || cp == 0xFF0E || cp == 0xFF61
}

///|
fn map_domain(domain : String, mapper : (String) -> String) -> String {
  let mut prefix = ""
  let mut rest = domain
  // Preserve email local-part before '@' (matching Node.js punycode.js)
  let mut at_idx = -1
  let chars : Array[Char] = []
  for c in domain {
    chars.push(c)
  }
  for i = 0; i < chars.length(); i = i + 1 {
    if chars[i] == '@' {
      at_idx = i
      break
    }
  }
  if at_idx >= 0 {
    let pbuf = StringBuilder()
    let rbuf = StringBuilder()
    for i = 0; i < chars.length(); i = i + 1 {
      if i <= at_idx {
        pbuf.write_char(chars[i])
      } else {
        rbuf.write_char(chars[i])
      }
    }
    prefix = pbuf.to_string()
    rest = rbuf.to_string()
  }

  let labels : Array[String] = []
  let cur = StringBuilder()
  for c in rest {
    if is_label_separator(c.to_int()) {
      labels.push(mapper(cur.to_string()))
      cur.reset()
    } else {
      cur.write_char(c)
    }
  }
  labels.push(mapper(cur.to_string()))
  prefix + labels.join(".")
}

///|
/// Convert a Unicode domain name or email address to its ASCII Punycode form.
#export_name("toASCII")
pub fn to_ascii(domain : String) -> String {
  map_domain(domain, fn(label) {
    if is_non_ascii(label) {
      "xn--" + encode(label)
    } else {
      label
    }
  })
}

///|
/// Convert a Punycode ASCII domain name or email address to Unicode.
#export_name("toUnicode")
pub fn to_unicode(domain : String) -> String {
  map_domain(domain, fn(label) {
    let lower = ascii_lower(label)
    if lower.has_prefix("xn--") {
      let rest = StringBuilder()
      let mut idx = 0
      for c in lower {
        if idx >= 4 {
          rest.write_char(c)
        }
        idx += 1
      }
      decode(rest.to_string())
    } else {
      label
    }
  })
}
