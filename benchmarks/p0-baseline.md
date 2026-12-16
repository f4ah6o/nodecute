# P0 Benchmark Baseline & Verification Matrix

Target upstream: **Node.js `v26.15.0`** (`d818f1a89471e73fe9d139b743784b7a9d24224c`), `linux-x64`.

## Comparison Profiles

| Profile | Description | Upstream Patch |
| --- | --- | --- |
| `upstream-full` | Default `./configure` | None |
| `upstream-minimal` | All existing `--without-*` flags (`ssl`, `inspector`, `intl`, `sqlite`, `ffi`, `amaro`, `lief`, `npm`, `node-snapshot`, `node-code-cache`, `disable-single-executable-application`) | None |
| `cute-minimal` | `upstream-minimal` + `--without-wasi` (physical elimination of `lib/wasi.js`, `src/node_wasi.cc`, `deps/uvwasi`) | `patches/v26.15.0/0001-without-wasi.patch` |

## Local Configure / GYP Verification (Completed)

- Verified `patches/v26.15.0/0001-without-wasi.patch` applies cleanly (`git apply --check`).
- Verified `./configure.py --without-wasi ...` succeeds and produces:
  - `"node_use_wasi": "false"` in `config.gypi`
  - **0** references to `lib/wasi.js` in `out/node_js2c.target.mk`
  - **0** references to `src/node_wasi.cc` or `deps/uvwasi` in `out/libnode.target.mk` and `out/node.target.mk`

## Full Binary Build & ELF/Symbol Measurement (GitHub Actions)

Run the `.github/workflows/p0-poc-benchmark.yml` workflow (`ubuntu-latest`, `g++ >= 13.2.0`) to record:
- Uncompressed, `gzip -9`, `brotli -q 11`, and `zstd -19` binary sizes
- Median cold startup time and peak RSS
- Physical elimination checks via `nm`, `readelf -Ws`, and `strings` (confirming 0 `uvwasi_*` symbols, 0 `node::wasi` symbols, and 0 `lib/wasi.js` payload strings)
- Behavioral conformance checks (`require('node:wasi')` fails cleanly; `fs`, `path`, `buffer`, `events`, `stream`, `url`, `timers` match `upstream-full`)
