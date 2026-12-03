# Security & Cryptography

Liso v2 follows a single, versioned cryptographic specification (`liso-crypto-v2`) defined in
`packages/crypto-spec/SPEC.md`. Both the Dart implementation (`dart/liso_crypto`, using
`package:sodium`) and the TypeScript implementation (`packages/liso-crypto-ts`, using
`libsodium-wrappers-sumo`) pass the exact same cross-language test vectors.

## Cryptographic Primitives

Liso uses libsodium exclusively—no custom ciphers or bespoke constructions:

| Purpose | Primitive | Parameters |
| --- | --- | --- |
| Authenticated encryption | `XChaCha20-Poly1305-IETF` | 32-byte key, 24-byte random nonce, 16-byte tag |
| Password key derivation | `Argon2id` (v1.3) | 64 MiB memory (`m_kib = 65536`), 3 passes (`t = 3`), `p = 1`, 16-byte random salt |
| Subkey derivation | `HKDF-SHA256` | Domain-separated ASCII labels (`liso/v2/...`) |
| Signatures & auth | `Ed25519` | Detached signatures over canonical length-prefixed tuples |
| Asymmetric key sharing | `X25519` sealed boxes | `crypto_box_seal` (ephemeral X25519 + BLAKE2b-192 nonce) |
| Recovery phrase | `BIP-39` (English) | 12 words (128-bit) or 24 words (256-bit) → `PBKDF2-HMAC-SHA512` |

## Key Hierarchy & Unlock Slots

1. **Account Master Key (AMK)**: 32 random bytes generated on-device.
2. **Unlock Slots**: The AMK is wrapped independently using `WrappedKey` envelopes authenticated
   with AAD binding the header, slot type, and account UUID:
   - `recovery` (synced): wrapped by the Recovery KEK derived from your BIP-39 phrase.
   - `password` (synced): wrapped by the Password KEK derived via Argon2id.
   - `biometric`, `pin`, `passkey` (device-local): never leave the device and never appear in
     synced account bundles.
3. **Vault Keys**: Each vault has its own 32-byte random vault key per `key_epoch`. Record keys
   (`liso/v2/record`) and file-wrap keys (`liso/v2/file-wrap`) are derived via HKDF-SHA256.
4. **Shared Vaults & Safety Numbers**: Shared vault keys are distributed as X25519 sealed grants
   signed by the sender's Ed25519 identity key. Members can verify each other's public identity
   out-of-band using **Safety Numbers**.

## Zero Telemetry

Liso clients ship with **zero telemetry**:

- No analytics SDKs
- No crash-reporting SDKs
- No advertising or attribution frameworks
- Plaintext secrets, keys, and recovery phrases are never logged or transmitted to any server
