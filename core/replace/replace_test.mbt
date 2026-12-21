///|
/// Verify every registered MoonBit replacement module declares a valid lib/*.js
/// upstream path, modules/* package path, and dist/modules/*.js artifact path.
test "v26.15.0 replacement registry contains verified MoonBit modules" {
  let reg = @replace.v26_15_0_replacements()
  assert_eq(reg.upstream_tag, "v26.15.0")
  assert_eq(reg.all_ids(), [
    "diagnostics_channel", "path", "punycode", "querystring", "string_decoder",
  ])
  for id in reg.all_ids() {
    match reg.find(id) {
      Some(m) => {
        assert_true(m.upstream_lib_path.has_prefix("lib/"))
        assert_true(m.upstream_lib_path.has_suffix(".js"))
        assert_true(m.moonbit_package.has_prefix("modules/"))
        assert_true(m.artifact_path.has_prefix("dist/modules/"))
        assert_true(m.exports.length() > 0)
      }
      None => fail("missing module: " + id)
    }
  }
  assert_true(reg.find("nonexistent") is None)
}
