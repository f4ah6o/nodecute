# nodecute

> **Cut Node.js. Keep it cute.**

An independent, reproducible Node.js runtime builder targeting pinned upstream Node.js with minimal patches, dependency-aware capability resolution, verified physical elimination, and **non-destructive per-module MoonBit replacement** inside `node` and `libnode` (`libnode.a` / `libnode.so.147`).

## Current Status

- **Pinned upstream**: Node.js **`v26.15.0`** ('Lithium', Active LTS) — commit `d818f1a89471e73fe9d139b743784b7a9d24224c` ([release notes](https://nodejs.org/en/blog/release/v26.15.0))
- **Core & CLI (`core/*`, `cmd/cute`)**:
  - Pure MoonBit, host-I/O-free `core/*` passing on both `--target native` and `--target js`.
  - **Capability Resolver (`core/resolver`)**: explicit + implicit cascade exclusions (e.g. excluding `crypto` cascades to `tls` and `http2`), shared configure flag contradiction detection across `http2`/`tls`/`crypto`/`intl`, and static `BuildPlan` consistency verification (`core/plan`).
  - **CLI (`cmd/cute`)**: exits non-zero and writes diagnostics strictly to `stderr` on error.
- **Non-Destructive `js2c` Override & Fail-Closed CI**:
  - `patches/v26.15.0/0004-js2c-override-file.patch` wires `--override-file` directly into `tools/js2c.cc` and `node.gyp` without touching upstream `lib/*.js`, verified by an automated **A→B→A reconfigure test** (`sha256sum` + `git diff lib/`).
  - CI checks (`ci.yml`, `p1-benchmark.yml`, `moonbit-runtime-verify.yml`) are fail-closed: missing/empty generated files, failing `grep`/`nm`, or unverifiable artifacts fail loudly instead of passing silently.
- **Runtime BuildPlan & MoonBit Runtime Verification**:
  - `scripts/verify_runtime_plan.cjs` + `.github/workflows/moonbit-runtime-verify.yml` build, boot, bootstrap, verify `BuildPlan.included_capabilities` vs `module.builtinModules` and binary provenance, and differentially test MoonBit-replaced `node` (`cute-moonbit-minimal`) and static `libnode.a` (`cute-moonbit-libnode` via `embedtest`) against stock Node.js `v26.15.0`, strictly distinguishing `PASS`, `FAIL`, `EXCLUDED`, and `SKIPPED`.

### Per-Module MoonBit Replacement in `node` & `libnode`

All replacement modules are written in Pure MoonBit, compiled via `moon build --target js --release`, bootstrap-isolated (no top-level `TextEncoder`/`TextDecoder`/`Buffer`/`URL`/`process` dependencies), and embedded non-destructively via `tools/js2c.cc --override-file`:

| Module ID | Upstream `libnode` Path | MoonBit Package | Key Parity & Performance Highlights |
| --- | --- | --- | --- |
| `diagnostics_channel` | `lib/diagnostics_channel.js` | `modules/diagnostics_channel` | `channel`/`subscribe`/`unsubscribe`/`hasSubscribers`, `TracingChannel` (`traceSync`, `tracePromise`, `traceCallback`), `BoundedChannel` parity |
| `path` | `lib/path.js` | `modules/path` | Full POSIX + Win32 + `matchesGlob` powered by a reproducibly generated Pure MoonBit compressed Unicode category table (`modules/path/unicode_category.mbt`, Unicode 17.0 / Node.js `v26.15.0` pinned, zero Intl/RegExp dependency) + `ERR_INVALID_ARG_TYPE` parity |
| `punycode` | `lib/punycode.js` | `modules/punycode` | RFC 3492 `encode`/`decode`/`toASCII`/`toUnicode`/`ucs2` parity |
| `querystring` | `lib/querystring.js` | `modules/querystring` | O(N) single-pass UTF-16 `parse_pairs`, surrogate-pair Unicode separators, `maxKeys` (including empty segments), WHATWG maximal-subpart UTF-8 fallback, `ERR_INVALID_URI` on lone surrogates |
| `string_decoder` | `lib/string_decoder.js` | `modules/string_decoder` | Direct port of upstream `src/string_decoder.cc` state machine operating directly on 7-byte `FixedArray[Byte]` / `Uint8Array` (zero Hex/JSON conversion overhead), exact `text`/`lastNeed`/`lastTotal`/`lastChar` and invalid UTF-8 boundary parity |

Declare replacements in any `cute.toml` profile (see [`profiles/cute-moonbit-libnode.toml`](profiles/cute-moonbit-libnode.toml) and [`profiles/cute-moonbit-minimal.toml`](profiles/cute-moonbit-minimal.toml)):

```toml
[modules]
replace = ["path", "punycode", "querystring", "string_decoder"]
```

## Measured Results vs. Unmeasured Items

To keep benchmark reporting strictly grounded, existing measured values, new measured values, and unmeasured items are separated explicitly below (full details in [`benchmarks/p1-report.md`](benchmarks/p1-report.md)).

### Existing Measured Values (P0 & P1, `linux-amd64`, Node.js `v26.15.0`)

Verified CI runs:
- P0 baseline: [`P0 PoC Benchmark & Physical Elimination` #49806964265](https://github.com/f4ah6o/nodecute/actions/runs/49806964265)
- P1 executable + `libnode`: [`P1 Benchmark & libnode Verification` #49906732379](https://github.com/f4ah6o/nodecute/actions/runs/49906732379) & [`#49927253604`](https://github.com/f4ah6o/nodecute/actions/runs/49927253604) (`Ubuntu 26.04.1 LTS`, `g++ 15.2.0`, `GNU ld 2.46`, `ninja 1.13.2`)

#### Standalone Executable (`node`, `linux-amd64`)

All figures are exact measured byte counts ([P0 JSON](benchmarks/p0-results-v26.15.0-linux-amd64.json), [P1 JSON](benchmarks/p1-results-v26.15.0-linux-amd64.json)).

| Metric | `upstream-full` | `upstream-minimal` | P0 `cute-minimal` (`--without-wasi`) | P1 `cute-p1-minimal` (`+js2c, -brotli, -zstd`) | `full -> P1` | `minimal -> P1` |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Unstripped ELF (`node`) | 158,645,800 B | 82,685,168 B | 82,246,416 B | **79,077,136 B** | -50.15% | -3,608,032 B (-4.36%) |
| Stripped ELF (`node`) | 133,671,256 B | 61,392,008 B | 61,047,944 B | **57,967,208 B** | -56.63% | -3,424,800 B (-5.58%) |
| `gzip -9` (`gzip 1.14`) | 50,124,537 B | 22,024,039 B | 21,932,551 B | **20,832,575 B** | -58.44% | -1,191,464 B (-5.41%) |
| `brotli -q 11` (`brotli 1.2.0`) | 33,524,214 B | 15,253,083 B | 15,192,498 B | **14,346,214 B** | -57.21% | -906,869 B (-5.95%) |
| `zstd -19` (`zstd v1.6.0`) | 36,369,878 B | 16,290,231 B | 16,226,019 B | **15,319,452 B** | -57.88% | -970,779 B (-5.96%) |
| Total dist (`stripped + ldd`) | 139,745,488 B | 67,466,240 B | 67,122,176 B | **64,041,440 B** | -54.17% | -3,424,800 B (-5.08%) |
| Peak RSS (`node -e ""`) | 51,616 KB | 44,528 KB | 44,232 KB | **44,028 KB** | -7,588 KB | -500 KB |

#### Embeddable Shared Library (`libnode.so.147`, `--shared`, `linux-amd64`)

| Metric | `upstream-minimal-libnode` | P1 `cute-p1-libnode` | Isolated P1 Delta |
| --- | ---: | ---: | ---: |
| Unstripped `libnode.so.147` | 103,120,208 B | **99,530,192 B** | -3,590,016 B (-3.48%) |
| Stripped `libnode.so.147` (`--strip-unneeded`) | 79,594,016 B | **76,186,144 B** | -3,407,872 B (-4.28%) |
| `gzip -9` | 26,785,603 B | **25,618,350 B** | -1,167,253 B (-4.36%) |
| `brotli -q 11` | 18,328,788 B | **17,440,359 B** | -888,429 B (-4.85%) |
| `zstd -19` | 19,663,287 B | **18,706,498 B** | -956,789 B (-4.87%) |
| `.text` / `.rodata` | 58.71 MB / 11.53 MB | **56.92 MB / 10.15 MB** | -1.80 MB / -1.38 MB (-11.95% `.rodata`) |
| Total dist (`stripped + ldd`) | 85,668,248 B | **82,260,376 B** | -3,407,872 B (-3.98%) |

#### Existing Physical Elimination & Compatibility Proof (P1)

- `out/Release/gen/node_javascript.cc` shrunk from `7,587,250 B` to `6,711,965 B` (**-11.54%**), with `0 / 8` disabled JS modules (`wasi`, `sqlite`, `ffi`, `inspector`, `crypto`, `tls`, `https`, `http2`) embedded.
- `0` compiled `.o` objects, `0` unstripped `nm -C` symbols, and `0` linker-map references for `node_wasi`, `uvwasi`, `brotli`, and `zstd` (vs `71` compiled objects and `754` unstripped symbols in `upstream-minimal-libnode`).
- `13 / 13` retained core suites `PASS`, `4 / 4` excluded suites (`wasi_api`, `wasi_esm`, `brotli_api`, `zstd_api`) verified `EXCLUDED` (`ERR_UNKNOWN_BUILTIN_MODULE`, `ERR_BROTLI_DISABLED`, `ERR_ZSTD_DISABLED`).

### New Measured Values (Post-P1)

- **MoonBit Replacement Differential & Non-Destructive Patch Verification**: Verified on GitHub Actions (`Node.js v26.15.0`, `ubuntu-24.04`) for all 5 MoonBit replacement modules (`diagnostics_channel`, `path`, `punycode`, `querystring`, `string_decoder`), including bootstrap isolation, lexical regex-literal `\p{...}` / `\P{...}` detection (`scripts/verify_moonbit_overrides.mjs` + `scripts/test_moonbit_overrides.mjs`), reproducible Unicode table checks (`scripts/generate_unicode_category_table.mjs --check`), and same-mode A→B→A non-destructive `js2c` override reconfiguration.
- **MoonBit-Replaced `node` & Static `libnode.a` SDK Verification**: Instrumented in `.github/workflows/moonbit-runtime-verify.yml` (`cute-moonbit-minimal` `--without-intl` executable + `cute-emoon-dsh` static `libnode.a` SDK with full `header_files` inventory, `build_provenance`, deterministic `sdk_content_sha256`, relocated independent empty external C++ consumer link/boot/N-API addon E2E/exit-0 test, separate `embedtest` 6-section differential verification, startup/RSS telemetry, and `integration-evidence.json` v1). Opt-in `macos-arm64` static SDK verification is gated behind `workflow_dispatch` (`include_macos: false` by default; reported as `NOT_RUN` unless explicitly dispatched).

### Unmeasured / Planned Items (Medium-Term & Long-Term Roadmap)

The following items are **not yet measured** and are tracked as explicit roadmap phases:

- **Medium-Term**:
  - BuildPlan-driven CLI subcommands (`cute build`, `cute build-modules`, `cute verify`, `cute report`)
  - `macos-arm64` full build & verification matrix alongside `linux-amd64`
  - Linkable static `libnode.a` SDK packaging (headers + archives + pkg-config / CMake)
  - LTO (`--enable-lto`) and dead-code stripping (`-ffunction-sections -fdata-sections -Wl,--gc-sections`) size, startup, and RSS measurements
  - `snapshot` / `code_cache` enabled vs. disabled startup & size comparison
  - Per-module size and microbenchmark performance deltas (`path`, `punycode`, `querystring`, `string_decoder`)
  - Shared Pure MoonBit implementation & differential test suite design with `node.mbt`
- **Long-Term**:
  - Application dependency static analysis & runtime trace collector
  - Automatic minimal `cute.toml` profile recommendation
  - Automated upstream Node.js release compatibility verification
  - Reproducible SDK distribution manifest (ABI version, build flags, upstream commit, artifact SHA-256 hashes)

## Quickstart

```bash
moon check
moon test --target native
moon test --target js

moon run --target native cmd/cute -- list
moon run --target native cmd/cute -- modules
moon run --target native cmd/cute -- inspect cute-moonbit-libnode
moon run --target native cmd/cute -- plan cute-moonbit-libnode
moon run --target native cmd/cute -- plan-toml "$(cat profiles/cute-moonbit-minimal.toml)"
moon run scripts/build_moonbit_modules.mbtx --target native -- --verify
moon run scripts/verify_runtime_plan_test.mbtx --target native
```

## Repository Layout

- `core/` — Pure MoonBit `cute.toml` parser, capability registry, MoonBit replacement registry (`core/replace`), dependency graph, implicit-cascade resolver (`core/resolver`), deterministic JSON Build Plan / Lockfile v1 planner + strict JSON parser & consistency verifier (`core/plan`), and R3 differential corpus & `integration-evidence.json` v1 verifier (`core/verify`)
- `modules/` — Pure MoonBit drop-in Node.js built-in module implementations (`modules/path`, `modules/punycode`, `modules/querystring`, `modules/string_decoder`) compiled via `moon build --target js --release`
- `scripts/` — Pure MoonBit module build & differential verification (`scripts/build_moonbit_modules.mbtx`) and runtime BuildPlan/provenance/differential verifier (`scripts/verify_runtime_plan.cjs`)
- `cmd/cute/` — `cute` CLI entrypoint (`list`, `modules`, `inspect`, `plan`, `plan-toml`) with strict non-zero exit + `stderr` diagnostics
- `upstream/v26.15.0/` — Machine-readable inventories, `bootstrap_audit.json`, `pin.json`, and P0 final report (`p0_findings.md`)
- `patches/v26.15.0/` — Minimal upstream selective-build & non-destructive module-replacement patch stack:
  - `0001-without-wasi.patch` — `--without-wasi`
  - `0002-js2c-exclude-file.patch` — `tools/js2c.cc --exclude-file` physical JS pruning
  - `0003-without-zstd-brotli.patch` — `--without-brotli` and `--without-zstd`
  - `0004-js2c-override-file.patch` — non-destructive `tools/js2c.cc --override-file` + `configure.py --js2c-override-file`
- `profiles/` — Declarative `cute.toml` profiles (`cute-moonbit-libnode.toml`, `cute-moonbit-minimal.toml`, `cute-emoon.toml`, `cute-p1-minimal.toml`, `cute-p1-libnode.toml`, plus P0 baselines)
- `benchmarks/` — Measured P0 & P1 benchmark JSON artifacts and reports (`p0-baseline.md`, `p1-report.md`)
- `.github/workflows/` — `ci.yml` (MoonBit + CLI + A→B→A non-destructive patch check), `p0-poc-benchmark.yml`, `p1-benchmark.yml` (fail-closed physical elimination), and `moonbit-runtime-verify.yml` (MoonBit-replaced `node` + static `libnode.a` build/boot/bootstrap/differential verification)
