# nodecute — Phase P1 Measured Report & Verification Status (`linux-amd64`, Node.js `v26.15.0`)

## 1. Scope & Patch Stack

Phase P1 extends the verified P0 `--without-wasi` baseline on pinned upstream Node.js **`v26.15.0`** (`d818f1a89471e73fe9d139b743784b7a9d24224c`) with:

1. **Pure MoonBit `cute.toml`, Resolver & Lockfile v1 (`core/profile`, `core/resolver`, `core/plan`, `cmd/cute`)**: Zero-dependency TOML parser, capability registry with `brotli`/`zstd` and `js2c_excludes` metadata, implicit cascade exclusion (`crypto` → `tls` → `http2`) with shared configure flag contradiction detection, static `BuildPlan` consistency verification, deterministic JSON Build Plan / Lockfile v1 (`executable`, `libnode`, `libnode-static`), and non-zero exit / `stderr` CLI diagnostics.
2. **`js2c` Physical Module Pruning (`patches/v26.15.0/0002-js2c-exclude-file.patch`)**: Adds `--exclude-file <path>` with directory-prefix matching to `tools/js2c.cc`, wired through `configure.py` and `node.gyp` (`node_js2c_excludes.txt`) so disabled JS modules (`wasi`, `sqlite`, `ffi`, `inspector`, `crypto`, `tls`, `https`, `http2`, etc.) are physically omitted from `out/Release/gen/node_javascript.cc`.
3. **Selective Codec Stripping (`patches/v26.15.0/0003-without-zstd-brotli.patch`)**: Adds `--without-brotli` and `--without-zstd`, physically removing `deps/brotli` and `deps/zstd` from compilation and linking, guarding `src/node_zlib.cc` and `src/node_metadata.{h,cc}`, while keeping core `zlib` (`gzip`/`deflate`) intact and throwing `ERR_BROTLI_DISABLED` / `ERR_ZSTD_DISABLED` for excluded codecs.
4. **Non-Destructive `js2c` Module Override (`patches/v26.15.0/0004-js2c-override-file.patch`)**: Adds `--override-file <path>` directly in `tools/js2c.cc` (`AddModule`) and `node.gyp` (`node_use_js2c_override` + `node_js2c_override_sources`) so MoonBit-compiled replacements (`path`, `punycode`, `querystring`, `string_decoder`) are embedded without mutating upstream `lib/*.js`, verified by an A→B→A reconfigure check in `.github/workflows/ci.yml`.
5. **Fail-Closed Verification & MoonBit Runtime CI (`.github/workflows/p1-benchmark.yml`, `.github/workflows/moonbit-runtime-verify.yml`)**: End-to-end `linux-amd64` build, byte measurement, multi-layer physical elimination audit, BuildPlan-vs-runtime consistency check (`scripts/verify_runtime_plan.cjs`), and differential compatibility matrix (`PASS`/`FAIL`/`EXCLUDED`/`SKIPPED`).

## 2. Build Environment & CI References

- **OS / Arch**: `Ubuntu 26.04.1 LTS` (`linux-amd64`, GitHub-hosted `ubuntu-latest`)
- **Toolchain**: `g++ (Ubuntu 15.2.0-16ubuntu1) 15.2.0`, `GNU ld (GNU Binutils for Ubuntu) 2.46`, `ninja 1.13.2`
- **Compressors**: `gzip 1.14 (-9)`, `brotli 1.2.0 (-q 11)`, `zstd v1.6.0 (-19)`
- **Existing Verified CI Runs (P0 & P1 Baseline)**:
  - P0 baseline: [`#49806964265`](https://github.com/f4ah6o/nodecute/actions/runs/49806964265)
  - P1 `cute-p1-minimal`: [`#49906732379` / job `153808458365`](https://github.com/f4ah6o/nodecute/actions/runs/49906732379/job/153808458365)
  - P1 `upstream-minimal-libnode`: [`#49906732379` / job `153808458087`](https://github.com/f4ah6o/nodecute/actions/runs/49906732379/job/153808458087)
  - P1 `cute-p1-libnode`: [`#49927253604` / job `153881224695`](https://github.com/f4ah6o/nodecute/actions/runs/49927253604/job/153881224695)
- **Machine-Readable Data**: [`benchmarks/p1-results-v26.15.0-linux-amd64.json`](p1-results-v26.15.0-linux-amd64.json)

## 3. Existing Measured Size Results (Exact Bytes, P0 & P1)

### 3.1 Standalone Executable (`node`)

| Metric | P0 `upstream-full` | P0 `upstream-minimal` | P0 `cute-minimal` | P1 `cute-p1-minimal` | `full -> P1` | `upstream-minimal -> P1` | `P0 cute -> P1` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Unstripped ELF (`node`) | 158,645,800 B | 82,685,168 B | 82,246,416 B | **79,077,136 B** | -50.15% | -3,608,032 B (-4.36%) | -3,169,280 B (-3.85%) |
| Stripped ELF (`node`) | 133,671,256 B | 61,392,008 B | 61,047,944 B | **57,967,208 B** | -56.63% | -3,424,800 B (-5.58%) | -3,080,736 B (-5.05%) |
| `gzip -9` | 50,124,537 B | 22,024,039 B | 21,932,551 B | **20,832,575 B** | -58.44% | -1,191,464 B (-5.41%) | -1,099,976 B (-5.02%) |
| `brotli -q 11` | 33,524,214 B | 15,253,083 B | 15,192,498 B | **14,346,214 B** | -57.21% | -906,869 B (-5.95%) | -846,284 B (-5.57%) |
| `zstd -19` | 36,369,878 B | 16,290,231 B | 16,226,019 B | **15,319,452 B** | -57.88% | -970,779 B (-5.96%) | -906,567 B (-5.59%) |
| Total dist (`stripped + ldd`) | 139,745,488 B | 67,466,240 B | 67,122,176 B | **64,041,440 B** | -54.17% | -3,424,800 B (-5.08%) | -3,080,736 B (-4.59%) |
| Cold startup median | 20.25 ms | 55.81 ms | — | **49.94 ms** | — | -5.87 ms | — |
| Peak RSS (`node -e ""`) | 51,616 KB | 44,528 KB | 44,232 KB | **44,028 KB** | -7,588 KB | -500 KB | -204 KB |

### 3.2 Embeddable Shared Library (`--shared`, `libnode.so.147`)

| Metric | `upstream-minimal-libnode` | `cute-p1-libnode` | Isolated P1 Delta |
| --- | ---: | ---: | ---: |
| Unstripped `libnode.so.147` | 103,120,208 B | **99,530,192 B** | -3,590,016 B (-3.48%) |
| Stripped `libnode.so.147` (`--strip-unneeded`) | 79,594,016 B | **76,186,144 B** | -3,407,872 B (-4.28%) |
| `gzip -9` | 26,785,603 B | **25,618,350 B** | -1,167,253 B (-4.36%) |
| `brotli -q 11` | 18,328,788 B | **17,440,359 B** | -888,429 B (-4.85%) |
| `zstd -19` | 19,663,287 B | **18,706,498 B** | -956,789 B (-4.87%) |
| Total dist (`stripped + ldd 6,074,232 B`) | 85,668,248 B | **82,260,376 B** | -3,407,872 B (-3.98%) |
| `.text` section | 58,713,840 B | **56,916,080 B** | -1,797,760 B (-3.06%) |
| `.rodata` section | 11,530,688 B | **10,152,800 B** | -1,377,888 B (-11.95%) |
| `.eh_frame` section | 3,589,152 B | **3,532,816 B** | -56,336 B (-1.57%) |
| Thin `node` launcher (`stripped`) | 14,464 B | **14,464 B** | 0 B |
| Peak RSS (`node -e ""`) | 44,940 KB | **44,476 KB** | -464 KB |

## 4. Physical Elimination Verification (Existing P1 Measured)

| Layer / Check | `upstream-minimal-libnode` | `cute-p1-minimal` | `cute-p1-libnode` |
| --- | ---: | ---: | ---: |
| `out/Release/gen/node_javascript.cc` size | 7,587,250 B | **6,711,965 B (-11.54%)** | **6,711,968 B (-11.54%)** |
| Hidden JS modules in `node_javascript.cc` (`wasi`, `sqlite`, `ffi`, `inspector`, `crypto`, `tls`, `https`, `http2`) | 8 / 8 present | **0 / 8 present** | **0 / 8 present** |
| Compiled `.o` files (`node_wasi` / `uvwasi` / `brotli` / `zstd`) | 1 / 9 / 35 / 26 | **0 / 0 / 0 / 0** | **0 / 0 / 0 / 0** |
| Unstripped `nm -C` symbols (`wasi` / `brotli` / `zstd`) | 569 / 176 / 9 | **0 / 0 / 0** | **0 / 0 / 0** |
| Linker map references (`uvwasi` / `brotli` / `zstd`) | 2 / 2 / 2 | **0 / 0 / 0** | **0 / 0 / 0** |
| `process.versions.{uvwasi,brotli,zstd}` | `true / true / true` | **`false / false / false`** | **`false / false / false`** |
| `process.versions.zlib` | `true` | **`true`** | **`true`** |
| `module.builtinModules.length` (`wasi` present) | `65` (`true`) | **`56` (`false`)** | **`56` (`false`)** |

## 5. Differential Compatibility Matrix (Existing P1 Measured — 17 Cases)

| Category | `upstream-minimal-libnode` | `cute-p1-minimal` | `cute-p1-libnode` |
| --- | --- | --- | --- |
| Core retained (13 cases: `bootstrap`, `commonjs`, `esm`, `buffer`, `filesystem`, `event_loop`, `timers`, `streams`, `networking`, `worker_threads`, `child_process`, `process_lifecycle`, `zlib_gzip_deflate`) | 13 / 13 `PASS` | **13 / 13 `PASS`** | **13 / 13 `PASS`** |
| `wasi_api` (`require('node:wasi')`) | `PASS` | **`EXCLUDED`** (`ERR_UNKNOWN_BUILTIN_MODULE`) | **`EXCLUDED`** (`ERR_UNKNOWN_BUILTIN_MODULE`) |
| `wasi_esm` (`import('node:wasi')`) | `PASS` | **`EXCLUDED`** (`ERR_UNKNOWN_BUILTIN_MODULE`) | **`EXCLUDED`** (`ERR_UNKNOWN_BUILTIN_MODULE`) |
| `brotli_api` (`zlib.brotliCompressSync`) | `PASS` | **`EXCLUDED`** (`ERR_BROTLI_DISABLED`) | **`EXCLUDED`** (`ERR_BROTLI_DISABLED`) |
| `zstd_api` (`zlib.zstdCompressSync`) | `PASS` | **`EXCLUDED`** (`ERR_ZSTD_DISABLED`) | **`EXCLUDED`** (`ERR_ZSTD_DISABLED`) |

## 6. New & Unmeasured Benchmarks (Explicit Tracking)

| Item | Status | Notes |
| --- | --- | --- |
| Non-destructive `js2c --override-file` + A→B→A reconfigure (`ci.yml`) | **VERIFIED (`PASS`)** | Verified via `sha256sum` + `git diff lib/` + `out/Release/obj/node_base.ninja` |
| 4 MoonBit replacement modules (`path`, `punycode`, `querystring`, `string_decoder`) differential vs `Node.js v26.15.0` | **VERIFIED (`PASS`)** | Bootstrap-isolated VM load + full differential assertions in `ci.yml` |
| MoonBit-replaced `node` (`cute-moonbit-minimal`) & static `libnode.a` (`cute-moonbit-libnode` + `embedtest`) real build, boot, BuildPlan consistency & differential verification | **INSTRUMENTED (PENDING FIRST PUBLISHED ARTIFACT)** | Workflow `.github/workflows/moonbit-runtime-verify.yml` + `scripts/verify_runtime_plan.cjs` |
| `macos-arm64` binary sizes, startup, and RSS | **UNMEASURED** | Planned medium-term milestone |
| LTO + `-ffunction-sections`/`--gc-sections` size, startup, and RSS delta | **UNMEASURED** | Planned medium-term milestone |
| `snapshot` / `code_cache` on vs. off startup & size comparison | **UNMEASURED** | Planned medium-term milestone |
| Per-module MoonBit replacement size & microbenchmark performance delta | **UNMEASURED** | Planned medium-term milestone |
