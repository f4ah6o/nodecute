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
    lto_mode: "none",
    export_policy: "full",
    gc_sections: false,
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
    lto_mode: "none",
    export_policy: "full",
    gc_sections: false,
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
    lto_mode: "none",
    export_policy: "full",
    gc_sections: false,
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
    lto_mode: "none",
    export_policy: "full",
    gc_sections: false,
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
/// Verify implicit cascade exclusions across shared configure flags (--without-ssl),
/// reverse dependencies (crypto -> tls, http2, inspector; lief -> sea), and intl = "none",
/// and verify contradictions with included capabilities fail loudly.
test "resolve computes implicit cascade exclusions and detects shared-flag/http2/intl conflicts" {
  let reg = @capability.v26_15_0_registry()

  // Excluding only crypto must cascade-exclude tls, http2, and inspector.
  let no_crypto : @resolver.ProfileSpec = {
    name: "no-crypto",
    include_caps: ["core", "filesystem"],
    exclude_caps: ["crypto"],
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
  }
  match @resolver.resolve(reg, no_crypto) {
    Ok(res) => {
      assert_true(res.excluded.contains("crypto"))
      assert_true(res.excluded.contains("tls"))
      assert_true(res.excluded.contains("http2"))
      assert_true(res.excluded.contains("inspector"))
      assert_true(res.implicitly_excluded.contains("tls"))
      assert_true(res.implicitly_excluded.contains("http2"))
      assert_true(res.implicitly_excluded.contains("inspector"))
      assert_false(res.included.contains("tls"))
      assert_false(res.included.contains("http2"))
      assert_false(res.included.contains("inspector"))
    }
    Err(e) => fail("unexpected error: " + e.message())
  }

  // Excluding tls while including crypto must fail due to shared --without-ssl flag.
  let tls_vs_crypto : @resolver.ProfileSpec = {
    name: "tls-vs-crypto",
    include_caps: ["crypto"],
    exclude_caps: ["tls"],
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
  }
  assert_eq(
    @resolver.resolve(reg, tls_vs_crypto),
    Err(SharedFlagConflict("tls", "crypto", "--without-ssl")),
  )

  // Including http2 while excluding crypto must fail with dependency path.
  let http2_vs_crypto : @resolver.ProfileSpec = {
    name: "http2-vs-crypto",
    include_caps: ["http2"],
    exclude_caps: ["crypto"],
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
  }
  match @resolver.resolve(reg, http2_vs_crypto) {
    Err(ExcludeConflict(ex, req_by, path)) => {
      assert_eq(ex, "crypto")
      assert_eq(req_by, "http2")
      assert_true(path.contains("http2") && path.contains("crypto"))
    }
    _ => fail("expected ExcludeConflict")
  }

  // build.intl = "none" implicitly excludes intl when not included,
  // and fails loudly when intl is included.
  let intl_none_ok : @resolver.ProfileSpec = {
    name: "intl-none",
    include_caps: ["core"],
    exclude_caps: [],
    replace_modules: [],
    shared: false,
    static_lib: false,
    intl_mode: "none",
    lto: false,
    lto_mode: "none",
    export_policy: "full",
    gc_sections: false,
    strip: true,
    target: "linux-amd64",
    apply_js2c_excludes: true,
  }
  match @resolver.resolve(reg, intl_none_ok) {
    Ok(res) => {
      assert_true(res.excluded.contains("intl"))
      assert_true(res.implicitly_excluded.contains("intl"))
      assert_false(res.included.contains("intl"))
    }
    Err(e) => fail("unexpected error: " + e.message())
  }

  let intl_none_bad : @resolver.ProfileSpec = {
    name: "intl-none-conflict",
    include_caps: ["intl"],
    exclude_caps: [],
    replace_modules: [],
    shared: false,
    static_lib: false,
    intl_mode: "none",
    lto: false,
    lto_mode: "none",
    export_policy: "full",
    gc_sections: false,
    strip: true,
    target: "linux-amd64",
    apply_js2c_excludes: true,
  }
  assert_true(@resolver.resolve(reg, intl_none_bad) is Err(IntlModeConflict(_)))

  let intl_small_bad : @resolver.ProfileSpec = {
    name: "intl-small-conflict",
    include_caps: ["core"],
    exclude_caps: ["intl"],
    replace_modules: [],
    shared: false,
    static_lib: false,
    intl_mode: "small-icu",
    lto: false,
    lto_mode: "none",
    export_policy: "full",
    gc_sections: false,
    strip: true,
    target: "linux-amd64",
    apply_js2c_excludes: true,
  }
  assert_true(@resolver.resolve(reg, intl_small_bad) is Err(IntlModeConflict(_)))

  // Excluding lief implicitly excludes sea (which depends on lief).
  let no_lief : @resolver.ProfileSpec = {
    name: "no-lief",
    include_caps: ["core"],
    exclude_caps: ["lief"],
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
  }
  match @resolver.resolve(reg, no_lief) {
    Ok(res) => {
      assert_true(res.implicitly_excluded.contains("sea"))
      assert_false(res.included.contains("sea"))
    }
    Err(e) => fail("unexpected error: " + e.message())
  }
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
    lto_mode: "none",
    export_policy: "full",
    gc_sections: false,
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
      assert_false(plan.included.contains("http2"))
      assert_true(plan.implicitly_excluded.contains("http2"))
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
    lto_mode: "none",
    export_policy: "full",
    gc_sections: false,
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
    lto_mode: "none",
    export_policy: "full",
    gc_sections: false,
    strip: true,
    target: "linux-amd64",
    apply_js2c_excludes: true,
  }
  assert_eq(
    @resolver.resolve(reg, bad_mod),
    Err(UnknownReplaceModule("does_not_exist")),
  )
}

///|
/// Verify resolver validates export_policy and lto_mode link options.
test "resolve validates export_policy and lto_mode link options" {
  let reg = @capability.v26_15_0_registry()
  let ok_prof : @resolver.ProfileSpec = {
    name: "napi-gc-thin",
    include_caps: ["core"],
    exclude_caps: [],
    replace_modules: [],
    shared: false,
    static_lib: true,
    intl_mode: "",
    lto: true,
    lto_mode: "thin",
    export_policy: "napi-only",
    gc_sections: true,
    strip: true,
    target: "linux-amd64",
    apply_js2c_excludes: true,
  }
  match @resolver.resolve(reg, ok_prof) {
    Ok(res) => {
      assert_eq(res.export_policy, "napi-only")
      assert_true(res.gc_sections)
      assert_eq(res.lto_mode, "thin")
      assert_true(res.lto)
    }
    Err(e) => fail("unexpected error: " + e.message())
  }

  let bad_policy : @resolver.ProfileSpec = {
    ..ok_prof,
    export_policy: "invalid",
  }
  assert_true(@resolver.resolve(reg, bad_policy) is Err(InvalidLinkOption(_)))

  let bad_lto : @resolver.ProfileSpec = { ..ok_prof, lto_mode: "bogus" }
  assert_true(@resolver.resolve(reg, bad_lto) is Err(InvalidLinkOption(_)))
}
