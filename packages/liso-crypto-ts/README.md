# @liso/crypto-ts

TypeScript implementation of the Liso v2 cryptography spec
([`packages/crypto-spec/SPEC.md`](../crypto-spec/SPEC.md)) on `libsodium-wrappers-sumo`, with
`@scure/bip39` and `@noble/hashes` (SHA-256, HMAC, HKDF). ESM only. Byte-for-byte compatible with
the Dart package `liso_crypto`; both run the shared vectors.

```ts
import * as L from "@liso/crypto-ts";

await L.ready(); // load libsodium WASM once

const phrase = L.generateMnemonic(); // 12 words
const seed = L.mnemonicToSeed(phrase);
const amk = L.generateKey();
const accountId = L.randomBytes(16);
const recoverySlot = L.createRecoverySlot({
  recoveryKek: L.deriveRecoveryKek(seed),
  amk,
  accountId,
});

const recordKey = L.deriveRecordKey(vaultKey);
const blob = L.encryptRecord({
  recordKey,
  vaultId,
  recordId,
  recordType: "login",
  keyEpoch: 1,
  rev: 1,
  plaintext,
});
```

All functions are synchronous after `ready()`. Errors are `LisoCryptoError` with a `code` from the
spec (`auth_failed`, `truncated`, `malformed`, ...). Optional `nonce` / `nonces` parameters exist
for test vectors only; never pass them in production.

The extension CSP needs `'wasm-unsafe-eval'`.

## Scripts

```sh
pnpm --filter @liso/crypto-ts build         # tsc → dist/
pnpm --filter @liso/crypto-ts typecheck
pnpm --filter @liso/crypto-ts test          # vitest: every vector in packages/crypto-spec/vectors
pnpm --filter @liso/crypto-ts bench:argon2  # Argon2id timings
```

License: Apache-2.0.
