///|
/// Verify JS/TS scanner handles CJS require, ESM import/export, dynamic import,
/// comments, brotli/zstd/Intl hints, and records dynamic require expressions.
test "scan_js_source detects static builtins, ignores comments, and flags dynamic requires" {
  let src =
    #|// require('node:sqlite') — commented out, must be ignored
    #|/* import 'node:wasi'; */
    #|import fs from 'node:fs/promises';
    #|import { join } from "path";
    #|export { createServer } from 'http';
    #|const crypto = require('crypto');
    #|const dyn = require(modName);
    #|const lazy = import(`./plugins/${name}.js`);
    #|const fmt = new Intl.DateTimeFormat('ja-JP');
  let res = @analyze.scan_js_source("src/index.mjs", src)
  assert_true(res.specifiers.contains("node:fs/promises"))
  assert_true(res.specifiers.contains("path"))
  assert_true(res.specifiers.contains("http"))
  assert_true(res.specifiers.contains("crypto"))
  assert_false(res.specifiers.contains("node:sqlite"))
  assert_false(res.specifiers.contains("node:wasi"))
  assert_true(res.uses_intl)
  assert_false(res.uses_dlopen)
  assert_eq(res.dynamic_requires.length(), 2)
  assert_eq(res.dynamic_requires[0].kind, "require")
  assert_eq(res.dynamic_requires[1].kind, "import()")
}

///|
/// Verify minimal pure-JS app produces export_policy = "none", excludes unused
/// removable capabilities, and emits a cute.toml that passes plan_from_toml.
test "analyze_project synthesizes minimal valid cute.toml for pure-JS app" {
  let reg = @capability.v26_15_0_registry()
  let files : Array[@analyze.VirtualFile] = [
    {
      path: "package.json",
      source: "{\"name\": \"my-cli-app\"}",
      is_native_addon: false,
      addon_undefined_symbols: [],
    },
    {
      path: "index.js",
      source: "const fs = require('node:fs'); const path = require('path'); console.log(path.join('/a', 'b'));",
      is_native_addon: false,
      addon_undefined_symbols: [],
    },
  ]
  let rep = @analyze.analyze_project(
    reg, files, "", "linux", "amd64", "libnode-static",
  )
  assert_eq(rep.profile_name, "cute-my-cli-app")
  assert_eq(rep.export_policy, "none")
  assert_true(rep.gc_sections)
  assert_eq(rep.confidence, "high")
  assert_true(rep.excluded_capabilities.contains("crypto"))
  assert_true(rep.excluded_capabilities.contains("wasi"))
  assert_true(rep.excluded_capabilities.contains("sqlite"))
  assert_true(rep.excluded_capabilities.contains("brotli"))
  assert_true(rep.excluded_capabilities.contains("zstd"))
  assert_eq(rep.replace_modules, [
    "diagnostics_channel", "path", "punycode", "querystring", "string_decoder",
  ])
  match @plan.plan_from_toml(reg, rep.to_toml(), rep.profile_name) {
    Ok(bp) => {
      assert_eq(bp.export_policy, "none")
      assert_true(bp.gc_sections)
      assert_eq(bp.verify_consistency(reg), Ok(()))
    }
    Err(e) => fail("generated cute.toml failed plan_from_toml: " + e)
  }
}

///|
/// Verify native addon symbol classification selects napi-only for standard N-API
/// addons and falls back to full with explicit warning for non-N-API (uv_*/V8) addons.
test "analyze_project selects export_policy based on N-API vs non-N-API addon symbols" {
  let reg = @capability.v26_15_0_registry()

  // 1. Standard N-API addon -> export_policy = "napi-only"
  let napi_bytes = Bytes::from_array([
    b'\x00', b'n', b'a', b'p', b'i', b'_', b'c', b'r', b'e', b'a', b't', b'e',
    b'_', b'i', b'n', b't', b'3', b'2', b'\x00', b'n', b'o', b'd', b'e', b'_',
    b'm', b'o', b'd', b'u', b'l', b'e', b'_', b'r', b'e', b'g', b'i', b's',
    b't', b'e', b'r', b'\x00',
  ])
  let napi_syms = @analyze.scan_addon_symbol_hints(napi_bytes)
  assert_true(napi_syms.contains("napi_create_int32"))
  assert_true(napi_syms.contains("node_module_register"))

  let files_napi : Array[@analyze.VirtualFile] = [
    {
      path: "index.mjs",
      source: "import https from 'node:https';",
      is_native_addon: false,
      addon_undefined_symbols: [],
    },
    {
      path: "node_modules/fast-hash/build/Release/hash.node",
      source: "",
      is_native_addon: true,
      addon_undefined_symbols: napi_syms,
    },
  ]
  let rep_napi = @analyze.analyze_project(
    reg, files_napi, "napi-app", "linux", "amd64", "libnode-static",
  )
  assert_eq(rep_napi.export_policy, "napi-only")
  assert_true(rep_napi.included_capabilities.contains("tls"))
  assert_true(rep_napi.included_capabilities.contains("crypto"))
  assert_false(rep_napi.excluded_capabilities.contains("crypto"))
  assert_true(
    @plan.plan_from_toml(reg, rep_napi.to_toml(), "napi-app") is Ok(_),
  )

  // 2. Non-N-API addon referencing uv_default_loop -> export_policy = "full" + warning
  let uv_bytes = Bytes::from_array([
    b'\x00', b'u', b'v', b'_', b'd', b'e', b'f', b'a', b'u', b'l', b't', b'_',
    b'l', b'o', b'o', b'p', b'\x00',
  ])
  let uv_syms = @analyze.scan_addon_symbol_hints(uv_bytes)
  assert_true(uv_syms.contains("uv_default_loop"))
  let files_uv : Array[@analyze.VirtualFile] = [
    {
      path: "native/legacy.node",
      source: "",
      is_native_addon: true,
      addon_undefined_symbols: uv_syms,
    },
  ]
  let rep_uv = @analyze.analyze_project(
    reg, files_uv, "legacy-app", "linux", "amd64", "libnode-static",
  )
  assert_eq(rep_uv.export_policy, "full")
  assert_true(rep_uv.non_napi_symbols.contains("uv_default_loop"))
  assert_true(rep_uv.warnings.length() > 0)
  assert_true(rep_uv.to_json_string().contains("\"export_policy\": \"full\""))
}

///|
/// Verify dynamic require lowers confidence to "medium" and emits explicit warnings.
test "analyze_project reports medium confidence and warnings on dynamic require" {
  let reg = @capability.v26_15_0_registry()
  let files : Array[@analyze.VirtualFile] = [
    {
      path: "app.js",
      source: "function load(x) { return require(x); } process.dlopen(m, p);",
      is_native_addon: false,
      addon_undefined_symbols: [],
    },
  ]
  let rep = @analyze.analyze_project(
    reg, files, "dyn-app", "linux", "amd64", "libnode-static",
  )
  assert_eq(rep.confidence, "medium")
  assert_true(rep.uses_dlopen)
  assert_eq(rep.export_policy, "napi-only")
  assert_eq(rep.dynamic_requires.length(), 1)
  assert_true(rep.warnings.length() >= 2)
}
