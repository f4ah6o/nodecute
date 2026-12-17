///|
/// Verify multi-line cute.toml profiles with comments, trailing commas, and
/// explicit libnode build mode parse into exact ProfileSpec values.
test "parse_toml parses cute-p1-libnode declarative profile" {
  let toml =
    #|[profile]
    #|name = "cute-p1-libnode"
    #|
    #|[upstream]
    #|version = "v26.15.0"
    #|commit = "d818f1a89471e73fe9d139b743784b7a9d24224c"
    #|
    #|[target]
    #|os = "linux"
    #|arch = "amd64"
    #|
    #|[capabilities]
    #|include = ["core", "filesystem"]
    #|exclude = [
    #|  "wasi", # P0 patch
    #|  "brotli",
    #|  "zstd",
    #|]
    #|
    #|[build]
    #|mode = "libnode"
    #|lto = false
    #|strip = true
    #|js2c_prune = true
  match @profile.parse_toml(toml, "fallback") {
    Ok(p) => {
      assert_eq(p.name, "cute-p1-libnode")
      assert_eq(p.upstream_version, "v26.15.0")
      assert_eq(p.target_triple(), "linux-amd64")
      assert_eq(p.mode, "libnode")
      assert_true(p.shared)
      assert_eq(p.include_caps, ["core", "filesystem"])
      assert_eq(p.exclude_caps, ["wasi", "brotli", "zstd"])
      assert_true(p.apply_js2c_excludes)
    }
    Err(e) => fail("unexpected parse error: " + e.message())
  }
}

///|
/// Verify invalid schemas, unknown keys, missing pins, and conflicting build
/// modes are rejected explicitly rather than silently ignored.
test "parse_toml rejects invalid sections, keys, and conflicting build modes" {
  let bad_section =
    #|[unknown]
    #|foo = "bar"
  assert_true(@profile.parse_toml(bad_section, "x") is Err(UnknownSection(1, "unknown")))

  let bad_mode =
    #|[upstream]
    #|version = "v26.15.0"
    #|commit = "d818f1a89471e73fe9d139b743784b7a9d24224c"
    #|[build]
    #|mode = "libnode"
    #|shared = false
  assert_true(@profile.parse_toml(bad_mode, "x") is Err(ConflictingBuildOptions(_)))

  let missing_commit =
    #|[upstream]
    #|version = "v26.15.0"
  assert_true(@profile.parse_toml(missing_commit, "x") is Err(MissingField("upstream.commit")))
}
