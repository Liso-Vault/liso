# @liso/crypto-spec

The byte-level specification of Liso v2 cryptography and the shared test vectors that every
implementation must pass.

- [`SPEC.md`](SPEC.md): BIP-39 recovery phrase, HKDF derivations, Argon2id password KEK, key wrap
  and unlock slots, Account Keyset, record AEAD, LISO2F files, sealed-box sharing, Safety Number
  and Liso ID, device enrollment and challenge signatures, `.liso` exports, Cipher Tool v2,
  Emergency Kit QR, and the JSON wire encodings of all of these (§15).
- [`vectors/`](vectors): deterministic JSON vectors, positive and negative, for every operation.
- [`BENCHMARKS.md`](BENCHMARKS.md): Argon2id timings.

Implementations: [`@liso/crypto-ts`](../liso-crypto-ts) and [`liso_crypto`](../../dart/liso_crypto).

## Scripts

```sh
pnpm --filter @liso/crypto-spec gen-vectors   # rebuild @liso/crypto-ts and rewrite vectors/*.json
pnpm --filter @liso/crypto-spec test          # fail if the committed vectors are not reproducible
```

A format change updates `SPEC.md`, `scripts/gen-vectors.ts` and the vectors in the same commit, and
both implementations must pass.

`scripts/data/bip39-trezor-english.json` is the official BIP-39 English test vector set from
[trezor/python-mnemonic](https://github.com/trezor/python-mnemonic) (MIT License).

License: Apache-2.0.
