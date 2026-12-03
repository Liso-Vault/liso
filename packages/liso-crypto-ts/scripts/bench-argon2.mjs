// Argon2id benchmark for @liso/crypto-ts (libsodium-wrappers-sumo, WASM).
// Run: pnpm --filter @liso/crypto-ts bench:argon2   (builds dist first)
import os from "node:os";
import { deriveArgon2idKey, randomBytes, ready } from "../dist/index.js";

const RUNS = Number(process.env.RUNS ?? 5);
const configs = [
  { memKib: 65536, iterations: 3 },
  { memKib: 65536, iterations: 2 },
];

await ready();
console.log(
  `@liso/crypto-ts Argon2id benchmark: node ${process.version}, ${os.platform()} ${os.arch()}, ${os.cpus()[0]?.model ?? "cpu"}`,
);
for (const c of configs) {
  const params = {
    alg: "argon2id13",
    memKib: c.memKib,
    iterations: c.iterations,
    parallelism: 1,
    salt: randomBytes(16),
  };
  deriveArgon2idKey("warm-up", params);
  const times = [];
  for (let i = 0; i < RUNS; i++) {
    const t0 = performance.now();
    deriveArgon2idKey("benchmark password", params);
    times.push(performance.now() - t0);
  }
  times.sort((a, b) => a - b);
  const median = times[Math.floor(times.length / 2)];
  console.log(
    `m=${c.memKib / 1024}MiB t=${c.iterations} p=1: median ${median.toFixed(0)} ms, min ${times[0].toFixed(0)} ms, max ${times[times.length - 1].toFixed(0)} ms (${RUNS} runs)`,
  );
}
