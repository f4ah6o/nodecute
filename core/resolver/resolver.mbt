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
  replace_modules : Array[String]
  shared : Bool
  static_lib : Bool
  intl_mode : String
  lto : Bool
  strip : Bool
  apply_js2c_excludes : Bool
}

///|
#derive(Eq, Debug)
pub(all) enum ResolveError {
  UnknownCapability(String)
  MandatoryExcluded(String)
  ExcludeConflict(String, String, Array[String])
  UnverifiedRemoval(String)
  UnknownReplaceModule(String)
  ReplaceExcludedConflict(String, String)
}

///|
/// Resolve a declarative profile into a deterministic capability & module-replacement plan.
/// Rejects unknown IDs, mandatory exclusions, dependency conflicts (with path),
/// unverified removals, unknown MoonBit replacement modules, and replace-vs-exclude conflicts.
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
    roots.push(id)
  }
  let closure = g.transitive_closure(roots)

  let sorted_excludes : Array[String] = []
  for ex in profile.exclude_caps {
    if !sorted_excludes.contains(ex) {
      sorted_excludes.push(ex)
    }
  }
  sorted_excludes.sort_by(fn(a, b) { a.lexical_compare(b) })
  for ex in sorted_excludes {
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

  // Validate per-module MoonBit replacements against the verified registry
  // and ensure no replaced module belongs to an excluded capability.
  let rep_reg = @replace.v26_15_0_replacements()
  let sorted_replaces : Array[String] = []
  for mod_id in profile.replace_modules {
    match rep_reg.find(mod_id) {
      None => return Err(UnknownReplaceModule(mod_id))
      Some(m) => {
        if sorted_excludes.contains(m.capability) {
          return Err(ReplaceExcludedConflict(mod_id, m.capability))
        }
        if !sorted_replaces.contains(mod_id) {
          sorted_replaces.push(mod_id)
        }
      }
    }
  }
  sorted_replaces.sort_by(fn(a, b) { a.lexical_compare(b) })

  let included_map : Map[String, Bool] = Map([])
  for id in closure {
    included_map.set(id, true)
  }
  for id in reg.all_ids() {
    if !sorted_excludes.contains(id) {
      included_map.set(id, true)
    }
  }
  let included : Array[String] = []
  for id in reg.all_ids() {
    if included_map.contains(id) {
      included.push(id)
    }
  }
  included.sort_by(fn(a, b) { a.lexical_compare(b) })

  Ok({
    profile_name: profile.name,
    upstream_tag: reg.upstream_tag,
    upstream_commit: reg.upstream_commit,
    target: profile.target,
    included,
    excluded: sorted_excludes,
    replace_modules: sorted_replaces,
    shared: profile.shared,
    static_lib: profile.static_lib,
    intl_mode: profile.intl_mode,
    lto: profile.lto,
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
    UnverifiedRemoval(id) =>
      "cannot exclude unverified capability '" + id + "' (physical elimination not yet verified)"
    UnknownReplaceModule(id) =>
      "unknown MoonBit replacement module: '" + id + "' (not in verified registry)"
    ReplaceExcludedConflict(mod_id, cap) =>
      "cannot replace module '" + mod_id + "' with MoonBit: owning capability '" + cap + "' is excluded"
  }
}
