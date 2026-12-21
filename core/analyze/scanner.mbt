///|
/// Pure MoonBit static scanner for JS/TS/CJS/ESM source files and `.node` binary
/// symbol tables. Zero host I/O so it runs identically on `--target native` and
/// `--target js`.
#derive(Eq, Debug)
pub(all) struct DynamicRequire {
  file : String
  kind : String
  snippet : String
}

///|
#derive(Eq, Debug)
pub(all) struct FileScanResult {
  specifiers : Array[String]
  dynamic_requires : Array[DynamicRequire]
  uses_dlopen : Bool
  uses_brotli : Bool
  uses_zstd : Bool
  uses_intl : Bool
  references_node_addon : Bool
}

///|
fn is_ident_start(c : Char) -> Bool {
  (c >= 'a' && c <= 'z') ||
  (c >= 'A' && c <= 'Z') ||
  c == '_' ||
  c == '$'
}

///|
fn is_ident_part(c : Char) -> Bool {
  is_ident_start(c) || (c >= '0' && c <= '9')
}

///|
fn is_ws(c : Char) -> Bool {
  c == ' ' || c == '\t' || c == '\n' || c == '\r'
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
fn skip_ws_and_comments(chars : Array[Char], start : Int) -> Int {
  let n = chars.length()
  let mut i = start
  while i < n {
    if is_ws(chars[i]) {
      i += 1
    } else if chars[i] == '/' && i + 1 < n && chars[i + 1] == '/' {
      i += 2
      while i < n && chars[i] != '\n' {
        i += 1
      }
    } else if chars[i] == '/' && i + 1 < n && chars[i + 1] == '*' {
      i += 2
      while i + 1 < n && !(chars[i] == '*' && chars[i + 1] == '/') {
        i += 1
      }
      if i + 1 < n {
        i += 2
      } else {
        i = n
      }
    } else {
      break
    }
  }
  i
}

///|
/// Parse a JS single-quoted, double-quoted, or static template string literal
/// starting at `start`. Returns `Some((value, next_idx))` if static, `None` if
/// non-string or interpolated template literal (`${...}`).
fn parse_static_js_string(chars : Array[Char], start : Int) -> (String, Int)? {
  let n = chars.length()
  if start >= n {
    return None
  }
  let quote = chars[start]
  if quote != '\'' && quote != '"' && quote != '`' {
    return None
  }
  let buf = StringBuilder()
  let mut i = start + 1
  while i < n {
    let c = chars[i]
    if c == '\\' && i + 1 < n {
      let next = chars[i + 1]
      match next {
        'n' => buf.write_char('\n')
        't' => buf.write_char('\t')
        'r' => buf.write_char('\r')
        _ => buf.write_char(next)
      }
      i += 2
    } else if quote == '`' && c == '$' && i + 1 < n && chars[i + 1] == '{' {
      return None
    } else if c == quote {
      return Some((buf.to_string(), i + 1))
    } else {
      buf.write_char(c)
      i += 1
    }
  }
  None
}

///|
/// Skip over a JS string or template literal starting at `start`.
fn skip_js_string(chars : Array[Char], start : Int) -> Int {
  let n = chars.length()
  if start >= n {
    return n
  }
  let quote = chars[start]
  let mut i = start + 1
  while i < n {
    let c = chars[i]
    if c == '\\' && i + 1 < n {
      i += 2
    } else if c == quote {
      return i + 1
    } else {
      i += 1
    }
  }
  n
}

///|
fn capture_call_arg_snippet(chars : Array[Char], arg_start : Int) -> String {
  let n = chars.length()
  let mut i = arg_start
  let mut depth = 0
  let buf = StringBuilder()
  let mut count = 0
  while i < n && count < 64 {
    let c = chars[i]
    if c == '(' || c == '[' || c == '{' {
      depth += 1
    } else if c == ')' || c == ']' || c == '}' {
      if depth == 0 {
        break
      }
      depth -= 1
    } else if c == ',' && depth == 0 {
      break
    } else if c == '\n' || c == '\r' {
      buf.write_char(' ')
      i += 1
      count += 1
      continue
    }
    buf.write_char(c)
    i += 1
    count += 1
  }
  buf.to_string().trim().to_owned()
}

///|
fn push_unique_str(arr : Array[String], val : String) -> Unit {
  if !arr.contains(val) {
    arr.push(val)
  }
}

///|
/// Scan a JS/TS/MJS/CJS source file for static & dynamic imports/requires,
/// `process.dlopen`, `.node` addon references, and codec/Intl hints.
pub fn scan_js_source(file_path : String, source : String) -> FileScanResult {
  let chars : Array[Char] = []
  for c in source {
    chars.push(c)
  }
  let n = chars.length()
  let specifiers : Array[String] = []
  let dynamic_requires : Array[DynamicRequire] = []
  let mut uses_dlopen = false
  let mut uses_brotli = false
  let mut uses_zstd = false
  let mut uses_intl = false
  let mut references_node_addon = false

  let mut i = 0
  let mut prev_non_ws : Char = ' '
  let mut prev_word = ""

  while i < n {
    let c = chars[i]
    // Skip comments
    if c == '/' && i + 1 < n && chars[i + 1] == '/' {
      i += 2
      while i < n && chars[i] != '\n' {
        i += 1
      }
      continue
    }
    if c == '/' && i + 1 < n && chars[i + 1] == '*' {
      i += 2
      while i + 1 < n && !(chars[i] == '*' && chars[i + 1] == '/') {
        i += 1
      }
      i = if i + 1 < n { i + 2 } else { n }
      continue
    }
    // Skip string literals outside import/require positions
    if c == '\'' || c == '"' || c == '`' {
      i = skip_js_string(chars, i)
      prev_non_ws = '"'
      prev_word = ""
      continue
    }
    if is_ws(c) {
      i += 1
      continue
    }

    if is_ident_start(c) {
      let word_start = i
      i += 1
      while i < n && is_ident_part(chars[i]) {
        i += 1
      }
      let word = slice_chars(chars, word_start, i)

      // Check runtime API hints
      if word == "dlopen" && prev_non_ws == '.' && prev_word == "process" {
        uses_dlopen = true
      } else if word == "Intl" && prev_non_ws != '.' {
        let after = skip_ws_and_comments(chars, i)
        if after < n && chars[after] == '.' {
          uses_intl = true
        }
      } else if word == "brotliCompress" ||
        word == "brotliCompressSync" ||
        word == "brotliDecompress" ||
        word == "brotliDecompressSync" ||
        word == "createBrotliCompress" ||
        word == "createBrotliDecompress" {
        uses_brotli = true
      } else if word == "zstdCompress" ||
        word == "zstdCompressSync" ||
        word == "zstdDecompress" ||
        word == "zstdDecompressSync" ||
        word == "createZstdCompress" ||
        word == "createZstdDecompress" {
        uses_zstd = true
      }

      // 1. CJS require(...) or require.resolve(...)
      if word == "require" && prev_non_ws != '.' {
        let mut cur = skip_ws_and_comments(chars, i)
        if cur < n && chars[cur] == '.' {
          let after_dot = skip_ws_and_comments(chars, cur + 1)
          let mut end_prop = after_dot
          while end_prop < n && is_ident_part(chars[end_prop]) {
            end_prop += 1
          }
          if slice_chars(chars, after_dot, end_prop) == "resolve" {
            cur = skip_ws_and_comments(chars, end_prop)
          }
        }
        if cur < n && chars[cur] == '(' {
          let arg_pos = skip_ws_and_comments(chars, cur + 1)
          match parse_static_js_string(chars, arg_pos) {
            Some((spec, after_str)) => {
              let after_ws = skip_ws_and_comments(chars, after_str)
              if after_ws < n &&
                (chars[after_ws] == ')' || chars[after_ws] == ',') {
                push_unique_str(specifiers, spec)
                if spec.has_suffix(".node") {
                  references_node_addon = true
                }
              } else {
                dynamic_requires.push({
                  file: file_path,
                  kind: "require",
                  snippet: capture_call_arg_snippet(chars, arg_pos),
                })
              }
            }
            None =>
              if arg_pos < n && chars[arg_pos] != ')' {
                dynamic_requires.push({
                  file: file_path,
                  kind: "require",
                  snippet: capture_call_arg_snippet(chars, arg_pos),
                })
              }
          }
        }
      } else if word == "import" && prev_non_ws != '.' {
        // 2. ESM import(...) or side-effect import '...'
        let cur = skip_ws_and_comments(chars, i)
        if cur < n && chars[cur] == '(' {
          let arg_pos = skip_ws_and_comments(chars, cur + 1)
          match parse_static_js_string(chars, arg_pos) {
            Some((spec, after_str)) => {
              let after_ws = skip_ws_and_comments(chars, after_str)
              if after_ws < n &&
                (chars[after_ws] == ')' || chars[after_ws] == ',') {
                push_unique_str(specifiers, spec)
                if spec.has_suffix(".node") {
                  references_node_addon = true
                }
              } else {
                dynamic_requires.push({
                  file: file_path,
                  kind: "import()",
                  snippet: capture_call_arg_snippet(chars, arg_pos),
                })
              }
            }
            None =>
              if arg_pos < n && chars[arg_pos] != ')' {
                dynamic_requires.push({
                  file: file_path,
                  kind: "import()",
                  snippet: capture_call_arg_snippet(chars, arg_pos),
                })
              }
          }
        } else if cur < n && (chars[cur] == '\'' || chars[cur] == '"') {
          match parse_static_js_string(chars, cur) {
            Some((spec, next_pos)) => {
              push_unique_str(specifiers, spec)
              if spec.has_suffix(".node") {
                references_node_addon = true
              }
              i = next_pos
            }
            None => ()
          }
        }
      } else if word == "from" && prev_non_ws != '.' {
        // 3. ESM `import ... from '...'` or `export ... from '...'`
        let cur = skip_ws_and_comments(chars, i)
        if cur < n && (chars[cur] == '\'' || chars[cur] == '"') {
          match parse_static_js_string(chars, cur) {
            Some((spec, next_pos)) => {
              push_unique_str(specifiers, spec)
              if spec.has_suffix(".node") {
                references_node_addon = true
              }
              i = next_pos
            }
            None => ()
          }
        }
      }

      prev_word = word
      prev_non_ws = 'a'
    } else {
      prev_non_ws = c
      if c != '.' {
        prev_word = ""
      }
      i += 1
    }
  }

  {
    specifiers,
    dynamic_requires,
    uses_dlopen,
    uses_brotli,
    uses_zstd,
    uses_intl,
    references_node_addon,
  }
}

///|
fn is_sym_byte(b : Int) -> Bool {
  (b >= 65 && b <= 90) || // A-Z
  (b >= 97 && b <= 122) || // a-z
  (b >= 48 && b <= 57) || // 0-9
  b == 95 || // _
  b == 36 // $
}

///|
fn normalize_macho_sym(sym : String) -> String {
  if sym.has_prefix("_napi_") ||
    sym.has_prefix("_node_api_") ||
    sym.has_prefix("_node_module_register") ||
    sym.has_prefix("_uv_") ||
    sym.has_prefix("__ZN2v8") ||
    sym.has_prefix("__ZN4node") {
    let buf = StringBuilder()
    let mut first = true
    for c in sym {
      if first {
        first = false
      } else {
        buf.write_char(c)
      }
    }
    buf.to_string()
  } else {
    sym
  }
}

///|
fn is_relevant_addon_symbol(sym : String) -> Bool {
  sym.has_prefix("napi_") ||
  sym.has_prefix("node_api_") ||
  sym == "node_module_register" ||
  sym.has_prefix("uv_") ||
  sym.has_prefix("_ZN2v8") ||
  sym.has_prefix("_ZN4node") ||
  sym.has_prefix("node_register_module_")
}

///|
/// Classify whether a symbol name requires exports beyond standard N-API
/// (`napi_*`, `node_api_*`, `node_module_register`).
pub fn is_non_napi_symbol(sym : String) -> Bool {
  let norm = normalize_macho_sym(sym)
  norm.has_prefix("uv_") ||
  norm.has_prefix("_ZN2v8") ||
  norm.has_prefix("_ZN4node") ||
  norm.has_prefix("node_register_module_")
}

///|
#derive(Eq, Debug)
pub(all) enum AddonFormat {
  Elf
  MachO
  Unknown
}

///|
/// Structured heuristic result for raw `.node` binary byte scanning.
/// Why conservative: byte-level scanning is only a hint, never a full ELF/Mach-O
/// dynamic symbol table parser. Empty, unrecognized, truncated, overlong, or
/// non-N-API binaries must never be asserted as N-API compatible.
#derive(Eq, Debug)
pub(all) struct AddonHintResult {
  format : AddonFormat
  symbols : Array[String]
  saw_napi_hint : Bool
  saw_non_napi_hint : Bool
  had_overlong_token : Bool
  is_empty : Bool
  conservative_full_required : Bool
  reason : String
}

///|
fn u32_be(raw : Bytes, offset : Int) -> UInt {
  (raw[offset].to_uint() << 24) |
  (raw[offset + 1].to_uint() << 16) |
  (raw[offset + 2].to_uint() << 8) |
  raw[offset + 3].to_uint()
}

///|
pub fn detect_addon_format(raw : Bytes) -> AddonFormat {
  if raw.length() < 4 {
    return Unknown
  }
  if raw[0] == b'\x7F' &&
    raw[1] == b'E' &&
    raw[2] == b'L' &&
    raw[3] == b'F' {
    return Elf
  }
  let magic = u32_be(raw, 0)
  if magic == 0xFEEDFACEU ||
    magic == 0xCEFAEDFEU ||
    magic == 0xFEEDFACFU ||
    magic == 0xCFFAEDFEU ||
    magic == 0xCAFEBABEU ||
    magic == 0xBEBAFECAU {
    return MachO
  }
  Unknown
}

///|
fn is_napi_hint_symbol(norm : String) -> Bool {
  norm.has_prefix("napi_") ||
  norm.has_prefix("node_api_") ||
  norm == "node_module_register"
}

///|
fn starts_with_relevant_addon_prefix(tok : String) -> Bool {
  tok.has_prefix("napi_") ||
  tok.has_prefix("_napi_") ||
  tok.has_prefix("node_api_") ||
  tok.has_prefix("_node_api_") ||
  tok.has_prefix("node_module_register") ||
  tok.has_prefix("_node_module_register") ||
  tok.has_prefix("node_register_module_") ||
  tok.has_prefix("_node_register_module_") ||
  tok.has_prefix("uv_") ||
  tok.has_prefix("_uv_") ||
  tok.has_prefix("_ZN2v8") ||
  tok.has_prefix("__ZN2v8") ||
  tok.has_prefix("_ZN4node") ||
  tok.has_prefix("__ZN4node")
}

///|
/// Pure MoonBit byte-level heuristic scanner over raw `.node` ELF/Mach-O bytes
/// that records binary format recognition, N-API / non-N-API hints, overlong
/// symbol tokens (> 128 bytes), and whether conservative `export_policy = "full"`
/// is required.
pub fn scan_addon_hints(raw : Bytes) -> AddonHintResult {
  let n = raw.length()
  if n == 0 {
    return {
      format: Unknown,
      symbols: [],
      saw_napi_hint: false,
      saw_non_napi_hint: false,
      had_overlong_token: false,
      is_empty: true,
      conservative_full_required: true,
      reason: "empty .node binary (0 bytes)",
    }
  }
  let format = detect_addon_format(raw)
  let out : Array[String] = []
  let mut saw_napi_hint = false
  let mut saw_non_napi_hint = false
  let mut had_overlong_token = false

  let mut i = 0
  while i < n {
    let b = raw[i].to_int()
    if is_sym_byte(b) {
      let start = i
      while i < n && is_sym_byte(raw[i].to_int()) {
        i += 1
      }
      let len = i - start
      if len >= 4 && len <= 128 {
        let buf = StringBuilder()
        let mut j = start
        while j < i {
          buf.write_char(Int::unsafe_to_char(raw[j].to_int()))
          j += 1
        }
        let norm = normalize_macho_sym(buf.to_string())
        if is_relevant_addon_symbol(norm) {
          push_unique_str(out, norm)
          if is_napi_hint_symbol(norm) {
            saw_napi_hint = true
          }
          if is_non_napi_symbol(norm) {
            saw_non_napi_hint = true
          }
        }
      } else if len > 128 {
        let prefix_len = if len < 32 { len } else { 32 }
        let buf = StringBuilder()
        let mut j = start
        while j < start + prefix_len {
          buf.write_char(Int::unsafe_to_char(raw[j].to_int()))
          j += 1
        }
        if starts_with_relevant_addon_prefix(buf.to_string()) {
          had_overlong_token = true
        }
      }
    } else {
      i += 1
    }
  }
  out.sort_by(fn(a, b) { a.lexical_compare(b) })

  let (conservative_full_required, reason) = if format == Unknown {
    (true, "unrecognized or corrupt .node binary format (neither ELF nor Mach-O)")
  } else if had_overlong_token {
    (true, "encountered overlong relevant symbol token (>128 bytes) during byte scan")
  } else if saw_non_napi_hint {
    (true, "detected non-N-API symbol hint (uv_*/V8/Node C++)")
  } else if out.is_empty() {
    (true, "no recognizable N-API or native symbol hints found in .node binary")
  } else if !saw_napi_hint {
    (true, "no N-API symbol hint found in .node binary")
  } else {
    (false, "byte-scan hints indicate N-API symbols only (heuristic; not a full dynamic symbol table parse)")
  }

  {
    format,
    symbols: out,
    saw_napi_hint,
    saw_non_napi_hint,
    had_overlong_token,
    is_empty: false,
    conservative_full_required,
    reason,
  }
}

///|
/// Pure MoonBit scanner over raw `.node` ELF/Mach-O bytes that extracts
/// N-API, libuv (`uv_*`), V8 (`_ZN2v8*`), and Node C++ (`_ZN4node*`) symbol
/// hints without invoking external host tools (`nm`/`otool`).
pub fn scan_addon_symbol_hints(raw : Bytes) -> Array[String] {
  scan_addon_hints(raw).symbols
}
