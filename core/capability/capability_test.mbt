///|
/// Verify every capability dependency target in the v26.15.0 registry exists
/// and that mandatory bootstrap capabilities are explicitly declared.
test "v26.15.0 registry has no dangling dependency targets" {
  let reg = @capability.v26_15_0_registry()
  assert_eq(reg.upstream_tag, "v26.15.0")
  for cap in reg.capabilities {
    for edge in cap.deps {
      assert_true(reg.find(edge.target) is Some(_))
    }
  }
  let mandatory = reg.mandatory_ids()
  assert_true(mandatory.contains("core"))
  assert_true(mandatory.contains("filesystem"))
}

///|
/// Verify P0 (wasi) and P1 (brotli, zstd) patch-backed capabilities declare
/// exact flags and ordered patch files.
test "patch-backed capabilities declare PatchFull removal with v26.15.0 patches" {
  let reg = @capability.v26_15_0_registry()
  match reg.find("wasi") {
    Some(cap) => {
      assert_false(cap.mandatory)
      assert_eq(
        cap.removal,
        @capability.RemovalStatus::PatchFull(
          "--without-wasi",
          "patches/v26.15.0/0001-without-wasi.patch",
        ),
      )
      assert_eq(cap.js2c_excludes, ["lib/wasi.js"])
    }
    None => fail("wasi capability missing")
  }
  match reg.find("brotli") {
    Some(cap) =>
      assert_eq(
        cap.removal,
        @capability.RemovalStatus::PatchFull(
          "--without-brotli",
          "patches/v26.15.0/0003-without-zstd-brotli.patch",
        ),
      )
    None => fail("brotli capability missing")
  }
  match reg.find("zstd") {
    Some(cap) =>
      assert_eq(
        cap.removal,
        @capability.RemovalStatus::PatchFull(
          "--without-zstd",
          "patches/v26.15.0/0003-without-zstd-brotli.patch",
        ),
      )
    None => fail("zstd capability missing")
  }
}
