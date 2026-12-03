/**
 * Generates packages/crypto-spec/vectors/*.json from the TypeScript implementation.
 *
 *   node scripts/gen-vectors.ts          write the vectors
 *   node scripts/gen-vectors.ts --check  regenerate in memory and fail if the committed files differ
 *
 * Every random input comes from det(label, n), an HKDF expansion of a fixed label, so the output
 * is byte-for-byte reproducible. Sealed boxes are built with a fixed ephemeral key (see sealDet).
 */
import { readFileSync, writeFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import * as L from "@liso/crypto-ts";
import sodiumModule from "libsodium-wrappers-sumo";

const here = dirname(fileURLToPath(import.meta.url));
const vectorsDir = join(here, "..", "vectors");
const check = process.argv.includes("--check");

await L.ready();
await sodiumModule.ready;
const S = sodiumModule;

const hex = L.toHex;
const det = (label: string, n: number): Uint8Array =>
  L.hkdfSha256(L.utf8("liso-crypto-spec/vectors"), label, n);
const pattern = (n: number): Uint8Array => {
  const out = new Uint8Array(n);
  for (let i = 0; i < n; i++) out[i] = i % 251;
  return out;
};
const flip = (b: Uint8Array, index: number): Uint8Array => {
  const c = Uint8Array.from(b);
  const i = index < 0 ? c.length + index : index;
  c[i] = (c[i] as number) ^ 0x01;
  return c;
};
function errorOf(fn: () => unknown): string {
  try {
    fn();
  } catch (e) {
    if (e instanceof L.LisoCryptoError) return e.code;
    throw e;
  }
  throw new Error("expected an error");
}
function must<T>(value: T | undefined): T {
  if (value === undefined) throw new Error("generator: unexpected undefined");
  return value;
}
function assert(cond: unknown, msg: string): asserts cond {
  if (!cond) throw new Error(`generator self-check failed: ${msg}`);
}

/** crypto_box_seal with a fixed ephemeral key pair: epk ‖ box_easy(m, blake2b-24(epk ‖ pk), pk, esk). */
function sealDet(message: Uint8Array, recipientPk: Uint8Array, label: string): Uint8Array {
  const eph = S.crypto_box_seed_keypair(det(label, 32));
  const nonce = S.crypto_generichash(24, L.concatBytes(eph.publicKey, recipientPk), null);
  return L.concatBytes(
    eph.publicKey,
    S.crypto_box_easy(message, nonce, recipientPk, eph.privateKey),
  );
}

const files: Record<string, unknown> = {};
const doc = (op: string, description: string, body: Record<string, unknown>) => ({
  spec: "liso-crypto-v2",
  op,
  description,
  encoding: "binary values are lowercase hex unless the field name says otherwise",
  ...body,
});

// ------------------------------------------------------------------ encoding
{
  const tupleCases = [
    { name: "empty tuple", parts: [] as unknown[] },
    { name: "domain only", parts: [{ str: "liso/v2/record" }] },
    { name: "empty string element", parts: [{ str: "" }, { hex: "" }] },
    {
      name: "mixed",
      parts: [
        { str: "liso/v2/x" },
        { hex: "00ff" },
        { u8: 1 },
        { u32: 65536 },
        { u64: "18446744073709551615" },
      ],
    },
    { name: "utf8 string", parts: [{ str: "héllo ✓" }] },
  ].map((c) => {
    const parts = c.parts.map((p) => {
      const q = p as Record<string, unknown>;
      if ("str" in q) return q.str as string;
      if ("hex" in q) return L.fromHex(q.hex as string);
      if ("u8" in q) return L.u8(q.u8 as number);
      if ("u32" in q) return L.u32(q.u32 as number);
      return L.u64(BigInt(q.u64 as string));
    });
    return { ...c, expected: hex(L.encodeTuple(parts)) };
  });
  const b64 = ["", "00", "0001", "000102", "fbff", "fbffbf", "ffffffff"].map((h) => ({
    hex: h,
    base64url: L.toBase64Url(L.fromHex(h)),
  }));
  const b64Invalid = [
    { name: "padding", base64url: "AA==" },
    { name: "standard alphabet +", base64url: "+w" },
    { name: "standard alphabet /", base64url: "_/8" },
    { name: "whitespace", base64url: "AA A" },
    { name: "length 1 mod 4", base64url: "AAAAA" },
    { name: "non-zero trailing bits", base64url: "AB" },
  ].map((c) => ({ ...c, error: errorOf(() => L.fromBase64Url(c.base64url)) }));
  const base32 = ["", "00", "ff", "0102030405", "00112233445566778899"].map((h) => ({
    hex: h,
    base32: L.toBase32(L.fromHex(h)),
  }));
  const uuids = [
    "0192f7a8-3c4d-7e5f-8a9b-0c1d2e3f4a5b",
    "00000000-0000-0000-0000-000000000000",
  ].map((u) => ({
    uuid: u,
    hex: hex(L.uuidToBytes(u)),
  }));
  files["encoding.json"] = doc(
    "encoding",
    "Canonical tuple, base64url, base32 and UUID encodings (SPEC §0).",
    {
      tuple: tupleCases,
      base64url: b64,
      base64url_invalid: b64Invalid,
      base32,
      uuid: uuids,
    },
  );
}

// ------------------------------------------------------------------ bip39
{
  const trezor = JSON.parse(
    readFileSync(join(here, "data", "bip39-trezor-english.json"), "utf8"),
  ) as {
    passphrase: string;
    english: { entropy: string; mnemonic: string; seed: string }[];
  };
  for (const v of trezor.english) {
    assert(
      L.entropyToMnemonic(L.fromHex(v.entropy)) === v.mnemonic,
      `trezor mnemonic ${v.entropy}`,
    );
    assert(
      hex(L.mnemonicToSeed(v.mnemonic, trezor.passphrase)) === v.seed,
      `trezor seed ${v.entropy}`,
    );
  }
  const liso = [
    det("bip39/entropy-12", 16),
    det("bip39/entropy-24", 32),
    new Uint8Array(16).fill(0xff),
  ].map((e) => {
    const mnemonic = L.entropyToMnemonic(e);
    return { entropy: hex(e), mnemonic, passphrase: "", seed: hex(L.mnemonicToSeed(mnemonic)) };
  });
  const abandon =
    "abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon abandon about";
  const normalize = [
    {
      input: `  Abandon\tABANDON abandon abandon\nabandon abandon abandon abandon abandon abandon abandon About \r\n`,
      normalized: abandon,
    },
  ].map((c) => ({ ...c, normalized: L.normalizeMnemonic(c.input) }));
  const invalid = [
    { name: "11 words", mnemonic: abandon.split(" ").slice(1).join(" ") },
    { name: "13 words", mnemonic: `${abandon} abandon` },
    { name: "unknown word", mnemonic: abandon.replace("about", "aboutt") },
    { name: "bad checksum", mnemonic: abandon.replace("about", "abandon") },
    { name: "bad checksum 24", mnemonic: `${"zoo ".repeat(23)}zoo` },
    { name: "non-ascii", mnemonic: abandon.replace("about", "abóut") },
    { name: "empty", mnemonic: "" },
  ].map((c) => ({ ...c, error: errorOf(() => L.mnemonicToEntropy(c.mnemonic)) }));
  const wordlistText = `${L.BIP39_ENGLISH_WORDLIST.join("\n")}\n`;
  files["bip39.json"] = doc(
    "bip39",
    "BIP-39 English (SPEC §1). official = Trezor vectors (passphrase TREZOR).",
    {
      wordlist_sha256: hex(L.sha256(L.utf8(wordlistText))),
      official_passphrase: trezor.passphrase,
      official: trezor.english,
      liso,
      normalize,
      invalid,
    },
  );
}

// ------------------------------------------------------------------ hkdf + derivations
{
  const rfc5869 = [
    {
      name: "RFC 5869 A.1",
      ikm: "0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b",
      salt: "000102030405060708090a0b0c",
      info: "f0f1f2f3f4f5f6f7f8f9",
      length: 42,
    },
    {
      name: "RFC 5869 A.3 (empty salt and info)",
      ikm: "0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b0b",
      salt: "",
      info: "",
      length: 42,
    },
  ].map((c) => ({
    ...c,
    okm: hex(L.hkdfSha256(L.fromHex(c.ikm), L.fromHex(c.info), c.length, L.fromHex(c.salt))),
  }));
  assert(
    rfc5869[0]?.okm ===
      "3cb25f25faacd57a90434f64d0362f2a2d2d0a90cf1a5a4c5db02d56ecc4c5bf34007208d5b887185865",
    "RFC 5869 A.1",
  );
  const seeds = [
    { mnemonic: L.entropyToMnemonic(det("derive/entropy-1", 16)) },
    { mnemonic: L.entropyToMnemonic(det("derive/entropy-2", 32)) },
  ].map((c) => {
    const seed = L.mnemonicToSeed(c.mnemonic);
    const auth = L.deriveRecoveryAuthKeyPair(seed);
    return {
      mnemonic: c.mnemonic,
      seed: hex(seed),
      recovery_kek: hex(L.deriveRecoveryKek(seed)),
      recovery_auth_seed: hex(auth.seed),
      recovery_auth_public_key: hex(auth.publicKey),
    };
  });
  const vaultKeys = [det("derive/vault-key-1", 32), det("derive/vault-key-2", 32)].map((vk) => ({
    vault_key: hex(vk),
    record_key: hex(L.deriveRecordKey(vk)),
    file_wrap_key: hex(L.deriveFileWrapKey(vk)),
  }));
  const amks = [det("derive/amk-1", 32)].map((amk) => ({
    amk: hex(amk),
    cipher_tool_key: hex(L.deriveCipherToolKey(amk)),
  }));
  files["derive.json"] = doc("derive", "HKDF-SHA256 and the versioned derivations (SPEC §2).", {
    hkdf: rfc5869,
    seed: seeds,
    vault_key: vaultKeys,
    amk: amks,
  });
}

// ------------------------------------------------------------------ argon2id
const smallParams = (label: string, memKib = 256, iterations = 2): L.KdfParams => ({
  alg: "argon2id13",
  memKib,
  iterations,
  parallelism: 1,
  salt: det(label, 16),
});
const paramsJson = (p: L.KdfParams) => ({
  mem_kib: p.memKib,
  iterations: p.iterations,
  parallelism: p.parallelism,
  salt: hex(p.salt),
});
{
  const cases = [
    {
      name: "small params",
      password: "correct horse battery staple",
      params: smallParams("argon2/salt-1"),
    },
    { name: "empty password", password: "", params: smallParams("argon2/salt-2", 64, 1) },
    {
      name: "utf8 password (no normalization)",
      password: "pässwörd ✓",
      params: smallParams("argon2/salt-3", 512, 3),
    },
    {
      name: "default params m=64MiB t=3 p=1",
      password: "liso default",
      params: smallParams("argon2/salt-4", 65536, 3),
    },
  ].map((c) => ({
    name: c.name,
    password: c.password,
    ...paramsJson(c.params),
    encoded_params: hex(L.encodeKdfParams(c.params)),
    key: hex(L.deriveArgon2idKey(c.password, c.params)),
  }));
  const base = L.encodeKdfParams(smallParams("argon2/salt-1"));
  const mut = (f: (b: Uint8Array) => void) => {
    const b = Uint8Array.from(base);
    f(b);
    return b;
  };
  const invalid = [
    {
      name: "unknown alg",
      encoded_params: mut((b) => {
        b[0] = 2;
      }),
    },
    {
      name: "parallelism 2",
      encoded_params: mut((b) => {
        b[9] = 2;
      }),
    },
    { name: "memory too large", encoded_params: mut((b) => b.set(L.u32(1048577), 1)) },
    { name: "memory too small", encoded_params: mut((b) => b.set(L.u32(7), 1)) },
    { name: "iterations 0", encoded_params: mut((b) => b.set(L.u32(0), 5)) },
    { name: "iterations 11", encoded_params: mut((b) => b.set(L.u32(11), 5)) },
    { name: "too short", encoded_params: base.subarray(0, 25) },
  ].map((c) => ({
    name: c.name,
    encoded_params: hex(c.encoded_params),
    error: errorOf(() => L.decodeKdfParams(c.encoded_params)),
  }));
  files["argon2id.json"] = doc(
    "argon2id",
    "Argon2id v1.3 password KEK and the KdfParams block (SPEC §3).",
    { cases, invalid },
  );
}

// ------------------------------------------------------------------ key wrap, slots, keyset
{
  const accountId = L.uuidToBytes("0192f7a8-3c4d-7e5f-8a9b-0c1d2e3f4a5b");
  const vaultId = L.uuidToBytes("0192f7a8-4000-7000-8000-000000000001");
  const amk = det("wrap/amk", 32);
  const kek = det("wrap/kek", 32);
  const wrapCases = [
    {
      name: "AMK under recovery KEK",
      wrappingKey: kek,
      key: amk,
      kid: "rkek",
      slotType: "recovery",
      scopeId: accountId,
      nonce: det("wrap/nonce-1", 24),
    },
    {
      name: "vault key under AMK",
      wrappingKey: amk,
      key: det("wrap/vault-key", 32),
      kid: "amk",
      slotType: "vault-key",
      scopeId: vaultId,
      nonce: det("wrap/nonce-2", 24),
    },
    {
      name: "65-byte keyset under AMK",
      wrappingKey: amk,
      key: det("wrap/keyset", 65),
      kid: "amk",
      slotType: "keyset",
      scopeId: accountId,
      nonce: det("wrap/nonce-3", 24),
    },
    {
      name: "long kid",
      wrappingKey: kek,
      key: amk,
      kid: "bkek:device:0192f7a8-3c4d-7e5f-8a9b-0c1d2e3f4a5b",
      slotType: "biometric",
      scopeId: accountId,
      nonce: det("wrap/nonce-4", 24),
    },
  ].map((c) => {
    const wrapped = L.wrapKey(c);
    return {
      name: c.name,
      wrapping_key: hex(c.wrappingKey),
      key: hex(c.key),
      kid: c.kid,
      slot_type: c.slotType,
      scope_id: hex(c.scopeId),
      nonce: hex(c.nonce),
      aad: hex(
        L.encodeTuple([
          "liso/v2/key-wrap",
          wrapped.subarray(0, 3 + c.kid.length),
          c.slotType,
          c.scopeId,
        ]),
      ),
      wrapped: hex(wrapped),
    };
  });
  const w0 = L.fromHex(must(wrapCases[0]).wrapped);
  const bad = (
    name: string,
    over: Partial<{
      wrappingKey: Uint8Array;
      wrapped: Uint8Array;
      slotType: string;
      scopeId: Uint8Array;
    }>,
  ) => {
    const input = {
      wrappingKey: kek,
      wrapped: w0,
      slotType: "recovery",
      scopeId: accountId,
      ...over,
    };
    return {
      name,
      wrapping_key: hex(input.wrappingKey),
      wrapped: hex(input.wrapped),
      slot_type: input.slotType,
      scope_id: hex(input.scopeId),
      error: errorOf(() => L.unwrapKey(input)),
    };
  };
  const vNext = Uint8Array.from(w0);
  vNext[0] = 2;
  const algNext = Uint8Array.from(w0);
  algNext[1] = 2;
  const kidChanged = Uint8Array.from(w0);
  kidChanged[3] = "p".charCodeAt(0);
  const wrapInvalid = [
    bad("wrong wrapping key", { wrappingKey: det("wrap/other", 32) }),
    bad("wrong slot type", { slotType: "password" }),
    bad("wrong scope id", { scopeId: vaultId }),
    bad("kid changed in header", { wrapped: kidChanged }),
    bad("ciphertext bit flip", { wrapped: flip(w0, -1) }),
    bad("nonce bit flip", { wrapped: flip(w0, 8) }),
    bad("unknown version", { wrapped: vNext }),
    bad("unknown alg", { wrapped: algNext }),
    bad("truncated", { wrapped: w0.subarray(0, 30) }),
    bad("kid length past end", { wrapped: Uint8Array.of(1, 1, 60, 0x61) }),
  ];

  const pwParams = smallParams("slot/salt");
  const pwNonce = det("slot/nonce", 24);
  const pwSlot = L.createPasswordSlot({
    password: "hunter2 ✓",
    amk,
    accountId,
    params: pwParams,
    nonce: pwNonce,
  });
  const passwordSlot = [
    {
      name: "password slot",
      password: "hunter2 ✓",
      amk: hex(amk),
      account_id: hex(accountId),
      ...paramsJson(pwParams),
      nonce: hex(pwNonce),
      slot: hex(pwSlot),
    },
  ];
  const pwBad = (name: string, password: string, slot: Uint8Array, account = accountId) => ({
    name,
    password,
    slot: hex(slot),
    account_id: hex(account),
    error: errorOf(() => L.openPasswordSlot({ password, slot, accountId: account })),
  });
  const pwSaltChanged = Uint8Array.from(pwSlot);
  pwSaltChanged[11] = (pwSaltChanged[11] as number) ^ 1;
  const pwVersion = Uint8Array.from(pwSlot);
  pwVersion[0] = 2;
  const passwordSlotInvalid = [
    pwBad("wrong password", "hunter3 ✓", pwSlot),
    pwBad("wrong account", "hunter2 ✓", pwSlot, vaultId),
    pwBad("salt changed", "hunter2 ✓", pwSaltChanged),
    pwBad("unknown slot version", "hunter2 ✓", pwVersion),
    pwBad("too short", "hunter2 ✓", pwSlot.subarray(0, 20)),
  ];

  const pinParams = smallParams("pin-slot/salt");
  const pinNonce = det("pin-slot/nonce", 24);
  const pin = "480613";
  const pinSlotBytes = L.createPinSlot({
    pin,
    amk,
    accountId,
    params: pinParams,
    nonce: pinNonce,
  });
  const pinSlot = [
    {
      name: "pin slot",
      pin,
      amk: hex(amk),
      account_id: hex(accountId),
      ...paramsJson(pinParams),
      nonce: hex(pinNonce),
      slot: hex(pinSlotBytes),
    },
  ];
  const pinBad = (name: string, p: string, slot: Uint8Array, account = accountId) => ({
    name,
    pin: p,
    slot: hex(slot),
    account_id: hex(account),
    error: errorOf(() => L.openPinSlot({ pin: p, slot, accountId: account })),
  });
  const pinSaltChanged = Uint8Array.from(pinSlotBytes);
  pinSaltChanged[11] = (pinSaltChanged[11] as number) ^ 1;
  const pinVersion = Uint8Array.from(pinSlotBytes);
  pinVersion[0] = 2;
  // A password slot with the same KEK input must not open as a PIN slot (slot type in the AAD).
  const pwAsPin = L.createPasswordSlot({
    password: pin,
    amk,
    accountId,
    params: pinParams,
    nonce: pinNonce,
  });
  const pinSlotInvalid = [
    pinBad("wrong pin", "480614", pinSlotBytes),
    pinBad("wrong account", pin, pinSlotBytes, vaultId),
    pinBad("salt changed", pin, pinSaltChanged),
    pinBad("password slot opened as pin slot", pin, pwAsPin),
    pinBad("unknown slot version", pin, pinVersion),
    pinBad("too short", pin, pinSlotBytes.subarray(0, 20)),
    pinBad("pin too short", "48061", pinSlotBytes),
    pinBad("pin not digits", "48061a", pinSlotBytes),
  ];

  const pkPrf = det("passkey-slot/prf-output", 32);
  const pkSalt = det("passkey-slot/prf-salt", 32);
  const pkCred = det("passkey-slot/credential-id", 20);
  const pkNonce = det("passkey-slot/nonce", 24);
  const pkRp = "lisovault.com";
  const pkSlotBytes = L.createPasskeySlot({
    prfOutput: pkPrf,
    prfSalt: pkSalt,
    rpId: pkRp,
    credentialId: pkCred,
    amk,
    accountId,
    nonce: pkNonce,
  });
  const pkLongCred = det("passkey-slot/credential-id-long", 1023);
  const pkLongNonce = det("passkey-slot/nonce-long", 24);
  const passkeySlot = [
    {
      name: "passkey slot",
      prf_output: hex(pkPrf),
      kek: hex(L.derivePasskeyKek(pkPrf)),
      prf_salt: hex(pkSalt),
      rp_id: pkRp,
      credential_id: hex(pkCred),
      amk: hex(amk),
      account_id: hex(accountId),
      nonce: hex(pkNonce),
      slot: hex(pkSlotBytes),
    },
    {
      name: "passkey slot, 1023-byte credential id, self-hosted rp id",
      prf_output: hex(pkPrf),
      kek: hex(L.derivePasskeyKek(pkPrf)),
      prf_salt: hex(pkSalt),
      rp_id: "vault.example-host.org",
      credential_id: hex(pkLongCred),
      amk: hex(amk),
      account_id: hex(accountId),
      nonce: hex(pkLongNonce),
      slot: hex(
        L.createPasskeySlot({
          prfOutput: pkPrf,
          prfSalt: pkSalt,
          rpId: "vault.example-host.org",
          credentialId: pkLongCred,
          amk,
          accountId,
          nonce: pkLongNonce,
        }),
      ),
    },
  ];
  const pkBad = (name: string, prf: Uint8Array, slot: Uint8Array, account = accountId) => ({
    name,
    prf_output: hex(prf),
    slot: hex(slot),
    account_id: hex(account),
    error: errorOf(() => L.openPasskeySlot({ prfOutput: prf, slot, accountId: account })),
  });
  const pkEdit = (index: number, value: number): Uint8Array => {
    const b = Uint8Array.from(pkSlotBytes);
    b[index] = value;
    return b;
  };
  // Offsets: 0 version, 1..33 salt, 33 rp_id_len, 34.. rp_id, then u16 cred_len and the cred.
  const pkCidAt = 34 + pkRp.length;
  const pkWrapStart = 1 + 32 + 1 + pkRp.length + 2 + pkCred.length;
  // A PIN-slot-style KEK input must not open as a passkey slot (slot type in the AAD).
  const pkAsOther = L.concatBytes(
    pkSlotBytes.subarray(0, pkWrapStart),
    L.wrapKey({
      wrappingKey: L.derivePasskeyKek(pkPrf),
      key: amk,
      kid: "pkkek",
      slotType: "pin",
      scopeId: accountId,
      nonce: pkNonce,
    }),
  );
  const passkeySlotInvalid = [
    pkBad("wrong prf output", det("passkey-slot/other-prf", 32), pkSlotBytes),
    pkBad("wrong account", pkPrf, pkSlotBytes, vaultId),
    pkBad("wrapped key bit flip", pkPrf, flip(pkSlotBytes, pkSlotBytes.length - 1)),
    pkBad("wrapped under another slot type", pkPrf, pkAsOther),
    pkBad("unknown slot version", pkPrf, pkEdit(0, 2)),
    pkBad("too short", pkPrf, pkSlotBytes.subarray(0, 33)),
    pkBad("rp id length zero", pkPrf, pkEdit(33, 0)),
    pkBad("rp id length past end", pkPrf, pkEdit(33, 255)),
    pkBad("rp id uppercase", pkPrf, pkEdit(34, 0x4c)),
    pkBad(
      "credential id length zero",
      pkPrf,
      (() => {
        const b = pkEdit(pkCidAt, 0);
        b[pkCidAt + 1] = 0;
        return b;
      })(),
    ),
    pkBad(
      "credential id length over 1023",
      pkPrf,
      (() => {
        const b = pkEdit(pkCidAt, 0x04);
        b[pkCidAt + 1] = 0;
        return b;
      })(),
    ),
    pkBad("cut inside credential id", pkPrf, pkSlotBytes.subarray(0, pkCidAt + 2 + 6)),
    pkBad("no wrapped key", pkPrf, pkSlotBytes.subarray(0, pkWrapStart)),
    pkBad("prf output 31 bytes", pkPrf.subarray(0, 31), pkSlotBytes),
  ];

  const mnemonic = L.entropyToMnemonic(det("slot/recovery-entropy", 16));
  const rkek = L.deriveRecoveryKek(L.mnemonicToSeed(mnemonic));
  const rNonce = det("slot/recovery-nonce", 24);
  const recoverySlot = [
    {
      name: "recovery slot from phrase",
      mnemonic,
      recovery_kek: hex(rkek),
      amk: hex(amk),
      account_id: hex(accountId),
      nonce: hex(rNonce),
      slot: hex(L.createRecoverySlot({ recoveryKek: rkek, amk, accountId, nonce: rNonce })),
    },
  ];

  const ks = L.keysetFromSecrets(det("keyset/identity-seed", 32), det("keyset/sharing-sk", 32));
  const ksEncoded = L.encodeAccountKeyset(ks);
  const ksNonce = det("keyset/nonce", 24);
  const keyset = [
    {
      name: "account keyset",
      identity_seed: hex(ks.identitySeed),
      sharing_secret_key: hex(ks.sharingSecretKey),
      identity_public_key: hex(ks.identityPublicKey),
      identity_secret_key: hex(ks.identitySecretKey),
      sharing_public_key: hex(ks.sharingPublicKey),
      encoded: hex(ksEncoded),
      amk: hex(amk),
      account_id: hex(accountId),
      nonce: hex(ksNonce),
      wrapped: hex(
        L.wrapKey({
          wrappingKey: amk,
          key: ksEncoded,
          kid: "amk",
          slotType: "keyset",
          scopeId: accountId,
          nonce: ksNonce,
        }),
      ),
    },
  ];
  const ksV = Uint8Array.from(ksEncoded);
  ksV[0] = 2;
  const keysetInvalid = [
    {
      name: "unknown version",
      encoded: hex(ksV),
      error: errorOf(() => L.decodeAccountKeyset(ksV)),
    },
    {
      name: "wrong length",
      encoded: hex(ksEncoded.subarray(0, 64)),
      error: errorOf(() => L.decodeAccountKeyset(ksEncoded.subarray(0, 64))),
    },
  ];
  files["keywrap.json"] = doc(
    "keywrap",
    "Key wrap, password slot, recovery slot, PIN slot, passkey slot and Account Keyset (SPEC §4, §5).",
    {
      wrap: wrapCases,
      wrap_invalid: wrapInvalid,
      password_slot: passwordSlot,
      password_slot_invalid: passwordSlotInvalid,
      recovery_slot: recoverySlot,
      pin_slot: pinSlot,
      pin_slot_invalid: pinSlotInvalid,
      passkey_slot: passkeySlot,
      passkey_slot_invalid: passkeySlotInvalid,
      keyset,
      keyset_invalid: keysetInvalid,
    },
  );
}

// ------------------------------------------------------------------ record
{
  const vaultKey = det("record/vault-key", 32);
  const recordKey = L.deriveRecordKey(vaultKey);
  const ctx = {
    vaultId: L.uuidToBytes("0192f7a8-4000-7000-8000-000000000001"),
    recordId: L.uuidToBytes("0192f7a8-5000-7000-8000-0000000000aa"),
    recordType: "login",
    keyEpoch: 1,
    rev: 7,
  };
  const ctxJson = (c: L.RecordContext) => ({
    vault_id: hex(c.vaultId),
    record_id: hex(c.recordId),
    record_type: c.recordType,
    key_epoch: String(c.keyEpoch),
    rev: String(c.rev),
  });
  const cases = [
    {
      name: "login record",
      ...ctx,
      plaintext: L.utf8('{"title":"Example","username":"me","password":"p@ss"}'),
      nonce: det("record/nonce-1", 24),
    },
    {
      name: "empty plaintext",
      ...ctx,
      recordType: "note",
      rev: 0,
      plaintext: new Uint8Array(0),
      nonce: det("record/nonce-2", 24),
    },
    {
      name: "large epoch and rev",
      ...ctx,
      keyEpoch: 2n ** 40n,
      rev: 2n ** 63n - 1n,
      plaintext: pattern(300),
      nonce: det("record/nonce-3", 24),
    },
  ].map((c) => {
    const blob = L.encryptRecord({ ...c, recordKey });
    return {
      name: c.name,
      vault_key: hex(vaultKey),
      record_key: hex(recordKey),
      ...ctxJson(c),
      plaintext: hex(c.plaintext),
      nonce: hex(c.nonce),
      aad: hex(L.recordAad(c)),
      blob: hex(blob),
    };
  });
  const blob0 = L.fromHex(must(cases[0]).blob);
  const bad = (
    name: string,
    over: Partial<L.RecordContext & { recordKey: Uint8Array; blob: Uint8Array }>,
  ) => {
    const input = { ...ctx, recordKey, blob: blob0, ...over };
    return {
      name,
      record_key: hex(input.recordKey),
      ...ctxJson(input),
      blob: hex(input.blob),
      error: errorOf(() => L.decryptRecord(input)),
    };
  };
  const v2 = Uint8Array.from(blob0);
  v2[0] = 2;
  const invalid = [
    bad("tampered AAD: rev", { rev: 8 }),
    bad("tampered AAD: key_epoch", { keyEpoch: 2 }),
    bad("tampered AAD: record_type", { recordType: "note" }),
    bad("tampered AAD: record_id", {
      recordId: L.uuidToBytes("0192f7a8-5000-7000-8000-0000000000ab"),
    }),
    bad("tampered AAD: vault_id", {
      vaultId: L.uuidToBytes("0192f7a8-4000-7000-8000-000000000002"),
    }),
    bad("wrong key", { recordKey: L.deriveRecordKey(det("record/other-vault-key", 32)) }),
    bad("ciphertext bit flip", { blob: flip(blob0, 30) }),
    bad("tag bit flip", { blob: flip(blob0, -1) }),
    bad("unknown version", { blob: v2 }),
    bad("too short", { blob: blob0.subarray(0, 40) }),
  ];
  const tooLarge = {
    name: "plaintext over 256 KiB limit",
    plaintext_length: L.RECORD_MAX_BLOB - 40,
    error: errorOf(() =>
      L.encryptRecord({ ...ctx, recordKey, plaintext: new Uint8Array(L.RECORD_MAX_BLOB - 40) }),
    ),
  };
  const maxOk = L.RECORD_MAX_BLOB - 41;
  L.encryptRecord({ ...ctx, recordKey, plaintext: new Uint8Array(maxOk) });
  files["record.json"] = doc(
    "record",
    "Record AEAD (SPEC §6). key_epoch and rev are decimal strings (u64).",
    {
      max_plaintext_length: maxOk,
      cases,
      invalid,
      encrypt_invalid: [tooLarge],
    },
  );
}

// ------------------------------------------------------------------ file
const fileId = L.uuidToBytes("0192f7a8-6000-7000-8000-0000000000f1");
{
  const dek = det("file/dek", 32);
  const mk = (
    name: string,
    plaintext: Uint8Array,
    chunkSize: number,
    label: string,
    id = fileId,
    key = dek,
  ) => {
    const n = L.chunkCount(plaintext.length, chunkSize);
    const nonces = Array.from({ length: n }, (_, i) => det(`${label}/nonce-${i}`, 24));
    const data = L.encryptFile({ dek: key, fileId: id, plaintext, chunkSize, nonces });
    return { name, dek: key, fileId: id, chunkSize, plaintext, nonces, data };
  };
  const small = [
    mk("empty file", new Uint8Array(0), 32, "file/empty"),
    mk("shorter than one chunk", pattern(10), 32, "file/short"),
    mk("exactly one chunk", pattern(32), 32, "file/one"),
    mk("two and a half chunks", pattern(80), 32, "file/2.5"),
    mk("exact multiple of chunk size", pattern(96), 32, "file/three"),
  ];
  const json = (c: ReturnType<typeof mk>) => ({
    name: c.name,
    dek: hex(c.dek),
    file_id: hex(c.fileId),
    chunk_size: c.chunkSize,
    plaintext: hex(c.plaintext),
    nonces: c.nonces.map(hex),
    header: hex(c.data.subarray(0, L.FILE_HEADER_LENGTH)),
    data: hex(c.data),
  });
  const big = mk("default 64 KiB chunks", pattern(150000), L.DEFAULT_CHUNK_SIZE, "file/big");
  const bigJson = {
    name: big.name,
    dek: hex(big.dek),
    file_id: hex(big.fileId),
    chunk_size: big.chunkSize,
    plaintext_pattern_length: 150000,
    plaintext_pattern: "byte i = i mod 251",
    nonces: big.nonces.map(hex),
    data_length: big.data.length,
    data_sha256: hex(L.sha256(big.data)),
  };
  const base = must(small[3]);
  const d = base.data;
  const H = L.FILE_HEADER_LENGTH;
  const full = 32 + 40;
  const chunk = (i: number) => d.subarray(H + i * full, Math.min(H + (i + 1) * full, d.length));
  const other = mk(
    "other file",
    pattern(80),
    32,
    "file/other",
    L.uuidToBytes("0192f7a8-6000-7000-8000-0000000000f2"),
  );
  const otherChunk1 = other.data.subarray(H + full, H + 2 * full);
  const hdr = (f: (b: Uint8Array) => void) => {
    const b = Uint8Array.from(d);
    f(b);
    return b;
  };
  const neg = (name: string, data: Uint8Array, key = dek) => ({
    name,
    dek: hex(key),
    data: hex(data),
    error: errorOf(() => L.decryptFile({ dek: key, data })),
  });
  const invalid = [
    neg("truncated: final chunk dropped", L.concatBytes(d.subarray(0, H), chunk(0), chunk(1))),
    neg("truncated: header only", d.subarray(0, H)),
    neg("truncated: partial chunk shorter than 40 bytes", d.subarray(0, H + full + 20)),
    neg("truncated mid-chunk", d.subarray(0, d.length - 5)),
    neg("reordered chunks", L.concatBytes(d.subarray(0, H), chunk(1), chunk(0), chunk(2))),
    neg("duplicated chunk", L.concatBytes(d.subarray(0, H), chunk(0), chunk(0), chunk(2))),
    neg(
      "spliced chunk from another file",
      L.concatBytes(d.subarray(0, H), chunk(0), otherChunk1, chunk(2)),
    ),
    neg("trailing data after final chunk", L.concatBytes(d, Uint8Array.of(0))),
    neg("wrong key", d, det("file/wrong-dek", 32)),
    neg(
      "header file_id changed",
      hdr((b) => {
        b[8] = (b[8] as number) ^ 1;
      }),
    ),
    neg(
      "header chunk_size changed",
      hdr((b) => b.set(L.u32(33), 24)),
    ),
    neg("chunk ciphertext bit flip", flip(d, H + 30)),
    neg(
      "bad magic",
      hdr((b) => {
        b[0] = 0x4d;
      }),
    ),
    neg(
      "unknown version",
      hdr((b) => {
        b[7] = 2;
      }),
    ),
    neg(
      "chunk_size zero",
      hdr((b) => b.set(L.u32(0), 24)),
    ),
    neg("shorter than header", d.subarray(0, 20)),
  ];
  const chunkCases = [0, 1, 2].map((i) => ({
    index: i,
    is_final: i === 2,
    chunk: hex(chunk(i)),
    plaintext: hex(base.plaintext.subarray(i * 32, Math.min((i + 1) * 32, 80))),
    offset: L.fileChunkOffset(32, i),
  }));
  const chunkInvalid = [
    { name: "final flag wrong", index: 2, is_final: false, chunk: hex(chunk(2)) },
    { name: "index wrong", index: 1, is_final: false, chunk: hex(chunk(0)) },
  ].map((c) => ({
    ...c,
    error: errorOf(() =>
      L.decryptFileChunk({
        dek,
        header: d.subarray(0, H),
        index: c.index,
        isFinal: c.is_final,
        chunk: L.fromHex(c.chunk),
      }),
    ),
  }));
  files["file.json"] = doc("file", "LISO2F chunked file encryption (SPEC §7).", {
    cases: small.map(json),
    large: [bigJson],
    invalid,
    chunk_access: {
      source: base.name,
      dek: hex(dek),
      header: hex(d.subarray(0, H)),
      cases: chunkCases,
      invalid: chunkInvalid,
    },
  });
}

// ------------------------------------------------------------------ sharing
{
  const rec = L.keysetFromSecrets(
    det("share/recipient-identity", 32),
    det("share/recipient-sharing", 32),
  );
  const inviter = L.keysetFromSecrets(
    det("share/inviter-identity", 32),
    det("share/inviter-sharing", 32),
  );
  const msg = L.utf8("sealed hello");
  const sealed = sealDet(msg, rec.sharingPublicKey, "share/eph-1");
  assert(
    hex(L.openSealedBox(sealed, rec.sharingPublicKey, rec.sharingSecretKey)) === hex(msg),
    "sealDet opens",
  );
  const seal = [
    {
      name: "sealed box",
      recipient_public_key: hex(rec.sharingPublicKey),
      recipient_secret_key: hex(rec.sharingSecretKey),
      plaintext: hex(msg),
      sealed: hex(sealed),
    },
  ];
  const sealNeg = (
    name: string,
    s: Uint8Array,
    pk = rec.sharingPublicKey,
    sk = rec.sharingSecretKey,
  ) => ({
    name,
    recipient_public_key: hex(pk),
    recipient_secret_key: hex(sk),
    sealed: hex(s),
    error: errorOf(() => L.openSealedBox(s, pk, sk)),
  });
  const sealInvalid = [
    sealNeg("tampered", flip(sealed, 40)),
    sealNeg("tampered ephemeral key", flip(sealed, 0)),
    sealNeg("wrong recipient", sealed, inviter.sharingPublicKey, inviter.sharingSecretKey),
    sealNeg("too short", sealed.subarray(0, 47)),
  ];

  const ctx: L.VaultInviteContext = {
    vaultId: L.uuidToBytes("0192f7a8-4000-7000-8000-000000000009"),
    keyEpoch: 3,
    inviterIdentityPublicKey: inviter.identityPublicKey,
    recipientIdentityPublicKey: rec.identityPublicKey,
    recipientSharingPublicKey: rec.sharingPublicKey,
  };
  const vaultKey = det("share/vault-key", 32);
  const grant = L.encodeVaultKeyGrant(ctx.vaultId, ctx.keyEpoch, vaultKey);
  const invSealed = sealDet(grant, rec.sharingPublicKey, "share/eph-2");
  const message = L.vaultInviteMessage(ctx, invSealed);
  const signature = L.signDetached(message, inviter.identitySecretKey);
  const ctxJson = (c: L.VaultInviteContext) => ({
    vault_id: hex(c.vaultId),
    key_epoch: String(c.keyEpoch),
    inviter_identity_public_key: hex(c.inviterIdentityPublicKey),
    recipient_identity_public_key: hex(c.recipientIdentityPublicKey),
    recipient_sharing_public_key: hex(c.recipientSharingPublicKey),
  });
  const invite = [
    {
      name: "vault invite",
      ...ctxJson(ctx),
      inviter_identity_secret_key: hex(inviter.identitySecretKey),
      recipient_sharing_secret_key: hex(rec.sharingSecretKey),
      vault_key: hex(vaultKey),
      grant: hex(grant),
      sealed: hex(invSealed),
      message: hex(message),
      signature: hex(signature),
    },
  ];
  assert(
    hex(
      L.openVaultInvite({
        ...ctx,
        sealed: invSealed,
        signature,
        recipientSharingSecretKey: rec.sharingSecretKey,
      }),
    ) === hex(vaultKey),
    "invite opens",
  );
  const mismatchedGrant = sealDet(
    L.encodeVaultKeyGrant(ctx.vaultId, 2, vaultKey),
    rec.sharingPublicKey,
    "share/eph-3",
  );
  const mismatchedSig = L.signDetached(
    L.vaultInviteMessage(ctx, mismatchedGrant),
    inviter.identitySecretKey,
  );
  const invNeg = (
    name: string,
    over: Partial<L.VaultInviteContext & { sealed: Uint8Array; signature: Uint8Array }>,
  ) => {
    const input = {
      ...ctx,
      sealed: invSealed,
      signature,
      recipientSharingSecretKey: rec.sharingSecretKey,
      ...over,
    };
    return {
      name,
      ...ctxJson(input),
      recipient_sharing_secret_key: hex(input.recipientSharingSecretKey),
      sealed: hex(input.sealed),
      signature: hex(input.signature),
      error: errorOf(() => L.openVaultInvite(input)),
    };
  };
  const inviteInvalid = [
    invNeg("signature bit flip", { signature: flip(signature, 0) }),
    invNeg("key_epoch differs from signed", { keyEpoch: 4 }),
    invNeg("vault_id differs from signed", {
      vaultId: L.uuidToBytes("0192f7a8-4000-7000-8000-00000000000a"),
    }),
    invNeg("signed by someone else", { inviterIdentityPublicKey: rec.identityPublicKey }),
    invNeg("sealed swapped", { sealed: sealed }),
    invNeg("grant epoch mismatch under valid signature", {
      sealed: mismatchedGrant,
      signature: mismatchedSig,
    }),
  ];
  files["sharing.json"] = doc("sharing", "Sealed boxes and signed vault invites (SPEC §8).", {
    seal,
    seal_invalid: sealInvalid,
    invite,
    invite_invalid: inviteInvalid,
  });
}

// ------------------------------------------------------------------ identity
{
  const a = L.signingKeyPairFromSeed(det("id/a", 32)).publicKey;
  const b = L.signingKeyPairFromSeed(det("id/b", 32)).publicKey;
  const c = L.signingKeyPairFromSeed(det("id/c", 32)).publicKey;
  const sn = [
    [a, b],
    [b, a],
    [a, c],
    [a, a],
  ].map(([x, y]) => ({
    key_a: hex(must(x)),
    key_b: hex(must(y)),
    safety_number: L.safetyNumber(must(x), must(y)),
  }));
  assert(sn[0]?.safety_number === sn[1]?.safety_number, "safety number symmetric");
  const ids = [a, b, c, new Uint8Array(32)].map((k) => ({
    identity_public_key: hex(k),
    liso_id: L.lisoId(k),
  }));
  files["identity.json"] = doc("identity", "Safety Number and Liso ID (SPEC §9).", {
    safety_number: sn,
    liso_id: ids,
  });
}

// ------------------------------------------------------------------ signatures
{
  const rfc8032 = {
    name: "RFC 8032 7.1 TEST 1",
    seed: "9d61b19deffd5a60ba844af492ec2cc44449c5697b326919703bac031cae7f60",
    public_key: "d75a980182b10ab7d54bfed3c964073a0ee172f3daa62325af021a68f707511a",
    message: "",
    signature:
      "e5564300c360ac729086e2cc806e828a84877f1eb8e5d974d873e065224901555fb8821590a33bacc61e39701cf9b46bd25bf5f0595bbe24655141438e7a100b",
  };
  const kp = L.signingKeyPairFromSeed(L.fromHex(rfc8032.seed));
  assert(hex(kp.publicKey) === rfc8032.public_key, "rfc8032 pk");
  assert(hex(L.signDetached(new Uint8Array(0), kp.secretKey)) === rfc8032.signature, "rfc8032 sig");

  const identity = L.signingKeyPairFromSeed(det("sig/identity", 32));
  const device = L.signingKeyPairFromSeed(det("sig/device", 32));
  const stmt: L.EnrollmentStatement = {
    accountId: L.uuidToBytes("0192f7a8-3c4d-7e5f-8a9b-0c1d2e3f4a5b"),
    deviceId: L.uuidToBytes("0192f7a8-7000-7000-8000-0000000000d1"),
    devicePublicKey: device.publicKey,
    platform: "android",
    createdAtMs: 1764633600000,
  };
  const stmtJson = (s: L.EnrollmentStatement) => ({
    account_id: hex(s.accountId),
    device_id: hex(s.deviceId),
    device_public_key: hex(s.devicePublicKey),
    platform: s.platform,
    created_at_ms: String(s.createdAtMs),
  });
  const sig = L.signEnrollment(stmt, identity.secretKey);
  const enrollment = [
    {
      name: "device enrollment",
      identity_seed: hex(identity.seed),
      identity_public_key: hex(identity.publicKey),
      ...stmtJson(stmt),
      message: hex(L.enrollmentStatementBytes(stmt)),
      signature: hex(sig),
    },
  ];
  const enrNeg = (
    name: string,
    s: L.EnrollmentStatement,
    signature = sig,
    pk = identity.publicKey,
  ) => {
    const valid = L.verifyEnrollment(s, signature, pk);
    assert(!valid, name);
    return { name, identity_public_key: hex(pk), ...stmtJson(s), signature: hex(signature), valid };
  };
  const enrollmentInvalid = [
    enrNeg("platform changed", { ...stmt, platform: "ios" }),
    enrNeg("created_at changed", { ...stmt, createdAtMs: 1764633600001 }),
    enrNeg("device key changed", { ...stmt, devicePublicKey: identity.publicKey }),
    enrNeg("signature bit flip", stmt, flip(sig, 10)),
    enrNeg("signed by device key", stmt, L.signEnrollment(stmt, device.secretKey)),
  ];
  const ch: L.AuthChallenge = {
    purpose: "device-session",
    serverOrigin: "https://sync.example.com",
    subjectId: stmt.deviceId,
    challenge: det("sig/challenge", 32),
    expiresAtMs: 1764633900000,
  };
  const recoveryAuth = L.deriveRecoveryAuthKeyPair(
    L.mnemonicToSeed(L.entropyToMnemonic(det("sig/recovery-entropy", 16))),
  );
  const ch2: L.AuthChallenge = { ...ch, purpose: "recovery-login", subjectId: stmt.accountId };
  const chJson = (c: L.AuthChallenge) => ({
    purpose: c.purpose,
    server_origin: c.serverOrigin,
    subject_id: hex(c.subjectId),
    challenge: hex(c.challenge),
    expires_at_ms: String(c.expiresAtMs),
  });
  const challenge = [
    {
      name: "device session",
      signer_seed: hex(device.seed),
      public_key: hex(device.publicKey),
      ...chJson(ch),
      message: hex(L.challengeBytes(ch)),
      signature: hex(L.signChallenge(ch, device.secretKey)),
    },
    {
      name: "recovery login",
      signer_seed: hex(recoveryAuth.seed),
      public_key: hex(recoveryAuth.publicKey),
      ...chJson(ch2),
      message: hex(L.challengeBytes(ch2)),
      signature: hex(L.signChallenge(ch2, recoveryAuth.secretKey)),
    },
  ];
  const chSig = L.signChallenge(ch, device.secretKey);
  const chNeg = (name: string, c: L.AuthChallenge) => {
    const valid = L.verifyChallenge(c, chSig, device.publicKey);
    assert(!valid, name);
    return { name, public_key: hex(device.publicKey), ...chJson(c), signature: hex(chSig), valid };
  };
  const challengeInvalid = [
    chNeg("purpose changed", { ...ch, purpose: "recovery-login" }),
    chNeg("origin changed", { ...ch, serverOrigin: "https://evil.example.com" }),
    chNeg("challenge changed", { ...ch, challenge: flip(ch.challenge, 0) }),
    chNeg("expiry changed", { ...ch, expiresAtMs: 1764633900001 }),
  ];
  files["signatures.json"] = doc(
    "signatures",
    "Ed25519 device enrollment and challenge signing (SPEC §10). Timestamps are decimal strings (u64 ms).",
    {
      rfc8032: [rfc8032],
      enrollment,
      enrollment_invalid: enrollmentInvalid,
      challenge,
      challenge_invalid: challengeInvalid,
    },
  );
}

// ------------------------------------------------------------------ export
{
  const params = smallParams("export/salt");
  const exportId = L.uuidToBytes("0192f7a8-8000-7000-8000-0000000000e1");
  const plaintext = L.utf8(
    `{"format":"liso-export","version":1,"items":[${'{"t":"login"},'.repeat(5)}{"t":"note"}]}`,
  );
  const chunkSize = 64;
  const n = L.chunkCount(plaintext.length, chunkSize);
  const nonces = Array.from({ length: n }, (_, i) => det(`export/nonce-${i}`, 24));
  const data = L.encryptExport({
    passphrase: "export passphrase",
    params,
    exportId,
    plaintext,
    chunkSize,
    nonces,
  });
  const cases = [
    {
      name: "export",
      passphrase: "export passphrase",
      ...paramsJson(params),
      export_id: hex(exportId),
      chunk_size: chunkSize,
      plaintext: hex(plaintext),
      nonces: nonces.map(hex),
      header: hex(data.subarray(0, L.EXPORT_HEADER_LENGTH)),
      data: hex(data),
    },
  ];
  const H = L.EXPORT_HEADER_LENGTH;
  const mut = (f: (b: Uint8Array) => void) => {
    const b = Uint8Array.from(data);
    f(b);
    return b;
  };
  const neg = (name: string, d: Uint8Array, passphrase = "export passphrase") => ({
    name,
    passphrase,
    data: hex(d),
    error: errorOf(() => L.decryptExport({ passphrase, data: d })),
  });
  const invalid = [
    neg("wrong passphrase", data, "export passphrasf"),
    neg("truncated: final chunk dropped", data.subarray(0, H + (chunkSize + 40))),
    neg(
      "salt changed",
      mut((b) => {
        b[20] = (b[20] as number) ^ 1;
      }),
    ),
    neg(
      "export_id changed",
      mut((b) => {
        b[34] = (b[34] as number) ^ 1;
      }),
    ),
    neg(
      "iterations 11 (DoS bound)",
      mut((b) => b.set(L.u32(11), 13)),
    ),
    neg(
      "bad magic",
      mut((b) => {
        b[5] = 0x46;
      }),
    ),
    neg(
      "unknown version",
      mut((b) => {
        b[7] = 2;
      }),
    ),
    neg("chunk bit flip", flip(data, H + 50)),
  ];
  files["export.json"] = doc("export", ".liso passphrase-encrypted export container (SPEC §11).", {
    cases,
    invalid,
  });
}

// ------------------------------------------------------------------ cipher tool
{
  const amk = det("ct/amk", 32);
  const params = smallParams("ct/salt");
  const text = [
    {
      name: "AMK mode",
      mode: "amk",
      amk,
      text: "Meet at the usual place at 9.",
      nonce: det("ct/text-nonce-1", 24),
    },
    {
      name: "passphrase mode",
      mode: "passphrase",
      passphrase: "shared secret",
      params,
      text: "Hello, non-Liso friend ✓",
      nonce: det("ct/text-nonce-2", 24),
    },
    { name: "empty text", mode: "amk", amk, text: "", nonce: det("ct/text-nonce-3", 24) },
  ].map((c) => {
    const key: L.CipherToolKey =
      c.mode === "amk"
        ? { amk: must(c.amk) }
        : { passphrase: must(c.passphrase), params: must(c.params) };
    const armored = L.cipherToolEncryptText({ key, text: c.text, nonce: c.nonce });
    return {
      name: c.name,
      mode: c.mode,
      ...(c.mode === "amk"
        ? { amk: hex(amk) }
        : { passphrase: c.passphrase, ...paramsJson(params) }),
      text: c.text,
      nonce: hex(c.nonce),
      armored,
    };
  });
  const a0 = must(text[0]).armored;
  const body0 = L.fromBase64Url(a0.slice(7));
  const rearm = (b: Uint8Array) => `LISO2T:${L.toBase64Url(b)}`;
  const tneg = (
    name: string,
    armored: string,
    secrets: { amk?: Uint8Array; passphrase?: string },
  ) => ({
    name,
    armored,
    ...(secrets.amk ? { amk: hex(secrets.amk) } : {}),
    ...(secrets.passphrase !== undefined ? { passphrase: secrets.passphrase } : {}),
    error: errorOf(() => L.cipherToolDecryptText({ armored, ...secrets })),
  });
  const mode3 = Uint8Array.from(body0);
  mode3[1] = 3;
  const v2 = Uint8Array.from(body0);
  v2[0] = 2;
  const textInvalid = [
    tneg("wrong AMK", a0, { amk: det("ct/other-amk", 32) }),
    tneg("wrong passphrase", must(text[1]).armored, { passphrase: "shared secreT" }),
    tneg("ciphertext bit flip", rearm(flip(body0, -1)), { amk }),
    tneg("mode byte changed to passphrase", rearm(Uint8Array.from([1, 2, ...body0.subarray(2)])), {
      amk,
      passphrase: "x",
    }),
    tneg("unknown mode", rearm(mode3), { amk }),
    tneg("unknown version", rearm(v2), { amk }),
    tneg("missing prefix", a0.slice(7), { amk }),
    tneg("invalid base64url", `${a0}=`, { amk }),
    tneg("needs AMK but only passphrase given", a0, { passphrase: "x" }),
    tneg("too short", rearm(body0.subarray(0, 30)), { amk }),
  ];
  const fileCases = [
    {
      name: "file, AMK mode",
      mode: "amk",
      key: { amk } as L.CipherToolKey,
      plaintext: pattern(70),
      label: "ct/file-1",
    },
    {
      name: "file, passphrase mode",
      mode: "passphrase",
      key: { passphrase: "shared secret", params } as L.CipherToolKey,
      plaintext: L.utf8("file body"),
      label: "ct/file-2",
    },
  ].map((c) => {
    const id = det(`${c.label}/id`, 16);
    const n = L.chunkCount(c.plaintext.length, 32);
    const nonces = Array.from({ length: n }, (_, i) => det(`${c.label}/nonce-${i}`, 24));
    const data = L.cipherToolEncryptFile({
      key: c.key,
      fileId: id,
      plaintext: c.plaintext,
      chunkSize: 32,
      nonces,
    });
    return {
      name: c.name,
      mode: c.mode,
      ...(c.mode === "amk"
        ? { amk: hex(amk) }
        : { passphrase: "shared secret", ...paramsJson(params) }),
      file_id: hex(id),
      chunk_size: 32,
      plaintext: hex(c.plaintext),
      nonces: nonces.map(hex),
      data: hex(data),
    };
  });
  const f0 = L.fromHex(must(fileCases[0]).data);
  const fneg = (
    name: string,
    data: Uint8Array,
    secrets: { amk?: Uint8Array; passphrase?: string },
  ) => ({
    name,
    data: hex(data),
    ...(secrets.amk ? { amk: hex(secrets.amk) } : {}),
    ...(secrets.passphrase !== undefined ? { passphrase: secrets.passphrase } : {}),
    error: errorOf(() => L.cipherToolDecryptFile({ data, ...secrets })),
  });
  const fileInvalid = [
    fneg("wrong AMK", f0, { amk: det("ct/other-amk", 32) }),
    fneg("truncated: final chunk dropped", f0.subarray(0, 9 + 28 + 72), { amk }),
    fneg("chunk bit flip", flip(f0, 60), { amk }),
    fneg("bad magic", flip(f0, 0), { amk }),
    fneg(
      "unknown version",
      (() => {
        const b = Uint8Array.from(f0);
        b[7] = 2;
        return b;
      })(),
      { amk },
    ),
  ];
  const detect = [
    { input_text: a0 },
    { input_text: `  ${a0}\n` },
    { input_text: "U2FsdGVkX1+legacy" },
    { input_hex: hex(f0.subarray(0, 16)) },
    { input_hex: hex(L.encodeFileHeader(fileId, 32)) },
    { input_hex: `${hex(L.utf8("LISO2E"))}0001` },
    { input_hex: hex(L.utf8(a0.slice(0, 12))) },
    { input_hex: "00112233445566778899" },
    { input_hex: "" },
  ].map((c) => ({
    ...c,
    format: L.detectFormat("input_text" in c ? must(c.input_text) : L.fromHex(must(c.input_hex))),
  }));
  files["cipher-tool.json"] = doc(
    "cipher-tool",
    "Cipher Tool v2: LISO2T text and LISO2C files (SPEC §12).",
    {
      text,
      text_invalid: textInvalid,
      file: fileCases,
      file_invalid: fileInvalid,
      detect,
    },
  );
}

// ------------------------------------------------------------------ emergency kit
{
  const accountId = L.uuidToBytes("0192f7a8-3c4d-7e5f-8a9b-0c1d2e3f4a5b");
  const cases = [
    { name: "12 words, Liso Cloud", entropy: det("kit/entropy-1", 16), serverUrl: "" },
    {
      name: "24 words, self-hosted",
      entropy: det("kit/entropy-2", 32),
      serverUrl: "https://liso.example.org",
    },
  ].map((c) => ({
    name: c.name,
    account_id: hex(accountId),
    entropy: hex(c.entropy),
    server_url: c.serverUrl,
    mnemonic: L.entropyToMnemonic(c.entropy),
    kit: L.encodeEmergencyKit({ accountId, entropy: c.entropy, serverUrl: c.serverUrl }),
  }));
  const k0 = must(cases[1]).kit;
  const raw = L.fromBase64Url(k0.slice(7));
  const rearm = (b: Uint8Array) => `LISO2K:${L.toBase64Url(b)}`;
  const withChecksum = (body: Uint8Array) =>
    rearm(L.concatBytes(body, L.sha256(body).subarray(0, 4)));
  const bodyV2 = Uint8Array.from(raw.subarray(0, raw.length - 4));
  bodyV2[0] = 2;
  const bodyEnt = Uint8Array.from(raw.subarray(0, raw.length - 4));
  bodyEnt[17] = 20;
  const neg = (name: string, kit: string) => ({
    name,
    kit,
    error: errorOf(() => L.decodeEmergencyKit(kit)),
  });
  const invalid = [
    neg("checksum mismatch", rearm(flip(raw, 5))),
    neg("missing prefix", k0.slice(7)),
    neg("unknown version", withChecksum(bodyV2)),
    neg("bad entropy length", withChecksum(bodyEnt)),
    neg(
      "url length mismatch",
      withChecksum(L.concatBytes(raw.subarray(0, raw.length - 4), Uint8Array.of(0x41))),
    ),
    neg("too short", rearm(raw.subarray(0, 20))),
  ];
  files["emergency-kit.json"] = doc("emergency-kit", "Emergency Kit QR payload (SPEC §13).", {
    cases,
    invalid,
  });
}

// ------------------------------------------------------------------ wire encodings
{
  /** contracts `canonicalJson` (sorted keys, no whitespace, safe integers only). */
  const canon = (v: unknown): string => {
    if (v === null) return "null";
    if (typeof v === "string") return JSON.stringify(v);
    if (typeof v === "boolean") return v ? "true" : "false";
    if (typeof v === "number") {
      if (!Number.isSafeInteger(v)) throw new Error("canon: safe integers only");
      return String(v);
    }
    if (Array.isArray(v)) return `[${v.map(canon).join(",")}]`;
    if (typeof v === "object") {
      const o = v as Record<string, unknown>;
      const keys = Object.keys(o)
        .filter((k) => o[k] !== undefined)
        .sort();
      return `{${keys.map((k) => `${JSON.stringify(k)}:${canon(o[k])}`).join(",")}}`;
    }
    throw new Error(`canon: ${typeof v}`);
  };
  const b64 = L.toBase64Url;
  const sigBytes = (purpose: string, statement: unknown) =>
    L.utf8(`liso/v2/sig/${purpose}\n${canon(statement)}`);
  const wkJson = (bin: Uint8Array) => {
    const h = L.parseWrappedKeyHeader(bin);
    return {
      v: h.v,
      alg: "xchacha20poly1305-ietf",
      kid: h.kid,
      nonce: b64(bin.subarray(h.length, h.length + 24)),
      ct: b64(bin.subarray(h.length + 24)),
    };
  };

  const accountIdText = "0192f7a8-3c4d-7e5f-8a9b-0c1d2e3f4a5b";
  const accountId = L.uuidToBytes(accountIdText);
  const amk = det("wire/amk", 32);
  const rkek = det("wire/recovery-kek", 32);
  const ks = L.keysetFromSecrets(det("wire/identity-seed", 32), det("wire/sharing-sk", 32));
  const rauth = L.signingKeyPairFromSeed(det("wire/recovery-auth-seed", 32));
  const password = "correct horse battery staple";
  const kdf: L.KdfParams = {
    alg: "argon2id13",
    memKib: 8192,
    iterations: 1,
    parallelism: 1,
    salt: det("wire/salt", 16),
  };

  const recoverySlot = L.createRecoverySlot({
    recoveryKek: rkek,
    amk,
    accountId,
    nonce: det("wire/nonce-recovery", 24),
  });
  const passwordSlot = L.createPasswordSlot({
    password,
    amk,
    accountId,
    params: kdf,
    nonce: det("wire/nonce-password", 24),
  });
  const wrappedKeyset = L.wrapKey({
    wrappingKey: amk,
    key: L.encodeAccountKeyset(ks),
    kid: "amk",
    slotType: L.SLOT_KEYSET,
    scopeId: accountId,
    nonce: det("wire/nonce-keyset", 24),
  });
  const recoveryJson = { type: "recovery", wrapped_amk: wkJson(recoverySlot) };
  const passwordJson = {
    type: "password",
    wrapped_amk: wkJson(passwordSlot.subarray(27)),
    kdf: {
      alg: "argon2id",
      m_kib: kdf.memKib,
      t: kdf.iterations,
      p: kdf.parallelism,
      salt: b64(kdf.salt),
    },
  };
  const bundle = {
    format: 1,
    slots: [recoveryJson, passwordJson],
    wrapped_keyset: wkJson(wrappedKeyset),
  };
  assert(
    hex(L.openPasswordSlot({ password, slot: passwordSlot, accountId })) === hex(amk),
    "password slot opens",
  );

  const wrappedKeyCases = [
    {
      name: "recovery slot",
      slot_type: "recovery",
      wrapping_key: hex(rkek),
      key: hex(amk),
      binary: recoverySlot,
    },
    {
      name: "wrapped keyset",
      slot_type: "keyset",
      wrapping_key: hex(amk),
      key: hex(L.encodeAccountKeyset(ks)),
      binary: wrappedKeyset,
    },
  ].map((c) => ({
    name: c.name,
    slot_type: c.slot_type,
    scope_id: hex(accountId),
    wrapping_key: c.wrapping_key,
    key: c.key,
    binary: hex(c.binary),
    json: wkJson(c.binary),
    canonical: canon(wkJson(c.binary)),
  }));
  const wkBase = wkJson(recoverySlot);
  const wrappedKeyInvalid = [
    { name: "unknown alg", json: { ...wkBase, alg: "aes-256-gcm" }, error: "unsupported" },
    { name: "version 2", json: { ...wkBase, v: 2 }, error: "unsupported" },
    { name: "empty kid", json: { ...wkBase, kid: "" }, error: "malformed" },
    { name: "kid over 64 bytes", json: { ...wkBase, kid: "k".repeat(65) }, error: "malformed" },
    {
      name: "short nonce",
      json: { ...wkBase, nonce: b64(new Uint8Array(23)) },
      error: "malformed",
    },
    { name: "padded base64url", json: { ...wkBase, ct: `${wkBase.ct}=` }, error: "malformed" },
  ];

  const vaultIdText = "0192f7a8-4000-7000-8000-00000000000a";
  const vaultId = L.uuidToBytes(vaultIdText);
  const personalKey = det("wire/personal-vault-key", 32);
  const personalEntry = b64(
    L.wrapKey({
      wrappingKey: amk,
      key: personalKey,
      kid: "amk",
      slotType: L.SLOT_VAULT_KEY,
      scopeId: vaultId,
      nonce: det("wire/nonce-personal", 24),
    }),
  );

  // Shared vault key entries: b64url(sealed(105) ‖ signature(64)), SPEC §8.2/§8.3.
  const signer = L.keysetFromSecrets(
    det("wire/signer-identity", 32),
    det("wire/signer-sharing", 32),
  );
  const sharedVaultIdText = "0192f7a8-4000-7000-8000-00000000000b";
  const sharedVaultId = L.uuidToBytes(sharedVaultIdText);
  const sharedKey = det("wire/shared-vault-key", 32);
  const sharedEntry = (
    from: L.AccountKeyset,
    to: L.AccountKeyset,
    epoch: number,
    label: string,
  ): Uint8Array => {
    const ctx: L.VaultInviteContext = {
      vaultId: sharedVaultId,
      keyEpoch: epoch,
      inviterIdentityPublicKey: from.identityPublicKey,
      recipientIdentityPublicKey: to.identityPublicKey,
      recipientSharingPublicKey: to.sharingPublicKey,
    };
    const sealed = sealDet(
      L.encodeVaultKeyGrant(sharedVaultId, epoch, sharedKey),
      to.sharingPublicKey,
      label,
    );
    return L.concatBytes(
      sealed,
      L.signDetached(L.vaultInviteMessage(ctx, sealed), from.identitySecretKey),
    );
  };
  const openShared = (
    raw: Uint8Array,
    signerPk: Uint8Array,
    epoch: number,
    vid = sharedVaultId,
  ) => {
    if (raw.length !== 169) throw new L.LisoCryptoError("malformed", "entry length");
    return L.openVaultInvite({
      vaultId: vid,
      keyEpoch: epoch,
      inviterIdentityPublicKey: signerPk,
      recipientIdentityPublicKey: ks.identityPublicKey,
      recipientSharingPublicKey: ks.sharingPublicKey,
      sealed: raw.subarray(0, 105),
      signature: raw.subarray(105),
      recipientSharingSecretKey: ks.sharingSecretKey,
    });
  };
  const byOther = sharedEntry(signer, ks, 2, "wire/eph-shared-1");
  const bySelf = sharedEntry(ks, ks, 1, "wire/eph-shared-2");
  assert(hex(openShared(byOther, signer.identityPublicKey, 2)) === hex(sharedKey), "shared entry");
  const sharedCases = [
    {
      name: "signed by another member",
      entry: byOther,
      signer: signer.identityPublicKey,
      epoch: 2,
    },
    { name: "self-signed (vault creator)", entry: bySelf, signer: ks.identityPublicKey, epoch: 1 },
  ].map((c) => ({
    name: c.name,
    vault_id: sharedVaultIdText,
    epoch: c.epoch,
    signer_identity_public_key: hex(c.signer),
    entry: b64(c.entry),
    vault_key: hex(sharedKey),
  }));
  const sharedNeg = (
    name: string,
    entry: Uint8Array,
    signerPk: Uint8Array,
    epoch: number,
    vid = sharedVaultIdText,
  ) => ({
    name,
    vault_id: vid,
    epoch,
    signer_identity_public_key: hex(signerPk),
    entry: b64(entry),
    error: errorOf(() => openShared(entry, signerPk, epoch, L.uuidToBytes(vid))),
  });
  const sharedInvalid = [
    sharedNeg("wrong signer", byOther, ks.identityPublicKey, 2),
    sharedNeg("wrong epoch", byOther, signer.identityPublicKey, 3),
    sharedNeg("wrong vault", byOther, signer.identityPublicKey, 2, vaultIdText),
    sharedNeg(
      "unsigned grant (sealed only)",
      byOther.subarray(0, 105),
      signer.identityPublicKey,
      2,
    ),
    sharedNeg("truncated signature", byOther.subarray(0, 168), signer.identityPublicKey, 2),
    sharedNeg("flipped signature", flip(byOther, -1), signer.identityPublicKey, 2),
    sharedNeg("flipped sealed byte", flip(byOther, 60), signer.identityPublicKey, 2),
  ];

  // Liso ID
  const lisoDisplay = L.lisoId(ks.identityPublicKey);
  const lisoWire = lisoDisplay.replaceAll("-", "");

  // QR pairing (PLAN §5.3)
  const ephSecret = det("wire/pairing-eph-sk", 32);
  const ephPub = L.sharingPublicKeyFromSecret(ephSecret);
  const pairingId = hex(det("wire/pairing-id", 32));
  const qr = {
    v: 1,
    pairing_id: pairingId,
    eph_pub: b64(ephPub),
    server_url: "https://sync.example.com",
  };
  const transcript = { pairing_id: pairingId, eph_pub: b64(ephPub), platform: "ios" };
  const codes = ["042517", "999999", "000000"].map((code) => ({
    code,
    mac: b64(L.hmacSha256(L.utf8(code), sigBytes("pairing_code", transcript))),
  }));
  const account = {
    account_id: accountIdText,
    liso_id: lisoWire,
    identity_pubkey: b64(ks.identityPublicKey),
    sharing_pubkey: b64(ks.sharingPublicKey),
    recovery_auth_pubkey: b64(rauth.publicKey),
    bundle,
    bundle_version: 3,
    is_admin: false,
    created_at: 1767225600000,
  };
  const grantObj = {
    v: 1,
    kind: "liso-pairing-grant",
    account_id: accountIdText,
    amk: b64(amk),
    account,
  };
  const grantText = canon(grantObj);
  const grantSealed = sealDet(L.utf8(grantText), ephPub, "wire/eph-pairing");
  assert(
    L.fromUtf8(L.openSealedBox(grantSealed, ephPub, ephSecret)) === grantText,
    "pairing grant opens",
  );
  const grantInvalid = [
    { name: "not JSON", plaintext: "not json" },
    { name: "version 2", plaintext: canon({ ...grantObj, v: 2 }) },
    { name: "missing kind", plaintext: canon({ ...grantObj, kind: undefined }) },
    { name: "wrong kind", plaintext: canon({ ...grantObj, kind: "liso-pairing" }) },
    {
      name: "account id mismatch",
      plaintext: canon({ ...grantObj, account_id: "0192f7a8-3c4d-7e5f-8a9b-0c1d2e3f4a5c" }),
    },
    { name: "short AMK", plaintext: canon({ ...grantObj, amk: b64(amk.subarray(0, 31)) }) },
    { name: "missing account", plaintext: canon({ ...grantObj, account: undefined }) },
    {
      name: "legacy TS keyset grant",
      plaintext: canon({
        v: 1,
        account_id: accountIdText,
        amk: b64(amk),
        keyset: b64(L.encodeAccountKeyset(ks)),
      }),
    },
  ].map((c) => ({ ...c, error: "malformed" }));

  files["wire.json"] = doc(
    "wire",
    "JSON wire encodings of the binary constructions (SPEC §15): WrappedKey, slots, account bundle, sealed vault keys, Liso ID and the QR pairing transcript.",
    {
      account: {
        account_id: accountIdText,
        amk: hex(amk),
        recovery_kek: hex(rkek),
        password,
        identity_seed: hex(ks.identitySeed),
        identity_public_key: hex(ks.identityPublicKey),
        sharing_secret_key: hex(ks.sharingSecretKey),
        sharing_public_key: hex(ks.sharingPublicKey),
      },
      wrapped_key: wrappedKeyCases,
      wrapped_key_invalid: wrappedKeyInvalid,
      password_slot: {
        binary: hex(passwordSlot),
        json: passwordJson,
        canonical: canon(passwordJson),
      },
      recovery_slot: { binary: hex(recoverySlot), json: recoveryJson },
      bundle: { json: bundle, canonical: canon(bundle) },
      personal_vault_key: {
        vault_id: vaultIdText,
        epoch: 1,
        vault_key: hex(personalKey),
        entry: personalEntry,
      },
      shared_vault_key: sharedCases,
      shared_vault_key_invalid: sharedInvalid,
      liso_id: {
        identity_public_key: hex(ks.identityPublicKey),
        wire: lisoWire,
        display: lisoDisplay,
      },
      pairing: {
        eph_secret_key: hex(ephSecret),
        eph_public_key: hex(ephPub),
        qr,
        qr_text: canon(qr),
        transcript,
        mac_message: L.fromUtf8(sigBytes("pairing_code", transcript)),
        codes,
        grant: {
          json: grantObj,
          plaintext: grantText,
          sealed: b64(grantSealed),
        },
        grant_invalid: grantInvalid,
      },
    },
  );
}

// ------------------------------------------------------------------ send & armored signing
{
  // Liso Send v1 (SPEC §16)
  const sendKey1 = det("send/link-key-1", 32);
  const sendNonce1 = det("send/nonce-1", 24);
  const sendPayload1: L.SendPayload = {
    title: "API Token",
    text: "tok_live_987654321",
    notes: "Rotate after use ✓",
    createdAt: 1730000000000,
  };
  const sealed1 = L.sealSendPayload(sendPayload1, {
    linkKey: sendKey1,
    nonce: sendNonce1,
  });
  const opened1 = L.openSendPayload(sealed1.ciphertext, sealed1.keyB64Url);
  assert(
    opened1.title === sendPayload1.title &&
      opened1.text === sendPayload1.text &&
      opened1.notes === sendPayload1.notes &&
      opened1.createdAt === sendPayload1.createdAt,
    "send v1 without password round-trip",
  );

  const sendKey2 = det("send/link-key-2", 32);
  const sendNonce2 = det("send/nonce-2", 24);
  const sendSalt2 = det("send/salt-2", 16);
  const sendPassword2 = "s3cr3t-passphrase ✓";
  const sendPayload2: L.SendPayload = {
    title: "Shared Secret",
    text: "correct-horse-battery-staple",
    createdAt: 1730000001000,
  };
  const sealed2 = L.sealSendPayload(sendPayload2, {
    password: sendPassword2,
    memKib: 256,
    iterations: 2,
    linkKey: sendKey2,
    nonce: sendNonce2,
    salt: sendSalt2,
  });
  const opened2 = L.openSendPayload(sealed2.ciphertext, sealed2.keyB64Url, {
    password: sendPassword2,
  });
  assert(
    opened2.title === sendPayload2.title &&
      opened2.text === sendPayload2.text &&
      opened2.notes === undefined &&
      opened2.createdAt === sendPayload2.createdAt,
    "send v1 with password round-trip",
  );

  // Tamper 1 bit of the inner AEAD ciphertext in sealed1
  const env1 = JSON.parse(L.fromUtf8(L.fromBase64Url(sealed1.ciphertext))) as Record<
    string,
    unknown
  >;
  const tamperedCt = flip(L.fromBase64Url(env1.ct as string), -1);
  const tamperedCiphertext1 = L.toBase64Url(
    L.utf8(JSON.stringify({ ...env1, ct: L.toBase64Url(tamperedCt) })),
  );
  const wrongKey1 = L.toBase64Url(det("send/wrong-key-1", 32));

  const sendInvalid = [
    {
      name: "tampered ciphertext (no password)",
      ciphertext: tamperedCiphertext1,
      key_b64url: sealed1.keyB64Url,
      password: null as string | null,
    },
    {
      name: "wrong key (no password)",
      ciphertext: sealed1.ciphertext,
      key_b64url: wrongKey1,
      password: null as string | null,
    },
    {
      name: "wrong password",
      ciphertext: sealed2.ciphertext,
      key_b64url: sealed2.keyB64Url,
      password: "wrong-password",
    },
    {
      name: "missing password",
      ciphertext: sealed2.ciphertext,
      key_b64url: sealed2.keyB64Url,
      password: null as string | null,
    },
  ].map((c) => ({
    ...c,
    error: errorOf(() =>
      L.openSendPayload(c.ciphertext, c.key_b64url, c.password ? { password: c.password } : {}),
    ),
  }));

  // Armored Ed25519 Signed Messages (SPEC §17)
  const signKp = L.signingKeyPairFromSeed(det("armored-signing/identity-seed", 32));
  const otherKp = L.signingKeyPairFromSeed(det("armored-signing/other-seed", 32));
  const signerId = L.lisoId(signKp.publicKey);
  const pubB64Url = L.toBase64Url(signKp.publicKey);

  const msgBasic = "Hello from Liso v2!\nLine 2 ✓";
  const armoredBasic = L.signArmoredText(msgBasic, signKp.secretKey, {
    signer: signerId,
    publicKey: signKp.publicKey,
  });
  const verifiedBasic = L.verifyArmoredText(armoredBasic, { expectedPublicKey: pubB64Url });
  assert(
    verifiedBasic.message === msgBasic &&
      verifiedBasic.signer === signerId &&
      verifiedBasic.publicKey === pubB64Url,
    "armored basic round-trip",
  );

  const msgCrlf = "Line one\nLine two\nLine three";
  const armoredCrlf = L.signArmoredText(msgCrlf, signKp.secretKey, {
    signer: signerId,
    publicKey: signKp.publicKey,
  }).replaceAll("\n", "\r\n");
  const verifiedCrlf = L.verifyArmoredText(armoredCrlf, { expectedPublicKey: pubB64Url });
  assert(verifiedCrlf.message === msgCrlf, "armored CRLF round-trip");

  const msgQuoted =
    'Here is an example:\n-----BEGIN LISO SIGNATURE-----\n{"fake":true}\nEnd of quote.';
  const armoredQuoted = L.signArmoredText(msgQuoted, signKp.secretKey, {
    signer: signerId,
    publicKey: signKp.publicKey,
  });
  const verifiedQuoted = L.verifyArmoredText(armoredQuoted, { expectedPublicKey: pubB64Url });
  assert(verifiedQuoted.message === msgQuoted, "armored quoted marker round-trip");

  const armoredTampered = armoredBasic.replace("Hello from Liso v2!", "Hello from Liso v3!");
  const armoredInvalid = [
    {
      name: "tampered message",
      armored: armoredTampered,
      expected_public_key: null as string | null,
    },
    {
      name: "wrong expected public key",
      armored: armoredBasic,
      expected_public_key: L.toBase64Url(otherKp.publicKey),
    },
  ].map((c) => ({
    ...c,
    error: errorOf(() =>
      L.verifyArmoredText(
        c.armored,
        c.expected_public_key ? { expectedPublicKey: c.expected_public_key } : {},
      ),
    ),
  }));

  files["send-and-signing.json"] = doc(
    "send-and-signing",
    "Liso Send v1 (SPEC §16) and Armored Ed25519 Signed Messages (SPEC §17).",
    {
      send: {
        valid: [
          {
            name: "send without password",
            payload: {
              title: sendPayload1.title,
              text: sendPayload1.text,
              notes: sendPayload1.notes,
              created_at: sendPayload1.createdAt,
            },
            password: null,
            link_key: hex(sendKey1),
            key_b64url: sealed1.keyB64Url,
            nonce: hex(sendNonce1),
            ciphertext: sealed1.ciphertext,
          },
          {
            name: "send with password",
            payload: {
              title: sendPayload2.title,
              text: sendPayload2.text,
              created_at: sendPayload2.createdAt,
            },
            password: sendPassword2,
            mem_kib: 256,
            iterations: 2,
            salt: hex(sendSalt2),
            link_key: hex(sendKey2),
            key_b64url: sealed2.keyB64Url,
            nonce: hex(sendNonce2),
            ciphertext: sealed2.ciphertext,
          },
        ],
        invalid: sendInvalid,
      },
      armored_signing: {
        identity_seed: hex(signKp.seed),
        identity_public_key: hex(signKp.publicKey),
        public_key_b64url: pubB64Url,
        signer: signerId,
        valid: [
          {
            name: "basic message",
            message: msgBasic,
            armored: armoredBasic,
            expected_message: msgBasic,
          },
          {
            name: "CRLF line endings",
            message: msgCrlf,
            armored: armoredCrlf,
            expected_message: msgCrlf,
          },
          {
            name: "message containing quoted signature marker",
            message: msgQuoted,
            armored: armoredQuoted,
            expected_message: msgQuoted,
          },
        ],
        invalid: armoredInvalid,
      },
    },
  );
}

// ------------------------------------------------------------------ write / check
let mismatches = 0;
for (const [name, content] of Object.entries(files)) {
  const text = `${JSON.stringify(content, null, 2)}\n`;
  const path = join(vectorsDir, name);
  if (check) {
    let current = "";
    try {
      current = readFileSync(path, "utf8");
    } catch {
      // missing file counts as a mismatch
    }
    if (current !== text) {
      console.error(
        `vectors/${name} is out of date; run pnpm --filter @liso/crypto-spec gen-vectors`,
      );
      mismatches++;
    }
  } else {
    writeFileSync(path, text);
    console.log(`wrote vectors/${name}`);
  }
}
if (check) {
  if (mismatches > 0) process.exit(1);
  console.log(`all ${Object.keys(files).length} vector files are reproducible`);
}
