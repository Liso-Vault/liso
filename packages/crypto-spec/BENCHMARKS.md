# Argon2id benchmarks

Target (PLAN §5.5): unlock in at most 1.5 s on the slowest supported device with the default
`m = 64 MiB, t = 3, p = 1`; if a platform misses it, new slots there use `t = 2` (the parameters
are stored per slot, so this needs no format change).

Scripts:

- TypeScript (libsodium-wrappers-sumo, WASM): `pnpm --filter @liso/crypto-ts bench:argon2`
  (`RUNS=n` to change the run count)
- Dart (`package:sodium`, native libsodium 1.0.22 built by its hook): from `dart/liso_crypto`,
  `dart run tool/bench_argon2.dart [runs]`

Each prints the median, min and max of N runs after one warm-up.

## Results

| Date       | Platform                              | Runtime                                 | m=64 MiB t=3     | m=64 MiB t=2  |
| ---------- | ------------------------------------- | --------------------------------------- | ---------------- | ------------- |
| 2026-12-02 | MacBook Pro, Apple M2 Max, macOS 27.2 | Node 26.13.1, libsodium.js 0.8.4 (WASM) | 112 ms (110–116) | 71 ms (70–76) |
| 2026-12-02 | MacBook Pro, Apple M2 Max, macOS 27.2 | Dart 3.14.0 VM, native libsodium 1.0.22 | 86 ms (81–127)   | 60 ms (57–63) |

Medians of 5 runs; min–max in brackets.

## Still to measure (Phase 1 gate)

These need real devices and are not run in CI:

- Low-end Android (e.g. a 2019-era 4-core ARMv8 phone with 3 GB RAM), Flutter release build.
- Safari WASM (macOS and iOS), which has historically been the slowest WASM engine.
- The browser extension background context (Chrome MV3 service worker, Firefox background page).

Rule of thumb from desktop numbers: WASM is about 1.3× slower than native here, and phones are
often 5–10× slower than an M2 Max, so `t = 3` should land around 0.5–1.2 s on a low-end phone.
Confirm before release.
