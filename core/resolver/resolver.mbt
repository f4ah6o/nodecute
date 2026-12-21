///|
#derive(Eq, Debug)
pub(all) struct ProfileSpec {
  name : String
  include_caps : Array[String]
  exclude_caps : Array[String]
  replace_modules : Array[String]
  shared : Bool
  static_lib : Bool
  intl_mode : String
  lto : Bool
  lto_mode : String
  export_policy : String
  gc_sections : Bool
  strip : Bool
  target : String
  apply_js2c_excludes : Bool
}

///|
#derive(Eq, Debug)
pub(all) struct ResolvedPlan {
  profile_name : String
  upstream_tag : String
  upstream_commit : String
  target : String
  included : Array[String]
  excluded : Array[String]
  implicitly_excluded : Array[String]
  replace_modules : Array[String]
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
pub(all) enum ResolveError {
  UnknownCapability(String)
  MandatoryExcluded(String)
  ExcludeConflict(String, String, Array[String])
  SharedFlagConflict(String, String, String)
  IntlModeConflict(String)
  InvalidLinkOption(String)
  UnverifiedRemoval(String)
  UnknownReplaceModule(String)
  ReplaceExcludedConflict(String, String)
}

///|
/// Resolve a declarative profile into a deterministic capability & module-replacement plan.
/// Computes implicit cascade exclusions across shared configure flags (e.g. --without-ssl
/// coupling crypto and tls), reverse required/bootstrap dependencies (e.g. crypto -> tls,
/// inspector, http2; lief -> sea), and build.intl = "none" (--without-intl).
/// Fails loudly on unknown IDs, mandatory exclusions, dependency/flag/intl conflicts,
/// unverified direct removals, unknown MoonBit replacement modules, and replace-vs-exclude conflicts.
pub fn resolve(
  reg : @capability.Registry,
  profile : ProfileSpec,
) -> Result[ResolvedPlan, ResolveError] {
  for id in profile.include_caps {
    if reg.find(id) is None {
      return Err(UnknownCapability(id))
    }
  }
  for id in profile.exclude_caps {
    match reg.find(id) {
      None => return Err(UnknownCapability(id))
      Some(cap) => {
        if cap.mandatory {
          return Err(MandatoryExcluded(id))
        }
        match cap.removal {
          Unverified => return Err(UnverifiedRemoval(id))
          _ => ()
        }
      }
    }
  }

  let g = @graph.DepGraph::from_registry(reg)
  let roots : Array[String] = []
  for m in reg.mandatory_ids() {
    roots.push(m)
  }
  for id in profile.include_caps {
    if !roots.contains(id) {
      roots.push(id)
    }
  }
  let closure = g.transitive_closure(roots)

  // Explicit excludes (deduplicated & sorted for deterministic diagnostics).
  let explicit_excludes : Array[String] = []
  for ex in profile.exclude_caps {
    if !explicit_excludes.contains(ex) {
      explicit_excludes.push(ex)
    }
  }
  explicit_excludes.sort_by(fn(a, b) { a.lexical_compare(b) })

  // First check direct explicit excludes against required closure so error messages
  // report the exact dependency path before cascade expansion.
  for ex in explicit_excludes {
    if closure.contains(ex) {
      for r in roots {
        match g.find_path(r, ex) {
          Some(path) => return Err(ExcludeConflict(ex, r, path))
          None => ()
        }
      }
      return Err(ExcludeConflict(ex, "bootstrap", [ex]))
    }
  }

  // Build effective exclusion set via fixpoint over:
  // 1. build.intl == "none" -> implicitly excludes "intl"
  // 2. shared configure flags (e.g. --without-ssl links crypto <-> tls)
  // 3. reverse Required / Bootstrap dependencies (e.g. crypto -> tls, http2, inspector; lief -> sea)
  let effective_excludes : Array[String] = []
  for ex in explicit_excludes {
    effective_excludes.push(ex)
  }
  // Track shared-flag cascade provenance: cap_id -> (trigger_cap, shared_flag)
  let shared_flag_origin : Map[String, (String, String)] = Map([])

  if profile.intl_mode == "none" && !effective_excludes.contains("intl") {
    effective_excludes.push("intl")
  }

  let mut changed = true
  while changed {
    changed = false
    // 1. Propagate across capabilities sharing the same upstream configure flag.
    let snapshot : Array[String] = []
    for ex in effective_excludes {
      snapshot.push(ex)
    }
    for ex in snapshot {
      match reg.find(ex) {
        Some(ex_cap) =>
          match ex_cap.removal.configure_flag() {
            Some(flag) =>
              for other in reg.capabilities {
                if other.id != ex &&
                  !effective_excludes.contains(other.id) &&
                  other.removal.configure_flag() == Some(flag) {
                  effective_excludes.push(other.id)
                  shared_flag_origin.set(other.id, (ex, flag))
                  changed = true
                }
              }
            None => ()
          }
        None => ()
      }
    }
    // 2. Propagate reverse Required / Bootstrap dependencies.
    for cap in reg.capabilities {
      if effective_excludes.contains(cap.id) {
        continue
      }
      for edge in cap.deps {
        match edge.kind {
          Required | Bootstrap =>
            if effective_excludes.contains(edge.target) {
              effective_excludes.push(cap.id)
              changed = true
              break
            }
          Conditional | Platform | Dynamic => ()
        }
      }
    }
  }

  effective_excludes.sort_by(fn(a, b) { a.lexical_compare(b) })

  // Validate intl_mode against resolved intl inclusion/exclusion.
  if profile.intl_mode == "none" && closure.contains("intl") {
    return Err(
      IntlModeConflict(
        "build.intl = \"none\" (--without-intl) conflicts with including capability 'intl'",
      ),
    )
  }
  if profile.intl_mode != "" &&
    profile.intl_mode != "none" &&
    effective_excludes.contains("intl") {
    return Err(
      IntlModeConflict(
        "build.intl = \"" +
        profile.intl_mode +
        "\" conflicts with excluded capability 'intl'",
      ),
    )
  }

  // Verify no implicitly excluded capability collides with mandatory or included closure.
  for ex in effective_excludes {
    if explicit_excludes.contains(ex) {
      continue
    }
    match reg.find(ex) {
      Some(cap) =>
        if cap.mandatory {
          return Err(MandatoryExcluded(ex))
        }
      None => ()
    }
    if closure.contains(ex) {
      match shared_flag_origin.get(ex) {
        Some((trigger, flag)) =>
          return Err(SharedFlagConflict(trigger, ex, flag))
        None => {
          for r in roots {
            match g.find_path(r, ex) {
              Some(path) => return Err(ExcludeConflict(ex, r, path))
              None => ()
            }
          }
          return Err(ExcludeConflict(ex, "bootstrap", [ex]))
        }
      }
    }
  }

  // Validate per-module MoonBit replacements against the verified registry
  // and ensure no replaced module belongs to an (explicitly or implicitly) excluded capability.
  let rep_reg = @replace.v26_15_0_replacements()
  let sorted_replaces : Array[String] = []
  for mod_id in profile.replace_modules {
    match rep_reg.find(mod_id) {
      None => return Err(UnknownReplaceModule(mod_id))
      Some(m) => {
        if effective_excludes.contains(m.capability) {
          return Err(ReplaceExcludedConflict(mod_id, m.capability))
        }
        if !sorted_replaces.contains(mod_id) {
          sorted_replaces.push(mod_id)
        }
      }
    }
  }
  sorted_replaces.sort_by(fn(a, b) { a.lexical_compare(b) })

  let implicitly_excluded : Array[String] = []
  for ex in effective_excludes {
    if !explicit_excludes.contains(ex) {
      implicitly_excluded.push(ex)
    }
  }

  let included : Array[String] = []
  for id in reg.all_ids() {
    if !effective_excludes.contains(id) {
      included.push(id)
    }
  }
  included.sort_by(fn(a, b) { a.lexical_compare(b) })

  let effective_export_policy = if profile.export_policy == "" {
    "full"
  } else {
    profile.export_policy
  }
  match effective_export_policy {
    "none" | "napi-only" | "full" => ()
    other =>
      return Err(
        InvalidLinkOption(
          "invalid export_policy '" +
          other +
          "' (expected \"none\", \"napi-only\", or \"full\")",
        ),
      )
  }

  let effective_lto_mode = if profile.lto_mode == "" {
    if profile.lto {
      "full"
    } else {
      "none"
    }
  } else {
    profile.lto_mode
  }
  match effective_lto_mode {
    "none" | "thin" | "full" => ()
    other =>
      return Err(
        InvalidLinkOption(
          "invalid lto mode '" +
          other +
          "' (expected \"none\", \"thin\", or \"full\")",
        ),
      )
  }

  Ok({
    profile_name: profile.name,
    upstream_tag: reg.upstream_tag,
    upstream_commit: reg.upstream_commit,
    target: profile.target,
    included,
    excluded: effective_excludes,
    implicitly_excluded,
    replace_modules: sorted_replaces,
    shared: profile.shared,
    static_lib: profile.static_lib,
    intl_mode: profile.intl_mode,
    lto: effective_lto_mode != "none",
    lto_mode: effective_lto_mode,
    export_policy: effective_export_policy,
    gc_sections: profile.gc_sections,
    strip: profile.strip,
    apply_js2c_excludes: profile.apply_js2c_excludes,
  })
}

///|
pub fn ResolveError::message(self : ResolveError) -> String {
  match self {
    UnknownCapability(id) => "unknown capability: " + id
    MandatoryExcluded(id) => "cannot exclude mandatory bootstrap capability: " + id
    ExcludeConflict(ex, req_by, path) =>
      "cannot exclude '" + ex + "': required by '" + req_by + "' via " + path.join(" -> ")
    SharedFlagConflict(trigger, affected, flag) =>
      "cannot exclude '" +
      trigger +
      "': shared configure flag '" +
      flag +
      "' also disables required capability '" +
      affected +
      "'"
    IntlModeConflict(msg) => "intl mode conflict: " + msg
    InvalidLinkOption(msg) => "invalid link option: " + msg
    UnverifiedRemoval(id) =>
      "cannot exclude unverified capability '" + id + "' (physical elimination not yet verified)"
    UnknownReplaceModule(id) =>
      "unknown MoonBit replacement module: '" + id + "' (not in verified registry)"
    ReplaceExcludedConflict(mod_id, cap) =>
      "cannot replace module '" + mod_id + "' with MoonBit: owning capability '" + cap + "' is excluded"
  }
}
