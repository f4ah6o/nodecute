# nodecute

> **Cut Node.js. Keep it cute.**

A customizable, lightweight Node.js runtime builder. Bundlers tree-shake your application; `nodecute` tree-shakes Node.js itself — targeting upstream Node.js with minimal patches, dependency-aware resolution, and verified physical elimination.

## Current Status: Phase P0 Complete

Pinned upstream baseline: **Node.js `v26.15.0`** (`d818f1a89471e73fe9d139b743784b7a9d24224c`).

### Verified P0 Findings (`upstream/v26.15.0/`)

- **433** JS builtins (`74` public, `359` internal; 5.97 MB source); **286 / 433** modules and **65 / 73** C++ internal bindings are transitively reachable from `lib/internal/bootstrap/`.
- **Upstream `js2c` gap**: `configure.py` runs `SearchFiles('lib', 'js')` unconditionally, so upstream `--without-sqlite` / `--without-ffi` / `--without-ssl` still embed disabled JS modules in `node_javascript.cc` and only hide them at runtime in `src/node_builtins.cc`.
- **PoC physical elimination (`patches/v26.15.0/0001-without-wasi.patch`)**: Minimal 8-file patch (+58/-9 lines) adding `--without-wasi`, verified via `./configure.py` + GYP generation to physically omit `lib/wasi.js` (`node_js2c`), `src/node_wasi.{cc,h}` (`libnode`), and `deps/uvwasi` (`libnode` / `node`).
- **Pure MoonBit core (`core/capability`, `core/graph`, `core/resolver`, `core/plan`) + `cute` CLI**: Compiles and passes all tests on both `--target native` and `--target js`.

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

- `core/` — Pure MoonBit capability registry, dependency graph, resolver, and build planner (shared between `native` and `js` targets)
- `cmd/cute/` — `cute` CLI entrypoint
- `upstream/v26.15.0/` — Machine-readable inventories (`builtins_inventory.json`, `bindings_inventory.json`, `deps_inventory.json`, `configure_options.json`, `pin.json`, `p0_findings.md`)
- `patches/v26.15.0/` — Minimal upstream selective-build patches (`0001-without-wasi.patch`)
- `profiles/` — Declarative profile templates (`upstream-full`, `upstream-minimal`, `cute-minimal`, `cute-desktop`, `cute-cli`)
- `benchmarks/` — Baseline comparison specification and CI measurement workflow (`.github/workflows/p0-poc-benchmark.yml`)
