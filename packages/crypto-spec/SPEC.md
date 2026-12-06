# Liso cryptography specification

Status: **v2.2 (Post-Quantum Cryptography)**. Spec id `liso-crypto-v2`.

This document defines every byte Liso clients write or read for keys, records, files, sharing,
device enrollment, exports, the Cipher Tool and the Emergency Kit, and (§15) how those bytes travel
in the JSON sync protocol. Two implementations follow it and
must pass the same vectors in [`vectors/`](vectors):

- TypeScript: `@liso/crypto-ts` (`packages/liso-crypto-ts`, libsodium-wrappers-sumo + `@noble/post-quantum`)
- Dart: `liso_crypto` (`dart/liso_crypto`, `package:sodium` + FIPS 204 `ML-DSA-65`)

Rules for changing this document: any change to a format or derivation updates this file and the
vectors in the same commit, and both implementations must pass them. No custom ciphers: everything
here uses standard libsodium primitives (XChaCha20-Poly1305-IETF, Argon2id, Ed25519, X25519,
X-Wing hybrid KEM), FIPS 204 ML-DSA-65, plus SHA-256, HMAC-SHA256/512, HKDF-SHA256 and
PBKDF2-HMAC-SHA512.

The key words MUST, MUST NOT, SHOULD and MAY are used as in RFC 2119.

---

## 0. Conventions

### 0.1 Notation

- `a ‖ b` is byte concatenation. `x[i..j]` is bytes `i` (inclusive) to `j` (exclusive).
- `u8(n)`, `u16(n)`, `u32(n)`, `u64(n)` are unsigned integers in **big-endian** byte order, 1, 2,
  4 and 8 bytes long. Every multi-byte integer in this spec is big-endian.
- `"text"` in a byte expression means the UTF-8 bytes of the string, with no terminator.
- `0x00`, `0x01` are single bytes.

### 0.2 Text, hex, base64url, base32

- **Strings** are UTF-8 with no byte-order mark and **no Unicode normalization** (Dart has no
  built-in normalizer, so normalizing on one platform would break the other). Fields restricted to
  ASCII say so.
- **Hex** (vectors and debugging only) is lowercase. Decoders MAY accept uppercase.
- **base64url** is RFC 4648 §5 (alphabet `A–Z a–z 0–9 - _`) **without padding**. Decoders MUST
  reject `=`, whitespace, any other character, an input whose length is `1 mod 4`, and non-zero
  unused trailing bits (so every byte string has exactly one encoding). Errors are `malformed`.
- **base32** is RFC 4648 §6 (alphabet `A–Z 2–7`) without padding. Used only for the Liso ID.

### 0.3 Identifiers

`account_id`, `device_id`, `vault_id`, `record_id`, `file_id`, `export_id` are UUIDs (UUIDv7 when a
client creates them). In binary contexts they are the **16 raw bytes** in RFC 9562 order. As text
they are lowercase `8-4-4-4-12` hex.

### 0.4 Canonical tuple encoding `T(...)`

Every AAD and every signed message is a canonical length-prefixed tuple:

```
LP(x)          = u32(len(x)) ‖ x
T(e1, ..., en) = LP(e1) ‖ LP(e2) ‖ ... ‖ LP(en)
```

Each element is a byte string. A string element is its UTF-8 bytes; an integer element is first
written as fixed-width big-endian bytes (`u8`, `u32` or `u64` as the format states) and then
length-prefixed like any other element (so a `u64` element is `00 00 00 08 ‖ 8 bytes`). The first
element is always a domain label (`"liso/v2/..."`), which separates every use from every other.
The empty tuple encodes to zero bytes.

### 0.5 Primitives

| Name                       | Definition                                                                                                                                                                             |
| -------------------------- | -------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `AEAD_Enc(k, n, m, ad)`    | `crypto_aead_xchacha20poly1305_ietf_encrypt`, combined mode: returns `ct ‖ tag`, `len = len(m) + 16`. Key 32 bytes, nonce 24 bytes.                                                    |
| `AEAD_Dec`                 | the matching decrypt; any failure is `auth_failed`.                                                                                                                                    |
| `SHA256(x)`                | FIPS 180-4, 32 bytes.                                                                                                                                                                  |
| `HKDF(ikm, info, L)`       | RFC 5869 HKDF-SHA256 with an **empty salt** (equivalent to 32 zero bytes), `info` = ASCII label bytes, `L = 32` unless stated.                                                         |
| `Argon2id(pw, P)`          | libsodium `crypto_pwhash` with `alg = crypto_pwhash_ALG_ARGON2ID13`, `outlen = 32`, `opslimit = P.t`, `memlimit = P.m_kib × 1024`, salt `P.salt`. libsodium always uses parallelism 1. |
| `Ed25519`                  | libsodium `crypto_sign_seed_keypair` (32-byte seed → 32-byte public key, 64-byte secret key = `seed ‖ pk`), `crypto_sign_detached`, `crypto_sign_verify_detached`.                     |
| `X25519`                   | 32-byte secret key; public key = `crypto_scalarmult_base(sk)`.                                                                                                                         |
| `Seal(m, pk)` / `SealOpen` | libsodium `crypto_box_seal` / `crypto_box_seal_open`: `epk(32) ‖ crypto_box_easy(m, nonce = BLAKE2b-192(epk ‖ pk), pk, esk)`; overhead 48 bytes.                                       |
| `XWing`                    | libsodium 1.0.22 `crypto_kem_xwing` (`draft-irtf-cfrg-hybrid-kems`: X25519 + NIST FIPS 203 ML-KEM-768 + SHA3-256). Seed/secret key 32 bytes, public key 1216 bytes (1622 base64url chars), ciphertext 1120 bytes, shared secret 32 bytes. `XWing_Keypair(seed)` via `crypto_kem_seed_keypair`. |
| `ML-DSA-65`                | NIST FIPS 204 Module-Lattice-Based Digital Signature Algorithm (Category 3), pure mode with empty context (`ctx = ""`, i.e., `M' = 0x00 ‖ 0x00 ‖ M`). Seed 32 bytes, public key 1952 bytes (2603 base64url chars), secret key 4032 bytes, signature 3309 bytes (4412 base64url chars). Production signing MUST use hedged mode (`rnd = random(32)`); deterministic mode (`rnd = 0x00^32`) is permitted ONLY for test vectors. |
| `random(n)`                | libsodium `randombytes_buf`.                                                                                                                                                           |

Every nonce in this spec is `random(24)`. Implementations MAY accept an explicit nonce for test
vectors only; production code MUST NOT pass one.

### 0.6 Error codes

Decoders fail with exactly one of these codes (both implementations expose them; the vectors use
the string form):

| Code               | Meaning                                                                              |
| ------------------ | ------------------------------------------------------------------------------------ |
| `malformed`        | structure is wrong: bad magic, short input, bad length field, bad encoding           |
| `unsupported`      | a version, algorithm, mode or parameter value this implementation does not accept    |
| `auth_failed`      | AEAD tag, sealed box or signature check failed (wrong key, wrong context, tampering) |
| `truncated`        | a chunked stream ends before its final chunk                                         |
| `too_large`        | a size limit is exceeded                                                             |
| `invalid_mnemonic` | wrong word count, unknown word or non-ASCII recovery phrase                          |
| `invalid_checksum` | BIP-39 checksum or Emergency Kit checksum mismatch                                   |
| `invalid_argument` | the caller passed a wrong-sized key or id, a missing secret, an out-of-range value   |

Where a decoder checks several things, it checks them **in the order the section lists**, so both
implementations report the same code for the same input.

---

## 1. Recovery phrase (BIP-39, English)

### 1.1 Wordlist

The official BIP-39 English list of 2048 words. `SHA256(words joined by "\n" ‖ "\n")` =
`2f5eed53a4727b4bf8880d8f3f199efc90e58503646d9ff8eff3a2ed3b24dbda`. Dart embeds it as a const
list; TypeScript uses `@scure/bip39`'s list.

### 1.2 Normalization

Input phrases are normalized before any other step:

1. If any character is outside ASCII (code point > 0x7F): `invalid_mnemonic`.
2. Lowercase ASCII letters.
3. Split on runs of ASCII whitespace (space, `\t`, `\r`, `\n`); drop empty words.
4. Join with a single space (0x20). This is the **canonical phrase**.

### 1.3 Entropy and words

- New phrases: **24 words** (32 bytes of entropy, the default) or **12 words** (16 bytes).
  24 words keep a post-quantum margin: Grover's algorithm halves the effective strength of a
  brute-force search, so 256 bits of entropy keep a 128-bit post-quantum floor. Recovery accepts
  both lengths.
- Encoding (standard BIP-39): checksum = first `len(entropy)×8/32` bits of `SHA256(entropy)`;
  `entropy bits ‖ checksum bits` split into 11-bit big-endian indexes into the wordlist.
- Decoding accepts 12, 15, 18, 21 or 24 words (so the official vectors run); the app only offers
  12 and 24. Check order: word count (`invalid_mnemonic`), each word in the list
  (`invalid_mnemonic`), checksum (`invalid_checksum`).

### 1.4 Seed

```
seed = PBKDF2-HMAC-SHA512(password = canonical phrase, salt = "mnemonic" ‖ passphrase,
                          iterations = 2048, dkLen = 64)
```

The checksum is validated first. **Liso always uses an empty passphrase.** BIP-39 applies NFKD to
the phrase and passphrase; both are ASCII here, where NFKD is the identity, so no normalizer is
needed. Implementations MAY reject non-ASCII passphrases (`invalid_argument`); the vectors' only
non-empty passphrase is the official `TREZOR`.

BIP-39 has no version field: versioning lives in the HKDF labels of §2.

---

## 2. Derivations (HKDF-SHA256)

All use `HKDF(ikm, info, 32)` with an empty salt.

| Output                              | ikm               | info                    |
| ----------------------------------- | ----------------- | ----------------------- |
| Recovery KEK                        | `seed` (64 bytes) | `liso/v2/recovery-kek`  |
| Recovery Auth seed                  | `seed`            | `liso/v2/recovery-auth` |
| PQ Recovery Auth seed               | `seed`            | `liso/v3/pq-recovery-auth` |
| Record key (per vault key epoch)    | vault key (32)    | `liso/v2/record`        |
| File-wrap key (per vault key epoch) | vault key (32)    | `liso/v2/file-wrap`     |
| Cipher Tool key                     | AMK (32)          | `liso/v2/cipher-tool`   |
| Agent approval key (§15.11)         | AMK (32)          | `liso/v2/agent-approval` |
| Agent trust key (§15.12)            | AMK (32)          | `liso/v2/agent-trust`   |
| Passkey KEK (§4.6)                  | PRF output (32)   | `liso/v2/passkey-kek`   |
| Windows Hello KEK (§4.7)            | KeyCredential signature (64–1024) | `liso/v2/windows-hello-kek` |

The Recovery Auth Key pair is `Ed25519` from the 32-byte Recovery Auth seed. Its public key is
registered with the server at sign-up and used for recovery login (§10.2). The phrase derives
nothing else: identity and sharing keys are random (§5), so a phrase can be rotated without
changing identity, memberships or Safety Numbers.

The Account Master Key (AMK), vault keys (one per `key_epoch`) and file DEKs are `random(32)`.

---

## 3. Password KEK (Argon2id)

### 3.1 KdfParams block (26 bytes)

```
KdfParams = u8 alg ‖ u32 m_kib ‖ u32 t ‖ u8 p ‖ salt(16)
```

| Field   | Value                                                                                                                        |
| ------- | ---------------------------------------------------------------------------------------------------------------------------- |
| `alg`   | `0x01` = Argon2id v1.3. Anything else: `unsupported`.                                                                        |
| `m_kib` | memory in KiB. Default **65536** (64 MiB). Decoders accept `8 ≤ m_kib ≤ 1048576` (1 GiB), else `unsupported`.                |
| `t`     | passes (`opslimit`). Default **3**; 2 on slow devices (see BENCHMARKS.md). Decoders accept `1 ≤ t ≤ 10`, else `unsupported`. |
| `p`     | parallelism, MUST be `1` (libsodium), else `unsupported`.                                                                    |
| `salt`  | `random(16)`, fresh for every new slot, export or Cipher Tool passphrase output.                                             |

Check order: length < 26 (`malformed`), `alg`, `p`, `m_kib`, `t`. The upper bounds stop a hostile
file from forcing huge memory or time. Writers MUST NOT go below `m_kib = 65536, t = 2` for real
data; vectors use small values only to stay fast.

### 3.2 Derivation

`KEK = Argon2id(UTF-8(password), params)`, 32 bytes. Passwords are not normalized (§0.2).

---

## 4. Key wrapping and unlock slots

### 4.1 WrappedKey

```
header     = u8 v ‖ u8 alg ‖ u8 kid_len ‖ kid
WrappedKey = header ‖ nonce(24) ‖ AEAD_Enc(wrapping_key, nonce, key, AAD)
AAD        = T("liso/v2/key-wrap", header, slot_type, scope_id)
```

| Field       | Value                                                                                                      |
| ----------- | ---------------------------------------------------------------------------------------------------------- |
| `v`         | `0x01` (format version)                                                                                    |
| `alg`       | `0x01` = XChaCha20-Poly1305-IETF                                                                           |
| `kid`       | key id naming the wrapping key: 1–64 printable ASCII bytes (0x21–0x7E), e.g. `rkek`, `pkek`, `amk`, `vk:3` |
| `slot_type` | ASCII `[a-z0-9-]{1,32}` from §4.2; not stored, supplied by context                                         |
| `scope_id`  | 16 bytes from §4.2; not stored, supplied by context                                                        |
| `key`       | 1–1024 bytes                                                                                               |

The header (version, algorithm and key id) is authenticated through the AAD, as are the slot type
and the scope, so a wrapped key cannot be moved to another slot, account, vault or file.

Unwrap check order: `len < 3` (`malformed`), `v` (`unsupported`), `alg` (`unsupported`),
`kid_len` in 1..64 and present (`malformed`), kid characters (`malformed`), remaining length
`< 24 + 16 + 1` (`malformed`), AEAD (`auth_failed`).

### 4.2 Slot registry

| slot_type   | wrapping key                                            | wrapped key                   | scope_id   | kid                                |
| ----------- | ------------------------------------------------------- | ----------------------------- | ---------- | ---------------------------------- |
| `recovery`  | Recovery KEK                                            | AMK                           | account_id | `rkek`                             |
| `password`  | Password KEK                                            | AMK                           | account_id | `pkek`                             |
| `biometric` | device hardware-backed key (device-local, never synced) | AMK                           | account_id | free-form, e.g. `bkek:<device_id>` |
| `pin`       | PIN KEK (§4.5, device-local, never synced)              | AMK                           | account_id | `pinkek`                           |
| `passkey`   | Passkey KEK (§4.6, device-local, never synced)          | AMK                           | account_id | `pkkek`                            |
| `windows-hello` | Windows Hello KEK (§4.7, device-local, never synced) | biometric KEK (32)          | 16 zero bytes | `whkek`                         |
| `keyset`    | AMK                                                     | Account Keyset (§5, 65/97/129) | account_id | `amk`                             |
| `vault-key` | AMK                                                     | personal vault key (32)       | vault_id   | `amk`                              |
| `file-dek`  | file-wrap key of the vault epoch (§2)                   | file DEK (32)                 | file_id    | `vk:<key_epoch>`                   |

Shared vault keys travel as sealed grants (§8), not as WrappedKeys. The `biometric`, `pin`,
`passkey` and `windows-hello` slots are device-local: they never appear in an AccountBundle (§15.3) and are never sent to a
server.

### 4.3 Password slot

```
PasswordSlot = u8 0x01 ‖ KdfParams(26) ‖ WrappedKey(slot_type "password", kid "pkek")
```

`KEK = Argon2id(password, KdfParams)`, then unwrap. Check order: length `< 1 + 26 + 3`
(`malformed`), version (`unsupported`), KdfParams (§3.1), then §4.1. A wrong password is
`auth_failed`. Changing the password writes a new slot with a new salt.

The KdfParams are not in the AAD: altering them only produces a different KEK, which fails
authentication.

### 4.4 Recovery slot

`RecoverySlot = WrappedKey(wrapping_key = Recovery KEK, key = AMK, slot_type "recovery",
kid "rkek", scope_id = account_id)`.

---

### 4.5 PIN slot

```
PinSlot = u8 0x01 ‖ KdfParams(26) ‖ WrappedKey(slot_type "pin", kid "pinkek")
```

`KEK = Argon2id(UTF-8(pin), KdfParams)`, then unwrap with scope `account_id`. The same layout as
the password slot (§4.3); the slot type in the AAD keeps a password slot from opening as a PIN
slot and the reverse. Writers use the same KdfParams defaults and floor as the password slot
(§3.1: `m_kib = 65536`, `t = 3`, at least `t = 2`) with a fresh salt.

- `pin` is 4–64 ASCII digits (`0`–`9`); anything else is `invalid_argument`, checked before the
  slot is parsed. Check order then follows §4.3: length `< 1 + 26 + 3` (`malformed`), version
  (`unsupported`), KdfParams (§3.1), §4.1. A wrong PIN is `auth_failed`.
- The slot is device-local. Clients MUST keep it only in the OS secure store (Keychain with a
  this-device-only accessibility, Android Keystore-backed storage) and MUST NOT sync it, back it
  up or send it to a server. A short PIN is far weaker than a master password against offline
  guessing, so the slot is only as safe as the store that holds it; clients without an OS secure
  store (the web) MUST NOT offer it.

Client guidance (policy, not wire format; the reference clients implement it):

- PINs are 4–12 digits on every platform and clients reject trivial ones (all one digit,
  ascending or descending runs such as `1234` or `9876`). Where the secure store is not
  hardware-bound (Windows Credential Manager, the Linux Secret Service, a CLI file store) the
  client says that the PIN is protected by the system keychain, not secure hardware. A 4-digit
  PIN has only 10^4 values, so someone who copies a slot out of such a store can try them all
  offline; the 5-attempt limit below only stops guessing inside the client.
- A failure counter lives next to the slot in the secure store. It is incremented **before** each
  attempt (so ending the process mid-attempt still counts) and reset on success. After 5
  consecutive failures the client deletes the slot and the counter and requires the master
  password.
- PIN unlock, and biometric unlock that accepts the device passcode, stop working when the
  master password (or recovery phrase) has not been used on the device for 14 days; the client
  then asks for the master password once. The time of the last master-password use is kept in
  the secure store. When an account has no `password` slot in its `AccountBundle` (§15.3,
  passwordless fast-start), the 14-day password-freshness check does not apply until a master
  password is added; clients MUST ensure at least one hardware-backed unlock slot (or passkey)
  exists before locking and MUST NOT allow disabling the last unlock method without first setting
  a master password or another unlock method.
- The slot wraps the AMK, which a password change or recovery-phrase rotation does not change,
  so the slot would stay valid across both; clients nevertheless delete every quick-unlock slot
  on the device (PIN, passkey, biometric and device-passcode items) after either change, and the
  user sets quick unlock up again — except when adding a master password for the first time on a
  passwordless account or when minting a never-viewed recovery phrase for initial backup. Signing
  out, account deletion and device revocation delete it too.

### 4.6 Passkey slot

```
PasskeySlot = u8 0x01 ‖ prf_salt(32) ‖ u8 rp_id_len ‖ rp_id ‖ u16 cred_id_len ‖ credential_id
              ‖ WrappedKey(slot_type "passkey", kid "pkkek")
KEK         = HKDF(prf_output, "liso/v2/passkey-kek", 32)
```

The KEK comes from a WebAuthn passkey through the PRF extension (WebAuthn Level 3 §10.1.4, CTAP2
`hmac-secret`); then the AMK is unwrapped with scope `account_id`. No new primitive: the
authenticator's HMAC output is input keying material for the §2 HKDF.

| Field           | Value                                                                                                                                                                                                                   |
| --------------- | ----------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `prf_salt`      | `random(32)`. A device's passkey slots for one `rp_id` MAY share one salt, so that a single `get()` with `eval` (several platform APIs have no `evalByCredential`) serves every credential; the output still differs per credential. Clients pass it unchanged as `extensions.prf.eval.first` (create and get); the platform hashes it as WebAuthn specifies (`SHA-256("WebAuthn PRF" ‖ 0x00 ‖ salt)`) before the authenticator sees it. |
| `rp_id`         | the WebAuthn relying party id the credential was created for: 1–253 bytes of `[a-z0-9.-]` (a lowercase host name, no port). `lisovault.com` for the native apps and for the web app on `lisovault.com` or any subdomain of it (so a passkey works in both); the page's own host on any other origin (self-hosted).                   |
| `credential_id` | the credential's raw id, 1–1023 bytes (the WebAuthn maximum). Clients pass it in `allowCredentials`.                                                                                                                  |
| `prf_output`    | `prf.results.first` of a `get()` with that credential and salt: exactly 32 bytes, else `invalid_argument`. It is never stored.                                                                                         |

Open check order: `prf_output` length (`invalid_argument`); slot length `< 1 + 32 + 1`
(`malformed`); version (`unsupported`); `rp_id_len` of 0 or past the end (`malformed`); `rp_id`
characters (`malformed`); fewer than 2 bytes left for `cred_id_len` (`malformed`); `cred_id_len`
of 0, above 1023 or past the end (`malformed`); then §4.1 on the rest. A PRF output from another
credential, another salt or another account is `auth_failed`. Writers reject an out-of-range
`rp_id` or credential id with `invalid_argument`.

The salt, rp id and credential id are not in the AAD (like KdfParams in §4.3): editing any of them
only changes the PRF output the client obtains, which fails authentication.

- The slot is device-local, like §4.5: clients MUST NOT sync it, back it up or send it to a server.
  It MAY live in ordinary app storage where no OS secure store exists (IndexedDB on the web and in
  the browser extension), because opening it needs the authenticator: the stored bytes alone give
  an attacker nothing to guess offline, unlike a PIN slot.
- Clients create the credential with `userVerification: "required"` and `residentKey:
  "preferred"`, and request PRF at create and get. When the authenticator returns no PRF output
  (no `hmac-secret`, or a platform without PRF), no slot is written.
- A device MAY hold several passkey slots (one per credential). The client policy of §4.5 applies
  unchanged except for the failure counter, which is not needed because the authenticator does its
  own user verification and rate limiting: passkey unlock also stops working after 14 days without
  the master password, and a password change, a recovery-phrase rotation, signing out,
  forgotten-password recovery, account deletion and device revocation delete every passkey slot.

### 4.7 Windows Hello item (device-local)

On Windows the `biometric` slot's wrapping key (the biometric KEK, `random(32)`) is kept in an
item that only a Windows Hello check can open. A Windows Hello KeyCredential
(`Windows.Security.Credentials.KeyCredentialManager`) is an RSA-2048 key pair held by the
Microsoft Passport key storage provider, in the TPM where one exists; it signs only after Windows
Hello verifies the user (face, fingerprint or Windows Hello PIN). Its signatures are
RSASSA-PKCS1-v1_5 with SHA-256, which is deterministic, so the same key and challenge always give
the same signature, and the signature is input keying material for the §2 HKDF. No new primitive.

```
WindowsHelloItem = u8 0x01 ‖ challenge(32) ‖ WrappedKey(slot_type "windows-hello", kid "whkek")
KEK              = HKDF(signature, "liso/v2/windows-hello-kek", 32)
```

| Field       | Value                                                                                                  |
| ----------- | ------------------------------------------------------------------------------------------------------ |
| `challenge` | `random(32)`, fresh per item. The client asks the KeyCredential to sign exactly these bytes.          |
| `signature` | the KeyCredential's signature over `challenge`: 64–1024 bytes (256 for RSA-2048), else `invalid_argument`. Never stored. |
| scope_id    | 16 zero bytes: the item belongs to one KeyCredential, not to an account or vault.                     |
| wrapped key | the device secret the item protects (the biometric KEK, 32 bytes).                                    |

Open check order: signature length (`invalid_argument`); item length `< 1 + 32` (`malformed`);
version (`unsupported`); then §4.1 on the rest. A signature from another KeyCredential or over
another challenge is `auth_failed`.

- Writers create the KeyCredential (one per item, named after it, replacing an older one), sign
  the fresh challenge, write the item and keep it in the OS secure store (Windows Credential
  Manager). Without the KeyCredential's private key the stored item gives an attacker nothing to
  guess offline.
- Clients offer it only when Windows Hello is set up (`KeyCredentialManager.IsSupportedAsync`)
  and a TPM is present (the Microsoft Platform Crypto Provider opens), so the private key is
  hardware-bound.
- Windows Hello always accepts its PIN as well as face or fingerprint, so the slot follows the
  device-passcode rules of §4.5: it stops working after 14 days without the master password, and
  every event that deletes quick-unlock slots also deletes the item and its KeyCredential. When
  the signature no longer opens the item (the user reset Windows Hello), the client deletes both
  and asks for the master password.

## 5. Account Keyset

### 5.1 Layout

```
AccountKeyset v4 = u8 0x04 ‖ identity_seed(32) ‖ pq_sharing_seed(32) ‖ pq_id_seed(32) (97 bytes)
```

- Identity key: `Ed25519` from `identity_seed`. Signs device enrollments, key bindings, vault invites, and armored messages.
- Post-quantum sharing key: X-Wing `crypto_kem_seed_keypair(pq_sharing_seed)` (secret key = `pq_sharing_seed`, public key = 1216 bytes). Receives `SealPQ` grants.
- Post-quantum identity key: `ML-DSA-65.KeyGen_internal(pq_id_seed)` (public key = 1952 bytes, secret key = 4032 bytes). Co-signs all hybrid identity statements, invites, and armored signed messages.
- All seeds are `random(32)`. The keyset is stored as a WrappedKey with slot `keyset` (which permits plaintexts up to 1024 bytes).

Decode check order:
1. `len == 0`: `malformed`.
2. Version byte: `0x04` → require `len == 97` (`malformed`); any other version (`0x01`–`0x03`, etc.) → `unsupported`.

---

## 6. Records

```
RecordBlob = u8 0x01 ‖ nonce(24) ‖ AEAD_Enc(record_key, nonce, plaintext, AAD)
AAD        = T("liso/v2/record", vault_id(16), record_id(16), record_type,
               u64(key_epoch), u64(rev))
```

- `record_key = HKDF(vault_key[key_epoch], "liso/v2/record")`.
- `record_type`: 1–64 printable ASCII bytes (e.g. `login`, `note`, `card`).
- `key_epoch` and `rev` are u64. Dart clients are limited to `< 2^63` (VM) and web clients to
  `< 2^53`; servers never assign values that large.
- The whole RecordBlob is at most **262144 bytes (256 KiB)**, so plaintext ≤ 262103 bytes.
  Larger content goes to files. Encrypting more is `too_large`.
- The version byte is not in the AAD; a different version selects a different decoder.

Decrypt check order: length > 262144 (`too_large`), length < 41 (`malformed`), version
(`unsupported`), AEAD (`auth_failed`). Changing any AAD field (vault, record, type, epoch, rev)
gives `auth_failed`; this is what stops the server from swapping records or replaying an older
revision under a newer `rev`.

---

## 7. Files: LISO2F

### 7.1 Header (28 bytes)

```
header = "LISO2F" ‖ 0x00 ‖ 0x01 ‖ file_id(16) ‖ u32(chunk_size)
header_hash = SHA256(header)
```

`chunk_size` MUST be 65536 for vault files. Decoders accept 1 ≤ `chunk_size` ≤ 16777216 (16 MiB),
else `malformed` (vectors use 32).

### 7.2 Chunks

The plaintext `P` is split into `n = max(1, ceil(len(P) / chunk_size))` chunks;
`chunk_i = P[i·cs .. min((i+1)·cs, len(P))]`. An empty file is one empty final chunk. A file whose
length is an exact multiple of `chunk_size` has no extra empty chunk.

```
C_i     = nonce_i(24) ‖ AEAD_Enc(DEK, nonce_i, chunk_i, AAD_i)
AAD_i   = T("liso/v2/file", file_id(16), u64(i), u8(is_final), header_hash)
is_final = 1 if i = n − 1 else 0
file    = header ‖ C_0 ‖ C_1 ‖ ... ‖ C_{n−1}
```

Every non-final `C_i` is exactly `chunk_size + 40` bytes; the final one is 40 to
`chunk_size + 40` bytes. Chunk `i` starts at byte `28 + i·(chunk_size + 40)`, so readers can seek
and uploads can be parallel.

The DEK is `random(32)` per file, stored as a WrappedKey (slot `file-dek`, scope `file_id`) under
the vault's file-wrap key. A modified file gets a new `file_id` and a new DEK.

### 7.3 Decoding

Check order:

1. `len < 28`: `malformed`. Magic `"LISO2F" ‖ 0x00` wrong: `malformed`. Version byte ≠ `0x01`:
   `unsupported`. `chunk_size` out of range: `malformed`.
2. Empty body: `truncated`.
3. Walk the body from offset 0 with `full = chunk_size + 40`. While more than `full` bytes remain,
   take `full` bytes and decrypt as non-final chunk `i`. Then the rest is the final chunk:
   - fewer than 40 bytes: `truncated`;
   - decrypt with `is_final = 1`. If that fails **and** the rest is exactly `full` bytes **and** it
     decrypts with `is_final = 0`, the stream was cut at a chunk boundary: `truncated`. Otherwise
     `auth_failed`.

This detects truncation (final flag), reordering and duplication (index), splicing from another
file (file_id, header_hash), header edits (header_hash) and trailing data (the last segment no
longer authenticates).

Random access: a reader that knows the total length decrypts chunk `i` alone, passing
`is_final = (i = n − 1)`.

---

## 8. Sharing

### 8.1 Post-quantum sealed box (`SealPQ`)

Anonymous hybrid post-quantum sealed box using X-Wing (`X25519 + ML-KEM-768`) + HKDF-SHA256 +
XChaCha20-Poly1305-IETF (overhead = **1162 bytes**):

```
header      = u8 0x02 ‖ u8 0x01                                     (version 2, alg 1 = X-Wing)
(kem_ct,ss) = XWing_Enc(recipient_pq_pk(1216))                      (kem_ct 1120B, ss 32B)
enc_key     = HKDF(ss, "liso/v2/seal-pq/aead-key", 32)
nonce       = random(24)
AAD         = T("liso/v2/seal-pq", header, recipient_pq_pk(1216), kem_ct(1120), context_ad)
ct_tag      = AEAD_Enc(enc_key, nonce, m, AAD)                      (len(m) + 16)
SealPQ      = header(2) ‖ kem_ct(1120) ‖ nonce(24) ‖ ct_tag
```

Open check order (`OpenSealPQ`):
1. `len(pk) ≠ 1216` or `len(sk) ≠ 32`: `invalid_argument`.
2. `len(sealed) < 2`: `malformed`.
3. `sealed[0] ≠ 0x02` or `sealed[1] ≠ 0x01`: `unsupported`.
4. `len(sealed) < 1162`: `malformed`.
5. `ss = XWing_Dec(kem_ct, sk)`, `enc_key = HKDF(ss, "liso/v2/seal-pq/aead-key", 32)` (wipe `ss` and `enc_key` in `finally`), `AEAD_Dec(enc_key, nonce, ct_tag, AAD)` → `auth_failed` on any failure.

### 8.2 Vault key grant

```
Grant = u8 0x01 ‖ vault_id(16) ‖ u64(key_epoch) ‖ vault_key(32)       (57 bytes)
```

### 8.3 Signed invite v3 (hybrid KEM + hybrid Ed25519 + ML-DSA-65 signatures)

```
context_ad   = T("liso/v2/vault-grant", vault_id(16), u64(key_epoch))
sealed_pq    = SealPQ(Grant(57), recipient_pq_sharing_pk(1216), context_ad) (1219 bytes)
message_v3   = T("liso/v3/vault-invite-pq", vault_id(16), u64(key_epoch),
                 inviter_identity_pk(32), inviter_pq_identity_pk(1952),
                 recipient_identity_pk(32), recipient_pq_sharing_pk(1216), sealed_pq(1219))
ed25519_sig  = Ed25519_sign(inviter_identity_sk, message_v3)                (64 bytes)
mldsa65_sig  = ML-DSA-65_sign(inviter_pq_identity_sk, message_v3)           (3309 bytes, hedged)
entry_v3     = b64url(u8 0x03 ‖ sealed_pq(1219) ‖ ed25519_sig(64) ‖ mldsa65_sig(3309))
                                                                            (4593 bytes decoded, 6124 chars)
```

Verification MUST check BOTH `ed25519_sig` and `mldsa65_sig` before calling `OpenSealPQ`, then check
grant length 57 (`malformed`), grant version (`unsupported`), and grant `vault_id` and `key_epoch`
equal the signed ones (`auth_failed`). Re-keying after member removal sends a new grant per remaining
member with the new epoch.

**Decoding entries.** Only v3 entries (4593 bytes decoded / 6124 base64url chars, starting with
`0x03`) are accepted. Any other length is `malformed`; a 4593-byte entry with a version byte other
than `0x03` is `unsupported`.

### 8.4 Account key binding

Every account binds its classical and post-quantum keys with a cross-signed v2 key binding:

```json
{"account_id": "<uuid>", "identity_pubkey": "<43>", "pq_identity_pubkey": "<2603>", "pq_sharing_pubkey": "<1622>", "v": 2}
```

Signed by BOTH `identity_sk` (`purpose: "key_binding"` → `key_binding_sig`) AND `pq_identity_sk`
(`purpose: "key_binding_pq"` → `pq_key_binding_sig`).

Clients MUST verify both key-binding signatures before trusting `pq_sharing_pubkey` / `pq_identity_pubkey`
and MUST refuse any server response that alters or strips a previously pinned key.

---

## 9. Safety Number and Liso ID

### 9.1 Safety Number v2 (post-quantum hybrid identity)

```
fp(ed_pk, pq_pk) = SHA256(T("liso/v3/identity-fingerprint", ed_pk(32), pq_pk(1952)))
(lo, hi)         = the two 32-byte fingerprints in lexicographic byte order
h                = SHA256(T("liso/v3/safety-number", lo, hi))
group_k          = u32(h[4k .. 4k+4]) mod 100000, as 5 decimal digits with leading zeros, k = 0..7
SN_v2            = group_0 ‖ " " ‖ group_1 ‖ ... ‖ " " ‖ group_7         (47 characters)
```

Both parties compute the same number. Users compare it in person or over a trusted channel.

### 9.2 Liso ID

```
h  = SHA256(T("liso/v3/liso-id", identity_pk(32), pq_identity_pk(1952)))
b  = base32(h[0..10])                                                    (16 characters)
ID = b[0..4] ‖ "-" ‖ b[4..8] ‖ "-" ‖ b[8..12] ‖ "-" ‖ b[12..16]
```

A short, typeable handle bound to both identity keys. It is not a security check; Safety Numbers are.

---

## 10. Signatures

### 10.1 Device enrollment (legacy binary format — unused on the wire)

> Note: On the wire, device enrollment signs canonical JSON (`§15.1`, purpose `device_enroll` and
> `device_possession`). The binary tuple below is retained only for test-vector backwards
> compatibility.

```
statement = T("liso/v2/device-enrollment", account_id(16), device_id(16), device_pk(32),
              platform, u64(created_at_ms))
signature = Ed25519_sign(identity_sk, statement)
```

`platform` is one of `ios`, `android`, `macos`, `windows`, `linux`, `web`, `extension`, `cli`.
`created_at_ms` is Unix time in milliseconds. `device_pk` is the device's Ed25519 key from the OS
keystore. The server verifies with the account's registered identity key before accepting the
device.

### 10.2 Challenge signing

```
message   = T("liso/v2/auth-challenge", purpose, server_origin, subject_id(16),
              challenge(32), u64(expires_at_ms))
signature = Ed25519_sign(signer_sk, message)
```

| purpose          | signer                 | subject_id |
| ---------------- | ---------------------- | ---------- |
| `device-session` | device key             | device_id  |
| `recovery-login` | Recovery Auth Key (§2) | account_id |

`server_origin` is the sync server origin as the client connects to it, lowercase, no trailing
slash (e.g. `https://sync.example.com`), 1–255 printable ASCII bytes; it binds the response to one
server. `challenge` is `random(32)` from the server, single use. `expires_at_ms` is chosen by the
server and checked by it. A valid response yields a 5-minute access token.

### 10.3 Hybrid canonical wire signatures and dual-seed device keys

Every account and device holds both an `Ed25519` key and a post-quantum `ML-DSA-65` key
(`pq_identity_pubkey`, `pq_device_pubkey`, and `pq_recovery_auth_pubkey`). Every canonical JSON wire
statement (§15.1) MUST be co-signed over the exact same `signingBytes(purpose, statement)` with BOTH
`Ed25519` and `ML-DSA-65` (hedged). Servers and clients MUST reject any request that omits either
half or fails either verification.

- Error codes (servers):
  - `invalid_signature` (HTTP 401): a missing or failing Ed25519 or ML-DSA-65 signature.
  - `validation_failed` (HTTP 400): malformed or missing required PQ key or signature fields.

  Client libraries report signature failures as `auth_failed`.
- Purposes: the ML-DSA half of a wire statement uses the same `purpose` as the Ed25519 half, with
  one exception: the account key binding (§8.4) uses `key_binding` for Ed25519 and
  `key_binding_pq` for ML-DSA-65, so a key-binding signature can never be replayed across halves.
- Purpose list (contracts `SIGNATURE_PURPOSES`): `auth`, `recovery_auth`, `register`,
  `device_enroll`, `device_possession`, `vault_invite`, `account_delete`, `recovery_rotate`,
  `pairing_code`, `pairing_join`, `key_binding`, `key_binding_pq`, `account_moved` (§15.10) and
  `agent_approval` (§15.11). A signature made
  for one purpose never verifies under another, because the purpose is part of the signed bytes.

Local device keystore dual-seed format (65 bytes, required for all devices):

```
DeviceSeed v2 = u8 0x02 ‖ ed25519_seed(32) ‖ mldsa65_seed(32)               (65 bytes)
```

Every device holds both an Ed25519 and an ML-DSA-65 device key. A browser client MAY keep the
Ed25519 key as a non-extractable WebCrypto key and the ML-DSA-65 seed encrypted at rest under a
non-extractable AES-256-GCM key instead of storing `DeviceSeed v2`. This is local storage only;
the public keys, signatures and wire format are identical.

---

## 11. `.liso` export

### 11.1 Header (54 bytes)

```
header = "LISO2E" ‖ 0x00 ‖ 0x01 ‖ KdfParams(26) ‖ export_id(16) ‖ u32(chunk_size)
```

### 11.2 Body

`key = Argon2id(passphrase, KdfParams)`. The body is chunked exactly as §7.2 with the domain label
`"liso/v2/export"` in place of `"liso/v2/file"`, `export_id` in place of `file_id`, and
`header_hash = SHA256(header)` over the 54-byte header. The plaintext is opaque here; its schema
(UTF-8 JSON) is defined by `packages/contracts`.

Decode check order: `len < 54` (`malformed`), magic (`malformed`), version (`unsupported`),
KdfParams (§3.1), chunk size (`malformed`), then §7.3 step 2 onward. A wrong passphrase is
`auth_failed`. KdfParams sit in the header, so the header hash also authenticates them.

---

## 12. Cipher Tool v2

### 12.1 Keys

| mode              | key                                                            |
| ----------------- | -------------------------------------------------------------- |
| `0x01` AMK        | `HKDF(AMK, "liso/v2/cipher-tool")`: for the user's own devices |
| `0x02` passphrase | `Argon2id(passphrase, KdfParams)`: for recipients without Liso |

`KeyPrefix = u8 mode` for mode 1, `u8 0x02 ‖ KdfParams(26)` for mode 2.

### 12.2 Text: LISO2T

```
body    = u8 0x01 ‖ KeyPrefix ‖ nonce(24) ‖ AEAD_Enc(key, nonce, UTF-8(text), AAD)
AAD     = T("liso/v2/cipher-tool/text", u8 0x01 ‖ KeyPrefix)
armored = "LISO2T:" ‖ base64url(body)
```

Plaintext at most 1 MiB (`too_large`). Decoders trim surrounding ASCII whitespace. Check order:
prefix (`malformed`), base64url (§0.2), empty body (`malformed`), version (`unsupported`), missing
mode byte (`malformed`), mode (`unsupported` if not 1 or 2), for mode 2 KdfParams present (`malformed`) and valid (§3.1), the
needed secret supplied (`invalid_argument`), remaining length `< 40` (`malformed`), AEAD
(`auth_failed`), UTF-8 (`malformed`).

### 12.3 Files: LISO2C

```
file = "LISO2C" ‖ 0x00 ‖ 0x01 ‖ KeyPrefix ‖ LISO2F stream (§7) with DEK = cipher tool key
```

The inner LISO2F stream has its own random `file_id` and header. The key prefix is not
authenticated directly; changing it changes the key, which fails authentication. Check order:
`len < 9` or bad magic (`malformed`), version (`unsupported`), key prefix as §12.2, then §7.3.

### 12.4 Detection

| Input                                           | Result                                                                            |
| ----------------------------------------------- | --------------------------------------------------------------------------------- |
| text starting (after trimming) with `LISO2T:`   | `liso2t`                                                                          |
| bytes starting `"LISO2C" 0x00`                  | `liso2c`                                                                          |
| bytes starting `"LISO2F" 0x00`                  | `liso2f` (a raw vault file)                                                       |
| bytes starting `"LISO2E" 0x00`                  | `liso2e` (an export)                                                              |
| bytes starting with the 7 ASCII bytes `LISO2T:` | `liso2t`                                                                          |
| anything else                                   | `unknown`: possibly headerless v1 Cipher Tool output, offered to `liso_legacy_v1` |

---

## 13. Emergency Kit QR payload

```
body = u8 0x01 ‖ account_id(16) ‖ u8(len(entropy)) ‖ entropy ‖ u16(len(url)) ‖ url
kit  = "LISO2K:" ‖ base64url(body ‖ SHA256(body)[0..4])
```

- `entropy`: the recovery phrase's BIP-39 entropy, 16 or 32 bytes (the phrase is recomputed with
  §1.3, which keeps the QR small).
- `url`: UTF-8 sync server URL, 0–1024 bytes; empty means the default Liso Cloud.
- The 4-byte checksum catches copy errors when the text is typed or OCR'd; QR codes have their own
  error correction.

Decode check order: trim, prefix (`malformed`), base64url (§0.2), length `< 1+16+1+16+2+4`
(`malformed`), checksum (`invalid_checksum`), version (`unsupported`), entropy length 16 or 32
(`malformed`), url length field consistent with the remaining bytes and ≤ 1024 (`malformed`),
UTF-8 (`malformed`).

The kit is as sensitive as the phrase. The app builds the PDF and QR on device and never uploads
them.

---

## 14. Vectors

`vectors/*.json` are generated by `scripts/gen-vectors.ts` from the TypeScript implementation with
fixed inputs (every key, salt and nonce is `HKDF(ikm = "liso-crypto-spec/vectors", info = label, L)`
for a per-field label, see the script) and committed.
`pnpm --filter @liso/crypto-spec test` regenerates them in memory and fails if the committed files
differ. Binary fields are lowercase hex; u64 fields are decimal strings.

| File                 | Covers                                                                   | Negative cases                                                                                                                                                |
| -------------------- | ------------------------------------------------------------------------ | ------------------------------------------------------------------------------------------------------------------------------------------------------------- |
| `encoding.json`      | §0 tuples, base64url, base32, UUID                                       | padding, foreign alphabet, whitespace, bad length, non-zero trailing bits                                                                                     |
| `bip39.json`         | §1: 24 official Trezor vectors, Liso cases, normalization, wordlist hash | word count, unknown word, checksum, non-ASCII, empty                                                                                                          |
| `derive.json`        | §2 and RFC 5869 A.1/A.3                                                  |                                                                                                                                                               |
| `argon2id.json`      | §3 incl. the default m=64 MiB t=3                                        | bad alg, p=2, memory and iteration bounds, short block                                                                                                        |
| `keywrap.json`       | §4, §5 incl. the PIN slot (§4.5), the passkey slot (§4.6) and the Windows Hello item (§4.7) | wrong key, slot, scope, kid edit, bit flips, version, alg, truncation, wrong password or PIN, salt edit, password slot as PIN slot, malformed PIN; passkey: wrong PRF output or account, other slot type, rp id and credential id lengths, short PRF output; Windows Hello item: wrong signature, bit flip, other slot type, version, truncation, short signature |
| `record.json`        | §6                                                                       | tampered AAD (each field), wrong key, bit flips, version, short, oversize                                                                                     |
| `file.json`          | §7 incl. a 150 000-byte file at 64 KiB chunks, random-access chunks      | truncation (boundary, partial, mid-chunk, header only), reordering, duplication, splicing, trailing data, wrong key, header edits, magic, version, chunk size |
| `sharing.json`       | §8 (sealed boxes made with a fixed ephemeral key)                        | tampering, wrong recipient, bad signature, context mismatch, grant mismatch under a valid signature                                                           |
| `identity.json`      | §9                                                                       |                                                                                                                                                               |
| `signatures.json`    | §10 and RFC 8032 test 1                                                  | every field changed, bit flip, wrong signer                                                                                                                   |
| `export.json`        | §11                                                                      | wrong passphrase, truncation, salt/id edits, DoS bound, magic, version, bit flip                                                                              |
| `cipher-tool.json`   | §12 incl. detection                                                      | wrong key/passphrase, bit flip, mode edits, version, prefix, base64url, missing secret, truncation                                                            |
| `emergency-kit.json` | §13                                                                      | checksum, prefix, version, entropy length, url length, short                                                                                                  |
| `wire.json`          | §15: WrappedKey/slot/bundle JSON, vault key entries, Liso ID, pairing    | WrappedKey JSON edits, unsigned/truncated/mis-signed shared entries, wrong epoch/vault, malformed pairing grants                                              |
| `send-and-signing.json` | §16 Liso Send v1 (`liso.send.v1`) and §17 Armored Ed25519 Signed Messages | tampered ciphertext, wrong key, wrong/missing password, tampered message, CRLF normalization, quoted signature marker                                         |
| `agent-approval.json` | §15.11 approval key, request AEAD and request hash, answer signing bytes and hybrid signatures | wrong key, each AAD field, bit flip, short nonce, oversize, plaintext `v`, mismatched `expires_at` and requester; answer: each field changed, out-of-range limits, decision/seconds mismatch, wrong signer; trust answers and the §15.12 trust key and MAC |

`wire.json` is consumed by the SDKs (`dart/liso_sdk/test/wire_vectors_test.dart`,
`packages/liso-sync-ts/test/crosslang.test.ts`), since the JSON mapping lives there.

---

## 15. Wire encodings

The sync protocol (`packages/contracts`) is JSON. This section fixes how the binary objects above
travel in it, so that an account created by one implementation can be recovered, read, written
and paired by any other. It adds no primitive. Vectors: `vectors/wire.json`.

### 15.1 General rules

- Every binary field in JSON is **base64url without padding** (§0.2), decoded strictly.
- Identifiers are lowercase UUID text (§0.3) in JSON and their 16 raw bytes in every AAD, scope
  and grant. Record ids of singleton records are the fixed UUIDs of `SINGLETON_RECORD_IDS`
  (contracts `records.ts`); `item`, `folder` and `template` records use their payload `id`, and
  `file_manifest` records their `file_id`.
- Key epochs are positive integers starting at **1**. In `sealed_vault_keys` maps they are the
  decimal string with no leading zeros (`"1"`, `"2"`, `"10"`).
- **Canonical JSON** is contracts `canonicalJson`: object keys sorted by UTF-16 code unit, no
  whitespace, strings as `JSON.stringify` writes them, safe integers only, keys whose value is
  absent dropped. Signed statements are signed over
  `signingBytes(purpose, statement) = utf8("liso/v2/sig/" ‖ purpose ‖ "\n" ‖ canonicalJson(statement))`
  (contracts `canonical.ts`, fixtures `packages/contracts/fixtures/canonical.json`).
- Records: `ciphertext` is base64url of the §6 RecordBlob, whose plaintext is the canonical record
  JSON of contracts `encodeRecordPlaintext`; the AAD uses the mutation's `record_type`,
  `key_epoch` and `rev = expected_rev + 1`.

### 15.2 WrappedKey

A §4.1 WrappedKey `u8 v ‖ u8 alg ‖ u8 kid_len ‖ kid ‖ nonce(24) ‖ ct` maps to the contracts object

```
{"v": v, "alg": "xchacha20poly1305-ietf", "kid": kid, "nonce": b64url(nonce), "ct": b64url(ct)}
```

`ct` includes the 16-byte tag. Decoding rebuilds the binary form and unwraps it, so the AAD
authenticates the header. Decoders reject, before unwrapping: `alg` other than
`"xchacha20poly1305-ietf"` or `v ≠ 1` (`unsupported`); a `kid` of 0 or more than 64 UTF-8 bytes,
a nonce that does not decode to 24 bytes, or any non-canonical base64url (`malformed`).

### 15.3 Account bundle and slots

```
AccountBundle = {"format": 1, "slots": [RecoverySlot, PasswordSlot?], "wrapped_keyset": WrappedKey}
RecoverySlot  = {"type": "recovery", "wrapped_amk": WrappedKey(§4.4)}
PasswordSlot  = {"type": "password", "wrapped_amk": WrappedKey(§4.3 inner),
                 "kdf": {"alg": "argon2id", "m_kib": m_kib, "t": t, "p": p, "salt": b64url(salt)}}
```

- The password slot's binary form (§4.3) is `0x01 ‖ KdfParams(alg = 0x01, m_kib, t, p, salt) ‖
  WrappedKey`; the JSON splits it into `kdf` and `wrapped_amk` without loss.
- `wrapped_keyset` is the §5 keyset wrapped under the AMK (slot `keyset`, kid `amk`, scope
  `account_id`).
- Writers put the recovery slot first. Readers find slots by `type`, not position. Biometric,
  PIN and passkey slots (§4.2, §4.5, §4.6) never leave the device.
- After unwrapping the keyset, clients MUST check that its identity public key equals the
  account's `identity_pubkey`.

### 15.4 Personal vault keys

For a vault with `kind: "personal"`, `sealed_vault_keys[epoch]` is `b64url(WrappedKey)` of that
epoch's vault key under the AMK: slot `vault-key`, kid `amk`, scope `vault_id` (§4.2). It is the
whole binary WrappedKey, not the JSON object.

### 15.5 Shared vault keys

For a vault with `kind: "shared"`, every `sealed_vault_keys` value (in vault creation, invites,
member rows and key rotations) is

```
entry_v3 = b64url(0x03 ‖ sealed_pq(1219) ‖ ed25519_sig(64) ‖ mldsa65_sig(3309))         (4593 bytes / 6124 chars)
```

with `sealed_pq` the §8.1 `SealPQ` Grant to the recipient's `pq_sharing_pubkey` and both signatures
computed over §8.3 `message_v3`. The signer is the account that produced the key entry: the vault
creator for its own epoch-1 entry (signer = recipient), the inviter for invite entries, or the
owner/admin that rotated the key.

A reader checks, in order: decoded length is 4593 (any other length is `malformed`), the version
byte is `0x03` (`unsupported` when wrong), BOTH signatures with a **trusted** signer hybrid identity
(`auth_failed`), then §8.3 (`OpenSealPQ`, grant length and version, grant `vault_id` and `key_epoch`
equal the expected ones). Trusted signer keys are the reader's own identity keys, the inviter's keys
the user verified (Safety Number v2 or Liso ID) when accepting the invite, and keys of the vault's
owner and admins pinned on first use after verifying their §8.4 key binding and checking that each
account's Liso ID (§9.2) matches both identity keys. A pinned key that later changes is never
trusted. Readers MAY re-wrap opened shared keys locally under the AMK (§15.4 format); such copies
never go on the wire.

In `KeyRotation.sealed_vault_keys` the map key is the recipient's `account_id` and the epoch is
`new_epoch`; everywhere else the map key is the epoch.

### 15.6 Liso ID

On the wire (`liso_id` in register requests, account info and lookups) the Liso ID is the §9.2 ID
**without dashes**: 16 characters of `[A-Z2-7]`. Clients show it as `XXXX-XXXX-XXXX-XXXX` and
accept typed input with or without dashes, spaces and lowercase letters.

At registration (`POST /v1/accounts`) the server recomputes the §9.2 ID from `identity_pubkey`
and `pq_identity_pubkey` and rejects a request whose `liso_id` differs with 400
`validation_failed`. So nobody can register someone else's Liso ID on a server before them.

### 15.7 QR device pairing (v2, post-quantum X-Wing)

The transport is contracts `pairing.ts` (PLAN §5.3). The cryptographic transcript is:

1. **Ephemeral key & QR.** New device generates `eph_sk = random(32)`, `eph_pub = XWing_Pub(eph_sk)`
   (1216 bytes), `eph_pub_hash = SHA256(eph_pub)` (32 bytes). Posts `{kem: "xwing", eph_pub: b64url(eph_pub), platform, device_name?}` to `POST /v1/pairing`.
   Shows `canonicalJson({"v": 2, "kem": "xwing", "pairing_id": <64 hex>, "eph_pub_hash": b64url(eph_pub_hash), "server_url": <origin>})`.
   Readers parse it as JSON and validate it as `PairingQr`.
2. **Code.** The approver picks a code of exactly **6 ASCII digits**, uniformly from
   `000000`–`999999` (leading zeros kept), and shows it. Before use, typed input has every
   whitespace character removed.
3. **Peer binding.** Approver checks `peer_info.pairing_id == qr.pairing_id`, `peer_info.kem == "xwing"`,
   `len(fromB64Url(peer_info.eph_pub)) == 1216`, and constant-time
   `SHA256(fromB64Url(peer_info.eph_pub)) == fromB64Url(qr.eph_pub_hash)`.
4. **Code proof.** `mac = HMAC-SHA256(utf8(code), signingBytes("pairing_code", {"eph_pub_hash", "kem": "xwing", "pairing_id", "platform"}))`
   as `b64url(mac)` (32 bytes) in `code_proof`. The approver recomputes the MAC and compares in
   constant time; a `mac` that is not valid base64url or not 32 bytes is a failed attempt. The
   approver MUST NOT treat the server's `code_verdict` as authoritative: it releases the grant only
   when its **own** comparison succeeded, MUST cancel after **3 locally failed proofs** whatever
   `attempts_left` the server reports, and SHOULD cancel when the server reports `ok` for a proof
   it rejected.
5. **Grant.**
   `G = canonicalJson({"v": 2, "kind": "liso-pairing-grant", "pairing_id": <64 hex>, "account_id": <uuid>, "amk": b64url(AMK), "account": <AccountInfo>})`
   `context_ad = T("liso/v2/pairing-grant", fromHex(pairing_id))`
   `grant.sealed = b64url(SealPQ(utf8(G), eph_pub, context_ad))`
   New device opens with `OpenSealPQ(..., context_ad)`, requires `G.v == 2`, `G.kind == "liso-pairing-grant"`,
   `G.pairing_id == pairing_id`, `G.account.account_id == G.account_id`, 32-byte AMK, unwraps keyset,
   verifies both identity keys (`identity_pubkey` and `pq_identity_pubkey`), enrolls its dual-seed
   device key (`DeviceSeed v2`), and wipes `eph_sk` and grant.

#### Approver-initiated pairing (`mode: "offer"`)

When the signed-in approver shows the QR code (for example a desktop showing a QR for a phone to
scan):

1. **Offer & QR.** After re-authentication, the approver generates `join_key = random(32)` (kept
   only in the QR, never sent to the server) and calls `POST /v1/pairing/offer` to open a 120 s
   session bound to its account (`{pairing_id, expires_at}`), connects to
   `GET /v1/pairing/:pairing_id/ws` with `hello_approver`, and shows
   `canonicalJson({"v": 2, "mode": "offer", "pairing_id": <64 hex>, "join_key": b64url(join_key), "server_url": <origin>})`.
2. **Join proof.** The new device scans the QR, generates `eph_sk = random(32)`,
   `eph_pub = XWing_Pub(eph_sk)` (1216 bytes), `eph_pub_hash = SHA256(eph_pub)` (32 bytes), and
   computes `join_mac = HMAC-SHA256(join_key, signingBytes("pairing_join", {"eph_pub_hash", "kem": "xwing", "pairing_id", "platform"}))`.
   It connects to `qr.server_url`'s `/v1/pairing/:pairing_id/ws` and sends
   `hello_join {kem: "xwing", eph_pub, platform, device_name?, join_mac: b64url(join_mac)}`.
3. **Peer binding & confirmation.** The server relays `peer_info` (including `join_mac` and
   server-observed location) to the approver. The approver checks `pairing_id`, `kem == "xwing"`,
   `len(fromB64Url(eph_pub)) == 1216`, recomputes `join_mac` with its local `join_key`, and
   compares in constant time; any mismatch MUST cancel immediately. After the user confirms the
   joining device's platform, name and location, the approver sends `code_result {ok: true}` and
   the same step-5 `grant {sealed}` (sealed to `eph_pub` with `context_ad`). Both sides wipe
   `join_key` and `eph_sk` on completion or close.

### 15.8 Files

A vault file is a §7 LISO2F stream with `chunk_size` 65536 under a random DEK, and a
`file_manifest` record (record id = `file_id`):

```
{"type": "file_manifest", "schema": 2, "file_id": <uuid>, "name": ..., "folder_id"?: <uuid>,
 "mime": ..., "size": <plaintext bytes>, "chunk_size": 65536,
 "sealed_dek": b64url(WrappedKey(file-wrap key of epoch e, DEK, slot "file-dek",
                                 kid "vk:<e>", scope file_id)),
 "sha256_plaintext": <64 lowercase hex chars of SHA256(plaintext)>, "created_at": <ms>}
```

The encrypted stream never changes: new contents are a new file with a new `file_id`. Only the
manifest's `name` and `folder_id` (its folder in the vault, omitted at the root; schema 1
manifests have none) may be rewritten, by re-encrypting the record as usual (§6).

`e` is the vault's current epoch at upload time; readers take the epoch from the kid (`vk:` and a
positive decimal integer, else `malformed`). The encrypted stream is uploaded through the Worker as
multipart parts numbered from 1, each exactly 8 MiB (`LIMITS.filePartBytes`) except the last, and
committed by the manifest's mutation listing the id in `file_ids`. Readers check the stream's
`file_id` against the manifest and the plaintext SHA-256 after a full download; range reads
decrypt single chunks (§7.3 random access).

### 15.9 Emergency access key entries

Emergency access (view only) reuses §15.5 unchanged: it adds no format and no primitive. For
each vault the grantor owns and each epoch key the grantor's device holds, the grantor's client
uploads (contracts `EmergencyKeyEntry`, `POST /v1/emergency/contacts/:grant_id/confirm` and
`.../keys`)

```
entry_v3 = b64url(0x03 ‖ sealed_pq(1219) ‖ ed25519_sig(64) ‖ mldsa65_sig(3309))         (4593 bytes / 6124 chars)
```

exactly as in §15.5, with the grantor as signer and the trusted contact as recipient
(`recipient_identity_pk` / `recipient_pq_sharing_pk` are the contact's keys from the account
lookup), for both personal and shared vaults. The server stores the entries and serves them
(`EmergencyVault.sealed_vault_keys`, epoch → entry) only after the grant is approved.

- The grantor seals only after comparing the contact's Safety Number (§9.1) and marking it
  verified; the contact opens entries only with the grantor's identity key, checked through
  the Liso ID (§9.2) and Safety Number. Reader checks are those of §15.5 with the grantor as the
  only trusted signer.
- Personal vault keys travel this way too, so an emergency entry is never an AMK-wrapped §15.4
  entry and the contact never learns the grantor's AMK or keyset.
- The wait period is enforced by the server, which holds the ciphertext: a malicious server
  could release it early. This is inherent to any escrow without the grantor online (Bitwarden
  makes the same trade-off); revoking deletes the entries, and the grantor should rotate the
  affected vault keys (new epoch) after access was used, since the contact may keep what it
  read.
- Vectors: the §15.5 shared entries in `wire.json` cover these bytes; no separate vectors.

### 15.10 Account moved

An account can move to another server and keep its identity: the same `account_id`, keys, Liso
ID, bundle and device keys. The old server learns where it went from a statement signed by the
account's identity keys. This adds one signature purpose and no primitive.

**Statement.** Contracts `AccountMovedStatement`, signed with purpose `account_moved`:

```
AccountMovedStatement = {challenge, account_id, to_server, moved_at}
msg          = signingBytes("account_moved", AccountMovedStatement)
signature    = Ed25519_sign(identity_sk, msg)
pq_signature = MLDSA65_sign(pq_identity_sk, msg)                         (hedged, §10.3)
```

- `challenge`: a fresh single-use challenge from the old server (`POST /v1/auth/challenge`).
- `account_id`: the account's id. The client does not send it; the server fills it in from the
  session.
- `to_server`: the base URL of the new server, at most 2048 characters.
- `moved_at`: Unix time in milliseconds.

Both signatures are required, as for every wire statement (§10.3). Fixture:
`packages/contracts/fixtures/canonical.json` (`account_moved`).

**Server.** `POST /v1/account/moved` takes contracts `AccountMovedRequest`
`{challenge, to_server, moved_at, signature, pq_signature}` from an authenticated, active device.
The server:

1. Rejects a `to_server` that is not an `https:` URL, unless its host is `localhost` or
   `127.0.0.1` (400 `validation_failed`).
2. Verifies both signatures with the account's registered `identity_pubkey` and
   `pq_identity_pubkey`, and consumes the challenge.
3. Stores the notice, contracts `AccountMovedNotice` = the statement plus `signature` and
   `pq_signature`, and returns `{moved: notice}`. `GET /v1/account/moved` returns the same, or
   `{moved: null}`.
4. Keeps a tombstone row (D1 `moved_accounts`): `account_id`, both recovery-auth public keys, the
   hybrid public keys of the account's active devices, the notice, and an expiry one year after
   the call. The row outlives `DELETE /v1/account`. Each
   call prunes expired rows.

After that:

- Access tokens issued for the account carry a moved claim. Writes made with them (`POST`, `PUT`
  and `DELETE` under `/v1/vaults`, `/v1/sends`, `/v1/emergency`, `/v1/registration-invites` and
  `/v1/account/bundle`) get 409 `account_moved`. Tokens issued before the call stay valid until
  they expire (5 minutes, §10.2). Reads keep working, so devices can still sync down and find
  the notice.
- Device enrollment and recovery login get 409 `account_moved`. Recovery login checks the
  recovery signature first.
- Once the account is deleted, a session request signed (both signatures, purpose `auth`) by one
  of the devices kept in the tombstone, or a recovery request signed by the kept recovery keys,
  gets 409 `account_moved` with the notice. Every other request gets the uniform 401 (audit
  S4b), so an account id or recovery public key alone reveals nothing.
- Every `account_moved` error carries the notice in `error.details.notice`.
- `/v1/meta` reports `capabilities.moved_notice: true`.

**Encrypted notice.** The moving device also writes the settings-record pref `account.moved` in
the account's personal vault (§6), so servers without `moved_notice` work too:

```
{"to_server": url, "moved_at": ms, "from_device"?: name,
 "vault_map"?: {old_vault_id: new_vault_id}, "dropped"?: [vault_id]}
```

`vault_map` lists vaults that got a new id on the new server. `dropped` lists vaults that did not
move. The record AEAD under the personal vault key authenticates it, so only the account's own
devices can write or read it. It is not signed.

**Clients.**

- Before following a server notice (a 409 `account_moved` or `GET /v1/account/moved`), a client
  MUST check that `account_id` is its own and verify both signatures over
  `signingBytes("account_moved", {challenge, account_id, to_server, moved_at})` with the
  account's identity keys. It ignores a notice that fails either check. The server is not
  trusted to say where the account went.
- A client MUST NOT follow a `to_server` that is not `https:`, except `localhost` and
  `127.0.0.1` for development.
- Following enrolls the device on `to_server` with its existing device keys (§10.3,
  `device_enroll` and `device_possession`), then pulls the account from there. No new key is
  made.
- A client that knows of a notice does not wipe itself when the old server signs it out; it
  follows instead.

### 15.11 Agent approvals

When `liso mcp` or `liso serve` needs the user's OK, it can ask the account's other devices
through the sync server. The server relays an encrypted request and a signed answer and can
neither read the request nor forge the answer. This adds one HKDF label (§2) and one signature
purpose (§10.3) and no primitive. Transport: contracts `approvals.ts`. Vectors:
`vectors/agent-approval.json`.

**Request.**

```
approval_key = HKDF(AMK, "liso/v2/agent-approval", 32)                          (§2)
aad          = T("liso/v2/agent-approval", account_id(16), approval_id(16),
                 requester_device_id(16), u64(expires_at_ms))
plaintext    = utf8(canonicalJson(ApprovalRequestPlaintext))                    (§15.1)
nonce        = random(24)
ciphertext   = AEAD_Enc(approval_key, nonce, plaintext, aad)
request_hash = SHA256(plaintext)                                                (32 bytes)
```

- `approval_id` is a fresh UUID chosen by the requesting device for each request.
  `requester_device_id` is that device's id. `expires_at_ms` is Unix time in milliseconds, 120 s
  after `requested_at`.
- `ciphertext` is at most **8192 bytes** (so `plaintext` is at most 8176 bytes); larger is
  `too_large`.
- The request travels as contracts `ApprovalCreateRequest`
  `{approval_id, nonce: b64url(nonce), ciphertext: b64url(ciphertext), expires_at}`. The server
  takes `account_id` and `requester_device_id` from the session.
- `request_hash` is computed over the exact plaintext bytes that were sealed (writer) or opened
  (reader), never over a re-encoding.

`ApprovalRequestPlaintext` (contracts) is a canonical JSON object. Optional fields are omitted,
not `null`. It mirrors the desktop IPC request (`dart/cli` README, "Desktop app approval
protocol"), so apps render both with one model:

| Field               | Value                                                                                  |
| ------------------- | -------------------------------------------------------------------------------------- |
| `v`                 | `1`                                                                                    |
| `action`            | `read`, `write`, `create`, `delete`, `share`, `exec` or `external`                     |
| `tool`, `profile`   | the MCP tool and the agent profile name                                                |
| `client`            | `{name, version}` of the MCP client                                                    |
| `item`?             | `{id, title, vault_id, vault, folder?}`                                                |
| `field`?            | the field the agent asks for                                                           |
| `reason`?, `detail`? | the agent's reason and extra detail (untrusted text, shown quoted)                    |
| `requested_at`      | Unix time in milliseconds                                                              |
| `expires_at`        | Unix time in milliseconds; equal to `expires_at_ms` in the AAD                         |
| `nonce_b64`         | base64url of `random(16)`                                                              |
| `requester`         | `{device_id, hostname}`; `device_id` equals `requester_device_id` in the AAD           |
| `grantable`         | `true` when an "Allow for ..." answer is honored for this action                       |
| `max_grant_seconds` | the longest grant the CLI honors, 0 to 28800                                           |
| `max_trust_seconds`? | the longest "Trust this agent" answer the CLI honors, 1 to 86400; omitted when trust is not offered for this request |

A reader (approver device) checks, in order: `ciphertext` length at most 8192 (`too_large`),
`nonce` is 24 bytes (`malformed`), `ciphertext` at least 16 bytes (`malformed`), AEAD with the
AAD rebuilt from the account id, the approval id, the server-reported requester device id and
`expires_at` (`auth_failed`), the plaintext is UTF-8 JSON with an object at the top
(`malformed`), `v = 1` (`unsupported`), then `expires_at` and `requester.device_id` equal the
AAD values (`malformed`). Writers check the same plaintext rules before sealing. Texts are
untrusted: apps strip control and bidi characters and show them quoted.

**Answer.** Contracts `ApprovalAnswerStatement`, signed by the approver **device** keys with
purpose `agent_approval`:

```
ApprovalAnswerStatement = {v: 1, account_id, approval_id, request_hash, requester_device_id,
                           approver_device_id, decision, grant_seconds, pause_seconds, decided_at,
                           trust_seconds?}
msg          = signingBytes("agent_approval", ApprovalAnswerStatement)          (§15.1)
signature    = Ed25519_sign(device_sk, msg)
pq_signature = MLDSA65_sign(pq_device_sk, msg)                                  (hedged, §10.3)
```

| Field                                                              | Rule                                                        |
| ------------------------------------------------------------------ | ----------------------------------------------------------- |
| `v`                                                                | `1`                                                         |
| `account_id`, `approval_id`, `requester_device_id`, `approver_device_id` | lowercase UUID text (§0.3)                            |
| `request_hash`                                                     | `b64url(request_hash)`, 43 characters (32 bytes)            |
| `decision`                                                         | `"approve"` or `"deny"`                                     |
| `grant_seconds`                                                    | integer 0 to 28800; MUST be 0 when `decision` is `deny`     |
| `pause_seconds`                                                    | integer 0 to 86400; MUST be 0 when `decision` is `approve`  |
| `decided_at`                                                       | Unix time in milliseconds                                   |
| `trust_seconds`?                                                   | integer 1 to 86400, omitted when 0; only with `decision` `approve` and `grant_seconds` 0 |

Implementations refuse to sign a statement that breaks a rule (`invalid_argument`), and
verification of such a statement returns false. The answer travels as contracts
`ApprovalAnswerRequest {statement, signature, pq_signature}`. The server verifies both
signatures with the approver device's keys only to drop junk; its check is not trusted.

**CLI verification.** The requesting CLI accepts an answer only after these checks, in order.
Any failure, no answer before `expires_at`, or an unknown device means the remote side does not
approve: a failed answer is recorded and treated as no answer (it cannot end a race with a local
approver that is still asking), and the request is **denied** unless a local approver approves:

1. `v = 1`, `account_id` is its own account, and `approval_id`, `requester_device_id` and
   `request_hash` equal those of the request it sealed (constant-time compare of the hash).
2. `decided_at ≤ expires_at + 30 000` (30 s of clock skew).
3. The approver device, from the signed device list (`GET /v1/devices`): its `statement` has the
   account's `account_id` and the `approver_device_id`, its keys equal `device_pubkey` and
   `pq_device_pubkey`, and both identity signatures (`device_enroll`) verify with the account's
   `identity_pubkey` and `pq_identity_pubkey`; `revoked_at` is null; `platform` is not `cli`;
   and the device is listed in the encrypted settings-record pref `agents.approver_devices`.
4. Both answer signatures verify over `signingBytes("agent_approval", statement)` with that
   device's `device_pubkey` and `pq_device_pubkey`.

Then `grant_seconds` is capped by local policy (15 minutes unless `--approve-for` allows more,
and only for grantable actions; a `grant_seconds` of 0 grants nothing) and `pause_seconds` pauses the profile.
A `trust_seconds` answer is honored only when the request offered `max_trust_seconds`, and is
capped by it; the CLI then stores the trust (§15.12). An older CLI that ignores the field treats
the answer as a plain approval. A malicious server can
drop, delay or withhold answers (the request then expires and is denied) and hide a device's
`revoked_at` (removing the device from `agents.approver_devices` stops it without trusting the
server), but it cannot read a request or forge or alter an answer.

**Transport notes (not cryptographic).** `ApprovalCreateRequest` may carry `client_hint`, a
plaintext display name of the MCP client (1..64 UTF-16 units). It is outside the AEAD and
unauthenticated: the server or anyone holding the CLI's session can set it. Apps show it only
on the iOS Live Activity and never use it for a decision; everywhere else they show the
authenticated `client.name` from the decrypted plaintext. The server normalizes it (strips C0/C1 controls, bidi and zero-width characters,
collapses whitespace, trims, truncates to 40 characters, drops it if empty) and deletes it when
the request closes. Push wake-ups carry `{t, id}`; for `t: "aa"` Liso Cloud also passes the
hint and `expires_at` to its APNs sender, which puts them only in a Live Activity start sent to
the device's registered `live_activity_token` (owner decision 2026-12-05). FCM, Web Push and
UnifiedPush payloads stay `{t, id}`.

### 15.12 Stored agent trust

"Trust this agent" (a `trust_seconds` answer, or the same choice in the desktop app over IPC) lets
one agent profile read, change and create items in its scope without asking until `until_ms`.
Deletes, sharing, `exec` and outside checks still ask. The CLI keeps the trust on disk so it
survives `liso mcp` restarts, authenticated with a key derived from the AMK, so a process that
can write the CLI folder but cannot open the vault cannot grant itself trust:

```
trust_key = HKDF(AMK, "liso/v2/agent-trust", 32)                                (§2)
mac       = HMAC-SHA256(trust_key, T("liso/v2/agent-trust", account_id(16), utf8(profile),
                                     utf8(policy_hash), u64(until_ms)))
```

- `policy_hash` is the profile's policy hash (the one agent tokens are bound to), so editing the
  profile ends its trust. `until_ms` is at most 86 400 000 ms after the trust was given.
- A record whose MAC does not verify (constant-time compare), whose `until_ms` has passed or is
  more than 24 hours ahead, or whose profile or policy hash differs is ignored (the agent asks).
- Removing a record (revoke) needs no key: deleting can only take trust away.
- Vectors: `vectors/agent-approval.json` (`trust`, `trust_verify_invalid`).

---

## 16. Liso Send v1 (`liso.send.v1`)

Ephemeral zero-knowledge encrypted links. A fresh 32-byte random `linkKey` is generated per Send
and placed strictly in the share URL fragment (`#k=<b64url(linkKey)>`) so the sync server never
sees plaintext or decryption keys. Vectors: `vectors/send-and-signing.json`.

### 16.1 Key derivation and encryption

- `linkKey = random(32)` (strictly in `#k=...`, never sent to the server).
- `nonce = random(24)`.
- `AAD = utf8("liso.send.v1")` (raw UTF-8 bytes, not a `T(...)` tuple).
- Plaintext is UTF-8 JSON:
  ```
  {"v": 1, "title": <string>, "text": <string>, "notes"?: <non-empty string>, "created_at": <ms>}
  ```
- **Without password (`pw = false`)**: `encKey = linkKey`.
- **With password (`pw = true`)**:
  ```
  pwKey  = Argon2id(UTF-8(password), KdfParams(m_kib, t, p = 1, salt = random(16)))
  encKey = HKDF(linkKey ‖ pwKey, "liso.send.v1", 32)
  ```
- Ciphertext: `ct = AEAD_Enc(encKey, nonce, plaintext, AAD)`.

### 16.2 Envelope

The uploaded `ciphertext` string is `b64url(utf8(JSON))` (unpadded base64url, §0.2) of:

- Without password:
  ```
  {"v": 1, "pw": false, "n": b64url(nonce), "ct": b64url(ct)}
  ```
- With password:
  ```
  {"v": 1, "pw": true, "salt": b64url(salt), "m": m_kib, "t": t, "p": 1,
   "n": b64url(nonce), "ct": b64url(ct)}
  ```

### 16.3 Opening and DoS limits

Readers MUST wipe `linkKey` and all temporary keys (`pwKey`, `ikm`, `encKey`) after opening.
Decoders check, in order: `linkKey` is 32 bytes (`invalid_argument`); outer envelope is valid
base64url UTF-8 JSON object (`malformed`); `v == 1` (`unsupported`); `n` (24 bytes) and `ct` are
valid base64url (`malformed`); if `pw == true`, non-empty password supplied (`invalid_argument`),
`salt` (16 bytes), `m`, `t`, `p` (default 1) present (`malformed`), and KDF parameters within
`8 ≤ m ≤ 262144` (256 MiB DoS cap), `1 ≤ t ≤ 10`, `p == 1` (`unsupported`); `AEAD_Dec`
(`auth_failed`); plaintext is UTF-8 JSON object (`malformed`).

---

## 17. Armored Hybrid Signed Messages (`LISO SIGNED MESSAGE` v2)

Portable detached hybrid (`ed25519+ml-dsa-65`) signatures over arbitrary UTF-8 text using an
account's identity keys (§5). Vectors: `vectors/send-and-signing.json`.

### 17.1 Format and Verification (`ed25519+ml-dsa-65`)

```
-----BEGIN LISO SIGNED MESSAGE-----
<message>
-----BEGIN LISO SIGNATURE-----
{"v":2,"alg":"ed25519+ml-dsa-65","signer":"<liso_id>","pubkey":"<b64url(ed_pk)>","pq_pubkey":"<b64url(mldsa65_pk)>","sig":"<b64url(ed_sig)>","pq_sig":"<b64url(mldsa65_sig)>"}
-----END LISO SIGNATURE-----
```

Followed by a single trailing `\n`.

- Both `ed_sig` (64 bytes) and `mldsa65_sig` (3309 bytes, hedged) sign the exact canonical tuple:
  `T("liso/v3/armored-sig", utf8(message), ed_pk(32), mldsa65_pk(1952))`.
- Verification normalizes CRLF to LF, locates the first `-----BEGIN LISO SIGNED MESSAGE-----\n`,
  the last `\n-----BEGIN LISO SIGNATURE-----\n`, and the first `\n-----END LISO SIGNATURE-----`
  after it (`malformed` if missing/out of order).
- Parses the JSON metadata (`malformed` if invalid), requires `v == 2` and `alg == "ed25519+ml-dsa-65"`
  (`unsupported` otherwise, including legacy `v: 1`), decodes all 4 fields (`ed_pk` 32B, `mldsa65_pk`
  1952B, `ed_sig` 64B, `mldsa65_sig` 3309B; `malformed` if wrong length or bad base64url), checks
  optional `expectedPublicKey` and `expectedPqPublicKey` (`auth_failed`), and requires BOTH
  `Ed25519_verify` and `ML-DSA-65_verify` to succeed (`auth_failed`).
