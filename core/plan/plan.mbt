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
  implicitly_excluded_capabilities : Array[String]
  export_policy : String
  gc_sections : Bool
  lto : String
  compile_flags : Array[String]
  link_flags : Array[String]
  strip_binary : Bool
}

///|
fn push_unique(arr : Array[String], val : String) -> Unit {
  if !arr.contains(val) {
    arr.push(val)
  }
}

///|
fn check_no_duplicates(
  items : Array[String],
  field_name : String,
  errors : Array[String],
) -> Unit {
  let seen : Array[String] = []
  for item in items {
    if item == "" {
      errors.push(field_name + " contains an empty string")
    } else if seen.contains(item) {
      errors.push("duplicate entry '" + item + "' in " + field_name)
    } else {
      seen.push(item)
    }
  }
}

///|
fn matches_js2c_exclude(path : String, excludes : Array[String]) -> Bool {
  for ex in excludes {
    if ex.has_suffix("/") {
      if path.has_prefix(ex) {
        return true
      }
    } else if path == ex {
      return true
    }
  }
  false
}

///|
/// Automatically verify internal consistency between `included_capabilities`,
/// `excluded_capabilities`, `implicitly_excluded_capabilities`, `configure_flags`,
/// `patches`, `js2c_excludes`, and `moonbit_replacements`.
/// Catches silent drift where a capability claims to be included even though its
/// configure flag or builtin JS module is actually disabled/excluded.
pub fn BuildPlan::verify_consistency(
  self : BuildPlan,
  reg : @capability.Registry,
) -> Result[Unit, Array[String]] {
  let errors : Array[String] = []

  // 0. Lockfile header, target, and upstream pin checks.
  if self.lockfile_version != 1 {
    errors.push(
      "unsupported lockfile_version: " + self.lockfile_version.to_string(),
    )
  }
  if self.profile_name == "" {
    errors.push("profile must be a non-empty string")
  }
  if self.target == "" {
    errors.push("target must be a non-empty string")
  } else {
    let parts : Array[String] = []
    for p in self.target.split("-") {
      parts.push(p.to_owned())
    }
    if parts.length() != 2 {
      errors.push(
        "invalid target triple '" + self.target + "' (expected '<os>-<arch>')",
      )
    } else {
      let os = parts[0]
      let arch = parts[1]
      if os != "linux" && os != "darwin" {
        errors.push(
          "unsupported target os '" + os + "' in target '" + self.target + "'",
        )
      }
      if arch != "amd64" &&
        arch != "x64" &&
        arch != "arm64" &&
        arch != "aarch64" {
        errors.push(
          "unsupported target arch '" +
          arch +
          "' in target '" +
          self.target +
          "'",
        )
      }
    }
  }
  if self.upstream_tag != reg.upstream_tag {
    errors.push(
      "upstream_tag mismatch: got '" +
      self.upstream_tag +
      "', expected '" +
      reg.upstream_tag +
      "'",
    )
  }
  if self.upstream_commit != reg.upstream_commit {
    errors.push(
      "upstream_commit mismatch: got '" +
      self.upstream_commit +
      "', expected '" +
      reg.upstream_commit +
      "'",
    )
  }

  // 1. Duplicate checks, disjointness, and full partition over registry capabilities.
  check_no_duplicates(self.configure_flags, "configure_flags", errors)
  check_no_duplicates(self.patches, "patches", errors)
  check_no_duplicates(self.js2c_excludes, "js2c_excludes", errors)
  check_no_duplicates(
    self.included_capabilities, "included_capabilities", errors,
  )
  check_no_duplicates(
    self.excluded_capabilities, "excluded_capabilities", errors,
  )
  check_no_duplicates(
    self.implicitly_excluded_capabilities, "implicitly_excluded_capabilities",
    errors,
  )
  check_no_duplicates(self.compile_flags, "compile_flags", errors)
  check_no_duplicates(self.link_flags, "link_flags", errors)

  for cap_id in self.included_capabilities {
    if self.excluded_capabilities.contains(cap_id) {
      errors.push(
        "capability '" + cap_id + "' appears in both included and excluded lists",
      )
    }
  }
  for cap_id in self.excluded_capabilities {
    match reg.find(cap_id) {
      None =>
        errors.push("unknown capability in excluded_capabilities: " + cap_id)
      Some(cap) =>
        if cap.mandatory {
          errors.push(
            "mandatory capability '" +
            cap_id +
            "' cannot appear in excluded_capabilities",
          )
        }
    }
  }
  for cap_id in self.implicitly_excluded_capabilities {
    if reg.find(cap_id) is None {
      errors.push(
        "unknown capability in implicitly_excluded_capabilities: " + cap_id,
      )
    }
    if !self.excluded_capabilities.contains(cap_id) {
      errors.push(
        "implicitly excluded capability '" +
        cap_id +
        "' is missing from excluded_capabilities",
      )
    }
  }
  for cap_id in reg.all_ids() {
    let in_inc = self.included_capabilities.contains(cap_id)
    let in_exc = self.excluded_capabilities.contains(cap_id)
    if !in_inc && !in_exc {
      errors.push(
        "capability '" + cap_id + "' is neither included nor excluded",
      )
    }
  }
  for mand_id in reg.mandatory_ids() {
    if !self.included_capabilities.contains(mand_id) {
      errors.push(
        "mandatory capability '" +
        mand_id +
        "' is missing from included_capabilities",
      )
    }
  }

  // 2. Every included capability must have:
  //    - all Required/Bootstrap dependencies included
  //    - its removal configure flag absent from configure_flags
  //    - none of its js_modules stripped by js2c_excludes
  for cap_id in self.included_capabilities {
    match reg.find(cap_id) {
      None =>
        errors.push("unknown capability in included_capabilities: " + cap_id)
      Some(cap) => {
        for dep in cap.deps {
          match dep.kind {
            Required | Bootstrap =>
              if !self.included_capabilities.contains(dep.target) {
                errors.push(
                  "included capability '" +
                  cap_id +
                  "' depends on excluded capability '" +
                  dep.target +
                  "'",
                )
              }
            Conditional | Platform | Dynamic => ()
          }
        }
        match cap.removal.configure_flag() {
          Some(flag) =>
            if self.configure_flags.contains(flag) {
              errors.push(
                "included capability '" +
                cap_id +
                "' conflicts with configure flag '" +
                flag +
                "'",
              )
            }
          None => ()
        }
        for mod_name in cap.js_modules {
          let lib_path = "lib/" + mod_name + ".js"
          if matches_js2c_exclude(lib_path, self.js2c_excludes) {
            errors.push(
              "included capability '" +
              cap_id +
              "' has builtin module '" +
              lib_path +
              "' excluded by js2c_excludes",
            )
          }
        }
      }
    }
  }

  // 3. Patch stack ordering and required patch presence.
  for i = 1; i < self.patches.length(); i = i + 1 {
    if self.patches[i - 1].lexical_compare(self.patches[i]) > 0 {
      errors.push(
        "patches are not in canonical ascending order: '" +
        self.patches[i - 1] +
        "' before '" +
        self.patches[i] +
        "'",
      )
    }
  }
  for cap_id in self.excluded_capabilities {
    match reg.find(cap_id) {
      Some(cap) =>
        match cap.removal {
          PatchFull(flag, patch_path) => {
            if !self.configure_flags.contains(flag) {
              errors.push(
                "excluded capability '" +
                cap_id +
                "' is missing required configure flag '" +
                flag +
                "'",
              )
            }
            if !self.patches.contains(patch_path) {
              errors.push(
                "excluded capability '" +
                cap_id +
                "' is missing required patch '" +
                patch_path +
                "'",
              )
            }
          }
          UpstreamFull(flag) | UpstreamNativeOnly(flag) =>
            if !self.configure_flags.contains(flag) {
              errors.push(
                "excluded capability '" +
                cap_id +
                "' is missing required configure flag '" +
                flag +
                "'",
              )
            }
          MandatoryBootstrap | Unverified => ()
        }
      None => ()
    }
  }
  if self.js2c_excludes.length() > 0 && !self.patches.contains(patch_0002_js2c) {
    errors.push(
      "js2c_excludes is non-empty but required patch '" +
      patch_0002_js2c +
      "' is missing",
    )
  }
  if self.moonbit_replacements.length() > 0 &&
    !self.patches.contains(patch_0004_js2c_override) {
    errors.push(
      "moonbit_replacements is non-empty but required patch '" +
      patch_0004_js2c_override +
      "' is missing",
    )
  }

  // 4. Intl flag consistency.
  let has_without_intl = self.configure_flags.contains("--without-intl")
  let mut has_with_intl = false
  for f in self.configure_flags {
    if f.has_prefix("--with-intl=") {
      has_with_intl = true
    }
  }
  if has_without_intl && has_with_intl {
    errors.push("configure_flags contains both --without-intl and --with-intl=*")
  }
  if self.excluded_capabilities.contains("intl") && has_with_intl {
    errors.push("excluded capability 'intl' conflicts with --with-intl=*")
  }
  if self.included_capabilities.contains("intl") && has_without_intl {
    errors.push("included capability 'intl' conflicts with --without-intl")
  }

  // 5. Build mode vs link flags consistency.
  let has_shared = self.configure_flags.contains("--shared")
  let has_static = self.configure_flags.contains("--enable-static")
  match self.build_mode {
    "libnode" =>
      if !has_shared || has_static {
        errors.push(
          "build_mode 'libnode' requires --shared and forbids --enable-static",
        )
      }
    "libnode-static" =>
      if !has_static || has_shared {
        errors.push(
          "build_mode 'libnode-static' requires --enable-static and forbids --shared",
        )
      }
    "executable" =>
      if has_shared || has_static {
        errors.push("build_mode 'executable' forbids --shared and --enable-static")
      }
    other => errors.push("unknown build_mode: " + other)
  }

  // 5b. Export policy, section GC, and LTO consistency.
  match self.export_policy {
    "none" | "napi-only" | "full" => ()
    other => errors.push("unknown export_policy: " + other)
  }
  match self.lto {
    "none" | "thin" | "full" => ()
    other => errors.push("unknown lto mode: " + other)
  }
  let has_enable_lto = self.configure_flags.contains("--enable-lto")
  if self.lto == "full" && !has_enable_lto {
    errors.push("lto 'full' requires --enable-lto in configure_flags")
  } else if self.lto != "full" && has_enable_lto {
    errors.push("lto '" + self.lto + "' forbids --enable-lto in configure_flags")
  }
  let expected_compile = compute_compile_flags(self.gc_sections, self.lto)
  if self.compile_flags != expected_compile {
    errors.push(
      "compile_flags mismatch: got [" +
      self.compile_flags.join(", ") +
      "], expected [" +
      expected_compile.join(", ") +
      "]",
    )
  }
  let expected_link = compute_link_flags(
    self.target,
    self.export_policy,
    self.gc_sections,
    self.lto,
  )
  if self.link_flags != expected_link {
    errors.push(
      "link_flags mismatch: got [" +
      self.link_flags.join(", ") +
      "], expected [" +
      expected_link.join(", ") +
      "]",
    )
  }

  // 6. MoonBit replacements must belong to included capabilities, match registry metadata,
  //    have no duplicates, and not be js2c-excluded.
  let rep_reg = @replace.v26_15_0_replacements()
  let seen_reps : Array[String] = []
  for rep in self.moonbit_replacements {
    if seen_reps.contains(rep.module_id) {
      errors.push("duplicate moonbit replacement module: " + rep.module_id)
    } else {
      seen_reps.push(rep.module_id)
    }
    match rep_reg.find(rep.module_id) {
      None =>
        errors.push("unknown moonbit replacement module: " + rep.module_id)
      Some(m) => {
        if rep.upstream_path != m.upstream_lib_path {
          errors.push(
            "moonbit replacement '" +
            rep.module_id +
            "' upstream_path mismatch: got '" +
            rep.upstream_path +
            "', expected '" +
            m.upstream_lib_path +
            "'",
          )
        }
        if rep.moonbit_package != m.moonbit_package {
          errors.push(
            "moonbit replacement '" +
            rep.module_id +
            "' moonbit_package mismatch: got '" +
            rep.moonbit_package +
            "', expected '" +
            m.moonbit_package +
            "'",
          )
        }
        if rep.artifact_path != m.artifact_path {
          errors.push(
            "moonbit replacement '" +
            rep.module_id +
            "' artifact_path mismatch: got '" +
            rep.artifact_path +
            "', expected '" +
            m.artifact_path +
            "'",
          )
        }
        if !self.included_capabilities.contains(m.capability) {
          errors.push(
            "moonbit replacement '" +
            rep.module_id +
            "' belongs to excluded capability '" +
            m.capability +
            "'",
          )
        }
        if matches_js2c_exclude(rep.upstream_path, self.js2c_excludes) {
          errors.push(
            "moonbit replacement '" +
            rep.module_id +
            "' target '" +
            rep.upstream_path +
            "' is excluded by js2c_excludes",
          )
        }
      }
    }
  }

  if errors.is_empty() {
    Ok(())
  } else {
    Err(errors)
  }
}

///|
fn require_json_string(
  obj : Map[String, Json],
  key : String,
  errors : Array[String],
) -> String {
  match obj.get(key) {
    Some(String(s)) => s
    Some(_) => {
      errors.push("field '" + key + "' must be a string")
      ""
    }
    None => {
      errors.push("missing required field '" + key + "'")
      ""
    }
  }
}

///|
fn require_json_bool(
  obj : Map[String, Json],
  key : String,
  errors : Array[String],
) -> Bool {
  match obj.get(key) {
    Some(True) => true
    Some(False) => false
    Some(_) => {
      errors.push("field '" + key + "' must be a boolean")
      false
    }
    None => {
      errors.push("missing required field '" + key + "'")
      false
    }
  }
}

///|
fn require_json_int(
  obj : Map[String, Json],
  key : String,
  errors : Array[String],
) -> Int {
  match obj.get(key) {
    Some(Number(n, ..)) => {
      let i = n.to_int()
      if i.to_double() != n {
        errors.push("field '" + key + "' must be an integer")
        -1
      } else {
        i
      }
    }
    Some(_) => {
      errors.push("field '" + key + "' must be an integer")
      -1
    }
    None => {
      errors.push("missing required field '" + key + "'")
      -1
    }
  }
}

///|
fn require_json_str_array(
  obj : Map[String, Json],
  key : String,
  errors : Array[String],
) -> Array[String] {
  let out : Array[String] = []
  match obj.get(key) {
    Some(Array(items)) =>
      for idx = 0; idx < items.length(); idx = idx + 1 {
        match items[idx] {
          String(s) => out.push(s)
          _ =>
            errors.push(
              "field '" + key + "[" + idx.to_string() + "]' must be a string",
            )
        }
      }
    Some(_) => errors.push("field '" + key + "' must be an array of strings")
    None => errors.push("missing required field '" + key + "'")
  }
  out
}

///|
fn require_json_replacements(
  obj : Map[String, Json],
  key : String,
  errors : Array[String],
) -> Array[ModuleReplacement] {
  let out : Array[ModuleReplacement] = []
  match obj.get(key) {
    Some(Array(items)) =>
      for idx = 0; idx < items.length(); idx = idx + 1 {
        match items[idx] {
          Object(m) => {
            let prefix = key + "[" + idx.to_string() + "]"
            let allowed = [
              "module", "upstream_path", "moonbit_package", "artifact_path",
            ]
            for entry in m {
              if !allowed.contains(entry.0) {
                errors.push(
                  "unknown field '" + entry.0 + "' in " + prefix,
                )
              }
            }
            let module_id = require_json_string(m, "module", errors)
            let upstream_path = require_json_string(m, "upstream_path", errors)
            let moonbit_package = require_json_string(
              m, "moonbit_package", errors,
            )
            let artifact_path = require_json_string(m, "artifact_path", errors)
            out.push({
              module_id,
              upstream_path,
              moonbit_package,
              artifact_path,
            })
          }
          _ =>
            errors.push(
              "field '" + key + "[" + idx.to_string() + "]' must be an object",
            )
        }
      }
    Some(_) => errors.push("field '" + key + "' must be an array")
    None => errors.push("missing required field '" + key + "'")
  }
  out
}

///|
/// Strictly parse and validate a BuildPlan JSON lockfile against `reg`.
/// Why not default missing arrays to empty: silent defaults let truncated or
/// malformed plans bypass capability, patch, and replacement verification.
pub fn BuildPlan::from_json_string(
  json_text : String,
  reg : @capability.Registry,
) -> Result[BuildPlan, Array[String]] {
  let parsed : Json = @json.parse(json_text) catch {
    err => return Err(["invalid BuildPlan JSON: " + err.to_string()])
  }
  let obj = match parsed {
    Object(m) => m
    _ => return Err(["BuildPlan JSON root must be an object"])
  }
  let errors : Array[String] = []
  let allowed_keys = [
    "lockfile_version", "profile", "target", "build_mode", "upstream_tag",
    "upstream_commit", "configure_flags", "patches", "js2c_excludes",
    "moonbit_replacements", "included_capabilities", "excluded_capabilities",
    "implicitly_excluded_capabilities", "export_policy", "gc_sections", "lto",
    "compile_flags", "link_flags", "strip_binary",
  ]
  for entry in obj {
    if !allowed_keys.contains(entry.0) {
      errors.push("unknown top-level BuildPlan field '" + entry.0 + "'")
    }
  }
  let lockfile_version = require_json_int(obj, "lockfile_version", errors)
  let profile_name = require_json_string(obj, "profile", errors)
  let target = require_json_string(obj, "target", errors)
  let build_mode = require_json_string(obj, "build_mode", errors)
  let upstream_tag = require_json_string(obj, "upstream_tag", errors)
  let upstream_commit = require_json_string(obj, "upstream_commit", errors)
  let configure_flags = require_json_str_array(obj, "configure_flags", errors)
  let patches = require_json_str_array(obj, "patches", errors)
  let js2c_excludes = require_json_str_array(obj, "js2c_excludes", errors)
  let moonbit_replacements = require_json_replacements(
    obj, "moonbit_replacements", errors,
  )
  let included_capabilities = require_json_str_array(
    obj, "included_capabilities", errors,
  )
  let excluded_capabilities = require_json_str_array(
    obj, "excluded_capabilities", errors,
  )
  let implicitly_excluded_capabilities = require_json_str_array(
    obj, "implicitly_excluded_capabilities", errors,
  )
  let export_policy = require_json_string(obj, "export_policy", errors)
  let gc_sections = require_json_bool(obj, "gc_sections", errors)
  let lto = require_json_string(obj, "lto", errors)
  let compile_flags = require_json_str_array(obj, "compile_flags", errors)
  let link_flags = require_json_str_array(obj, "link_flags", errors)
  let strip_binary = require_json_bool(obj, "strip_binary", errors)

  if !errors.is_empty() {
    return Err(errors)
  }

  let bp : BuildPlan = {
    lockfile_version,
    profile_name,
    target,
    build_mode,
    upstream_tag,
    upstream_commit,
    configure_flags,
    patches,
    js2c_excludes,
    moonbit_replacements,
    included_capabilities,
    excluded_capabilities,
    implicitly_excluded_capabilities,
    export_policy,
    gc_sections,
    lto,
    compile_flags,
    link_flags,
    strip_binary,
  }
  match bp.verify_consistency(reg) {
    Ok(_) => Ok(bp)
    Err(consistency_errs) => Err(consistency_errs)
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
  if resolved.lto_mode == "full" {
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
  let compile_flags = compute_compile_flags(
    resolved.gc_sections,
    resolved.lto_mode,
  )
  let link_flags = compute_link_flags(
    resolved.target,
    resolved.export_policy,
    resolved.gc_sections,
    resolved.lto_mode,
  )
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
    implicitly_excluded_capabilities: resolved.implicitly_excluded,
    export_policy: resolved.export_policy,
    gc_sections: resolved.gc_sections,
    lto: resolved.lto_mode,
    compile_flags,
    link_flags,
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
    Ok(res) => {
      let bp = build_plan(reg, res)
      match bp.verify_consistency(reg) {
        Ok(_) => Ok(bp)
        Err(errs) => Err("BuildPlan consistency error: " + errs.join("; "))
      }
    }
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
    "implicitly_excluded_capabilities": json_str_array(
      self.implicitly_excluded_capabilities,
    ),
    "export_policy": Json::string(self.export_policy),
    "gc_sections": Json::boolean(self.gc_sections),
    "lto": Json::string(self.lto),
    "compile_flags": json_str_array(self.compile_flags),
    "link_flags": json_str_array(self.link_flags),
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
        lto_mode: "none",
        export_policy: "full",
        gc_sections: false,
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
        lto_mode: "none",
        export_policy: "full",
        gc_sections: false,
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
        lto_mode: "none",
        export_policy: "full",
        gc_sections: false,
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
        lto_mode: "none",
        export_policy: "full",
        gc_sections: false,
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
        lto_mode: "none",
        export_policy: "full",
        gc_sections: false,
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
        lto_mode: "full",
        export_policy: "full",
        gc_sections: false,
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
        lto_mode: "full",
        export_policy: "full",
        gc_sections: false,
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
        lto_mode: "none",
        export_policy: "napi-only",
        gc_sections: true,
        strip: true,
        target: "linux-amd64",
        apply_js2c_excludes: true,
      })
    "cute-emoon-dsh" =>
      Some({
        name: "cute-emoon-dsh",
        include_caps: [
          "core", "filesystem", "networking", "dns", "http", "http2", "crypto",
          "tls", "compression", "subprocess", "workers", "intl", "zstd",
        ],
        exclude_caps: [
          "inspector", "sqlite", "ffi", "amaro", "lief", "sea", "npm",
          "snapshot", "code_cache", "wasi", "brotli",
        ],
        replace_modules: [],
        shared: false,
        static_lib: true,
        intl_mode: "small-icu",
        lto: false,
        lto_mode: "none",
        export_policy: "napi-only",
        gc_sections: true,
        strip: true,
        target: "linux-amd64",
        apply_js2c_excludes: true,
      })
    "cute-moonbit-minimal" =>
      Some({
        name: "cute-moonbit-minimal",
        include_caps: ["core", "filesystem"],
        exclude_caps: [
          "crypto", "tls", "inspector", "intl", "sqlite", "ffi", "amaro",
          "lief", "sea", "npm", "snapshot", "code_cache", "wasi", "brotli",
          "zstd",
        ],
        replace_modules: ["path", "punycode", "querystring", "string_decoder"],
        shared: false,
        static_lib: false,
        intl_mode: "",
        lto: false,
        lto_mode: "none",
        export_policy: "full",
        gc_sections: false,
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
        lto_mode: "none",
        export_policy: "napi-only",
        gc_sections: true,
        strip: true,
        target: "linux-amd64",
        apply_js2c_excludes: true,
      })
    _ => None
  }
}
