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
  assert_false(um_plan.included_capabilities.contains("http2"))
  assert_true(um_plan.implicitly_excluded_capabilities.contains("http2"))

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
  assert_false(p1_plan.included_capabilities.contains("http2"))
  assert_true(p1_plan.excluded_capabilities.contains("http2"))
  assert_eq(p1_plan.build_mode, "executable")
  assert_eq(p1_plan.verify_consistency(reg), Ok(()))
}

///|
/// Verify every built-in profile passes BuildPlan::verify_consistency and that
/// contradictory manually constructed BuildPlans are caught with explicit errors.
test "verify_consistency validates all built-in profiles and catches contradictions" {
  let reg = @capability.v26_15_0_registry()
  let names = [
    "upstream-full", "upstream-minimal", "cute-minimal", "cute-p1-minimal",
    "cute-p1-libnode", "cute-desktop", "cute-cli", "cute-emoon",
    "cute-moonbit-libnode",
  ]
  for name in names {
    let prof = @plan.builtin_profile(name).unwrap()
    let res = @resolver.resolve(reg, prof).unwrap()
    let bp = @plan.build_plan(reg, res)
    match bp.verify_consistency(reg) {
      Ok(_) => ()
      Err(errs) =>
        fail("built-in profile '" + name + "' failed consistency: " + errs.join("; "))
    }
  }

  // Construct an inconsistent BuildPlan where http2 is claimed included
  // even though lib/http2.js is in js2c_excludes and crypto is excluded.
  let p1_res = @resolver.resolve(reg, @plan.builtin_profile("cute-p1-minimal").unwrap()).unwrap()
  let base_plan = @plan.build_plan(reg, p1_res)
  let bad_included : Array[String] = []
  for c in base_plan.included_capabilities {
    bad_included.push(c)
  }
  bad_included.push("http2")
  let bad_excluded : Array[String] = []
  for c in base_plan.excluded_capabilities {
    if c != "http2" {
      bad_excluded.push(c)
    }
  }
  let broken_plan : @plan.BuildPlan = {
    ..base_plan,
    included_capabilities: bad_included,
    excluded_capabilities: bad_excluded,
  }
  match broken_plan.verify_consistency(reg) {
    Ok(_) => fail("expected consistency error for included http2 with lib/http2.js excluded")
    Err(errs) => {
      let joined = errs.join("\n")
      assert_true(joined.contains("lib/http2.js"))
      assert_true(joined.contains("depends on excluded capability"))
    }
  }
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

///|
/// Verify BuildPlan::from_json_string roundtrips every built-in profile cleanly
/// and rejects incomplete plans, unknown capabilities, unknown keys, and contradictions.
test "BuildPlan::from_json_string enforces strict lockfile schema and consistency" {
  let reg = @capability.v26_15_0_registry()
  let names = [
    "upstream-full", "upstream-minimal", "cute-minimal", "cute-p1-minimal",
    "cute-p1-libnode", "cute-desktop", "cute-cli", "cute-emoon",
    "cute-emoon-dsh", "cute-moonbit-minimal", "cute-moonbit-libnode",
  ]
  for name in names {
    let prof = @plan.builtin_profile(name).unwrap()
    let res = @resolver.resolve(reg, prof).unwrap()
    let bp = @plan.build_plan(reg, res)
    let json_text = bp.to_json_string()
    match @plan.BuildPlan::from_json_string(json_text, reg) {
      Ok(parsed) => assert_eq(parsed, bp)
      Err(errs) =>
        fail("roundtrip failed for '" + name + "': " + errs.join("; "))
    }
  }

  // Two-field truncated plan must be rejected with missing field errors.
  let two_fields =
    #|{"lockfile_version": 1, "upstream_tag": "v26.15.0"}
  match @plan.BuildPlan::from_json_string(two_fields, reg) {
    Ok(_) => fail("expected two-field plan to be rejected")
    Err(errs) => {
      let joined = errs.join("\n")
      assert_true(joined.contains("missing required field 'profile'"))
      assert_true(joined.contains("missing required field 'included_capabilities'"))
    }
  }

  // Unknown capability inside a complete plan must be rejected.
  let full_res = @resolver.resolve(reg, @plan.builtin_profile("upstream-full").unwrap()).unwrap()
  let full_bp = @plan.build_plan(reg, full_res)
  let with_unknown = full_bp.to_json_string().replace(
    old="\"core\"",
    new="\"core\", \"__unknown__\"",
  )
  match @plan.BuildPlan::from_json_string(with_unknown, reg) {
    Ok(_) => fail("expected unknown capability to be rejected")
    Err(errs) => assert_true(errs.join("\n").contains("unknown capability"))
  }

  // Unknown top-level field must be rejected.
  let with_extra_key = full_bp.to_json_string().replace(
    old="\"lockfile_version\": 1,",
    new="\"lockfile_version\": 1, \"unexpected_key\": true,",
  )
  match @plan.BuildPlan::from_json_string(with_extra_key, reg) {
    Ok(_) => fail("expected unknown top-level field to be rejected")
    Err(errs) => assert_true(errs.join("\n").contains("unknown top-level BuildPlan field"))
  }

  // Mode vs configure_flags conflict must be rejected.
  let mode_conflict = full_bp.to_json_string().replace(
    old="\"build_mode\": \"executable\"",
    new="\"build_mode\": \"libnode-static\"",
  )
  match @plan.BuildPlan::from_json_string(mode_conflict, reg) {
    Ok(_) => fail("expected build_mode conflict to be rejected")
    Err(errs) => assert_true(errs.join("\n").contains("libnode-static"))
  }
}

///|
/// Verify Milestone 1 export_policy, gc_sections, lto, ELF/Mach-O export list
/// generation, and compile/link flag lowering on cute-emoon & cute-moonbit-libnode.
test "M1 export_policy, gc_sections, and ELF/Mach-O N-API export lists" {
  let reg = @capability.v26_15_0_registry()
  for name in ["cute-emoon", "cute-moonbit-libnode"] {
    let prof = @plan.builtin_profile(name).unwrap()
    let res = @resolver.resolve(reg, prof).unwrap()
    let bp = @plan.build_plan(reg, res)
    assert_eq(bp.export_policy, "napi-only")
    assert_true(bp.gc_sections)
    assert_eq(bp.lto, "none")
    assert_eq(bp.compile_flags, ["-ffunction-sections", "-fdata-sections"])
    assert_eq(bp.link_flags, [
      "-Wl,--gc-sections",
      "-Wl,--dynamic-list=nodecute-napi.dynamic-list",
    ])
    assert_eq(bp.verify_consistency(reg), Ok(()))
  }

  // Deterministic ELF dynamic-list (LLD-compatible /* ... */ comments) & Mach-O exported_symbols_list
  let elf = @plan.emit_elf_dynamic_list("napi-only").unwrap()
  assert_true(elf.contains("/* Generated by nodecute"))
  assert_false(elf.contains("#"))
  assert_true(elf.contains("napi_*;"))
  assert_true(elf.contains("node_api_*;"))
  assert_true(elf.contains("node_module_register;"))
  assert_true(@plan.emit_elf_dynamic_list("full") is Err(_))

  let macho = @plan.emit_macho_exported_symbols_list("napi-only").unwrap()
  assert_true(macho.contains("_main"))
  assert_true(macho.contains("_napi_*"))
  assert_true(macho.contains("_node_api_*"))
  assert_true(macho.contains("_node_module_register"))
  assert_true(@plan.emit_macho_exported_symbols_list("full") is Err(_))

  // Mach-O + thin LTO lowering via cute.toml
  let darwin_toml =
    #|[profile]
    #|name = "cute-darwin-thin"
    #|[upstream]
    #|version = "v26.15.0"
    #|commit = "d818f1a89471e73fe9d139b743784b7a9d24224c"
    #|[target]
    #|os = "darwin"
    #|arch = "arm64"
    #|[build]
    #|mode = "libnode-static"
    #|export_policy = "napi-only"
    #|gc_sections = true
    #|lto = "thin"
  let darwin_bp = @plan.plan_from_toml(reg, darwin_toml, "darwin").unwrap()
  assert_eq(darwin_bp.compile_flags, [
    "-ffunction-sections", "-fdata-sections", "-flto=thin",
  ])
  assert_eq(darwin_bp.link_flags, [
    "-Wl,-dead_strip",
    "-Wl,-exported_symbols_list,nodecute-napi.exported-symbols",
    "-flto=thin",
  ])
  assert_false(darwin_bp.configure_flags.contains("--enable-lto"))
  assert_eq(darwin_bp.verify_consistency(reg), Ok(()))
}

///|
/// Verify cute-emoon-dsh matches emoon's dsh_profile.py derivation: base cute-emoon,
/// zstd included without --without-zstd, brotli excluded with --without-brotli,
/// libnode-static, napi-only, gc_sections, and no MoonBit module replacements.
test "cute-emoon-dsh includes zstd without --without-zstd and keeps cute-emoon link policy" {
  let reg = @capability.v26_15_0_registry()
  let prof = @plan.builtin_profile("cute-emoon-dsh").unwrap()
  let res = @resolver.resolve(reg, prof).unwrap()
  let plan = @plan.build_plan(reg, res)
  assert_eq(plan.profile_name, "cute-emoon-dsh")
  assert_eq(plan.build_mode, "libnode-static")
  assert_eq(plan.export_policy, "napi-only")
  assert_true(plan.gc_sections)
  assert_eq(plan.lto, "none")
  assert_eq(plan.moonbit_replacements, [])
  assert_true(plan.included_capabilities.contains("zstd"))
  assert_false(plan.excluded_capabilities.contains("zstd"))
  assert_false(plan.configure_flags.contains("--without-zstd"))
  assert_true(plan.excluded_capabilities.contains("brotli"))
  assert_true(plan.configure_flags.contains("--without-brotli"))
  assert_eq(plan.compile_flags, ["-ffunction-sections", "-fdata-sections"])
  assert_eq(plan.link_flags, [
    "-Wl,--gc-sections",
    "-Wl,--dynamic-list=nodecute-napi.dynamic-list",
  ])
  assert_eq(plan.verify_consistency(reg), Ok(()))
}

///|
/// Verify BuildPlan::verify_consistency rejects mutated compile_flags/link_flags,
/// unknown target OS, and unsupported LTO modes (parity with JS validateBuildPlan).
test "BuildPlan::verify_consistency rejects #15 flag mutation, unknown OS, and bad LTO" {
  let reg = @capability.v26_15_0_registry()
  let prof = @plan.builtin_profile("cute-emoon-dsh").unwrap()
  let bp = @plan.build_plan(reg, @resolver.resolve(reg, prof).unwrap())

  let mutated_flags : @plan.BuildPlan = {
    ..bp,
    compile_flags: [],
    link_flags: ["-rdynamic"],
  }
  match mutated_flags.verify_consistency(reg) {
    Ok(_) => fail("expected mutated compile_flags/link_flags to be rejected")
    Err(errs) => {
      let joined = errs.join("\n")
      assert_true(joined.contains("compile_flags mismatch"))
      assert_true(joined.contains("link_flags mismatch"))
    }
  }

  let bad_os : @plan.BuildPlan = { ..bp, target: "solaris-amd64" }
  match bad_os.verify_consistency(reg) {
    Ok(_) => fail("expected unknown target OS to be rejected")
    Err(errs) => assert_true(errs.join("\n").contains("unsupported target os"))
  }

  let bad_lto : @plan.BuildPlan = { ..bp, lto: "fat" }
  match bad_lto.verify_consistency(reg) {
    Ok(_) => fail("expected unsupported lto mode to be rejected")
    Err(errs) => assert_true(errs.join("\n").contains("unknown lto mode"))
  }
}
