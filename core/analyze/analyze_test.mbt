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
    @analyze.VirtualFile::complete("package.json", "{\"name\": \"my-cli-app\"}"),
    @analyze.VirtualFile::complete(
      "index.js",
      "const fs = require('node:fs'); const path = require('path'); console.log(path.join('/a', 'b'));",
    ),
  ]
  let rep = @analyze.analyze_project(
    reg, files, "", "linux", "amd64", "libnode-static",
  ).unwrap()
  assert_true(rep.is_complete)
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
/// Verify native addon symbol classification selects napi-only only for valid
/// ELF/Mach-O binaries with N-API hints and falls back conservatively to "full"
/// for non-N-API, empty, unrecognized, symbol-less, overlong, or truncated addons.
test "analyze_project classifies ELF/Mach-O N-API, non-N-API, corrupt, empty, and overlong addons" {
  let reg = @capability.v26_15_0_registry()

  // 1. Valid ELF binary with N-API hints -> export_policy = "napi-only", medium confidence (heuristic warning)
  let elf_napi = Bytes::from_array([
    b'\x7F', b'E', b'L', b'F', b'\x00',
    b'n', b'a', b'p', b'i', b'_', b'c', b'r', b'e', b'a', b't', b'e',
    b'_', b'i', b'n', b't', b'3', b'2', b'\x00',
    b'n', b'o', b'd', b'e', b'_', b'm', b'o', b'd', b'u', b'l', b'e', b'_',
    b'r', b'e', b'g', b'i', b's', b't', b'e', b'r', b'\x00',
  ])
  let elf_hint = @analyze.scan_addon_hints(elf_napi)
  assert_eq(elf_hint.format, Elf)
  assert_false(elf_hint.conservative_full_required)
  assert_true(elf_hint.symbols.contains("napi_create_int32"))
  assert_true(elf_hint.symbols.contains("node_module_register"))

  let rep_napi = @analyze.analyze_project(
    reg,
    [
      @analyze.VirtualFile::complete("index.mjs", "import https from 'node:https';"),
      @analyze.VirtualFile::addon("node_modules/fast-hash/build/Release/hash.node", elf_hint, Complete),
    ],
    "napi-app", "linux", "amd64", "libnode-static",
  ).unwrap()
  assert_eq(rep_napi.export_policy, "napi-only")
  assert_eq(rep_napi.confidence, "medium")
  assert_true(rep_napi.warnings.length() > 0)
  assert_true(rep_napi.included_capabilities.contains("tls"))
  assert_true(rep_napi.included_capabilities.contains("crypto"))

  // 2. Valid Mach-O 64-bit LE with _uv_default_loop -> export_policy = "full"
  let macho_uv = Bytes::from_array([
    b'\xCF', b'\xFA', b'\xED', b'\xFE', b'\x00',
    b'_', b'u', b'v', b'_', b'd', b'e', b'f', b'a', b'u', b'l', b't', b'_',
    b'l', b'o', b'o', b'p', b'\x00',
  ])
  let uv_hint = @analyze.scan_addon_hints(macho_uv)
  assert_eq(uv_hint.format, MachO)
  assert_true(uv_hint.conservative_full_required)
  assert_true(uv_hint.saw_non_napi_hint)
  assert_true(uv_hint.symbols.contains("uv_default_loop"))

  let rep_uv = @analyze.analyze_project(
    reg,
    [@analyze.VirtualFile::addon("native/legacy.node", uv_hint, Complete)],
    "legacy-app", "linux", "amd64", "libnode-static",
  ).unwrap()
  assert_eq(rep_uv.export_policy, "full")
  assert_true(rep_uv.non_napi_symbols.contains("uv_default_loop"))

  // 3. Empty, corrupt/unknown magic, valid ELF with 0 symbols, and overlong >128-byte _ZN4node token -> MUST fall back to "full" + "low"
  let empty_hint = @analyze.scan_addon_hints(Bytes::make(0, b'\x00'))
  assert_true(empty_hint.is_empty)
  assert_true(empty_hint.conservative_full_required)

  let corrupt_hint = @analyze.scan_addon_hints(
    Bytes::from_array([b'X', b'Y', b'Z', b'!', b'n', b'a', b'p', b'i', b'_', b'o', b'k']),
  )
  assert_eq(corrupt_hint.format, Unknown)
  assert_true(corrupt_hint.conservative_full_required)

  let empty_elf_hint = @analyze.scan_addon_hints(
    Bytes::from_array([b'\x7F', b'E', b'L', b'F', b'\x00', b'x', b'\x00']),
  )
  assert_eq(empty_elf_hint.format, Elf)
  assert_true(empty_elf_hint.symbols.is_empty())
  assert_true(empty_elf_hint.conservative_full_required)

  let long_arr : Array[Byte] = [
    b'\x7F', b'E', b'L', b'F', b'\x00',
    b'_', b'Z', b'N', b'4', b'n', b'o', b'd', b'e',
  ]
  for _k = 0; _k < 150; _k = _k + 1 {
    long_arr.push(b'A')
  }
  long_arr.push(b'\x00')
  let long_hint = @analyze.scan_addon_hints(Bytes::from_array(long_arr))
  assert_true(long_hint.had_overlong_token)
  assert_true(long_hint.conservative_full_required)

  for bad_hint in [empty_hint, corrupt_hint, empty_elf_hint, long_hint] {
    let r = @analyze.analyze_project(
      reg,
      [@analyze.VirtualFile::addon("native/bad.node", bad_hint, Complete)],
      "bad-addon", "linux", "amd64", "libnode-static",
    ).unwrap()
    assert_eq(r.export_policy, "full")
    assert_eq(r.confidence, "low")
  }
}

///|
/// Verify dynamic require lowers confidence and process.dlopen forces
/// conservative export_policy = "full" with confidence = "low".
test "analyze_project treats dynamic require and process.dlopen conservatively" {
  let reg = @capability.v26_15_0_registry()
  let files : Array[@analyze.VirtualFile] = [
    @analyze.VirtualFile::complete(
      "app.js",
      "function load(x) { return require(x); } process.dlopen(m, p);",
    ),
  ]
  let rep = @analyze.analyze_project(
    reg, files, "dyn-app", "linux", "amd64", "libnode-static",
  ).unwrap()
  assert_eq(rep.confidence, "low")
  assert_true(rep.uses_dlopen)
  assert_eq(rep.export_policy, "full")
  assert_eq(rep.dynamic_requires.length(), 1)
  assert_true(rep.warnings.length() >= 2)
}

///|
/// Verify truncated files, read errors, depth-limit hits, and empty directories
/// NEVER produce high confidence or auto-exclude optional capabilities (like zstd).
test "analyze_project refuses silent exclusion and high confidence on incomplete inputs" {
  let reg = @capability.v26_15_0_registry()

  // Truncated JS (simulating 8 MiB spaces before require('node:zlib').zstdCompress)
  let trunc_file : @analyze.VirtualFile = {
    path: "huge.js",
    source: "   ",
    is_native_addon: false,
    addon_undefined_symbols: [],
    read_status: Truncated(8388642L, 8388608),
    addon_hint: None,
  }
  let rep_trunc = @analyze.analyze_project(
    reg, [trunc_file], "huge-app", "linux", "amd64", "libnode-static",
  ).unwrap()
  assert_false(rep_trunc.is_complete)
  assert_eq(rep_trunc.confidence, "low")
  assert_eq(rep_trunc.excluded_capabilities, [])
  assert_true(rep_trunc.included_capabilities.contains("zstd"))
  assert_eq(rep_trunc.export_policy, "full")
  assert_true(rep_trunc.to_json_string().contains("\"TruncatedFile\""))

  // Depth limit exceeded
  let rep_depth = @analyze.analyze_project(
    reg,
    [@analyze.VirtualFile::complete("index.js", "console.log(1)")],
    "deep-app", "linux", "amd64", "libnode-static",
    incomplete_inputs=[
      {
        path: "a/b/c",
        kind: DepthLimitExceeded,
        detail: "depth_limit_exceeded",
      },
    ],
  ).unwrap()
  assert_false(rep_depth.is_complete)
  assert_eq(rep_depth.confidence, "low")
  assert_eq(rep_depth.excluded_capabilities, [])
  assert_eq(rep_depth.export_policy, "full")

  // Empty directory
  let rep_empty = @analyze.analyze_project(
    reg, [], "empty-app", "linux", "amd64", "libnode-static",
  ).unwrap()
  assert_false(rep_empty.is_complete)
  assert_eq(rep_empty.confidence, "low")
  assert_eq(rep_empty.excluded_capabilities, [])
  assert_eq(rep_empty.export_policy, "full")
  assert_true(rep_empty.to_json_string().contains("\"EmptyDirectory\""))

  // Read error
  let err_file : @analyze.VirtualFile = {
    path: "unreadable.js",
    source: "",
    is_native_addon: false,
    addon_undefined_symbols: [],
    read_status: ReadError("fopen_failed"),
    addon_hint: None,
  }
  let rep_err = @analyze.analyze_project(
    reg, [err_file], "err-app", "linux", "amd64", "libnode-static",
  ).unwrap()
  assert_false(rep_err.is_complete)
  assert_eq(rep_err.confidence, "low")
  assert_eq(rep_err.excluded_capabilities, [])
}

///|
/// Verify plan_from_toml self-verification failure returns Err rather than
/// continuing with only a warning.
test "analyze_project fails loudly when generated TOML fails plan_from_toml" {
  let reg = @capability.v26_15_0_registry()
  let files = [@analyze.VirtualFile::complete("index.js", "console.log(1)")]
  let res = @analyze.analyze_project(
    reg, files, "bad-os-app", "solaris", "amd64", "libnode-static",
  )
  assert_true(res is Err(_))
}
