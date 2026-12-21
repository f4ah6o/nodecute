///|
/// Verify differential corpus comparison accepts complete matching 5-section
/// corpora and rejects empty, partial, extra-section, and mismatched inputs.
test "verify_diff_corpus_json enforces complete 5-section parity" {
  let valid =
    #|{
    #|  "punycode": { "enc:abc": ["abc", "abc"] },
    #|  "querystring": { "esc:a": "a" },
    #|  "pathPosix": { "join": "/a/b" },
    #|  "pathWin32": { "join": "C:\\a" },
    #|  "stringDecoder": { "utf8_1": { "encoding": "utf8" } }
    #|}
  match @verify.verify_diff_corpus_json(valid, valid) {
    Ok(counts) => {
      assert_eq(counts.length(), 5)
      assert_eq(counts[0], ("punycode", 1))
    }
    Err(e) => fail("unexpected error: " + e.join("; "))
  }

  // Empty comparison object must be rejected (never 0-case pass).
  assert_true(@verify.verify_diff_corpus_json(valid, "{}") is Err(_))

  // Partial comparison corpus must be rejected.
  let partial =
    #|{ "punycode": { "enc:abc": ["abc", "abc"] } }
  assert_true(@verify.verify_diff_corpus_json(valid, partial) is Err(_))

  // Empty section object must be rejected.
  let empty_sec =
    #|{
    #|  "punycode": {},
    #|  "querystring": { "esc:a": "a" },
    #|  "pathPosix": { "join": "/a/b" },
    #|  "pathWin32": { "join": "C:\\a" },
    #|  "stringDecoder": { "utf8_1": { "encoding": "utf8" } }
    #|}
  assert_true(@verify.verify_diff_corpus_json(valid, empty_sec) is Err(_))

  // Extra unexpected section must be rejected.
  let extra_sec =
    #|{
    #|  "punycode": { "enc:abc": ["abc", "abc"] },
    #|  "querystring": { "esc:a": "a" },
    #|  "pathPosix": { "join": "/a/b" },
    #|  "pathWin32": { "join": "C:\\a" },
    #|  "stringDecoder": { "utf8_1": { "encoding": "utf8" } },
    #|  "bogus": { "x": 1 }
    #|}
  assert_true(@verify.verify_diff_corpus_json(valid, extra_sec) is Err(_))

  // Value mismatch must be rejected.
  let changed =
    #|{
    #|  "punycode": { "enc:abc": ["abc", "xyz"] },
    #|  "querystring": { "esc:a": "a" },
    #|  "pathPosix": { "join": "/a/b" },
    #|  "pathWin32": { "join": "C:\\a" },
    #|  "stringDecoder": { "utf8_1": { "encoding": "utf8" } }
    #|}
  assert_true(@verify.verify_diff_corpus_json(valid, changed) is Err(_))
}

///|
/// Verify R3 integration-evidence.json v1 validation, arch normalization,
/// and strict status mapping.
test "IntegrationEvidence validates R3 contract and rejects broken references" {
  assert_eq(@verify.normalize_arch("amd64"), "x64")
  assert_eq(@verify.normalize_arch("aarch64"), "arm64")
  assert_eq(@verify.map_nodecute_status("EXCLUDED"), "SKIP")
  assert_eq(@verify.map_nodecute_status("SKIPPED"), "SKIP")
  assert_eq(@verify.map_nodecute_status("PASS"), "PASS")
  assert_eq(@verify.map_nodecute_status("FAIL"), "FAIL")

  let sha40 = "90a2029d6cc43b6c901fda0fbac50f70a47d1edd"
  let sha64 = "0123456789abcdef0123456789abcdef0123456789abcdef0123456789abcdef"
  let ev : @verify.IntegrationEvidence = {
    schema_version: 1,
    repository: "f4ah6o/nodecute",
    source_sha: sha40,
    dirty: false,
    diff_digest: "",
    measured: true,
    os: "linux",
    arch: @verify.normalize_arch("amd64"),
    toolchain: { "node": "v26.15.0", "moon": "0.1.20261207" },
    profile: "cute-moonbit-libnode",
    dependencies: { "nodejs": "v26.15.0@d818f1a89471e73fe9d139b743784b7a9d24224c" },
    metrics: Map([]),
    artifacts: [{ name: "verify-report.json", sha256: sha64, bytes: 1234L }],
    checks: [
      {
        id: "nodecute.plan",
        status: "PASS",
        detail: "verified",
        evidence: "verify-report.json",
      },
    ],
  }
  assert_eq(ev.validate(), Ok(()))
  let json_out = ev.to_json_string()
  assert_true(json_out.contains("\"schemaVersion\": 1"))
  assert_true(json_out.contains("\"arch\": \"x64\""))

  // PASS check referencing a missing artifact must be rejected.
  let broken : @verify.IntegrationEvidence = {
    ..ev,
    checks: [
      {
        id: "nodecute.plan",
        status: "PASS",
        detail: "verified",
        evidence: "missing.json",
      },
    ],
  }
  assert_true(broken.validate() is Err(_))
}
