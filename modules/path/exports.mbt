///|
/// CJS exports for nodecute's `lib/path.js` adapter (POSIX + Win32 + matchesGlob).

#export_name("normalize")
pub fn export_normalize(path : String, windows : Bool) -> String {
  normalize(path, windows)
}

///|
#export_name("join")
pub fn export_join(parts : FixedArray[String], windows : Bool) -> String {
  join(parts, windows)
}

///|
#export_name("resolve")
pub fn export_resolve(
  count : Int32,
  arg : (Int32) -> String,
  cwd : (String) -> String,
  windows : Bool,
) -> String {
  resolve(count, arg, cwd, windows)
}

///|
#export_name("relative")
pub fn export_relative(from : String, to : String, windows : Bool) -> String {
  relative(from, to, windows)
}

///|
#export_name("absolute")
pub fn export_absolute(path : String, windows : Bool) -> Bool {
  absolute(path, windows)
}

///|
#export_name("dirname")
pub fn export_dirname(path : String, windows : Bool) -> String {
  dirname(path, windows)
}

///|
#export_name("basename")
pub fn export_basename(path : String, suffix : String, windows : Bool) -> String {
  basename(path, suffix, windows)
}

///|
#export_name("extname")
pub fn export_extname(path : String, windows : Bool) -> String {
  extname(path, windows)
}

///|
#export_name("parse")
pub fn export_parse(path : String, windows : Bool) -> FixedArray[String] {
  parse(path, windows)
}

///|
#export_name("format")
pub fn export_format(
  dir : String,
  is_root : Bool,
  base : String,
  name : String,
  ext : String,
  windows : Bool,
) -> String {
  format(dir, is_root, base, name, ext, windows)
}

///|
#export_name("namespaced")
pub fn export_namespaced(path : String, resolved : String) -> String {
  namespaced(path, resolved)
}

///|
#export_name("matchesGlob")
pub fn export_matches_glob(path : String, pattern : String, windows : Bool) -> Bool {
  matches_glob(path, pattern, windows)
}
