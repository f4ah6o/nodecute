///|
/// Verify upstream-minimal emits zero patches while cute-minimal adds
/// --without-wasi and patches/v26.15.0/0001-without-wasi.patch.
test "cute-minimal build plan adds --without-wasi and PoC patch" {
  let reg = @capability.v26_15_0_registry()

  let um_prof = @plan.builtin_profile("upstream-minimal").unwrap()
  let um_res = @resolver.resolve(reg, um_prof).unwrap()
  let um_plan = @plan.build_plan(reg, um_res)
  assert_eq(um_plan.patches, [])
  assert_true(um_plan.configure_flags.contains("--without-ssl"))
  assert_true(um_plan.configure_flags.contains("--without-sqlite"))
  assert_false(um_plan.configure_flags.contains("--without-wasi"))

  let cm_prof = @plan.builtin_profile("cute-minimal").unwrap()
  let cm_res = @resolver.resolve(reg, cm_prof).unwrap()
  let cm_plan = @plan.build_plan(reg, cm_res)
  assert_eq(cm_plan.patches, ["patches/v26.15.0/0001-without-wasi.patch"])
  assert_true(cm_plan.configure_flags.contains("--without-wasi"))
}

///|
/// Verify cute-desktop emits --shared and --enable-lto while keeping TLS/crypto.
test "cute-desktop emits shared libnode flags and keeps crypto" {
  let reg = @capability.v26_15_0_registry()
  let prof = @plan.builtin_profile("cute-desktop").unwrap()
  let res = @resolver.resolve(reg, prof).unwrap()
  let plan = @plan.build_plan(reg, res)
  assert_true(plan.configure_flags.contains("--shared"))
  assert_true(plan.configure_flags.contains("--enable-lto"))
  assert_false(plan.configure_flags.contains("--without-ssl"))
  assert_true(plan.configure_flags.contains("--without-wasi"))
}
