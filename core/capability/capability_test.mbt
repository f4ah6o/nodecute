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
/// Verify the P0 PoC capability (wasi) maps to its minimal upstream patch.
test "wasi capability declares PatchFull removal with v26.15.0 patch" {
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
    }
    None => fail("wasi capability missing")
  }
}
