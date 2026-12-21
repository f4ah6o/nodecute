///|
/// Required differential corpus sections for the 4 verified MoonBit modules.
/// Why a closed 5-section list: empty or partial expected files must never
/// silently pass with zero compared cases.
pub fn required_diff_sections() -> Array[String] {
  ["punycode", "querystring", "pathPosix", "pathWin32", "stringDecoder"]
}

///|
/// Strictly compare two JSON-serialized differential corpora.
/// Rejects empty objects, missing sections, unexpected extra sections,
/// empty section maps, missing/extra keys, and any value drift.
pub fn verify_diff_corpus_json(
  actual_json : String,
  expected_json : String,
) -> Result[Array[(String, Int)], Array[String]] {
  let actual_parsed : Json = @json.parse(actual_json) catch {
    err => return Err(["invalid actual differential JSON: " + err.to_string()])
  }
  let expected_parsed : Json = @json.parse(expected_json) catch {
    err => return Err(["invalid expected differential JSON: " + err.to_string()])
  }
  let actual_obj = match actual_parsed {
    Object(m) => m
    _ => return Err(["actual differential corpus root must be an object"])
  }
  let expected_obj = match expected_parsed {
    Object(m) => m
    _ => return Err(["expected differential corpus root must be an object"])
  }

  let required = required_diff_sections()
  let errors : Array[String] = []
  let section_counts : Array[(String, Int)] = []

  for entry in expected_obj {
    if !required.contains(entry.0) {
      errors.push("unexpected extra section '" + entry.0 + "' in expected corpus")
    }
  }
  for entry in actual_obj {
    if !required.contains(entry.0) {
      errors.push("unexpected extra section '" + entry.0 + "' in actual corpus")
    }
  }

  for sec in required {
    match (actual_obj.get(sec), expected_obj.get(sec)) {
      (None, _) => errors.push("missing required section '" + sec + "' in actual corpus")
      (_, None) => errors.push("missing required section '" + sec + "' in expected corpus")
      (Some(Object(a_map)), Some(Object(e_map))) => {
        if e_map.length() == 0 {
          errors.push("expected corpus section '" + sec + "' must be non-empty")
          continue
        }
        if a_map.length() == 0 {
          errors.push("actual corpus section '" + sec + "' must be non-empty")
          continue
        }
        let mut sec_ok = true
        for e_entry in e_map {
          match a_map.get(e_entry.0) {
            None => {
              sec_ok = false
              errors.push("section '" + sec + "' missing actual case '" + e_entry.0 + "'")
            }
            Some(a_val) =>
              if a_val != e_entry.1 {
                sec_ok = false
                errors.push("section '" + sec + "' mismatch on case '" + e_entry.0 + "'")
              }
          }
        }
        for a_entry in a_map {
          if e_map.get(a_entry.0) is None {
            sec_ok = false
            errors.push("section '" + sec + "' missing expected case '" + a_entry.0 + "'")
          }
        }
        if sec_ok {
          section_counts.push((sec, e_map.length()))
        }
      }
      (Some(_), Some(Object(_))) =>
        errors.push("actual corpus section '" + sec + "' must be an object")
      (_, Some(_)) =>
        errors.push("expected corpus section '" + sec + "' must be an object")
    }
  }

  if errors.is_empty() {
    Ok(section_counts)
  } else {
    Err(errors)
  }
}

///|
/// Normalize architecture identifiers for the R3 integration-evidence contract.
/// Why normalize amd64 -> x64: nodecute targets use Go/Debian-style linux-amd64
/// while cross-repo evidence consumers require x64 | arm64.
pub fn normalize_arch(raw : String) -> String {
  match raw {
    "amd64" | "x86_64" | "x64" => "x64"
    "arm64" | "aarch64" => "arm64"
    other => other
  }
}

///|
/// Map nodecute's native 4-state status into the R3 cross-repo status taxonomy
/// while preserving the original status and reason in detail.
/// Why never map EXCLUDED or SKIPPED to PASS: physical elimination and skipped
/// checks are distinct from positive execution passes.
pub fn map_nodecute_status(native_status : String) -> String {
  match native_status {
    "PASS" => "PASS"
    "FAIL" => "FAIL"
    "EXCLUDED" | "SKIPPED" | "SKIP" => "SKIP"
    "NOT_RUN" => "NOT_RUN"
    _ => "FAIL"
  }
}

///|
fn is_lower_hex(s : String, expected_len : Int) -> Bool {
  if s.length() != expected_len {
    return false
  }
  for c in s {
    let ok = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f')
    if !ok {
      return false
    }
  }
  true
}

///|
#derive(Eq, Debug)
pub(all) struct EvidenceArtifact {
  name : String
  sha256 : String
  bytes : Int64
}

///|
#derive(Eq, Debug)
pub(all) struct EvidenceCheck {
  id : String
  status : String
  detail : String
  evidence : String
}

///|
#derive(Eq, Debug)
pub(all) struct IntegrationEvidence {
  schema_version : Int
  repository : String
  source_sha : String
  dirty : Bool
  diff_digest : String
  measured : Bool
  os : String
  arch : String
  toolchain : Map[String, String]
  profile : String
  dependencies : Map[String, String]
  metrics : Map[String, Json]
  artifacts : Array[EvidenceArtifact]
  checks : Array[EvidenceCheck]
}

///|
/// Required check IDs for f4ah6o/nodecute under the R3 contract.
pub fn required_evidence_check_ids(plan : @plan.BuildPlan) -> Array[String] {
  let ids = [
    "nodecute.plan",
    "nodecute.bootstrap",
    "nodecute.libnode.link",
  ]
  if plan.moonbit_replacements.length() > 0 {
    ids.push("nodecute.modules.diff")
  }
  ids
}

///|
pub fn IntegrationEvidence::validate(
  self : IntegrationEvidence,
) -> Result[Unit, Array[String]] {
  let errors : Array[String] = []
  if self.schema_version != 1 {
    errors.push("schemaVersion must be 1")
  }
  if self.repository != "f4ah6o/nodecute" {
    errors.push("repository must be 'f4ah6o/nodecute'")
  }
  if !is_lower_hex(self.source_sha, 40) {
    errors.push("sourceSha must be a 40-char lowercase hex SHA")
  }
  if self.dirty && !is_lower_hex(self.diff_digest, 64) {
    errors.push("dirty=true requires a 64-char lowercase hex diffDigest")
  }
  if self.os != "linux" && self.os != "darwin" {
    errors.push("os must be 'linux' or 'darwin'")
  }
  if self.arch != "x64" && self.arch != "arm64" {
    errors.push("arch must be 'x64' or 'arm64'")
  }
  if self.profile == "" {
    errors.push("profile must be non-empty")
  }
  if self.toolchain.length() == 0 {
    errors.push("toolchain must be a non-empty map")
  } else {
    for entry in self.toolchain {
      if entry.1 == "" {
        errors.push("toolchain['" + entry.0 + "'] must be non-empty")
      }
    }
  }
  let artifact_names : Array[String] = []
  for art in self.artifacts {
    if art.name == "" {
      errors.push("artifact name must be non-empty")
    } else if artifact_names.contains(art.name) {
      errors.push("duplicate artifact name '" + art.name + "'")
    } else {
      artifact_names.push(art.name)
    }
    if !is_lower_hex(art.sha256, 64) {
      errors.push("artifact '" + art.name + "' sha256 must be 64-char lowercase hex")
    }
    if art.bytes < 0L {
      errors.push("artifact '" + art.name + "' bytes must be non-negative")
    }
  }
  let seen_checks : Array[String] = []
  for chk in self.checks {
    if seen_checks.contains(chk.id) {
      errors.push("duplicate check id '" + chk.id + "'")
    } else {
      seen_checks.push(chk.id)
    }
    if chk.status != "PASS" &&
      chk.status != "FAIL" &&
      chk.status != "SKIP" &&
      chk.status != "NOT_RUN" {
      errors.push("check '" + chk.id + "' has invalid status '" + chk.status + "'")
    }
    if chk.status == "PASS" && (chk.evidence == "" || !artifact_names.contains(chk.evidence)) {
      errors.push(
        "PASS check '" + chk.id + "' must reference an existing artifact in artifacts[]",
      )
    }
  }
  if errors.is_empty() {
    Ok(())
  } else {
    Err(errors)
  }
}

///|
pub fn IntegrationEvidence::to_json_string(
  self : IntegrationEvidence,
) -> String {
  let tc : Map[String, Json] = Map([])
  for entry in self.toolchain {
    tc[entry.0] = Json::string(entry.1)
  }
  let deps : Map[String, Json] = Map([])
  for entry in self.dependencies {
    deps[entry.0] = Json::string(entry.1)
  }
  let arts : Array[Json] = []
  for art in self.artifacts {
    let a : Map[String, Json] = {
      "name": Json::string(art.name),
      "sha256": Json::string(art.sha256),
      "bytes": Json::number(art.bytes.to_double()),
    }
    arts.push(Json::object(a))
  }
  let chks : Array[Json] = []
  for chk in self.checks {
    let c : Map[String, Json] = {
      "id": Json::string(chk.id),
      "status": Json::string(chk.status),
      "detail": Json::string(chk.detail),
      "evidence": Json::string(chk.evidence),
    }
    chks.push(Json::object(c))
  }
  let root : Map[String, Json] = {
    "schemaVersion": Json::number(self.schema_version.to_double()),
    "repository": Json::string(self.repository),
    "sourceSha": Json::string(self.source_sha),
    "dirty": Json::boolean(self.dirty),
    "measured": Json::boolean(self.measured),
    "os": Json::string(self.os),
    "arch": Json::string(self.arch),
    "toolchain": Json::object(tc),
    "profile": Json::string(self.profile),
    "dependencies": Json::object(deps),
    "metrics": Json::object(self.metrics),
    "artifacts": Json::array(arts),
    "checks": Json::array(chks),
  }
  if self.dirty {
    root["diffDigest"] = Json::string(self.diff_digest)
  }
  Json::object(root).stringify(indent=2)
}
