///|
/// Verify excluding a dependency required by an included capability fails with
/// the exact dependency path instead of silently accepting an invalid config.
test "resolve rejects exclude conflict with concrete dependency path" {
  let reg = @capability.v26_15_0_registry()
  let prof : @resolver.ProfileSpec = {
    name: "bad-tls",
    include_caps: ["tls"],
    exclude_caps: ["crypto"],
    shared: false,
    lto: false,
    strip: false,
  }
  match @resolver.resolve(reg, prof) {
    Err(ExcludeConflict(ex, req_by, path)) => {
      assert_eq(ex, "crypto")
      assert_eq(req_by, "tls")
      assert_eq(path, ["tls", "crypto"])
    }
    _ => fail("expected ExcludeConflict")
  }
}

///|
/// Verify mandatory bootstrap capabilities and unverified removals are rejected.
test "resolve rejects mandatory and unverified exclusions" {
  let reg = @capability.v26_15_0_registry()
  let bad_core : @resolver.ProfileSpec = {
    name: "no-core",
    include_caps: [],
    exclude_caps: ["core"],
    shared: false,
    lto: false,
    strip: false,
  }
  assert_eq(@resolver.resolve(reg, bad_core), Err(MandatoryExcluded("core")))

  let bad_http2 : @resolver.ProfileSpec = {
    name: "no-http2",
    include_caps: [],
    exclude_caps: ["http2"],
    shared: false,
    lto: false,
    strip: false,
  }
  assert_eq(@resolver.resolve(reg, bad_http2), Err(UnverifiedRemoval("http2")))

  let bad_unknown : @resolver.ProfileSpec = {
    name: "unknown",
    include_caps: ["nonexistent"],
    exclude_caps: [],
    shared: false,
    lto: false,
    strip: false,
  }
  assert_eq(
    @resolver.resolve(reg, bad_unknown),
    Err(UnknownCapability("nonexistent")),
  )
}

///|
/// Verify cute-minimal excludes all upstream-removable features plus wasi cleanly.
test "resolve accepts cute-minimal profile deterministically" {
  let reg = @capability.v26_15_0_registry()
  let prof : @resolver.ProfileSpec = {
    name: "cute-minimal",
    include_caps: ["core", "filesystem"],
    exclude_caps: [
      "wasi", "sqlite", "ffi", "amaro", "lief", "sea", "npm", "intl",
      "inspector", "crypto", "tls", "snapshot", "code_cache",
    ],
    shared: false,
    lto: true,
    strip: true,
  }
  match @resolver.resolve(reg, prof) {
    Ok(plan) => {
      assert_true(plan.included.contains("core"))
      assert_true(plan.included.contains("filesystem"))
      assert_false(plan.included.contains("wasi"))
      assert_true(plan.excluded.contains("wasi"))
    }
    Err(e) => fail("unexpected error: " + e.message())
  }
}
