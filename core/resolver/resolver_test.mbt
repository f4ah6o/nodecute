///|
/// Verify excluding a dependency required by an included capability fails with
/// the exact dependency path instead of silently accepting an invalid config.
test "resolve rejects exclude conflict with concrete dependency path" {
  let reg = @capability.v26_15_0_registry()
  let prof : @resolver.ProfileSpec = {
    name: "bad-tls",
    include_caps: ["tls"],
    exclude_caps: ["crypto"],
    replace_modules: [],
    shared: false,
    static_lib: false,
    intl_mode: "",
    lto: false,
    strip: false,
    target: "linux-amd64",
    apply_js2c_excludes: true,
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
    replace_modules: [],
    shared: false,
    static_lib: false,
    intl_mode: "",
    lto: false,
    strip: false,
    target: "linux-amd64",
    apply_js2c_excludes: true,
  }
  assert_eq(@resolver.resolve(reg, bad_core), Err(MandatoryExcluded("core")))

  let bad_http2 : @resolver.ProfileSpec = {
    name: "no-http2",
    include_caps: [],
    exclude_caps: ["http2"],
    replace_modules: [],
    shared: false,
    static_lib: false,
    intl_mode: "",
    lto: false,
    strip: false,
    target: "linux-amd64",
    apply_js2c_excludes: true,
  }
  assert_eq(@resolver.resolve(reg, bad_http2), Err(UnverifiedRemoval("http2")))

  let bad_unknown : @resolver.ProfileSpec = {
    name: "unknown",
    include_caps: ["nonexistent"],
    exclude_caps: [],
    replace_modules: [],
    shared: false,
    static_lib: false,
    intl_mode: "",
    lto: false,
    strip: false,
    target: "linux-amd64",
    apply_js2c_excludes: true,
  }
  assert_eq(
    @resolver.resolve(reg, bad_unknown),
    Err(UnknownCapability("nonexistent")),
  )
}

///|
/// Verify cute-p1-minimal excludes wasi, brotli, zstd, and upstream-removable features.
test "resolve accepts cute-p1-minimal profile deterministically" {
  let reg = @capability.v26_15_0_registry()
  let prof : @resolver.ProfileSpec = {
    name: "cute-p1-minimal",
    include_caps: ["core", "filesystem"],
    exclude_caps: [
      "wasi", "brotli", "zstd", "sqlite", "ffi", "amaro", "lief", "sea",
      "npm", "intl", "inspector", "crypto", "tls", "snapshot", "code_cache",
    ],
    replace_modules: [],
    shared: false,
    static_lib: false,
    intl_mode: "",
    lto: false,
    strip: true,
    target: "linux-amd64",
    apply_js2c_excludes: true,
  }
  match @resolver.resolve(reg, prof) {
    Ok(plan) => {
      assert_true(plan.included.contains("core"))
      assert_true(plan.included.contains("filesystem"))
      assert_true(plan.included.contains("compression"))
      assert_false(plan.included.contains("wasi"))
      assert_false(plan.included.contains("brotli"))
      assert_false(plan.included.contains("zstd"))
    }
    Err(e) => fail("unexpected error: " + e.message())
  }
}

///|
/// Verify per-module MoonBit replacements deduplicate, sort, and reject unknown modules.
test "resolve validates MoonBit replacement modules" {
  let reg = @capability.v26_15_0_registry()
  let ok_prof : @resolver.ProfileSpec = {
    name: "moonbit-replace",
    include_caps: ["core", "filesystem"],
    exclude_caps: ["wasi"],
    replace_modules: ["querystring", "punycode", "querystring", "path"],
    shared: false,
    static_lib: true,
    intl_mode: "small-icu",
    lto: false,
    strip: true,
    target: "linux-amd64",
    apply_js2c_excludes: true,
  }
  match @resolver.resolve(reg, ok_prof) {
    Ok(plan) =>
      assert_eq(plan.replace_modules, ["path", "punycode", "querystring"])
    Err(e) => fail("unexpected error: " + e.message())
  }

  let bad_mod : @resolver.ProfileSpec = {
    name: "bad-replace",
    include_caps: ["core"],
    exclude_caps: [],
    replace_modules: ["does_not_exist"],
    shared: false,
    static_lib: true,
    intl_mode: "",
    lto: false,
    strip: true,
    target: "linux-amd64",
    apply_js2c_excludes: true,
  }
  assert_eq(
    @resolver.resolve(reg, bad_mod),
    Err(UnknownReplaceModule("does_not_exist")),
  )
}
