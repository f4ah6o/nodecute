///|
#derive(Eq, Debug)
pub(all) struct BuildPlan {
  profile_name : String
  upstream_tag : String
  upstream_commit : String
  configure_flags : Array[String]
  patches : Array[String]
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
/// Lower a resolved capability plan into concrete upstream configure.py flags
/// and minimal patch files.
pub fn build_plan(
  reg : @capability.Registry,
  resolved : @resolver.ResolvedPlan,
) -> BuildPlan {
  let flags : Array[String] = []
  let patches : Array[String] = []
  for ex in resolved.excluded {
    match reg.find(ex) {
      Some(cap) =>
        match cap.removal {
          UpstreamFull(flag) | UpstreamNativeOnly(flag) =>
            push_unique(flags, flag)
          PatchFull(flag, patch_path) => {
            push_unique(flags, flag)
            push_unique(patches, patch_path)
          }
          MandatoryBootstrap | Unverified => ()
        }
      None => ()
    }
  }
  if resolved.shared {
    push_unique(flags, "--shared")
  }
  if resolved.lto {
    push_unique(flags, "--enable-lto")
  }
  flags.sort_by(fn(a, b) { a.lexical_compare(b) })
  patches.sort_by(fn(a, b) { a.lexical_compare(b) })
  {
    profile_name: resolved.profile_name,
    upstream_tag: resolved.upstream_tag,
    upstream_commit: resolved.upstream_commit,
    configure_flags: flags,
    patches,
    included_capabilities: resolved.included,
    excluded_capabilities: resolved.excluded,
    strip_binary: resolved.strip,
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
pub fn BuildPlan::to_json_string(self : BuildPlan) -> String {
  let obj : Map[String, Json] = {
    "profile": Json::string(self.profile_name),
    "upstream_tag": Json::string(self.upstream_tag),
    "upstream_commit": Json::string(self.upstream_commit),
    "configure_flags": json_str_array(self.configure_flags),
    "patches": json_str_array(self.patches),
    "included_capabilities": json_str_array(self.included_capabilities),
    "excluded_capabilities": json_str_array(self.excluded_capabilities),
    "strip_binary": Json::boolean(self.strip_binary),
  }
  Json::object(obj).stringify(indent=2)
}

///|
/// Built-in P0 comparison profiles matching Section 14 of the project handoff.
pub fn builtin_profile(name : String) -> @resolver.ProfileSpec? {
  match name {
    "upstream-full" =>
      Some({
        name: "upstream-full",
        include_caps: [],
        exclude_caps: [],
        shared: false,
        lto: false,
        strip: false,
      })
    "upstream-minimal" =>
      Some({
        name: "upstream-minimal",
        include_caps: ["core", "filesystem"],
        exclude_caps: [
          "crypto", "tls", "inspector", "intl", "sqlite", "ffi", "amaro",
          "lief", "sea", "npm", "snapshot", "code_cache",
        ],
        shared: false,
        lto: false,
        strip: true,
      })
    "cute-minimal" =>
      Some({
        name: "cute-minimal",
        include_caps: ["core", "filesystem"],
        exclude_caps: [
          "crypto", "tls", "inspector", "intl", "sqlite", "ffi", "amaro",
          "lief", "sea", "npm", "snapshot", "code_cache", "wasi",
        ],
        shared: false,
        lto: false,
        strip: true,
      })
    "cute-desktop" =>
      Some({
        name: "cute-desktop",
        include_caps: ["core", "filesystem", "networking", "http", "tls"],
        exclude_caps: [
          "inspector", "sqlite", "ffi", "amaro", "lief", "sea", "npm", "wasi",
        ],
        shared: true,
        lto: true,
        strip: true,
      })
    "cute-cli" =>
      Some({
        name: "cute-cli",
        include_caps: ["core", "filesystem", "networking", "http", "tls"],
        exclude_caps: ["inspector", "ffi", "lief", "sea", "npm", "wasi"],
        shared: false,
        lto: true,
        strip: true,
      })
    _ => None
  }
}
