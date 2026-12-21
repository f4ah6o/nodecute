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
      assert_eq(p.replace_modules, [])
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

///|
/// Verify libnode-static mode, small-icu intl option, and [modules] replace parse cleanly.
test "parse_toml supports libnode-static, build.intl, and [modules] replace" {
  let toml =
    #|[profile]
    #|name = "cute-moonbit-libnode"
    #|[upstream]
    #|version = "v26.15.0"
    #|commit = "d818f1a89471e73fe9d139b743784b7a9d24224c"
    #|[capabilities]
    #|include = ["core", "filesystem", "http", "tls", "intl"]
    #|exclude = ["wasi", "sqlite", "brotli", "zstd"]
    #|[modules]
    #|replace = ["punycode", "querystring", "path"]
    #|[build]
    #|mode = "libnode-static"
    #|intl = "small-icu"
    #|lto = false
    #|strip = true
    #|js2c_prune = true
  match @profile.parse_toml(toml, "fallback") {
    Ok(p) => {
      assert_eq(p.mode, "libnode-static")
      assert_false(p.shared)
      assert_true(p.static_lib)
      assert_eq(p.intl_mode, "small-icu")
      assert_eq(p.replace_modules, ["punycode", "querystring", "path"])
    }
    Err(e) => fail("unexpected parse error: " + e.message())
  }

  let bad_static =
    #|[upstream]
    #|version = "v26.15.0"
    #|commit = "d818f1a89471e73fe9d139b743784b7a9d24224c"
    #|[build]
    #|mode = "libnode-static"
    #|shared = true
  assert_true(@profile.parse_toml(bad_static, "x") is Err(ConflictingBuildOptions(_)))

  let bad_intl =
    #|[upstream]
    #|version = "v26.15.0"
    #|commit = "d818f1a89471e73fe9d139b743784b7a9d24224c"
    #|[capabilities]
    #|exclude = ["intl"]
    #|[build]
    #|mode = "libnode-static"
    #|intl = "small-icu"
  assert_true(@profile.parse_toml(bad_intl, "x") is Err(ConflictingBuildOptions(_)))
}

///|
/// Verify export_policy, gc_sections, and string/bool lto modes parse and validate strictly.
test "parse_toml supports export_policy, gc_sections, and string lto modes" {
  let toml =
    #|[profile]
    #|name = "cute-m1"
    #|[upstream]
    #|version = "v26.15.0"
    #|commit = "d818f1a89471e73fe9d139b743784b7a9d24224c"
    #|[build]
    #|mode = "libnode-static"
    #|export_policy = "napi-only"
    #|gc_sections = true
    #|lto = "thin"
  match @profile.parse_toml(toml, "fallback") {
    Ok(p) => {
      assert_eq(p.export_policy, "napi-only")
      assert_true(p.gc_sections)
      assert_eq(p.lto_mode, "thin")
      assert_true(p.lto)
    }
    Err(e) => fail("unexpected parse error: " + e.message())
  }

  let bad_policy =
    #|[upstream]
    #|version = "v26.15.0"
    #|commit = "d818f1a89471e73fe9d139b743784b7a9d24224c"
    #|[build]
    #|export_policy = "bogus"
  assert_true(@profile.parse_toml(bad_policy, "x") is Err(InvalidValue(_, "export_policy", _)))

  let bad_lto =
    #|[upstream]
    #|version = "v26.15.0"
    #|commit = "d818f1a89471e73fe9d139b743784b7a9d24224c"
    #|[build]
    #|lto = "ultra"
  assert_true(@profile.parse_toml(bad_lto, "x") is Err(InvalidValue(_, "lto", _)))

  let bad_os =
    #|[upstream]
    #|version = "v26.15.0"
    #|commit = "d818f1a89471e73fe9d139b743784b7a9d24224c"
    #|[target]
    #|os = "freebsd"
    #|arch = "amd64"
  assert_true(@profile.parse_toml(bad_os, "x") is Err(InvalidValue(_, "os", _)))
}
