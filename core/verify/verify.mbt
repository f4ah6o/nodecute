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
/// Normalize architecture identifiers for the R3/R4 integration-evidence contract.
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
/// Map nodecute's native 4-state status into the R3/R4 cross-repo status taxonomy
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
/// Aggregate a category's native check statuses without letting SKIPPED-only
/// categories masquerade as PASS.
pub fn category_status(statuses : Array[String]) -> String {
  if statuses.is_empty() {
    return "NOT_RUN"
  }
  let mut has_pass_or_excluded = false
  let mut all_skipped = true
  for s in statuses {
    if s == "FAIL" {
      return "FAIL"
    }
    if s != "SKIPPED" && s != "SKIP" {
      all_skipped = false
    }
    if s == "PASS" || s == "EXCLUDED" {
      has_pass_or_excluded = true
    }
  }
  if all_skipped {
    "SKIP"
  } else if has_pass_or_excluded {
    "PASS"
  } else {
    "NOT_RUN"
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
pub(all) struct SdkArchive {
  logical_name : String
  relative_path : String
  sha256 : String
  bytes : Int64
}

///|
#derive(Eq, Debug)
pub(all) struct SdkArchiveMapping {
  nodecute_path : String
  consumer_path : String
  sha256 : String
}

///|
#derive(Eq, Debug)
pub(all) struct SdkManifest {
  schema_version : Int
  profile : String
  build_mode : String
  target : String
  os : String
  arch : String
  abi : String
  upstream_tag : String
  upstream_commit : String
  configure_flags : Array[String]
  patches : Array[String]
  headers : Array[String]
  link_order : Array[String]
  system_libs : Array[String]
  archives : Array[SdkArchive]
  archive_mapping : Array[SdkArchiveMapping]
}

///|
pub fn SdkManifest::validate(
  self : SdkManifest,
  plan : @plan.BuildPlan,
) -> Result[Unit, Array[String]] {
  let errors : Array[String] = []
  if self.schema_version != 1 {
    errors.push("sdk-manifest schemaVersion must be 1")
  }
  if self.profile != plan.profile_name {
    errors.push(
      "sdk-manifest profile mismatch: got '" +
      self.profile +
      "', expected '" +
      plan.profile_name +
      "'",
    )
  }
  if self.build_mode != plan.build_mode {
    errors.push(
      "sdk-manifest build_mode mismatch: got '" +
      self.build_mode +
      "', expected '" +
      plan.build_mode +
      "'",
    )
  }
  if self.build_mode != "libnode-static" {
    errors.push("sdk-manifest is only valid for build_mode 'libnode-static'")
  }
  if self.target != plan.target {
    errors.push(
      "sdk-manifest target mismatch: got '" +
      self.target +
      "', expected '" +
      plan.target +
      "'",
    )
  }
  if self.os != "linux" && self.os != "darwin" {
    errors.push("sdk-manifest os must be 'linux' or 'darwin'")
  }
  if self.arch != "x64" && self.arch != "arm64" {
    errors.push("sdk-manifest arch must be 'x64' or 'arm64'")
  }
  if self.abi == "" {
    errors.push("sdk-manifest abi must be non-empty")
  }
  if self.upstream_tag != plan.upstream_tag {
    errors.push("sdk-manifest upstream_tag mismatch")
  }
  if self.upstream_commit != plan.upstream_commit {
    errors.push("sdk-manifest upstream_commit mismatch")
  }
  if self.configure_flags != plan.configure_flags {
    errors.push("sdk-manifest configure_flags do not match BuildPlan")
  }
  if self.patches != plan.patches {
    errors.push("sdk-manifest patches do not match BuildPlan")
  }
  if self.headers.is_empty() {
    errors.push("sdk-manifest headers must be non-empty")
  }
  if self.link_order.is_empty() {
    errors.push("sdk-manifest link_order must be non-empty")
  }
  if self.system_libs.is_empty() {
    errors.push("sdk-manifest system_libs must be non-empty")
  }
  if self.archives.is_empty() {
    errors.push("sdk-manifest archives must be non-empty")
  }
  let mut has_libnode = false
  let seen_paths : Array[String] = []
  for a in self.archives {
    if a.logical_name == "" || a.relative_path == "" {
      errors.push("sdk-manifest archive name/path must be non-empty")
    } else if seen_paths.contains(a.relative_path) {
      errors.push("duplicate sdk-manifest archive path '" + a.relative_path + "'")
    } else {
      seen_paths.push(a.relative_path)
    }
    if !is_lower_hex(a.sha256, 64) {
      errors.push("sdk-manifest archive '" + a.relative_path + "' sha256 must be 64-char lowercase hex")
    }
    if a.bytes <= 0L {
      errors.push("sdk-manifest archive '" + a.relative_path + "' bytes must be positive")
    }
    if a.logical_name == "libnode.a" {
      has_libnode = true
    }
  }
  if !has_libnode {
    errors.push("sdk-manifest archives must contain logical_name 'libnode.a'")
  }
  if self.archive_mapping.is_empty() {
    errors.push("sdk-manifest archive_mapping must be non-empty")
  } else {
    for m in self.archive_mapping {
      if m.nodecute_path == "" || m.consumer_path == "" || !is_lower_hex(m.sha256, 64) {
        errors.push("sdk-manifest archive_mapping entry has invalid path or sha256")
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
#derive(Eq, Debug)
pub(all) struct ExternalConsumerResult {
  sdk_manifest_sha256 : String
  binary_sha256 : String
  binary_bytes : Int64
  compile_ok : Bool
  link_ok : Bool
  boot_ok : Bool
  builtins_ok : Bool
  exit_code : Int
  target_os : String
  target_arch : String
  profile : String
  node_version : String
}

///|
pub fn ExternalConsumerResult::validate(
  self : ExternalConsumerResult,
  expected_manifest_sha256 : String,
  expected_os : String,
  expected_arch : String,
  expected_profile : String,
) -> Result[Unit, Array[String]] {
  let errors : Array[String] = []
  if !is_lower_hex(self.sdk_manifest_sha256, 64) ||
    self.sdk_manifest_sha256 != expected_manifest_sha256 {
    errors.push("external consumer sdk_manifest_sha256 mismatch")
  }
  if !is_lower_hex(self.binary_sha256, 64) {
    errors.push("external consumer binary_sha256 must be 64-char lowercase hex")
  }
  if self.binary_bytes <= 0L {
    errors.push("external consumer binary_bytes must be positive")
  }
  if !self.compile_ok {
    errors.push("external consumer compile_ok is false")
  }
  if !self.link_ok {
    errors.push("external consumer link_ok is false")
  }
  if !self.boot_ok {
    errors.push("external consumer boot_ok is false")
  }
  if !self.builtins_ok {
    errors.push("external consumer builtins_ok is false")
  }
  if self.exit_code != 0 {
    errors.push(
      "external consumer exited with non-zero code " + self.exit_code.to_string(),
    )
  }
  if self.target_os != expected_os {
    errors.push("external consumer target_os mismatch")
  }
  if self.target_arch != expected_arch {
    errors.push("external consumer target_arch mismatch")
  }
  if self.profile != expected_profile {
    errors.push("external consumer profile mismatch")
  }
  if self.node_version == "" {
    errors.push("external consumer node_version must be non-empty")
  }
  if errors.is_empty() {
    Ok(())
  } else {
    Err(errors)
  }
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
  pr_head_sha : String
  run_id : String
  run_attempt : String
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
/// Required check IDs for f4ah6o/nodecute under the R3/R4 contract.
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
  if self.pr_head_sha != "" && !is_lower_hex(self.pr_head_sha, 40) {
    errors.push("prHeadSha must be a 40-char lowercase hex SHA when provided")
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
  if self.pr_head_sha != "" {
    root["prHeadSha"] = Json::string(self.pr_head_sha)
  }
  if self.run_id != "" {
    root["runId"] = Json::string(self.run_id)
  }
  if self.run_attempt != "" {
    root["runAttempt"] = Json::string(self.run_attempt)
  }
  if self.dirty {
    root["diffDigest"] = Json::string(self.diff_digest)
  }
  Json::object(root).stringify(indent=2)
}
