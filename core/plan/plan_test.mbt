///|
/// Verify upstream-minimal emits zero patches while cute-minimal adds
/// --without-wasi and cute-p1-minimal adds the full ordered 3-patch stack + js2c_excludes.
test "build_plan lowers P0 and P1 profiles with ordered patches and js2c_excludes" {
  let reg = @capability.v26_15_0_registry()

  let um_prof = @plan.builtin_profile("upstream-minimal").unwrap()
  let um_res = @resolver.resolve(reg, um_prof).unwrap()
  let um_plan = @plan.build_plan(reg, um_res)
  assert_eq(um_plan.patches, [])
  assert_eq(um_plan.js2c_excludes, [])
  assert_eq(um_plan.moonbit_replacements, [])
  assert_true(um_plan.configure_flags.contains("--without-ssl"))
  assert_false(um_plan.configure_flags.contains("--without-wasi"))

  let cm_prof = @plan.builtin_profile("cute-minimal").unwrap()
  let cm_res = @resolver.resolve(reg, cm_prof).unwrap()
  let cm_plan = @plan.build_plan(reg, cm_res)
  assert_eq(cm_plan.patches, ["patches/v26.15.0/0001-without-wasi.patch"])
  assert_true(cm_plan.configure_flags.contains("--without-wasi"))

  let p1_prof = @plan.builtin_profile("cute-p1-minimal").unwrap()
  let p1_res = @resolver.resolve(reg, p1_prof).unwrap()
  let p1_plan = @plan.build_plan(reg, p1_res)
  assert_eq(p1_plan.patches, [
    "patches/v26.15.0/0001-without-wasi.patch",
    "patches/v26.15.0/0002-js2c-exclude-file.patch",
    "patches/v26.15.0/0003-without-zstd-brotli.patch",
  ])
  assert_true(p1_plan.configure_flags.contains("--without-wasi"))
  assert_true(p1_plan.configure_flags.contains("--without-brotli"))
  assert_true(p1_plan.configure_flags.contains("--without-zstd"))
  assert_true(p1_plan.js2c_excludes.contains("lib/wasi.js"))
  assert_true(p1_plan.js2c_excludes.contains("lib/sqlite.js"))
  assert_true(p1_plan.js2c_excludes.contains("lib/internal/crypto/"))
  assert_eq(p1_plan.build_mode, "executable")
}

///|
/// Verify plan_from_toml lowers declarative cute.toml into libnode BuildPlan and
/// rejects mismatched upstream pins.
test "plan_from_toml emits deterministic libnode lockfile and verifies upstream pin" {
  let reg = @capability.v26_15_0_registry()
  let toml =
    #|[profile]
    #|name = "cute-p1-libnode"
    #|[upstream]
    #|version = "v26.15.0"
    #|commit = "d818f1a89471e73fe9d139b743784b7a9d24224c"
    #|[target]
    #|os = "linux"
    #|arch = "amd64"
    #|[capabilities]
    #|include = ["core", "filesystem"]
    #|exclude = ["wasi", "brotli", "zstd", "sqlite"]
    #|[build]
    #|mode = "libnode"
    #|strip = true
  match @plan.plan_from_toml(reg, toml, "fallback") {
    Ok(plan) => {
      assert_eq(plan.build_mode, "libnode")
      assert_true(plan.configure_flags.contains("--shared"))
      assert_true(plan.configure_flags.contains("--without-brotli"))
      assert_true(plan.configure_flags.contains("--without-zstd"))
      assert_true(plan.js2c_excludes.contains("lib/sqlite.js"))
      assert_true(plan.to_json_string().contains("\"lockfile_version\": 1"))
    }
    Err(e) => fail("unexpected error: " + e)
  }

  let bad_pin =
    #|[upstream]
    #|version = "v22.0.0"
    #|commit = "deadbeef"
  assert_true(@plan.plan_from_toml(reg, bad_pin, "bad") is Err(_))
}

///|
/// Verify cute-emoon built-in profile emits --enable-static, --with-intl=small-icu,
/// full P1 patch stack, and js2c_excludes while retaining all desktop runtime capabilities.
test "cute-emoon emits libnode-static plan with P1 patches and small-icu" {
  let reg = @capability.v26_15_0_registry()
  let prof = @plan.builtin_profile("cute-emoon").unwrap()
  let res = @resolver.resolve(reg, prof).unwrap()
  let plan = @plan.build_plan(reg, res)
  assert_eq(plan.build_mode, "libnode-static")
  assert_true(plan.configure_flags.contains("--enable-static"))
  assert_false(plan.configure_flags.contains("--shared"))
  assert_true(plan.configure_flags.contains("--with-intl=small-icu"))
  assert_true(plan.configure_flags.contains("--without-wasi"))
  assert_true(plan.configure_flags.contains("--without-brotli"))
  assert_true(plan.configure_flags.contains("--without-zstd"))
  assert_true(plan.configure_flags.contains("--without-sqlite"))
  assert_true(plan.configure_flags.contains("--without-lief"))
  assert_true(plan.configure_flags.contains("--without-amaro"))
  assert_true(plan.configure_flags.contains("--without-node-code-cache"))
  assert_true(plan.configure_flags.contains("--without-node-snapshot"))
  assert_eq(plan.patches, [
    "patches/v26.15.0/0001-without-wasi.patch",
    "patches/v26.15.0/0002-js2c-exclude-file.patch",
    "patches/v26.15.0/0003-without-zstd-brotli.patch",
  ])
  assert_true(plan.js2c_excludes.contains("lib/wasi.js"))
  assert_true(plan.js2c_excludes.contains("lib/sqlite.js"))
  assert_true(plan.js2c_excludes.contains("lib/inspector.js"))
  assert_false(plan.js2c_excludes.contains("lib/crypto.js"))
  assert_true(plan.included_capabilities.contains("crypto"))
  assert_true(plan.included_capabilities.contains("tls"))
  assert_true(plan.included_capabilities.contains("compression"))
  assert_true(plan.included_capabilities.contains("workers"))
  assert_true(plan.included_capabilities.contains("subprocess"))
}

///|
/// Verify cute-moonbit-libnode emits 0004-js2c-override-file.patch and
/// per-module MoonBit replacements in the JSON lockfile.
test "cute-moonbit-libnode lowers per-module MoonBit replacements with 0004 patch" {
  let reg = @capability.v26_15_0_registry()
  let prof = @plan.builtin_profile("cute-moonbit-libnode").unwrap()
  let res = @resolver.resolve(reg, prof).unwrap()
  let plan = @plan.build_plan(reg, res)
  assert_eq(plan.build_mode, "libnode-static")
  assert_eq(plan.patches, [
    "patches/v26.15.0/0001-without-wasi.patch",
    "patches/v26.15.0/0002-js2c-exclude-file.patch",
    "patches/v26.15.0/0003-without-zstd-brotli.patch",
    "patches/v26.15.0/0004-js2c-override-file.patch",
  ])
  assert_eq(plan.moonbit_replacements.length(), 4)
  assert_eq(plan.moonbit_replacements[0].module_id, "path")
  assert_eq(plan.moonbit_replacements[0].upstream_path, "lib/path.js")
  assert_eq(plan.moonbit_replacements[1].module_id, "punycode")
  assert_eq(plan.moonbit_replacements[2].module_id, "querystring")
  assert_eq(plan.moonbit_replacements[3].module_id, "string_decoder")
  assert_eq(plan.moonbit_replacements[3].upstream_path, "lib/string_decoder.js")
  let json_out = plan.to_json_string()
  assert_true(json_out.contains("\"moonbit_replacements\""))
  assert_true(json_out.contains("\"modules/punycode\""))
  assert_true(json_out.contains("\"dist/modules/querystring.js\""))
  assert_true(json_out.contains("\"modules/string_decoder\""))
}
