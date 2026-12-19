///|
let patch_0001_wasi : String = "patches/v26.15.0/0001-without-wasi.patch"

///|
let patch_0002_js2c : String = "patches/v26.15.0/0002-js2c-exclude-file.patch"

///|
let patch_0003_zstd_brotli : String = "patches/v26.15.0/0003-without-zstd-brotli.patch"

///|
let patch_0004_js2c_override : String = "patches/v26.15.0/0004-js2c-override-file.patch"

///|
#derive(Eq, Debug)
pub(all) struct ModuleReplacement {
  module_id : String
  upstream_path : String
  moonbit_package : String
  artifact_path : String
}

///|
#derive(Eq, Debug)
pub(all) struct BuildPlan {
  lockfile_version : Int
  profile_name : String
  target : String
  build_mode : String
  upstream_tag : String
  upstream_commit : String
  configure_flags : Array[String]
  patches : Array[String]
  js2c_excludes : Array[String]
  moonbit_replacements : Array[ModuleReplacement]
  included_capabilities : Array[String]
  excluded_capabilities : Array[String]
  strip_binary : Bool
}

///|
fn push_unique(arr : Array[String], val : String) -> Unit {
  if !arr.contains(val) {
    arr.push(val)
  }
}

///|
/// Lower a resolved capability & module-replacement plan into concrete upstream
/// configure.py flags, ordered minimal patch files, physical js2c exclude entries,
/// and per-module MoonBit js2c overrides.
pub fn build_plan(
  reg : @capability.Registry,
  resolved : @resolver.ResolvedPlan,
) -> BuildPlan {
  let flags : Array[String] = []
  let patches : Array[String] = []
  let js2c_excludes : Array[String] = []
  for ex in resolved.excluded {
    match reg.find(ex) {
      Some(cap) => {
        match cap.removal {
          UpstreamFull(flag) | UpstreamNativeOnly(flag) =>
            push_unique(flags, flag)
          PatchFull(flag, patch_path) => {
            push_unique(flags, flag)
            push_unique(patches, patch_path)
          }
          MandatoryBootstrap | Unverified => ()
        }
        if resolved.apply_js2c_excludes {
          for path in cap.js2c_excludes {
            push_unique(js2c_excludes, path)
          }
        }
      }
      None => ()
    }
  }
  if resolved.apply_js2c_excludes && js2c_excludes.length() > 0 {
    push_unique(patches, patch_0002_js2c)
  }

  let rep_reg = @replace.v26_15_0_replacements()
  let moonbit_replacements : Array[ModuleReplacement] = []
  for mod_id in resolved.replace_modules {
    match rep_reg.find(mod_id) {
      Some(m) =>
        moonbit_replacements.push({
          module_id: m.id,
          upstream_path: m.upstream_lib_path,
          moonbit_package: m.moonbit_package,
          artifact_path: m.artifact_path,
        })
      None => ()
    }
  }
  if moonbit_replacements.length() > 0 {
    push_unique(patches, patch_0004_js2c_override)
  }

  // Patch stack ordering: 0004 builds on 0003, 0003 on 0002, 0002 on 0001.
  if patches.contains(patch_0004_js2c_override) {
    push_unique(patches, patch_0003_zstd_brotli)
    push_unique(patches, patch_0002_js2c)
    push_unique(patches, patch_0001_wasi)
  } else if patches.contains(patch_0003_zstd_brotli) {
    push_unique(patches, patch_0002_js2c)
    push_unique(patches, patch_0001_wasi)
  } else if patches.contains(patch_0002_js2c) {
    push_unique(patches, patch_0001_wasi)
  }

  if resolved.static_lib {
    push_unique(flags, "--enable-static")
  } else if resolved.shared {
    push_unique(flags, "--shared")
  }
  if resolved.intl_mode != "" && !resolved.excluded.contains("intl") {
    if resolved.intl_mode == "none" {
      push_unique(flags, "--without-intl")
    } else {
      push_unique(flags, "--with-intl=" + resolved.intl_mode)
    }
  }
  if resolved.lto {
    push_unique(flags, "--enable-lto")
  }
  flags.sort_by(fn(a, b) { a.lexical_compare(b) })
  patches.sort_by(fn(a, b) { a.lexical_compare(b) })
  js2c_excludes.sort_by(fn(a, b) { a.lexical_compare(b) })
  let build_mode = if resolved.static_lib {
    "libnode-static"
  } else if resolved.shared {
    "libnode"
  } else {
    "executable"
  }
  {
    lockfile_version: 1,
    profile_name: resolved.profile_name,
    target: resolved.target,
    build_mode,
    upstream_tag: resolved.upstream_tag,
    upstream_commit: resolved.upstream_commit,
    configure_flags: flags,
    patches,
    js2c_excludes,
    moonbit_replacements,
    included_capabilities: resolved.included,
    excluded_capabilities: resolved.excluded,
    strip_binary: resolved.strip,
  }
}

///|
/// Parse a declarative cute.toml string, verify its upstream pin against `reg`,
/// resolve capabilities & MoonBit replacements, and lower into a deterministic BuildPlan / lockfile.
pub fn plan_from_toml(
  reg : @capability.Registry,
  toml_text : String,
  fallback_name : String,
) -> Result[BuildPlan, String] {
  let parsed = match @profile.parse_toml(toml_text, fallback_name) {
    Ok(p) => p
    Err(e) => return Err(e.message())
  }
  if parsed.upstream_version != reg.upstream_tag {
    return Err(
      "upstream version mismatch: profile pins '" +
      parsed.upstream_version +
      "', registry supports '" +
      reg.upstream_tag +
      "'",
    )
  }
  if parsed.upstream_commit != reg.upstream_commit {
    return Err(
      "upstream commit mismatch: profile pins '" +
      parsed.upstream_commit +
      "', registry pins '" +
      reg.upstream_commit +
      "'",
    )
  }
  match @resolver.resolve(reg, parsed.to_spec()) {
    Ok(res) => Ok(build_plan(reg, res))
    Err(e) => Err(e.message())
  }
}

///|
fn json_str_array(items : Array[String]) -> Json {
  let arr : Array[Json] = []
  for item in items {
    arr.push(Json::string(item))
  }
  Json::array(arr)
}

///|
fn json_replacements_array(items : Array[ModuleReplacement]) -> Json {
  let arr : Array[Json] = []
  for item in items {
    let obj : Map[String, Json] = {
      "module": Json::string(item.module_id),
      "upstream_path": Json::string(item.upstream_path),
      "moonbit_package": Json::string(item.moonbit_package),
      "artifact_path": Json::string(item.artifact_path),
    }
    arr.push(Json::object(obj))
  }
  Json::array(arr)
}

///|
pub fn BuildPlan::to_json_string(self : BuildPlan) -> String {
  let obj : Map[String, Json] = {
    "lockfile_version": Json::number(self.lockfile_version.to_double()),
    "profile": Json::string(self.profile_name),
    "target": Json::string(self.target),
    "build_mode": Json::string(self.build_mode),
    "upstream_tag": Json::string(self.upstream_tag),
    "upstream_commit": Json::string(self.upstream_commit),
    "configure_flags": json_str_array(self.configure_flags),
    "patches": json_str_array(self.patches),
    "js2c_excludes": json_str_array(self.js2c_excludes),
    "moonbit_replacements": json_replacements_array(self.moonbit_replacements),
    "included_capabilities": json_str_array(self.included_capabilities),
    "excluded_capabilities": json_str_array(self.excluded_capabilities),
    "strip_binary": Json::boolean(self.strip_binary),
  }
  Json::object(obj).stringify(indent=2)
}

///|
/// Built-in P0, P1, and MoonBit-module-replacement profiles.
pub fn builtin_profile(name : String) -> @resolver.ProfileSpec? {
  match name {
    "upstream-full" =>
      Some({
        name: "upstream-full",
        include_caps: [],
        exclude_caps: [],
        replace_modules: [],
        shared: false,
        static_lib: false,
        intl_mode: "",
        lto: false,
        strip: false,
        target: "linux-amd64",
        apply_js2c_excludes: false,
      })
    "upstream-minimal" =>
      Some({
        name: "upstream-minimal",
        include_caps: ["core", "filesystem"],
        exclude_caps: [
          "crypto", "tls", "inspector", "intl", "sqlite", "ffi", "amaro",
          "lief", "sea", "npm", "snapshot", "code_cache",
        ],
        replace_modules: [],
        shared: false,
        static_lib: false,
        intl_mode: "",
        lto: false,
        strip: true,
        target: "linux-amd64",
        apply_js2c_excludes: false,
      })
    "cute-minimal" =>
      Some({
        name: "cute-minimal",
        include_caps: ["core", "filesystem"],
        exclude_caps: [
          "crypto", "tls", "inspector", "intl", "sqlite", "ffi", "amaro",
          "lief", "sea", "npm", "snapshot", "code_cache", "wasi",
        ],
        replace_modules: [],
        shared: false,
        static_lib: false,
        intl_mode: "",
        lto: false,
        strip: true,
        target: "linux-amd64",
        apply_js2c_excludes: false,
      })
    "cute-p1-minimal" =>
      Some({
        name: "cute-p1-minimal",
        include_caps: ["core", "filesystem"],
        exclude_caps: [
          "crypto", "tls", "inspector", "intl", "sqlite", "ffi", "amaro",
          "lief", "sea", "npm", "snapshot", "code_cache", "wasi", "brotli",
          "zstd",
        ],
        replace_modules: [],
        shared: false,
        static_lib: false,
        intl_mode: "",
        lto: false,
        strip: true,
        target: "linux-amd64",
        apply_js2c_excludes: true,
      })
    "cute-p1-libnode" =>
      Some({
        name: "cute-p1-libnode",
        include_caps: ["core", "filesystem"],
        exclude_caps: [
          "crypto", "tls", "inspector", "intl", "sqlite", "ffi", "amaro",
          "lief", "sea", "npm", "snapshot", "code_cache", "wasi", "brotli",
          "zstd",
        ],
        replace_modules: [],
        shared: true,
        static_lib: false,
        intl_mode: "",
        lto: false,
        strip: true,
        target: "linux-amd64",
        apply_js2c_excludes: true,
      })
    "cute-desktop" =>
      Some({
        name: "cute-desktop",
        include_caps: ["core", "filesystem", "networking", "http", "tls"],
        exclude_caps: [
          "inspector", "sqlite", "ffi", "amaro", "lief", "sea", "npm", "wasi",
          "brotli", "zstd",
        ],
        replace_modules: [],
        shared: true,
        static_lib: false,
        intl_mode: "",
        lto: true,
        strip: true,
        target: "linux-amd64",
        apply_js2c_excludes: true,
      })
    "cute-cli" =>
      Some({
        name: "cute-cli",
        include_caps: ["core", "filesystem", "networking", "http", "tls"],
        exclude_caps: [
          "inspector", "ffi", "lief", "sea", "npm", "wasi", "brotli", "zstd",
        ],
        replace_modules: [],
        shared: false,
        static_lib: false,
        intl_mode: "",
        lto: true,
        strip: true,
        target: "linux-amd64",
        apply_js2c_excludes: true,
      })
    "cute-emoon" =>
      Some({
        name: "cute-emoon",
        include_caps: [
          "core", "filesystem", "networking", "dns", "http", "http2", "crypto",
          "tls", "compression", "subprocess", "workers", "intl",
        ],
        exclude_caps: [
          "inspector", "sqlite", "ffi", "amaro", "lief", "sea", "npm",
          "snapshot", "code_cache", "wasi", "brotli", "zstd",
        ],
        replace_modules: [],
        shared: false,
        static_lib: true,
        intl_mode: "small-icu",
        lto: false,
        strip: true,
        target: "linux-amd64",
        apply_js2c_excludes: true,
      })
    "cute-moonbit-libnode" =>
      Some({
        name: "cute-moonbit-libnode",
        include_caps: [
          "core", "filesystem", "networking", "dns", "http", "http2", "crypto",
          "tls", "compression", "subprocess", "workers", "intl",
        ],
        exclude_caps: [
          "inspector", "sqlite", "ffi", "amaro", "lief", "sea", "npm",
          "snapshot", "code_cache", "wasi", "brotli", "zstd",
        ],
        replace_modules: ["path", "punycode", "querystring", "string_decoder"],
        shared: false,
        static_lib: true,
        intl_mode: "small-icu",
        lto: false,
        strip: true,
        target: "linux-amd64",
        apply_js2c_excludes: true,
      })
    _ => None
  }
}
