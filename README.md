# nodecute

> **Cut Node.js. Keep it cute.**

A customizable, lightweight Node.js runtime builder. Bundlers tree-shake your application; `nodecute` tree-shakes Node.js itself — targeting upstream Node.js with minimal patches, dependency-aware resolution, verified physical elimination, and **per-module MoonBit replacement** inside `libnode`.

## Current Status: Phase P1 Complete + Per-Module MoonBit `libnode` Replacement (`linux-amd64`, Executable + `libnode`)

- **Pinned upstream**: Node.js **`v26.15.0`** ('Lithium', Active LTS) — commit `d818f1a89471e73fe9d139b743784b7a9d24224c` ([release notes](https://nodejs.org/en/blog/release/v26.15.0))
- **Verified CI Runs**:
  - P0 baseline: [`P0 PoC Benchmark & Physical Elimination` #49806964265](https://github.com/f4ah6o/nodecute/actions/runs/49806964265)
  - P1 executable + `libnode`: [`P1 Benchmark & libnode Verification` #49906732379](https://github.com/f4ah6o/nodecute/actions/runs/49906732379) & [`#49927253604`](https://github.com/f4ah6o/nodecute/actions/runs/49927253604) (`Ubuntu 26.04.1 LTS`, `g++ 15.2.0`, `GNU ld 2.46`, `ninja 1.13.2`)

### Per-Module MoonBit Replacement in `libnode`

`nodecute` supports selectively replacing upstream Node.js built-in modules inside `libnode` (`libnode.a` / `libnode.so.147` / `node`) on a per-module basis with Pure MoonBit implementations compiled via `moon build --target js --release` and embedded via `js2c` (`patches/v26.15.0/0004-js2c-override-file.patch`):

| Module ID | Upstream `libnode` Path | MoonBit Package | Verification |
| --- | --- | --- | --- |
| `punycode` | `lib/punycode.js` | `modules/punycode` | Unit tests (`native` + `js`) & differential vs `node:punycode` |
| `querystring` | `lib/querystring.js` | `modules/querystring` | Unit tests (`native` + `js`) & differential vs `node:querystring` |
| `path` | `lib/path.js` | `modules/path` | Unit tests (`native` + `js`) & differential vs `node:path` |
| `string_decoder` | `lib/string_decoder.js` | `modules/string_decoder` | Unit tests (`native` + `js`) & differential vs `node:string_decoder` |

Declare replacements in any `cute.toml` profile (see [`profiles/cute-moonbit-libnode.toml`](profiles/cute-moonbit-libnode.toml)):

```toml
[modules]
replace = ["path", "punycode", "querystring", "string_decoder"]
```

```bash
# List verified MoonBit replacement modules
moon run --target native cmd/cute -- modules

# Emit JSON Build Plan with moonbit_replacements and 0004-js2c-override-file.patch
moon run --target native cmd/cute -- plan cute-moonbit-libnode

# Compile MoonBit modules to drop-in lib/*.js, generate js2c_overrides.txt, and differentially verify
moon run scripts/build_moonbit_modules.mbtx --target native -- --verify
```

### Measured Binary Sizes — Standalone Executable (`node`, `linux-amd64`)

All figures are exact measured byte counts ([P0 JSON](benchmarks/p0-results-v26.15.0-linux-amd64.json), [P1 JSON](benchmarks/p1-results-v26.15.0-linux-amd64.json), [P1 Report](benchmarks/p1-report.md)).

| Metric | `upstream-full` | `upstream-minimal` | P0 `cute-minimal` (`--without-wasi`) | P1 `cute-p1-minimal` (`+js2c, -brotli, -zstd`) | `full -> P1` | `minimal -> P1` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Unstripped ELF (`node`) | 158,645,800 B | 82,685,168 B | 82,246,416 B | **79,077,136 B** | -50.15% | -3,608,032 B (-4.36%) |
| Stripped ELF (`node`) | 133,671,256 B | 61,392,008 B | 61,047,944 B | **57,967,208 B** | -56.63% | -3,424,800 B (-5.58%) |
| `gzip -9` (`gzip 1.14`) | 50,124,537 B | 22,024,039 B | 21,932,551 B | **20,832,575 B** | -58.44% | -1,191,464 B (-5.41%) |
| `brotli -q 11` (`brotli 1.2.0`) | 33,524,214 B | 15,253,083 B | 15,192,498 B | **14,346,214 B** | -57.21% | -906,869 B (-5.95%) |
| `zstd -19` (`zstd v1.6.0`) | 36,369,878 B | 16,290,231 B | 16,226,019 B | **15,319,452 B** | -57.88% | -970,779 B (-5.96%) |
| Total dist (`stripped + ldd`) | 139,745,488 B | 67,466,240 B | 67,122,176 B | **64,041,440 B** | -54.17% | -3,424,800 B (-5.08%) |
| Peak RSS (`node -e ""`) | 51,616 KB | 44,528 KB | 44,232 KB | **44,028 KB** | -7,588 KB | -500 KB |

### Measured Binary Sizes — Embeddable `libnode.so.147` (`--shared`, `linux-amd64`)

| Metric | `upstream-minimal-libnode` | P1 `cute-p1-libnode` | Isolated P1 Delta |
| --- | ---: | ---: | ---: |
| Unstripped `libnode.so.147` | 103,120,208 B | **99,530,192 B** | -3,590,016 B (-3.48%) |
| Stripped `libnode.so.147` (`--strip-unneeded`) | 79,594,016 B | **76,186,144 B** | -3,407,872 B (-4.28%) |
| `gzip -9` | 26,785,603 B | **25,618,350 B** | -1,167,253 B (-4.36%) |
| `brotli -q 11` | 18,328,788 B | **17,440,359 B** | -888,429 B (-4.85%) |
| `zstd -19` | 19,663,287 B | **18,706,498 B** | -956,789 B (-4.87%) |
| `.text` / `.rodata` | 58.71 MB / 11.53 MB | **56.92 MB / 10.15 MB** | -1.80 MB / -1.38 MB (-11.95% `.rodata`) |
| Total dist (`stripped + ldd`) | 85,668,248 B | **82,260,376 B** | -3,407,872 B (-3.98%) |

### Key Verification Highlights

- **Multi-Layer Physical Elimination (Verified on both `node` and `libnode.so.147`)**:
  - `js2c` `out/Release/gen/node_javascript.cc` shrunk from `7,587,250 B` to `6,711,965 B` (**-11.54%**), with `0 / 8` disabled JS modules (`wasi`, `sqlite`, `ffi`, `inspector`, `crypto`, `tls`, `https`, `http2`) embedded.
  - `0` compiled `.o` objects, `0` unstripped `nm -C` symbols, and `0` linker-map references for `node_wasi`, `uvwasi`, `brotli`, and `zstd` (vs `71` compiled objects and `754` unstripped symbols in `upstream-minimal-libnode`).
  - `process.versions.{uvwasi,brotli,zstd}` absent while `process.versions.zlib` remains active; `module.builtinModules.length` drops from `65` to `56`.
- **Differential Compatibility (17/17 Verified)**: All `13` retained core suites (including `zlib` `gzip`/`deflate`, `worker_threads`, `child_process`, `esm`, `networking`, `streams`) pass identically, while excluded APIs throw explicit errors (`ERR_UNKNOWN_BUILTIN_MODULE`, `ERR_BROTLI_DISABLED`, `ERR_ZSTD_DISABLED`).
- **Pure MoonBit Core, Replacement Modules & CLI**: `core/*`, `modules/*`, and `cmd/cute` compile with zero warnings and pass all tests on both `--target native` and `--target js`.

## Quickstart

```bash
moon check
moon test --target native
moon test --target js

moon run --target native cmd/cute -- list
moon run --target native cmd/cute -- modules
moon run --target native cmd/cute -- inspect cute-moonbit-libnode
moon run --target native cmd/cute -- plan cute-moonbit-libnode
moon run --target native cmd/cute -- plan-toml "$(cat profiles/cute-moonbit-libnode.toml)"
moon run scripts/build_moonbit_modules.mbtx --target native -- --verify
```

## Repository Layout

- `core/` — Pure MoonBit `cute.toml` parser, capability registry, MoonBit module replacement registry (`core/replace`), dependency graph, resolver, and deterministic JSON Build Plan / Lockfile v1 planner (`native` + `js`)
- `modules/` — Pure MoonBit drop-in Node.js built-in module implementations (`modules/punycode`, `modules/querystring`, `modules/path`, `modules/string_decoder`) compiled via `moon build --target js --release`
- `scripts/` — Pure MoonBit build & differential verification tooling (`scripts/build_moonbit_modules.mbtx`)
- `cmd/cute/` — `cute` CLI entrypoint (`list`, `modules`, `inspect`, `plan`, `plan-toml`)
- `upstream/v26.15.0/` — Machine-readable inventories, `bootstrap_audit.json`, `pin.json`, and P0 final report (`p0_findings.md`)
- `patches/v26.15.0/` — Minimal upstream selective-build & module-replacement patch stack:
  - `0001-without-wasi.patch` — `--without-wasi`
  - `0002-js2c-exclude-file.patch` — `tools/js2c.cc --exclude-file` physical JS pruning
  - `0003-without-zstd-brotli.patch` — `--without-brotli` and `--without-zstd`
  - `0004-js2c-override-file.patch` — `configure.py --js2c-override-file` per-module MoonBit replacement in `libnode`
- `profiles/` — Declarative `cute.toml` profiles (`cute-moonbit-libnode.toml`, `cute-emoon.toml`, `cute-p1-minimal.toml`, `cute-p1-libnode.toml`, plus P0 baselines)
- `benchmarks/` — Measured P0 & P1 benchmark JSON artifacts, reports (`p0-baseline.md`, `p1-report.md`), and CI workflows (`.github/workflows/p0-poc-benchmark.yml`, `.github/workflows/p1-benchmark.yml`)
