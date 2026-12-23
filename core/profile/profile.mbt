///|
/// Parsed declarative cute.toml profile.
#derive(Eq, Debug)
pub(all) struct CuteProfile {
  name : String
  upstream_version : String
  upstream_commit : String
  target_os : String
  target_arch : String
  include_caps : Array[String]
  exclude_caps : Array[String]
  replace_modules : Array[String]
  mode : String
  shared : Bool
  static_lib : Bool
  intl_mode : String
  lto : Bool
  lto_mode : String
  export_policy : String
  gc_sections : Bool
  strip : Bool
  apply_js2c_excludes : Bool
}

///|
#derive(Eq, Debug)
pub(all) enum ProfileError {
  SyntaxError(Int, String)
  UnknownSection(Int, String)
  UnknownKey(Int, String, String)
  InvalidValue(Int, String, String)
  MissingField(String)
  ConflictingBuildOptions(String)
}

///|
pub fn ProfileError::message(self : ProfileError) -> String {
  match self {
    SyntaxError(line, msg) =>
      "cute.toml line " + line.to_string() + ": syntax error: " + msg
    UnknownSection(line, sec) =>
      "cute.toml line " + line.to_string() + ": unknown section [" + sec + "]"
    UnknownKey(line, sec, key) =>
      "cute.toml line " + line.to_string() + ": unknown key '" + key + "' in [" + sec + "]"
    InvalidValue(line, key, msg) =>
      "cute.toml line " + line.to_string() + ": invalid value for '" + key + "': " + msg
    MissingField(field) => "cute.toml: missing required field '" + field + "'"
    ConflictingBuildOptions(msg) => "cute.toml: conflicting build options: " + msg
  }
}

///|
/// Strip inline `#` comments outside double-quoted strings.
fn strip_comment(line : String) -> String {
  let buf = StringBuilder()
  let mut in_quote = false
  let mut escaped = false
  for c in line {
    if escaped {
      buf.write_char(c)
      escaped = false
    } else if c == '\\' && in_quote {
      buf.write_char(c)
      escaped = true
    } else if c == '"' {
      in_quote = !in_quote
      buf.write_char(c)
    } else if c == '#' && !in_quote {
      break
    } else {
      buf.write_char(c)
    }
  }
  buf.to_string().trim().to_owned()
}

///|
fn parse_quoted_string(raw : String) -> String? {
  let s = raw.trim().to_owned()
  if s.length() < 2 {
    return None
  }
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  if chars[0] != '"' || chars[chars.length() - 1] != '"' {
    return None
  }
  let buf = StringBuilder()
  let mut i = 1
  let end = chars.length() - 1
  while i < end {
    let c = chars[i]
    if c == '\\' && i + 1 < end {
      let next = chars[i + 1]
      match next {
        '"' => buf.write_char('"')
        '\\' => buf.write_char('\\')
        'n' => buf.write_char('\n')
        't' => buf.write_char('\t')
        _ => return None
      }
      i += 2
    } else if c == '"' {
      return None
    } else {
      buf.write_char(c)
      i += 1
    }
  }
  Some(buf.to_string())
}

///|
fn parse_bool(raw : String) -> Bool? {
  match raw.trim().to_owned() {
    "true" => Some(true)
    "false" => Some(false)
    _ => None
  }
}

///|
/// Parse a TOML string array literal (`["a", "b"]`, allowing trailing comma).
fn parse_string_array(raw : String) -> Result[Array[String], String] {
  let s = raw.trim().to_owned()
  let chars : Array[Char] = []
  for c in s {
    chars.push(c)
  }
  if chars.length() < 2 || chars[0] != '[' || chars[chars.length() - 1] != ']' {
    return Err("expected array literal [...]")
  }
  let out : Array[String] = []
  let mut i = 1
  let end = chars.length() - 1
  while i < end {
    while i < end && (chars[i] == ' ' || chars[i] == '\t' || chars[i] == '\n' || chars[i] == '\r') {
      i += 1
    }
    if i >= end {
      break
    }
    if chars[i] != '"' {
      return Err("expected quoted string element inside array")
    }
    let elem = StringBuilder()
    elem.write_char('"')
    i += 1
    let mut closed = false
    let mut escaped = false
    while i < end {
      let c = chars[i]
      elem.write_char(c)
      i += 1
      if escaped {
        escaped = false
      } else if c == '\\' {
        escaped = true
      } else if c == '"' {
        closed = true
        break
      }
    }
    if !closed {
      return Err("unterminated string inside array")
    }
    match parse_quoted_string(elem.to_string()) {
      Some(val) => out.push(val)
      None => return Err("invalid escape in array string")
    }
    while i < end && (chars[i] == ' ' || chars[i] == '\t' || chars[i] == '\n' || chars[i] == '\r') {
      i += 1
    }
    if i < end {
      if chars[i] == ',' {
        i += 1
      } else {
        return Err("expected ',' between array elements")
      }
    }
  }
  Ok(out)
}

///|
fn count_unquoted_brackets(s : String) -> Int {
  let mut depth = 0
  let mut in_quote = false
  let mut escaped = false
  for c in s {
    if escaped {
      escaped = false
    } else if c == '\\' && in_quote {
      escaped = true
    } else if c == '"' {
      in_quote = !in_quote
    } else if !in_quote {
      if c == '[' {
        depth += 1
      } else if c == ']' {
        depth -= 1
      }
    }
  }
  depth
}

///|
fn split_key_value(line : String) -> (String, String)? {
  let mut idx = -1
  let mut i = 0
  for c in line {
    if c == '=' {
      idx = i
      break
    }
    i += 1
  }
  if idx <= 0 {
    return None
  }
  let left = StringBuilder()
  let right = StringBuilder()
  let mut pos = 0
  for c in line {
    if pos < idx {
      left.write_char(c)
    } else if pos > idx {
      right.write_char(c)
    }
    pos += 1
  }
  Some((left.to_string().trim().to_owned(), right.to_string().trim().to_owned()))
}

///|
/// Parse and validate a declarative `cute.toml` profile string.
/// Why not a generic dynamic TOML AST: nodecute profiles have a strict schema
/// and must fail loudly on unknown sections, unknown keys, or invalid modes.
pub fn parse_toml(
  text : String,
  fallback_name : String,
) -> Result[CuteProfile, ProfileError] {
  let raw_lines : Array[String] = []
  for part in text.split("\n") {
    raw_lines.push(part.to_owned())
  }

  let mut section = ""
  let mut name = fallback_name
  let mut upstream_version = ""
  let mut upstream_commit = ""
  let mut target_os = "linux"
  let mut target_arch = "amd64"
  let mut include_caps : Array[String] = []
  let mut exclude_caps : Array[String] = []
  let mut replace_modules : Array[String] = []
  let mut mode_opt : String? = None
  let mut shared_opt : Bool? = None
  let mut intl_mode = ""
  let mut lto_mode = "none"
  let mut export_policy = "full"
  let mut gc_sections = false
  let mut strip = true
  let mut apply_js2c_excludes = true

  let mut line_idx = 0
  while line_idx < raw_lines.length() {
    let line_num = line_idx + 1
    let line = strip_comment(raw_lines[line_idx])
    line_idx += 1
    if line.length() == 0 {
      continue
    }
    if line.has_prefix("[") && line.has_suffix("]") {
      let sec_buf = StringBuilder()
      let mut p = 0
      let total = line.length()
      for c in line {
        if p > 0 && p < total - 1 {
          sec_buf.write_char(c)
        }
        p += 1
      }
      let sec = sec_buf.to_string().trim().to_owned()
      match sec {
        "profile" | "upstream" | "target" | "capabilities" | "modules" | "build" =>
          section = sec
        _ => return Err(UnknownSection(line_num, sec))
      }
      continue
    }
    if section.length() == 0 {
      return Err(SyntaxError(line_num, "key-value pair outside any [section]"))
    }
    let (key, val_init) = match split_key_value(line) {
      Some(pair) => pair
      None => return Err(SyntaxError(line_num, "expected key = value"))
    }
    let mut val = val_init

    // Collect multi-line array literals until bracket depth reaches 0.
    if val.has_prefix("[") {
      let mut depth = count_unquoted_brackets(val)
      while depth > 0 && line_idx < raw_lines.length() {
        let cont = strip_comment(raw_lines[line_idx])
        line_idx += 1
        if cont.length() > 0 {
          val = val + " " + cont
          depth += count_unquoted_brackets(cont)
        }
      }
      if depth != 0 {
        return Err(SyntaxError(line_num, "unclosed array literal for '" + key + "'"))
      }
    }

    match (section, key) {
      ("profile", "name") =>
        match parse_quoted_string(val) {
          Some(v) => name = v
          None => return Err(InvalidValue(line_num, key, "expected quoted string"))
        }
      ("upstream", "version") =>
        match parse_quoted_string(val) {
          Some(v) => upstream_version = v
          None => return Err(InvalidValue(line_num, key, "expected quoted string"))
        }
      ("upstream", "commit") =>
        match parse_quoted_string(val) {
          Some(v) => upstream_commit = v
          None => return Err(InvalidValue(line_num, key, "expected quoted string"))
        }
      ("target", "os") =>
        match parse_quoted_string(val) {
          Some("linux") => target_os = "linux"
          Some("darwin") => target_os = "darwin"
          _ =>
            return Err(
              InvalidValue(
                line_num,
                key,
                "expected \"linux\" or \"darwin\"",
              ),
            )
        }
      ("target", "arch") =>
        match parse_quoted_string(val) {
          Some("amd64") => target_arch = "amd64"
          Some("x64") => target_arch = "x64"
          Some("arm64") => target_arch = "arm64"
          Some("aarch64") => target_arch = "aarch64"
          _ =>
            return Err(
              InvalidValue(
                line_num,
                key,
                "expected \"amd64\", \"x64\", \"arm64\", or \"aarch64\"",
              ),
            )
        }
      ("capabilities", "include") =>
        match parse_string_array(val) {
          Ok(arr) => include_caps = arr
          Err(msg) => return Err(InvalidValue(line_num, key, msg))
        }
      ("capabilities", "exclude") =>
        match parse_string_array(val) {
          Ok(arr) => exclude_caps = arr
          Err(msg) => return Err(InvalidValue(line_num, key, msg))
        }
      ("modules", "replace") =>
        match parse_string_array(val) {
          Ok(arr) => replace_modules = arr
          Err(msg) => return Err(InvalidValue(line_num, key, msg))
        }
      ("build", "mode") =>
        match parse_quoted_string(val) {
          Some("executable") => mode_opt = Some("executable")
          Some("libnode") => mode_opt = Some("libnode")
          Some("libnode-static") => mode_opt = Some("libnode-static")
          _ =>
            return Err(
              InvalidValue(
                line_num,
                key,
                "expected \"executable\", \"libnode\", or \"libnode-static\"",
              ),
            )
        }
      ("build", "intl") =>
        match parse_quoted_string(val) {
          Some("small-icu") => intl_mode = "small-icu"
          Some("full-icu") => intl_mode = "full-icu"
          Some("system-icu") => intl_mode = "system-icu"
          Some("none") => intl_mode = "none"
          _ =>
            return Err(
              InvalidValue(
                line_num,
                key,
                "expected \"small-icu\", \"full-icu\", \"system-icu\", or \"none\"",
              ),
            )
        }
      ("build", "shared") =>
        match parse_bool(val) {
          Some(b) => shared_opt = Some(b)
          None => return Err(InvalidValue(line_num, key, "expected true or false"))
        }
      ("build", "lto") =>
        match parse_bool(val) {
          Some(true) => lto_mode = "full"
          Some(false) => lto_mode = "none"
          None =>
            match parse_quoted_string(val) {
              Some("none") => lto_mode = "none"
              Some("thin") => lto_mode = "thin"
              Some("full") => lto_mode = "full"
              _ =>
                return Err(
                  InvalidValue(
                    line_num,
                    key,
                    "expected true, false, \"none\", \"thin\", or \"full\"",
                  ),
                )
            }
        }
      ("build", "export_policy") =>
        match parse_quoted_string(val) {
          Some("none") => export_policy = "none"
          Some("napi-only") => export_policy = "napi-only"
          Some("full") => export_policy = "full"
          _ =>
            return Err(
              InvalidValue(
                line_num,
                key,
                "expected \"none\", \"napi-only\", or \"full\"",
              ),
            )
        }
      ("build", "gc_sections") =>
        match parse_bool(val) {
          Some(b) => gc_sections = b
          None => return Err(InvalidValue(line_num, key, "expected true or false"))
        }
      ("build", "strip") =>
        match parse_bool(val) {
          Some(b) => strip = b
          None => return Err(InvalidValue(line_num, key, "expected true or false"))
        }
      ("build", "js2c_prune") =>
        match parse_bool(val) {
          Some(b) => apply_js2c_excludes = b
          None => return Err(InvalidValue(line_num, key, "expected true or false"))
        }
      _ => return Err(UnknownKey(line_num, section, key))
    }
  }

  if upstream_version.length() == 0 {
    return Err(MissingField("upstream.version"))
  }
  if upstream_commit.length() == 0 {
    return Err(MissingField("upstream.commit"))
  }

  let (mode, shared, static_lib) = match (mode_opt, shared_opt) {
    (Some("libnode"), Some(false)) =>
      return Err(
        ConflictingBuildOptions("mode = \"libnode\" conflicts with shared = false"),
      )
    (Some("libnode-static"), Some(true)) =>
      return Err(
        ConflictingBuildOptions("mode = \"libnode-static\" conflicts with shared = true"),
      )
    (Some("executable"), Some(true)) =>
      return Err(
        ConflictingBuildOptions("mode = \"executable\" conflicts with shared = true"),
      )
    (Some("libnode"), _) => ("libnode", true, false)
    (Some("libnode-static"), _) => ("libnode-static", false, true)
    (Some("executable"), _) => ("executable", false, false)
    (None, Some(true)) => ("libnode", true, false)
    (None, _) => ("executable", false, false)
    (Some(other), _) => return Err(ConflictingBuildOptions("invalid mode: " + other))
  }

  if intl_mode != "" && intl_mode != "none" && exclude_caps.contains("intl") {
    return Err(
      ConflictingBuildOptions(
        "build.intl = \"" + intl_mode + "\" conflicts with excluding capability \"intl\"",
      ),
    )
  }

  Ok({
    name,
    upstream_version,
    upstream_commit,
    target_os,
    target_arch,
    include_caps,
    exclude_caps,
    replace_modules,
    mode,
    shared,
    static_lib,
    intl_mode,
    lto: lto_mode != "none",
    lto_mode,
    export_policy,
    gc_sections,
    strip,
    apply_js2c_excludes,
  })
}

///|
pub fn CuteProfile::target_triple(self : CuteProfile) -> String {
  self.target_os + "-" + self.target_arch
}

///|
pub fn CuteProfile::to_spec(self : CuteProfile) -> @resolver.ProfileSpec {
  {
    name: self.name,
    include_caps: self.include_caps,
    exclude_caps: self.exclude_caps,
    replace_modules: self.replace_modules,
    shared: self.shared,
    static_lib: self.static_lib,
    intl_mode: self.intl_mode,
    lto: self.lto,
    lto_mode: self.lto_mode,
    export_policy: self.export_policy,
    gc_sections: self.gc_sections,
    strip: self.strip,
    target: self.target_triple(),
    apply_js2c_excludes: self.apply_js2c_excludes,
  }
}
