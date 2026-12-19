///|
/// Pure MoonBit implementation of POSIX path algorithms for Node.js `node:path`.
/// Compiles cleanly on both `--target native` and `--target js` (CJS).

fn to_chars(s : String) -> Array[Char] {
  let out : Array[Char] = []
  for c in s {
    out.push(c)
  }
  out
}

///|
fn slice_str(chars : Array[Char], start : Int, end : Int) -> String {
  let buf = StringBuilder()
  let mut i = start
  while i < end && i < chars.length() {
    buf.write_char(chars[i])
    i += 1
  }
  buf.to_string()
}

///|
/// Determine whether a POSIX path is absolute.
#export_name("posixIsAbsolute")
pub fn posix_is_absolute(path : String) -> Bool {
  path.has_prefix("/")
}

///|
/// Normalize a POSIX path, resolving `..` and `.` segments and collapsing slashes.
#export_name("posixNormalize")
pub fn posix_normalize(path : String) -> String {
  if path.length() == 0 {
    return "."
  }
  let is_abs = path.has_prefix("/")
  let trailing_sep = path.has_suffix("/")

  let segments : Array[String] = []
  for part in path.split("/") {
    let seg = part.to_owned()
    if seg.length() == 0 || seg == "." {
      continue
    } else if seg == ".." {
      if segments.length() > 0 && segments[segments.length() - 1] != ".." {
        let _ = segments.pop()
      } else if !is_abs {
        segments.push("..")
      }
    } else {
      segments.push(seg)
    }
  }

  let mut res = segments.join("/")
  if res.length() == 0 {
    if is_abs {
      return "/"
    }
    if trailing_sep {
      return "./"
    }
    return "."
  }
  if trailing_sep {
    res = res + "/"
  }
  if is_abs {
    "/" + res
  } else {
    res
  }
}

///|
/// Join an array of POSIX path segments and normalize the result.
pub fn posix_join(parts : Array[String]) -> String {
  let non_empty : Array[String] = []
  for p in parts {
    if p.length() > 0 {
      non_empty.push(p)
    }
  }
  if non_empty.length() == 0 {
    return "."
  }
  posix_normalize(non_empty.join("/"))
}

///|
/// Resolve a sequence of POSIX paths from right to left against `cwd`.
pub fn posix_resolve(parts : Array[String], cwd : String) -> String {
  let mut resolved = ""
  let mut resolved_abs = false
  let mut i = parts.length() - 1
  while i >= 0 && !resolved_abs {
    let p = parts[i]
    if p.length() > 0 {
      if resolved.length() == 0 {
        resolved = p
      } else {
        resolved = p + "/" + resolved
      }
      resolved_abs = p.has_prefix("/")
    }
    i -= 1
  }
  if !resolved_abs {
    if resolved.length() == 0 {
      resolved = cwd
    } else {
      resolved = cwd + "/" + resolved
    }
    resolved_abs = cwd.has_prefix("/")
  }
  let norm = posix_normalize(resolved)
  if norm.length() > 1 && norm.has_suffix("/") {
    let chars = to_chars(norm)
    slice_str(chars, 0, chars.length() - 1)
  } else if norm == "." && resolved_abs {
    "/"
  } else {
    norm
  }
}

///|
/// Return the directory name of a POSIX path.
#export_name("posixDirname")
pub fn posix_dirname(path : String) -> String {
  let chars = to_chars(path)
  let len = chars.length()
  if len == 0 {
    return "."
  }
  let has_root = chars[0] == '/'
  let mut end = -1
  let mut matched_slash = true
  let mut i = len - 1
  while i >= 1 {
    if chars[i] == '/' {
      if !matched_slash {
        end = i
        break
      }
    } else {
      matched_slash = false
    }
    i -= 1
  }
  if end == -1 {
    if has_root {
      "/"
    } else {
      "."
    }
  } else if has_root && end == 1 {
    "//"
  } else {
    slice_str(chars, 0, end)
  }
}

///|
/// Return the last portion of a POSIX path, optionally stripping `suffix`.
#export_name("posixBasename")
pub fn posix_basename(path : String, suffix : String) -> String {
  let chars = to_chars(path)
  let len = chars.length()
  if len == 0 {
    return ""
  }
  let mut end = len
  while end > 0 && chars[end - 1] == '/' {
    end -= 1
  }
  if end == 0 {
    return ""
  }
  let mut start = end
  while start > 0 && chars[start - 1] != '/' {
    start -= 1
  }
  let base = slice_str(chars, start, end)
  if suffix.length() > 0 && base.has_suffix(suffix) && base.length() >= suffix.length() {
    let bchars = to_chars(base)
    slice_str(bchars, 0, bchars.length() - suffix.length())
  } else {
    base
  }
}

///|
/// Return the extension of a POSIX path (from the last `.` to end of basename).
#export_name("posixExtname")
pub fn posix_extname(path : String) -> String {
  let base = posix_basename(path, "")
  let chars = to_chars(base)
  let len = chars.length()
  if len <= 1 {
    return ""
  }
  let mut last_dot = -1
  for i = len - 1; i >= 0; i = i - 1 {
    if chars[i] == '.' {
      last_dot = i
      break
    }
  }
  if last_dot <= 0 {
    return ""
  }
  // Ignore leading dot-only names like ".."
  let mut all_dots = true
  for i = 0; i < last_dot; i = i + 1 {
    if chars[i] != '.' {
      all_dots = false
      break
    }
  }
  if all_dots && last_dot == 1 && chars[0] == '.' && len == 2 {
    return ""
  }
  slice_str(chars, last_dot, len)
}

///|
/// Compute the relative POSIX path from `from` to `to` (both normalized against `cwd`).
#export_name("posixRelative")
pub fn posix_relative(from : String, to : String, cwd : String) -> String {
  let abs_from = posix_resolve([from], cwd)
  let abs_to = posix_resolve([to], cwd)
  if abs_from == abs_to {
    return ""
  }
  let from_parts : Array[String] = []
  for p in abs_from.split("/") {
    let s = p.to_owned()
    if s.length() > 0 {
      from_parts.push(s)
    }
  }
  let to_parts : Array[String] = []
  for p in abs_to.split("/") {
    let s = p.to_owned()
    if s.length() > 0 {
      to_parts.push(s)
    }
  }
  let min_len = if from_parts.length() < to_parts.length() {
    from_parts.length()
  } else {
    to_parts.length()
  }
  let mut common = 0
  while common < min_len && from_parts[common] == to_parts[common] {
    common += 1
  }
  let out : Array[String] = []
  for _i = common; _i < from_parts.length(); _i = _i + 1 {
    out.push("..")
  }
  for j = common; j < to_parts.length(); j = j + 1 {
    out.push(to_parts[j])
  }
  out.join("/")
}

///|
/// JS interop entrypoint: join a JSON array of path segments.
#export_name("posixJoinJson")
pub fn posix_join_json(parts_json : String) -> String {
  let parsed = try {
    @json.parse(parts_json)
  } catch {
    _ => return "."
  }
  match parsed {
    Array(items) => {
      let parts : Array[String] = []
      for item in items {
        match item {
          String(s) => parts.push(s)
          _ => ()
        }
      }
      posix_join(parts)
    }
    _ => "."
  }
}

///|
/// JS interop entrypoint: resolve a JSON array of path segments against `cwd`.
#export_name("posixResolveJson")
pub fn posix_resolve_json(parts_json : String, cwd : String) -> String {
  let parsed = try {
    @json.parse(parts_json)
  } catch {
    _ => return posix_resolve([], cwd)
  }
  match parsed {
    Array(items) => {
      let parts : Array[String] = []
      for item in items {
        match item {
          String(s) => parts.push(s)
          _ => ()
        }
      }
      posix_resolve(parts, cwd)
    }
    _ => posix_resolve([], cwd)
  }
}
