# P0 Upstream Investigation Findings — Node.js v26.15.0

- **Pinned upstream**: `nodejs/node` tag `v26.15.0` (Latest LTS as of 2026-12-16), commit `d818f1a89471e73fe9d139b743784b7a9d24224c`
- **Target baseline**: `linux-x64` (upstream requires `g++ >= 13.2.0` or `clang++ >= 19.1.0`)
- **MoonBit toolchain**: `moon 0.1.20261207`, `moonc v1.0.0-rc2+ca74ebe6d`, `moonbitlang/x@0.5.10`

## 1. Key Structural Findings

1. **JS Builtins (`lib/**/*.js`)**:
   - **433** total JS builtin files (`74` public, `359` internal), totaling **5,966,711 bytes** of JS source.
   - **Critical physical-elimination gap in upstream**: `configure.py:1945` unconditionally executes `o['variables']['node_library_files'] = SearchFiles('lib', 'js')`. Even when `--without-sqlite`, `--without-ffi`, `--without-ssl`, or `--without-inspector` is passed, `tools/js2c.cc` still embeds those JS files into `node_javascript.cc`; `src/node_builtins.cc` only hides them at runtime via `cannot_be_required`.
   - **Bootstrap transitive closure**: Starting from the 9 files under `lib/internal/bootstrap/`, static `require()` edges transitively reach **286 / 433** JS modules (**4,080,905 bytes**) and **65 / 73** C++ internal bindings.
   - **37 public modules lie outside bootstrap closure** (including `wasi`, `http2`, `sqlite`, `ffi`, `dtls`, `quic`, `repl`, `test`, `bench`, `vfs`, `domain`, `punycode`, `sea`, `trace_events`).
   - **12 modules contain dynamic `require()` calls**, requiring conservative dependency retention unless explicitly verified.

2. **C++ Internal Bindings (`src/node_binding.cc`, `src/node_binding.h`)**:
   - **73** total internal bindings: **63** unconditional in `NODE_BUILTIN_STANDARD_BINDINGS` and **10** already guarded by compile-time macros (`HAVE_OPENSSL`, `NODE_HAVE_I18N_SUPPORT`, `HAVE_INSPECTOR`, `DEBUG`, `HAVE_DTLS`, `OPENSSL_NO_QUIC`, `HAVE_SQLITE`, `HAVE_FFI`).
   - Only **3** unconditional bindings (`locks`, `stream_pipe`, `wasi`) lie completely outside the bootstrap closure, and `wasi` is the only one backed by an external C library (`deps/uvwasi`).
   - **Hidden cross-layer coupling example (`http2`)**: `lib/http2.js` is outside bootstrap closure, yet `internalBinding('http2')` IS inside bootstrap closure because `lib/internal/inspector_network_tracking.js` requires `lib/internal/inspector/network_http2.js`, and `lib/internal/quic/quic.js` requires `internal/http2/util`.

3. **External Libraries (`deps/`)**:
   - **32** directories in `deps/`. Largest source footprints: `openssl` (230.8 MB), `v8` (183.0 MB), `icu-small` (31.6 MB), `LIEF` (16.2 MB), `sqlite` (9.8 MB), `libffi` (5.9 MB), `amaro` (5.8 MB), `cares` (4.1 MB), `undici` (4.0 MB), `zstd` (3.2 MB), `zlib` (3.0 MB), `brotli` (2.1 MB), `nghttp2` (1.1 MB), `uvwasi` (0.2 MB).
   - Existing upstream `--without-*` flags already cover `openssl`, `icu-small`, `inspector_protocol`, `sqlite`, `libffi`, `amaro`, `LIEF`, `npm`, `postject` (`--disable-single-executable-application`), plus `--without-node-snapshot` and `--without-node-code-cache`.
   - `uvwasi`, `nghttp2`, `zstd`, `brotli`, `cares`, and `zlib` have **no** upstream `--without-*` flag.

## 2. P0 Physical Elimination PoC (`--without-wasi`)

- **Patch**: `patches/v26.15.0/0001-without-wasi.patch` (8 files, +58 / -9 lines).
- **Why WASI first**: Zero bootstrap coupling, zero per-isolate init coupling, spans all 4 layers (public JS `lib/wasi.js`, C++ binding `V(wasi)`, C++ implementation `src/node_wasi.{cc,h}`, external C library `deps/uvwasi`).
- **Verified at configure/GYP level**:
  - `git apply --check patches/v26.15.0/0001-without-wasi.patch` passes cleanly on `v26.15.0`.
  - `./configure.py --without-wasi ...` completes cleanly with `"node_use_wasi": "false"`.
  - `out/libnode.target.mk`, `out/node.target.mk`, and `out/node_js2c.target.mk` contain **zero** references to `lib/wasi.js`, `node_wasi.cc`, or `deps/uvwasi`.
- **Full binary compile & ELF/symbol verification**: Automated in `.github/workflows/p0-poc-benchmark.yml` on `ubuntu-latest` (`g++ >= 13.2.0`, 16 GB RAM).

## 3. MoonBit Library Audit (`moonc v1.0.0-rc2`)

- **Core (`moonbitlang/core`)**: `json`, `env`, `argparse`, `path`, `quickcheck`, `compress`, `diff`, `async` are built-in.
- **Extended (`moonbitlang/x@0.5.10`)**: `fs`, `sys`, `path`, `time`, `crypto`, `encoding`, `json5` are available and verified on native target.
- **Cross-target verification**: `core/capability`, `core/graph`, `core/resolver`, and `core/plan` compile and pass all tests on both `--target native` and `--target js` with zero warnings.

## 4. P1 Acceptance Criteria

1. Parse declarative `cute.toml` profiles in Pure MoonBit (`core/profile/`).
2. Generate lockfile / deterministic JSON Build Plan (`cute plan`) with explicit upstream pin, patch hashes, and configure flags.
3. Reject unknown capabilities, mandatory exclusions, unverified removals, and exclusion-vs-dependency conflicts with concrete dependency paths.
4. Execute upstream `configure` + `make` for `upstream-full`, `upstream-minimal`, and `cute-minimal` (both binary and `--shared` `libnode`), recording uncompressed/gzip/brotli/zstd sizes, startup latency, RSS, and symbol-level physical elimination proof.
5. Run differential compatibility tests against `upstream-full` distinguishing `PASS`, `FAIL`, `EXCLUDED`, and `SKIPPED`.
