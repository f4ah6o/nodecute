# AGENTS.md — nodecute Engineering Rules

## Core Principles

1. **Upstream-first**: Pin an exact upstream Node.js tag and commit (`upstream/v26.15.0/pin.json`). Never maintain a permanent fork or reimplement Node.js/V8.
2. **Physical elimination over runtime hiding**: A capability is only marked `PatchFull` / `UpstreamFull` when its JS builtins, C++ bindings, C++ sources, and native libraries are physically omitted from the compile/link/js2c graph — verified via generated build files and binary inspection (`nm`, `readelf`, `strings`).
3. **Pure MoonBit tooling**: Write core logic, CLI, analyzers, and test runners in Pure MoonBit (`.mbt`). Keep `core/*` free of host I/O so it compiles and passes tests identically on `--target native` and `--target js`.
4. **Fail loudly on invalid configs**: Never silently accept unknown capabilities, mandatory bootstrap exclusions, unverified removals, or exclusion-vs-dependency conflicts. Always report the concrete dependency path.
5. **Distinguish test outcomes**: Record `PASS`, `FAIL`, `EXCLUDED`, and `SKIPPED` separately. Never mark an excluded feature's skipped test as `PASS`.

## Documentation & Commit Conventions

- **Code**: Explain *How* (clear structure and types).
- **Tests (`*_test.mbt`)**: Explain *What* invariant or behavior is verified.
- **Commit logs**: Explain *Why* the change is needed.
- **Code comments**: Explain *Why not* (why an alternative design or shortcut was rejected).

## Verification Commands

```bash
moon check
moon test --target native
moon test --target js
moon run --target native cmd/cute -- plan cute-minimal
```
