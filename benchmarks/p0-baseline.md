# P0 Benchmark Results & Verification Matrix (`linux-amd64`)

- **Pinned upstream**: `nodejs/node` `v26.15.0` ('Lithium', Active LTS) — commit `d818f1a89471e73fe9d139b743784b7a9d24224c` ([release notes](https://nodejs.org/en/blog/release/v26.15.0))
- **CI Run**: [`P0 PoC Benchmark & Physical Elimination` #49806964265](https://github.com/f4ah6o/nodecute/actions/runs/49806964265) (`2026-12-16T15:08:10Z`, commit `f2c181fd22bac431e336e380a4f550524dcc224f`)
- **Machine-readable data**: [`benchmarks/p0-results-v26.15.0-linux-amd64.json`](p0-results-v26.15.0-linux-amd64.json)
- **Unverified artifact**: `libnode` (`--shared`) was not built in the P0 single-binary matrix and is explicitly marked `unverified` (scheduled for P1).

## 1. Build Environment & Fixed Toolchain

| Item | Measured Value |
| --- | --- |
| Runner / Arch | `ubuntu-latest` (`Ubuntu 26.04.1 LTS`, `x86_64`, 4 vCPUs) |
| Compiler | `g++ (Ubuntu 15.2.0-16ubuntu1) 15.2.0` |
| Linker | `GNU ld (GNU Binutils for Ubuntu) 2.46` (`-Wl,-Map=/tmp/node.map`) |
| Build generator | `Python 3.14.4` + `ninja 1.13.2` |
| Compression tools & levels | `gzip 1.14` (`-9`), `brotli 1.2.0` (`-q 11`), `zstd v1.6.0` (`-19`) |

## 2. Binary Size Benchmark (Exact Bytes)

The only configuration difference between `upstream-minimal` and `cute-minimal` is `--without-wasi` (via `patches/v26.15.0/0001-without-wasi.patch`).

| Metric | `upstream-full` | `upstream-minimal` | `cute-minimal` | `full → cute` Saved | Isolated `minimal → cute` (`--without-wasi`) |
| --- | ---: | ---: | ---: | ---: | ---: |
| Unstripped ELF (`node`) | 158,645,800 B | 82,685,168 B | 82,246,416 B | -76,399,384 B (-48.16%) | -438,752 B (-0.5306%) |
| Stripped ELF (`--strip-unneeded`) | 133,671,256 B | 61,392,008 B | 61,047,944 B | -72,623,312 B (-54.33%) | -344,064 B (-0.5604%) |
| `gzip -9` (stripped) | 50,124,537 B | 22,024,039 B | 21,932,551 B | -28,191,986 B (-56.24%) | -91,488 B (-0.4154%) |
| `brotli -q 11` (stripped) | 33,524,214 B | 15,253,083 B | 15,192,498 B | -18,331,716 B (-54.68%) | -60,585 B (-0.3972%) |
| `zstd -19` (stripped) | 36,369,878 B | 16,290,231 B | 16,226,019 B | -20,143,859 B (-55.39%) | -64,212 B (-0.3942%) |
| Dynamic libs total (`ldd`) | 6,074,232 B | 6,074,232 B | 6,074,232 B | 0 B (0.00%) | 0 B (0.00%) |
| Total dist (`stripped + ldd`) | 139,745,488 B | 67,466,240 B | 67,122,176 B | -72,623,312 B (-51.97%) | -344,064 B (-0.5100%) |
| `libnode` (`--shared`) | unverified | unverified | unverified | unverified | unverified |

Shared library dependencies (identical across all 3 profiles): `libstdc++.so.6` (`2,764,384` B), `libc.so.6` (`2,206,992` B), `libm.so.6` (`919,848` B), `libgcc_s.so.1` (`183,008` B).

## 3. ELF Section Deltas (`upstream-minimal` → `cute-minimal`)

| Section | `upstream-minimal` | `cute-minimal` | Delta (Bytes) | Reduction |
| --- | ---: | ---: | ---: | ---: |
| `.text` | 42,001,328 | 41,830,448 | -170,880 B | -0.4068% |
| `.dynstr` | 1,350,373 | 1,285,788 | -64,585 B | -4.7828% |
| `.rodata` | 11,332,792 | 11,281,656 | -51,136 B | -0.4512% |
| `.eh_frame` | 3,003,584 | 2,984,328 | -19,256 B | -0.6411% |
| `.rela.dyn` | 1,457,472 | 1,445,088 | -12,384 B | -0.8497% |
| `.dynsym` | 436,416 | 426,384 | -10,032 B | -2.2987% |
| `.data.rel.ro` | 629,528 | 624,088 | -5,440 B | -0.8641% |
| `.eh_frame_hdr` | 646,188 | 642,140 | -4,048 B | -0.6264% |

## 4. Runtime Metrics (Startup & Peak RSS)

| Metric | `upstream-full` | `upstream-minimal` | `cute-minimal` | Notes |
| --- | ---: | ---: | ---: | --- |
| Cold startup median (10 runs, `node -e ""`) | 20.25 ms | 55.81 ms | 69.90 ms | `upstream-full` includes V8 startup snapshot; minimal builds pass `--without-node-snapshot` |
| Peak RSS (`/usr/bin/time -v`) | 51,616 KB | 44,528 KB | 44,232 KB | -7,384 KB vs `upstream-full`, -296 KB vs `upstream-minimal` |

## 5. Physical Elimination Proof (All 7 Checks)

| Check | `upstream-full` | `upstream-minimal` | `cute-minimal` | Verdict |
| --- | --- | --- | --- | --- |
| `lib/wasi.js` in `out/Release/gen/node_javascript.cc` | `true` | `true` | `false` | **ELIMINATED** |
| Compiled `node_wasi` objects (`out/Release`) | 1 (`node_base.node_wasi.o`) | 1 (`node_base.node_wasi.o`) | `0` (`[]`) | **ELIMINATED** |
| Compiled `uvwasi` objects (`out/Release`) | 12 (`libuvwasi.a` + 9 `.o` + dir/ninja) | 12 (`libuvwasi.a` + 9 `.o` + dir/ninja) | `0` (`[]`) | **ELIMINATED** |
| Linker map (`/tmp/node.map`) WASI refs | `1,339` | `1,339` | `0` | **ELIMINATED** |
| Unstripped `nm -C` WASI symbols | `1,488` | `1,488` | `0` | **ELIMINATED** |
| Unstripped `readelf -Ws` WASI symbols | `661` | `661` | `0` | **ELIMINATED** |
| Stripped `strings` (`lib/wasi.js` / `wasi_snapshot_preview1`) | `3` | `2` | `0` | **ELIMINATED** |
| `process.versions.uvwasi` | `true` | `true` | `false` | **ELIMINATED** |
| `module.builtinModules` includes `wasi` | `true` | `true` | `false` | **ELIMINATED** |
| `require('node:wasi')` | succeeds | succeeds | `ERR_UNKNOWN_BUILTIN_MODULE` | **ELIMINATED** |
| `import('node:wasi')` | succeeds | succeeds | `ERR_UNKNOWN_BUILTIN_MODULE` | **ELIMINATED** |

## 6. Behavioral Compatibility Matrix (`upstream-minimal` Oracle)

All 12 required domains passed identically across `upstream-full`, `upstream-minimal`, and `cute-minimal`:

- `bootstrap`: PASS
- `commonjs`: PASS
- `esm`: PASS
- `buffer`: PASS
- `filesystem`: PASS
- `event_loop`: PASS
- `timers`: PASS
- `streams`: PASS
- `networking`: PASS
- `worker_threads`: PASS
- `child_process`: PASS
- `process_lifecycle`: PASS

`process.versions` key diff between `upstream-minimal` and `cute-minimal`: **only `uvwasi` removed** (`added: []`, `removed: ["uvwasi"]`). Zero unintended regressions observed.
