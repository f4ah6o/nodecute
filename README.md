# nodecute

> **Cut Node.js. Keep it cute.**

A customizable, lightweight Node.js runtime builder. Bundlers tree-shake your application; `nodecute` tree-shakes Node.js itself — targeting upstream Node.js with minimal patches, dependency-aware resolution, and verified physical elimination.

## Current Status: Phase P0 Completion Gate Passed (`linux-amd64`)

- **Pinned upstream**: Node.js **`v26.15.0`** ('Lithium', Active LTS) — commit `d818f1a89471e73fe9d139b743784b7a9d24224c` ([release notes](https://nodejs.org/en/blog/release/v26.15.0))
- **Verified CI Benchmark Run**: [`P0 PoC Benchmark & Physical Elimination` #49806964265](https://github.com/f4ah6o/nodecute/actions/runs/49806964265) (`ubuntu-latest`, `Ubuntu 26.04.1 LTS`, `g++ 15.2.0`, `GNU ld 2.46`, `ninja 1.13.2`)

### Measured Binary Sizes (`linux-amd64`, Exact Bytes)

All figures below are real measured values from CI run `#49806964265` ([machine-readable JSON](benchmarks/p0-results-v26.15.0-linux-amd64.json)). The sole difference between `upstream-minimal` and `cute-minimal` is `--without-wasi` (`patches/v26.15.0/0001-without-wasi.patch`).

| Metric | `upstream-full` | `upstream-minimal` | `cute-minimal` | `full → cute` | Isolated `minimal → cute` |
| --- | ---: | ---: | ---: | ---: | ---: |
| Unstripped ELF (`node`) | 158,645,800 B | 82,685,168 B | 82,246,416 B | -48.16% | -438,752 B (-0.53%) |
| Stripped ELF (`--strip-unneeded`) | 133,671,256 B | 61,392,008 B | 61,047,944 B | -54.33% | -344,064 B (-0.56%) |
| `gzip -9` (`gzip 1.14`) | 50,124,537 B | 22,024,039 B | 21,932,551 B | -56.24% | -91,488 B (-0.42%) |
| `brotli -q 11` (`brotli 1.2.0`) | 33,524,214 B | 15,253,083 B | 15,192,498 B | -54.68% | -60,585 B (-0.40%) |
| `zstd -19` (`zstd v1.6.0`) | 36,369,878 B | 16,290,231 B | 16,226,019 B | -55.39% | -64,212 B (-0.39%) |
| Total dist (`stripped + ldd`) | 139,745,488 B | 67,466,240 B | 67,122,176 B | -51.97% | -344,064 B (-0.51%) |
| Peak RSS (`node -e ""`) | 51,616 KB | 44,528 KB | 44,232 KB | -7,384 KB | -296 KB |
| `libnode` (`--shared`) | unverified | unverified | unverified | — | Deferred to P1 |

### Key P0 Verification Highlights

- **Physical Elimination (7/7 verified on `cute-minimal`)**: `0` WASI entries in `out/Release/gen/node_javascript.cc`, `0` compiled `node_wasi`/`uvwasi` objects, `0` linker-map references (vs `1,339` in `upstream-minimal`), `0` unstripped `nm`/`readelf` WASI symbols (vs `1,488`/`661`), `0` stripped `strings` hits, `process.versions.uvwasi` absent, `wasi` absent from `module.builtinModules`, and both `require('node:wasi')` and `import('node:wasi')` throwing `ERR_UNKNOWN_BUILTIN_MODULE`.
- **Behavioral Compatibility (12/12 PASS)**: `bootstrap`, `commonjs`, `esm`, `buffer`, `filesystem`, `event_loop`, `timers`, `streams`, `networking`, `worker_threads`, `child_process`, and `process_lifecycle` all pass identically against `upstream-minimal`.
- **Bootstrap Dependency Audit (`upstream/v26.15.0/bootstrap_audit.json`)**: Naive static reachability from `lib/internal/bootstrap/` covers `284` JS modules (`65` C++ bindings), but strict top-level unconditional dependencies drop to **`94` JS modules (-66.9%)** and **`33` C++ bindings**, proving `32` bindings (including `http2`, `zlib`, `cares_wrap`, `report`, `crypto`, `inspector`) are lazy/conditional only.
- **Pure MoonBit Core & CLI**: `core/capability`, `core/graph`, `core/resolver`, `core/plan`, and `cmd/cute` compile and pass all tests on both `--target native` and `--target js`.

## Quickstart

```bash
moon check
moon test --target native
moon test --target js

moon run --target native cmd/cute -- list
moon run --target native cmd/cute -- inspect cute-minimal
moon run --target native cmd/cute -- plan cute-minimal
```

## Repository Layout

- `core/` — Pure MoonBit capability registry, dependency graph, resolver, and build planner (`native` + `js`)
- `cmd/cute/` — `cute` CLI entrypoint
- `upstream/v26.15.0/` — Machine-readable inventories, `bootstrap_audit.json`, `pin.json`, and P0 final report (`p0_findings.md`)
- `patches/v26.15.0/` — Minimal upstream selective-build patches (`0001-without-wasi.patch`, 9 files, +83/-9 lines)
- `profiles/` — Declarative profile templates (`upstream-full`, `upstream-minimal`, `cute-minimal`, `cute-desktop`, `cute-cli`)
- `benchmarks/` — Measured P0 benchmark results (`p0-results-v26.15.0-linux-amd64.json`, `p0-baseline.md`) and CI workflow (`.github/workflows/p0-poc-benchmark.yml`)
