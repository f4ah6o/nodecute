///|
/// Pure MoonBit application analyzer that inspects virtual project files
/// (JS/TS/MJS/CJS sources, `package.json`, and `.node` native addon metadata)
/// and synthesizes a minimal, resolver-verified `cute.toml` profile and
/// machine-readable analysis report.
#derive(Eq, Debug)
pub(all) struct VirtualFile {
  path : String
  source : String
  is_native_addon : Bool
  addon_undefined_symbols : Array[String]
}

///|
#derive(Eq, Debug)
pub(all) struct AnalyzeReport {
  profile_name : String
  target_os : String
  target_arch : String
  build_mode : String
  files_scanned : Int
  detected_builtins : Array[String]
  included_capabilities : Array[String]
  excluded_capabilities : Array[String]
  replace_modules : Array[String]
  native_addons : Array[String]
  non_napi_symbols : Array[String]
  uses_dlopen : Bool
  export_policy : String
  gc_sections : Bool
  dynamic_requires : Array[DynamicRequire]
  confidence : String
  warnings : Array[String]
  generated_toml : String
}

///|
fn strip_node_prefix(spec : String) -> String {
  if spec.has_prefix("node:") {
    let buf = StringBuilder()
    let mut idx = 0
    for c in spec {
      if idx >= 5 {
        buf.write_char(c)
      }
      idx += 1
    }
    buf.to_string()
  } else {
    spec
  }
}

///|
/// Map a Node.js v26.15.0 builtin module name (with or without `node:` prefix)
/// to its owning nodecute capability ID, or `None` for non-builtin specifiers.
pub fn builtin_to_capability(spec : String) -> String? {
  let clean = strip_node_prefix(spec)
  match clean {
    "assert" | "assert/strict" | "async_hooks" | "buffer" | "cluster"
    | "console" | "constants" | "diagnostics_channel" | "domain" | "events"
    | "module" | "os" | "path" | "path/posix" | "path/win32" | "perf_hooks"
    | "process" | "punycode" | "querystring" | "readline"
    | "readline/promises" | "repl" | "stream" | "stream/consumers"
    | "stream/promises" | "stream/web" | "string_decoder" | "sys" | "timers"
    | "timers/promises" | "trace_events" | "tty" | "url" | "util"
    | "util/types" | "v8" | "vm" | "test" | "test/reporters" => Some("core")
    "fs" | "fs/promises" => Some("filesystem")
    "net" | "dgram" => Some("networking")
    "dns" | "dns/promises" => Some("dns")
    "http" | "_http_agent" | "_http_client" | "_http_common"
    | "_http_incoming" | "_http_outgoing" | "_http_server" => Some("http")
    "http2" => Some("http2")
    "crypto" | "crypto/promises" => Some("crypto")
    "tls" | "https" | "_tls_common" | "_tls_wrap" => Some("tls")
    "zlib" | "zlib/iter" => Some("compression")
    "worker_threads" => Some("workers")
    "child_process" => Some("subprocess")
    "inspector" | "inspector/promises" => Some("inspector")
    "sqlite" => Some("sqlite")
    "ffi" => Some("ffi")
    "wasi" => Some("wasi")
    "sea" => Some("sea")
    _ => None
  }
}

///|
fn is_js_or_ts_path(path : String) -> Bool {
  path.has_suffix(".js") ||
  path.has_suffix(".cjs") ||
  path.has_suffix(".mjs") ||
  path.has_suffix(".ts") ||
  path.has_suffix(".cts") ||
  path.has_suffix(".mts") ||
  path.has_suffix(".jsx") ||
  path.has_suffix(".tsx")
}

///|
fn sanitize_profile_name(raw : String) -> String {
  let buf = StringBuilder()
  for c in raw {
    if (c >= 'a' && c <= 'z') ||
      (c >= 'A' && c <= 'Z') ||
      (c >= '0' && c <= '9') ||
      c == '-' ||
      c == '_' {
      buf.write_char(c)
    } else if c == '/' || c == ' ' || c == '.' {
      buf.write_char('-')
    }
  }
  let res = buf.to_string()
  if res.length() == 0 {
    "cute-analyzed"
  } else {
    res
  }
}

///|
fn extract_package_json_hints(
  source : String,
  warnings : Array[String],
) -> String? {
  let parsed : Json = @json.parse(source) catch { _ => return None }
  let obj = match parsed {
    Object(m) => m
    _ => return None
  }
  let pkg_name : String? = match obj.get("name") {
    Some(String(s)) => if s.length() > 0 { Some(s) } else { None }
    _ => None
  }
  for dep_section in ["dependencies", "optionalDependencies"] {
    match obj.get(dep_section) {
      Some(Object(deps)) =>
        for entry in deps {
          let dep_name = entry.0
          if dep_name == "node-gyp-build" ||
            dep_name == "bindings" ||
            dep_name == "prebuild-install" {
            push_unique_str(
              warnings,
              "package.json references native-addon loader '" +
              dep_name +
              "'; verify .node binaries are present when running analyze",
            )
          }
        }
      _ => ()
    }
  }
  pkg_name
}

///|
fn format_toml_string_array(items : Array[String]) -> String {
  if items.is_empty() {
    return "[]"
  }
  let buf = StringBuilder()
  buf.write_string("[\n")
  for item in items {
    buf.write_string("  \"")
    buf.write_string(item)
    buf.write_string("\",\n")
  }
  buf.write_string("]")
  buf.to_string()
}

///|
fn render_cute_toml(
  reg : @capability.Registry,
  profile_name : String,
  target_os : String,
  target_arch : String,
  build_mode : String,
  include_caps : Array[String],
  exclude_caps : Array[String],
  replace_modules : Array[String],
  intl_mode : String,
  export_policy : String,
  gc_sections : Bool,
) -> String {
  let buf = StringBuilder()
  buf.write_string("# Generated by `cute analyze`\n")
  buf.write_string("[profile]\n")
  buf.write_string("name = \"" + profile_name + "\"\n\n")
  buf.write_string("[upstream]\n")
  buf.write_string("version = \"" + reg.upstream_tag + "\"\n")
  buf.write_string("commit = \"" + reg.upstream_commit + "\"\n\n")
  buf.write_string("[target]\n")
  buf.write_string("os = \"" + target_os + "\"\n")
  buf.write_string("arch = \"" + target_arch + "\"\n\n")
  buf.write_string("[capabilities]\n")
  buf.write_string("include = " + format_toml_string_array(include_caps) + "\n")
  buf.write_string("exclude = " + format_toml_string_array(exclude_caps) + "\n\n")
  buf.write_string("[modules]\n")
  buf.write_string(
    "replace = " + format_toml_string_array(replace_modules) + "\n\n",
  )
  buf.write_string("[build]\n")
  buf.write_string("mode = \"" + build_mode + "\"\n")
  if intl_mode.length() > 0 {
    buf.write_string("intl = \"" + intl_mode + "\"\n")
  }
  buf.write_string("export_policy = \"" + export_policy + "\"\n")
  buf.write_string(
    "gc_sections = " + (if gc_sections { "true" } else { "false" }) + "\n",
  )
  buf.write_string("lto = \"none\"\n")
  buf.write_string("strip = true\n")
  buf.write_string("js2c_prune = true\n")
  buf.to_string()
}

///|
/// Analyze a virtual file set representing an unmodified Node.js / Electron app
/// and synthesize a minimal, resolver-verified `cute.toml` profile and report.
pub fn analyze_project(
  reg : @capability.Registry,
  files : Array[VirtualFile],
  profile_name_override : String,
  target_os : String,
  target_arch : String,
  build_mode : String,
) -> AnalyzeReport {
  let detected_builtins : Array[String] = []
  let direct_caps : Array[String] = []
  let dynamic_requires : Array[DynamicRequire] = []
  let native_addons : Array[String] = []
  let non_napi_symbols : Array[String] = []
  let warnings : Array[String] = []
  let mut uses_dlopen = false
  let mut references_node_addon = false
  let mut pkg_name_hint : String? = None

  // Sort files by path for deterministic output regardless of host readdir order.
  let sorted_files : Array[VirtualFile] = []
  for f in files {
    sorted_files.push(f)
  }
  sorted_files.sort_by(fn(a, b) { a.path.lexical_compare(b.path) })

  for f in sorted_files {
    if f.is_native_addon || f.path.has_suffix(".node") {
      push_unique_str(native_addons, f.path)
      for sym in f.addon_undefined_symbols {
        if is_non_napi_symbol(sym) {
          push_unique_str(non_napi_symbols, sym)
        }
      }
      continue
    }
    if f.path == "package.json" {
      pkg_name_hint = extract_package_json_hints(f.source, warnings)
      continue
    }
    if is_js_or_ts_path(f.path) {
      let scan = scan_js_source(f.path, f.source)
      for spec in scan.specifiers {
        match builtin_to_capability(spec) {
          Some(cap) => {
            push_unique_str(detected_builtins, strip_node_prefix(spec))
            push_unique_str(direct_caps, cap)
          }
          None => ()
        }
      }
      for dr in scan.dynamic_requires {
        dynamic_requires.push(dr)
      }
      if scan.uses_dlopen {
        uses_dlopen = true
      }
      if scan.references_node_addon {
        references_node_addon = true
      }
      if scan.uses_brotli {
        push_unique_str(direct_caps, "brotli")
      }
      if scan.uses_zstd {
        push_unique_str(direct_caps, "zstd")
      }
      if scan.uses_intl {
        push_unique_str(direct_caps, "intl")
      }
    }
  }

  // Compute transitive dependency closure over core/graph.
  let g = @graph.DepGraph::from_registry(reg)
  let roots : Array[String] = []
  for m in reg.mandatory_ids() {
    push_unique_str(roots, m)
  }
  for cap in direct_caps {
    push_unique_str(roots, cap)
  }
  let required_closure = g.transitive_closure(roots)

  // Collect configure flags owned by any required capability so we never exclude
  // a sibling capability that shares the same configure flag (e.g. --without-ssl).
  let blocked_flags : Array[String] = []
  for cap_id in required_closure {
    match reg.find(cap_id) {
      Some(cap) =>
        match cap.removal.configure_flag() {
          Some(flag) => push_unique_str(blocked_flags, flag)
          None => ()
        }
      None => ()
    }
  }

  let exclude_caps : Array[String] = []
  for cap in reg.capabilities {
    if cap.mandatory || required_closure.contains(cap.id) {
      continue
    }
    match cap.removal {
      MandatoryBootstrap | Unverified => continue
      UpstreamFull(flag) | UpstreamNativeOnly(flag) | PatchFull(flag, _) =>
        if !blocked_flags.contains(flag) {
          exclude_caps.push(cap.id)
        }
    }
  }

  detected_builtins.sort_by(fn(a, b) { a.lexical_compare(b) })
  required_closure.sort_by(fn(a, b) { a.lexical_compare(b) })
  exclude_caps.sort_by(fn(a, b) { a.lexical_compare(b) })
  native_addons.sort_by(fn(a, b) { a.lexical_compare(b) })
  non_napi_symbols.sort_by(fn(a, b) { a.lexical_compare(b) })

  // Determine export_policy from native addon & dlopen analysis.
  let has_addons = !native_addons.is_empty() ||
    references_node_addon ||
    uses_dlopen
  let export_policy = if !has_addons {
    "none"
  } else if !non_napi_symbols.is_empty() {
    push_unique_str(
      warnings,
      "native addon(s) reference non-N-API symbols (" +
      non_napi_symbols.join(", ") +
      "); falling back to export_policy = \"full\"",
    )
    "full"
  } else {
    if uses_dlopen && native_addons.is_empty() {
      push_unique_str(
        warnings,
        "process.dlopen detected without static .node binaries to inspect; defaulting to export_policy = \"napi-only\"",
      )
    }
    "napi-only"
  }

  if !dynamic_requires.is_empty() {
    push_unique_str(
      warnings,
      "detected " +
      dynamic_requires.length().to_string() +
      " dynamic require()/import() call(s); verify dynamically loaded builtins are covered in capabilities.include",
    )
  }

  let confidence = if dynamic_requires.is_empty() &&
    !(uses_dlopen && native_addons.is_empty()) {
    "high"
  } else {
    "medium"
  }

  // Pick all verified MoonBit replacements whose owning capability is included.
  let rep_reg = @replace.v26_15_0_replacements()
  let replace_modules : Array[String] = []
  for m in rep_reg.modules {
    if !exclude_caps.contains(m.capability) {
      replace_modules.push(m.id)
    }
  }
  replace_modules.sort_by(fn(a, b) { a.lexical_compare(b) })

  let profile_name = if profile_name_override.length() > 0 {
    sanitize_profile_name(profile_name_override)
  } else {
    match pkg_name_hint {
      Some(n) => "cute-" + sanitize_profile_name(n)
      None => "cute-analyzed"
    }
  }

  let intl_mode = if required_closure.contains("intl") {
    "small-icu"
  } else {
    ""
  }
  let gc_sections = true
  let generated_toml = render_cute_toml(
    reg,
    profile_name,
    target_os,
    target_arch,
    build_mode,
    required_closure,
    exclude_caps,
    replace_modules,
    intl_mode,
    export_policy,
    gc_sections,
  )

  // Self-verify generated TOML against core/plan (fail-loud invariant in warnings if ever inconsistent).
  match @plan.plan_from_toml(reg, generated_toml, profile_name) {
    Ok(_) => ()
    Err(err) =>
      push_unique_str(warnings, "internal plan verification error: " + err)
  }

  {
    profile_name,
    target_os,
    target_arch,
    build_mode,
    files_scanned: sorted_files.length(),
    detected_builtins,
    included_capabilities: required_closure,
    excluded_capabilities: exclude_caps,
    replace_modules,
    native_addons,
    non_napi_symbols,
    uses_dlopen,
    export_policy,
    gc_sections,
    dynamic_requires,
    confidence,
    warnings,
    generated_toml,
  }
}

///|
fn json_str_list(items : Array[String]) -> Json {
  let arr : Array[Json] = []
  for item in items {
    arr.push(Json::string(item))
  }
  Json::array(arr)
}

///|
pub fn AnalyzeReport::to_toml(self : AnalyzeReport) -> String {
  self.generated_toml
}

///|
pub fn AnalyzeReport::to_json_string(self : AnalyzeReport) -> String {
  let dyn_arr : Array[Json] = []
  for dr in self.dynamic_requires {
    let o : Map[String, Json] = {
      "file": Json::string(dr.file),
      "kind": Json::string(dr.kind),
      "snippet": Json::string(dr.snippet),
    }
    dyn_arr.push(Json::object(o))
  }
  let obj : Map[String, Json] = {
    "profile_name": Json::string(self.profile_name),
    "target": Json::string(self.target_os + "-" + self.target_arch),
    "build_mode": Json::string(self.build_mode),
    "files_scanned": Json::number(self.files_scanned.to_double()),
    "detected_builtins": json_str_list(self.detected_builtins),
    "included_capabilities": json_str_list(self.included_capabilities),
    "excluded_capabilities": json_str_list(self.excluded_capabilities),
    "replace_modules": json_str_list(self.replace_modules),
    "native_addons": json_str_list(self.native_addons),
    "non_napi_symbols": json_str_list(self.non_napi_symbols),
    "uses_dlopen": Json::boolean(self.uses_dlopen),
    "export_policy": Json::string(self.export_policy),
    "gc_sections": Json::boolean(self.gc_sections),
    "dynamic_requires": Json::array(dyn_arr),
    "confidence": Json::string(self.confidence),
    "warnings": json_str_list(self.warnings),
    "generated_toml": Json::string(self.generated_toml),
  }
  Json::object(obj).stringify(indent=2)
}
