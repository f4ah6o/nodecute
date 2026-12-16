# P0 Final Report — Node.js `v26.15.0` Investigation & Completion Gate

## 1. Verified Upstream Pin

| Field | Verified Value |
| --- | --- |
| Repository | `https://github.com/nodejs/node` |
| Tag / Codename | `v26.15.0` ('Lithium') |
| Commit SHA | `d818f1a89471e73fe9d139b743784b7a9d24224c` |
| LTS Channel | **Active LTS** (Initial release `2026-05-05`, Active LTS `2026-10-28`, `v26.15.0` security release `2026-12-09`, EOL `2029-04-30`) |
| Official Release URL | `https://nodejs.org/en/blog/release/v26.15.0` |
| Target Baseline | `linux-amd64` (`Ubuntu 26.04.1 LTS`, `g++ 15.2.0`, `GNU ld 2.46`, `ninja 1.13.2`) |

## 2. Structural & Empirical Findings

1. **JS Builtins (`lib/**/*.js`) & the `js2c` Directory-Walk Discovery**:
   - **433** total JS builtin files (`74` public, `359` internal; `5,966,711` bytes source).
   - **Two-layer upstream embedding gap (empirically verified in P0 CI)**:
     1. `configure.py` populates `node_library_files = SearchFiles('lib', 'js')` unconditionally, so upstream `--without-sqlite`, `--without-ffi`, `--without-ssl`, and `--without-inspector` only hide modules at runtime in `src/node_builtins.cc` while still embedding their JS sources.
     2. Even when `configure.py` filters `node_library_files`, `node.gyp`'s `node_js2c` action invokes `tools/js2c.cc` with the raw directory argument `'lib'`, causing `js2c` to walk `lib/` on disk and re-embed filtered files into `out/Release/gen/node_javascript.cc`.
   - **Resolution**: Adding `--exclude <path>` to `tools/js2c.cc` and passing `--exclude lib/wasi.js` from `node.gyp` when `node_use_wasi=="false"` physically eliminated `lib/wasi.js` from `node_javascript.cc`, `module.builtinModules`, and the final binary's `.rodata` section (confirmed via `strings` = 0 hits and an additional `-4,864` B `.rodata` reduction).

2. **C++ Internal Bindings & External Libraries (`deps/`)**:
   - **73** total internal bindings (`63` unconditional in `NODE_BUILTIN_STANDARD_BINDINGS`, `10` macro-guarded).
   - **32** directories under `deps/`. Existing upstream `--without-*` flags cover `openssl`, `icu-small`, `inspector_protocol`, `sqlite`, `libffi`, `amaro`, `LIEF`, `npm`, `postject` (`--disable-single-executable-application`), snapshot, and code cache.
   - `uvwasi`, `nghttp2`, `zstd`, `brotli`, `cares`, and `zlib` have no upstream `--without-*` flag.

3. **Bootstrap Dependency Inventory Audit (`upstream/v26.15.0/bootstrap_audit.json`)**:
   - Auditing static `require()` calls by syntactic context (top-level unconditional vs conditional `if`/ternary vs lazy function-body vs `process.platform` vs snapshot-only vs dynamic) showed that naive static reachability **severely overestimates** true startup requirements:

| Closure Definition | JS Modules | JS Source Bytes | C++ Bindings |
| --- | ---: | ---: | ---: |
| All static edges from `lib/internal/bootstrap/` | 284 (286 w/ aliases) | 4,078,586 B | 65 / 73 |
| Excluding `lazy_function` & `snapshot_only` | 95 | 1,815,248 B | 34 / 73 |
| Strict top-level `unconditional` only | **94** (-66.9%) | **1,813,603 B** (-55.5%) | **33 / 73** |

   - Edge context breakdown inside the static closure: `unconditional: 1,738`, `lazy_function: 472`, `snapshot_only: 13`, `conditional: 9`, `platform_specific: 6`.
   - **32 C++ bindings** are referenced only lazily or conditionally from bootstrap (not top-level unconditional), including `http2`, `http_parser`, `cares_wrap`, `zlib`, `tcp_wrap`, `udp_wrap`, `pipe_wrap`, `process_wrap`, `spawn_sync`, `report`, `sea`, `crypto`, `tls_wrap`, `inspector`, `profiler`, `icu`, `webstorage`, `mksnapshot`, `v8`, and `tty_wrap`.
   - **Implication for P1/P2**: High-impact targets such as `http2` (`nghttp2`), `compression` (`zlib`/`brotli`/`zstd`), `dns` (`c-ares`), and `diagnostics`/`report` are **physically removable** once lazy-loading boundaries are guarded, without rewriting Node.js bootstrap.

## 3. P0 PoC Verification Summary (`--without-wasi`)

- **Patch**: `patches/v26.15.0/0001-without-wasi.patch` (9 files, +83 / -9 lines).
- **CI Reference**: [Run #49806964265](https://github.com/f4ah6o/nodecute/actions/runs/49806964265) — all 3 profiles (`upstream-full`, `upstream-minimal`, `cute-minimal`) built and passed on `ubuntu-latest` (`linux-amd64`).
- **Physical Elimination**: Confirmed **0** `lib/wasi.js` entries in `node_javascript.cc`, **0** `node_wasi` / `uvwasi` object files, **0** linker-map references (down from `1,339`), **0** unstripped `nm`/`readelf` WASI symbols (down from `1,488` / `661`), **0** stripped `strings` hits, `process.versions.uvwasi` absent, `wasi` absent from `module.builtinModules`, and both `require('node:wasi')` and `import('node:wasi')` failing with `ERR_UNKNOWN_BUILTIN_MODULE`.
- **Measured Size Reduction**:
  - `upstream-full` → `cute-minimal`: stripped `133,671,256` B → `61,047,944` B (`-54.33%`), `brotli -q 11` `33,524,214` B → `15,192,498` B (`-54.68%`).
  - Isolated `upstream-minimal` → `cute-minimal` (`--without-wasi` only): unstripped `-438,752` B (`-0.5306%`), stripped `-344,064` B (`-0.5604%`), `gzip -9` `-91,488` B (`-0.4154%`), `brotli -q 11` `-60,585` B (`-0.3972%`), `zstd -19` `-64,212` B (`-0.3942%`).
- **Behavioral Compatibility**: **12 / 12** required domains (`bootstrap`, `commonjs`, `esm`, `buffer`, `filesystem`, `event_loop`, `timers`, `streams`, `networking`, `worker_threads`, `child_process`, `process_lifecycle`) passed identically against the `upstream-minimal` oracle, with `uvwasi` as the sole `process.versions` difference.
- **Unverified**: `libnode` (`--shared`) was not built in P0 and is deferred to P1.

## 4. P1 Acceptance Criteria

1. **Declarative Profile Parser (`core/profile`)**: Parse `cute.toml` in Pure MoonBit (schema validation, explicit upstream pin, target platform, capability inclusions/exclusions, and build mode `executable` / `libnode`).
2. **Graph-Backed Resolver & Lockfile (`cute plan`)**: Emit deterministic JSON build plan + lockfile containing upstream commit SHA, patch SHA-256 hashes, resolved `js2c --exclude` list, and exact `./configure.py` flags; reject unknown capabilities, mandatory removals, unverified removals, and dependency conflicts with full dependency chains.
3. **Generalized `js2c` Physical Elimination**: Reuse `tools/js2c.cc --exclude` (or `--exclude-file`) to physically omit disabled upstream JS modules (`sqlite`, `ffi`, `tls`/`crypto`, `inspector`, `wasi`, etc.) rather than leaving them embedded in `node_javascript.cc`.
4. **Second & Third Capability Patches (`--without-nghttp2` / `--without-brotli` / `--without-zstd`)**: Leverage the bootstrap audit's lazy-only bindings to deliver multi-megabyte `nodecute`-exclusive reductions beyond upstream flags.
5. **Executable + `libnode` (`--shared`) CI Matrix**: Build and measure both single-binary `node` and shared `libnode.so` on `linux-amd64`, with automated physical-elimination assertions and differential compatibility reporting (`PASS` / `FAIL` / `EXCLUDED` / `SKIPPED`).
