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
