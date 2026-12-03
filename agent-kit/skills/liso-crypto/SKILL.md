---

name: liso-crypto
description: How Liso v2 encrypts vaults, records, files and shares, and the rules for touching crypto code in liso_crypto or liso-crypto-ts. Use before changing any key derivation, format or crypto dependency.
---

# Liso v2 cryptography

The normative document is `packages/crypto-spec/SPEC.md`, with shared vectors in
`packages/crypto-spec/vectors/`. This is a map, not a replacement.

## Libraries

- Dart and Flutter: `sodium` (libsodium, Sumo build for Argon2id and X25519) plus `crypto` for
  HMAC-SHA512 (`dart/liso_crypto`).
- TypeScript: `libsodium-wrappers-sumo` and `@scure/bip39` (`packages/liso-crypto-ts`).
- Both use the same C library, so formats match byte for byte.

## Keys

- Recovery phrase (BIP-39, 12 words by default) → seed → HKDF-SHA256 with versioned labels
  (`liso/v2/...`) → Recovery KEK and a Recovery Auth Key (Ed25519).
- Master password → Argon2id (default m=64 MiB, t=3, p=1, 16-byte salt) → Password KEK.
- Biometric KEK lives in the Secure Enclave or Android Keystore (device-local).
- Each KEK wraps the random Account Master Key (AMK). The AMK wraps the random Account Keyset
  (identity Ed25519, sharing X25519) and the per-epoch vault keys.

## Formats

- Records: XChaCha20-Poly1305 with a 24-byte random nonce and AAD binding vault, record id, type,
  key epoch and revision.
- Files: `LISO2F` header, 64 KiB chunks, each chunk's AAD binds file id, index, final flag and the
  header hash (truncation, reordering and splicing are detected).
- Sharing: `crypto_box_seal` to the recipient's X25519 key, invites signed by the identity key,
  Safety Numbers over both identity keys.

## Rules

- Only the constructions in SPEC.md. No new algorithms, no custom ciphers, no hand-rolled
  primitives.
- A change to any format or derivation updates SPEC.md and the shared vectors in the same commit;
  Dart and TypeScript must both pass them.
- `dart/liso_legacy_v1` is read-only and quarantined. Never open a user's original v1 `.hive`
  file; copy it first.
- Never log keys, plaintext or secrets. Zero key material on lock.
