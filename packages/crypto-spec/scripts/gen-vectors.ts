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

const here = dirname(fileURLToPath(import.meta.url));
const vectorsDir = join(here, "..", "vectors");
const check = process.argv.includes("--check");

await L.ready();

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
    const pqAuth = L.derivePqRecoveryAuthKeyPair(seed);
    return {
      mnemonic: c.mnemonic,
      seed: hex(seed),
      recovery_kek: hex(L.deriveRecoveryKek(seed)),
      recovery_auth_seed: hex(auth.seed),
      recovery_auth_public_key: hex(auth.publicKey),
      pq_recovery_auth_seed: hex(pqAuth.seed),
      pq_recovery_auth_public_key: hex(pqAuth.publicKey),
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
    allowWeakForTesting: true,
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
    // The shortest PIN the spec allows (4 digits).
    {
      name: "pin slot, 4 digits",
      pin: "4806",
      amk: hex(amk),
      account_id: hex(accountId),
      ...paramsJson(pinParams),
      nonce: hex(pinNonce),
      slot: hex(
        L.createPinSlot({ pin: "4806", amk, accountId, params: pinParams, nonce: pinNonce }),
      ),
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
    allowWeakForTesting: true,
  });
  const pinSlotInvalid = [
    pinBad("wrong pin", "480614", pinSlotBytes),
    pinBad("wrong account", pin, pinSlotBytes, vaultId),
    pinBad("salt changed", pin, pinSaltChanged),
    pinBad("password slot opened as pin slot", pin, pwAsPin),
    pinBad("unknown slot version", pin, pinVersion),
    pinBad("too short", pin, pinSlotBytes.subarray(0, 20)),
    pinBad("pin too short", "480", pinSlotBytes),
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

  // SPEC §4.7: a 256-byte RSA-2048 signature stands in for the Windows Hello KeyCredential.
  const whSig = det("windows-hello/signature", 256);
  const whChallenge = det("windows-hello/challenge", 32);
  const whSecret = det("windows-hello/secret", 32);
  const whNonce = det("windows-hello/nonce", 24);
  const whItemBytes = L.createWindowsHelloItem({
    signature: whSig,
    challenge: whChallenge,
    secret: whSecret,
    nonce: whNonce,
  });
  const windowsHelloItem = [
    {
      name: "windows hello item",
      signature: hex(whSig),
      kek: hex(L.deriveWindowsHelloKek(whSig)),
      challenge: hex(whChallenge),
      secret: hex(whSecret),
      nonce: hex(whNonce),
      item: hex(whItemBytes),
    },
  ];
  const whBad = (name: string, sig: Uint8Array, item: Uint8Array) => ({
    name,
    signature: hex(sig),
    item: hex(item),
    error: errorOf(() => L.openWindowsHelloItem({ signature: sig, item })),
  });
  const whAsBiometric = L.concatBytes(
    whItemBytes.subarray(0, 33),
    L.wrapKey({
      wrappingKey: L.deriveWindowsHelloKek(whSig),
      key: whSecret,
      kid: "whkek",
      slotType: "biometric",
      scopeId: new Uint8Array(16),
      nonce: whNonce,
    }),
  );
  const whVersion = Uint8Array.from(whItemBytes);
  whVersion[0] = 2;
  const windowsHelloItemInvalid = [
    whBad("wrong signature", det("windows-hello/other-signature", 256), whItemBytes),
    whBad("wrapped key bit flip", whSig, flip(whItemBytes, whItemBytes.length - 1)),
    whBad("wrapped under another slot type", whSig, whAsBiometric),
    whBad("unknown item version", whSig, whVersion),
    whBad("too short", whSig, whItemBytes.subarray(0, 32)),
    whBad("no wrapped key", whSig, whItemBytes.subarray(0, 33)),
    whBad("signature 63 bytes", whSig.subarray(0, 63), whItemBytes),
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

  const ks = L.keysetFromSecrets(
    det("keyset/identity-seed", 32),
    det("keyset/pq-sharing-seed", 32),
    det("keyset/pq-identity-seed", 32),
  );
  const ksEncoded = L.encodeAccountKeyset(ks);
  const ksNonce = det("keyset/nonce", 24);
  const keyset = [
    {
      name: "account keyset v4",
      identity_seed: hex(ks.identitySeed),
      pq_sharing_seed: hex(ks.pqSharingSeed),
      pq_identity_seed: hex(ks.pqIdentitySeed),
      identity_public_key: hex(ks.identityPublicKey),
      identity_secret_key: hex(ks.identitySecretKey),
      pq_sharing_public_key: hex(ks.pqSharingPublicKey),
      pq_identity_public_key: hex(ks.pqIdentityPublicKey),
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
  const ksV1 = Uint8Array.from(ksEncoded.subarray(0, 65));
  ksV1[0] = 1;
  const ksV2 = Uint8Array.from(ksEncoded);
  ksV2[0] = 2;
  const ksV3 = Uint8Array.from(ksEncoded);
  ksV3[0] = 3;
  const ksV5 = Uint8Array.from(ksEncoded);
  ksV5[0] = 5;
  const keysetInvalid = [
    {
      name: "legacy v1 rejected as unsupported",
      encoded: hex(ksV1),
      error: errorOf(() => L.decodeAccountKeyset(ksV1)),
    },
    {
      name: "legacy v2 rejected as unsupported",
      encoded: hex(ksV2),
      error: errorOf(() => L.decodeAccountKeyset(ksV2)),
    },
    {
      name: "legacy v3 rejected as unsupported",
      encoded: hex(ksV3),
      error: errorOf(() => L.decodeAccountKeyset(ksV3)),
    },
    {
      name: "unknown version 5",
      encoded: hex(ksV5),
      error: errorOf(() => L.decodeAccountKeyset(ksV5)),
    },
    {
      name: "v4 wrong length",
      encoded: hex(ksEncoded.subarray(0, 96)),
      error: errorOf(() => L.decodeAccountKeyset(ksEncoded.subarray(0, 96))),
    },
    {
      name: "empty",
      encoded: "",
      error: errorOf(() => L.decodeAccountKeyset(new Uint8Array(0))),
    },
  ];
  files["keywrap.json"] = doc(
    "keywrap",
    "Key wrap, password slot, recovery slot, PIN slot, passkey slot, Windows Hello item and Account Keyset (SPEC §4, §5).",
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
      windows_hello_item: windowsHelloItem,
      windows_hello_item_invalid: windowsHelloItemInvalid,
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
    det("share/recipient-pq-sharing", 32),
    det("share/recipient-pq-identity", 32),
  );
  const inviter = L.keysetFromSecrets(
    det("share/inviter-identity", 32),
    det("share/inviter-pq-sharing", 32),
    det("share/inviter-pq-identity", 32),
  );
  const msg = L.utf8("sealed hello");
  const ad = L.utf8("liso/v2/sharing-test");
  const sealed = L.sealBoxPq(msg, rec.pqSharingPublicKey, ad, {
    kemSeed: det("share/pq-kem-seed-1", 64),
    nonce: det("share/pq-nonce-1", 24),
  });
  assert(
    hex(L.openSealedBoxPq(sealed, rec.pqSharingPublicKey, rec.pqSharingSecretKey, ad)) === hex(msg),
    "sealBoxPq opens",
  );
  const sealPq = [
    {
      name: "sealed PQ box",
      recipient_pq_public_key: hex(rec.pqSharingPublicKey),
      recipient_pq_secret_key: hex(rec.pqSharingSecretKey),
      context_ad: hex(ad),
      plaintext: hex(msg),
      sealed: hex(sealed),
    },
  ];
  const sealPqNeg = (
    name: string,
    s: Uint8Array,
    pk = rec.pqSharingPublicKey,
    sk = rec.pqSharingSecretKey,
    ctxAd = ad,
  ) => ({
    name,
    recipient_pq_public_key: hex(pk),
    recipient_pq_secret_key: hex(sk),
    context_ad: hex(ctxAd),
    sealed: hex(s),
    error: errorOf(() => L.openSealedBoxPq(s, pk, sk, ctxAd)),
  });
  const sealPqInvalid = [
    sealPqNeg("tampered", flip(sealed, 40)),
    sealPqNeg(
      "wrong context AD",
      sealed,
      rec.pqSharingPublicKey,
      rec.pqSharingSecretKey,
      L.utf8("other"),
    ),
    sealPqNeg("wrong recipient", sealed, inviter.pqSharingPublicKey, inviter.pqSharingSecretKey),
    sealPqNeg("too short", sealed.subarray(0, 47)),
  ];

  const ctx: L.VaultInviteV3Context = {
    vaultId: L.uuidToBytes("0192f7a8-4000-7000-8000-000000000009"),
    keyEpoch: 3,
    inviterIdentityPublicKey: inviter.identityPublicKey,
    inviterPqIdentityPublicKey: inviter.pqIdentityPublicKey,
    recipientIdentityPublicKey: rec.identityPublicKey,
    recipientPqSharingPublicKey: rec.pqSharingPublicKey,
  };
  const vaultKey = det("share/vault-key", 32);
  const grant = L.encodeVaultKeyGrant(ctx.vaultId, ctx.keyEpoch, vaultKey);
  const inv = L.createVaultInviteV3({
    ...ctx,
    vaultKey,
    inviterIdentitySecretKey: inviter.identitySecretKey,
    inviterPqIdentitySecretKey: inviter.pqIdentitySecretKey,
    testOpts: {
      kemSeed: det("share/inv3-kem-seed", 64),
      nonce: det("share/inv3-nonce", 24),
      deterministicSig: true,
    },
  });
  const message = L.vaultInviteV3Message(ctx, inv.sealed);
  const ctxJson = (c: L.VaultInviteV3Context) => ({
    vault_id: hex(c.vaultId),
    key_epoch: String(c.keyEpoch),
    inviter_identity_public_key: hex(c.inviterIdentityPublicKey),
    inviter_pq_identity_public_key: hex(c.inviterPqIdentityPublicKey),
    recipient_identity_public_key: hex(c.recipientIdentityPublicKey),
    recipient_pq_sharing_public_key: hex(c.recipientPqSharingPublicKey),
  });
  const invite = [
    {
      name: "vault invite v3",
      ...ctxJson(ctx),
      inviter_identity_secret_key: hex(inviter.identitySecretKey),
      inviter_pq_identity_secret_key: hex(inviter.pqIdentitySecretKey),
      recipient_pq_sharing_secret_key: hex(rec.pqSharingSecretKey),
      vault_key: hex(vaultKey),
      grant: hex(grant),
      sealed: hex(inv.sealed),
      message: hex(message),
      signature: hex(inv.signature),
      pq_signature: hex(inv.pqSignature),
    },
  ];
  assert(
    hex(
      L.openVaultInviteV3({
        ...ctx,
        sealed: inv.sealed,
        signature: inv.signature,
        pqSignature: inv.pqSignature,
        recipientPqSharingSecretKey: rec.pqSharingSecretKey,
      }),
    ) === hex(vaultKey),
    "invite v3 opens",
  );
  const mismatchedGrant = L.sealBoxPq(
    L.encodeVaultKeyGrant(ctx.vaultId, 2, vaultKey),
    rec.pqSharingPublicKey,
    L.vaultGrantPqContextAd(ctx.vaultId, ctx.keyEpoch),
    { kemSeed: det("share/inv3-mismatch-kem", 64), nonce: det("share/inv3-mismatch-nonce", 24) },
  );
  const mismatchedMsg = L.vaultInviteV3Message(ctx, mismatchedGrant);
  const mismatchedSig = L.signDetached(mismatchedMsg, inviter.identitySecretKey);
  const mismatchedPqSig = L.mldsa65Sign(mismatchedMsg, inviter.pqIdentitySecretKey, {
    deterministic: true,
  });
  const invNeg = (
    name: string,
    over: Partial<
      L.VaultInviteV3Context & {
        sealed: Uint8Array;
        signature: Uint8Array;
        pqSignature: Uint8Array;
      }
    >,
  ) => {
    const input = {
      ...ctx,
      sealed: inv.sealed,
      signature: inv.signature,
      pqSignature: inv.pqSignature,
      recipientPqSharingSecretKey: rec.pqSharingSecretKey,
      ...over,
    };
    return {
      name,
      ...ctxJson(input),
      recipient_pq_sharing_secret_key: hex(input.recipientPqSharingSecretKey),
      sealed: hex(input.sealed),
      signature: hex(input.signature),
      pq_signature: hex(input.pqSignature),
      error: errorOf(() => L.openVaultInviteV3(input)),
    };
  };
  const inviteInvalid = [
    invNeg("Ed25519 signature bit flip", { signature: flip(inv.signature, 0) }),
    invNeg("ML-DSA-65 signature bit flip", { pqSignature: flip(inv.pqSignature, 100) }),
    invNeg("key_epoch differs from signed", { keyEpoch: 4 }),
    invNeg("vault_id differs from signed", {
      vaultId: L.uuidToBytes("0192f7a8-4000-7000-8000-00000000000a"),
    }),
    invNeg("signed by someone else", {
      inviterIdentityPublicKey: rec.identityPublicKey,
      inviterPqIdentityPublicKey: rec.pqIdentityPublicKey,
    }),
    invNeg("sealed swapped", { sealed }),
    invNeg("grant epoch mismatch under valid signatures", {
      sealed: mismatchedGrant,
      signature: mismatchedSig,
      pqSignature: mismatchedPqSig,
    }),
  ];
  files["sharing.json"] = doc(
    "sharing",
    "Post-quantum sealed boxes and signed vault invites v3 (SPEC §8).",
    {
      seal_pq: sealPq,
      seal_pq_invalid: sealPqInvalid,
      invite: invite,
      invite_invalid: inviteInvalid,
    },
  );
}

// ------------------------------------------------------------------ identity
{
  const a = L.keysetFromSecrets(det("id/a", 32), det("id/a-sh", 32), det("id/a-pq", 32));
  const b = L.keysetFromSecrets(det("id/b", 32), det("id/b-sh", 32), det("id/b-pq", 32));
  const c = L.keysetFromSecrets(det("id/c", 32), det("id/c-sh", 32), det("id/c-pq", 32));
  const sn = [
    [a, b],
    [b, a],
    [a, c],
    [a, a],
  ].map(([x, y]) => ({
    key_a: hex(must(x).identityPublicKey),
    pq_key_a: hex(must(x).pqIdentityPublicKey),
    key_b: hex(must(y).identityPublicKey),
    pq_key_b: hex(must(y).pqIdentityPublicKey),
    safety_number: L.safetyNumberV2(
      must(x).identityPublicKey,
      must(x).pqIdentityPublicKey,
      must(y).identityPublicKey,
      must(y).pqIdentityPublicKey,
    ),
  }));
  assert(sn[0]?.safety_number === sn[1]?.safety_number, "safety number v2 symmetric");
  const ids = [a, b, c].map((k) => ({
    identity_public_key: hex(k.identityPublicKey),
    pq_identity_public_key: hex(k.pqIdentityPublicKey),
    liso_id: L.lisoId(k.identityPublicKey, k.pqIdentityPublicKey),
  }));
  files["identity.json"] = doc("identity", "Safety Number v2 and hybrid Liso ID (SPEC §9).", {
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
    allowWeakForTesting: true,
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
    const armored = L.cipherToolEncryptText({
      key,
      text: c.text,
      nonce: c.nonce,
      allowWeakForTesting: true,
    });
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
      allowWeakForTesting: true,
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
  const ks = L.keysetFromSecrets(
    det("wire/identity-seed", 32),
    det("wire/pq-sharing-seed", 32),
    det("wire/pq-identity-seed", 32),
  );
  const rauth = L.signingKeyPairFromSeed(det("wire/recovery-auth-seed", 32));
  const pqRauth = L.mldsa65KeyPairFromSeed(det("wire/pq-recovery-auth-seed", 32));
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
    allowWeakForTesting: true,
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

  // Shared vault key entries: b64url(0x03 ‖ sealed_pq(1219) ‖ ed25519_sig(64) ‖ mldsa65_sig(3309)) (4593B), SPEC §15.5.
  const signer = L.keysetFromSecrets(
    det("wire/signer-identity", 32),
    det("wire/signer-pq-sharing", 32),
    det("wire/signer-pq-identity", 32),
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
    const inv = L.createVaultInviteV3({
      vaultId: sharedVaultId,
      keyEpoch: epoch,
      vaultKey: sharedKey,
      inviterIdentityPublicKey: from.identityPublicKey,
      inviterIdentitySecretKey: from.identitySecretKey,
      inviterPqIdentityPublicKey: from.pqIdentityPublicKey,
      inviterPqIdentitySecretKey: from.pqIdentitySecretKey,
      recipientIdentityPublicKey: to.identityPublicKey,
      recipientPqSharingPublicKey: to.pqSharingPublicKey,
      testOpts: {
        kemSeed: det(`${label}/kem`, 64),
        nonce: det(`${label}/nonce`, 24),
        deterministicSig: true,
      },
    });
    return L.concatBytes(Uint8Array.of(0x03), inv.sealed, inv.signature, inv.pqSignature);
  };
  const openShared = (
    raw: Uint8Array,
    signerEdPk: Uint8Array,
    signerPqPk: Uint8Array,
    epoch: number,
    vid = sharedVaultId,
  ) => {
    if (raw.length !== 4593) throw new L.LisoCryptoError("malformed", "entry length");
    if (raw[0] !== 0x03) throw new L.LisoCryptoError("unsupported", "entry version");
    return L.openVaultInviteV3({
      vaultId: vid,
      keyEpoch: epoch,
      inviterIdentityPublicKey: signerEdPk,
      inviterPqIdentityPublicKey: signerPqPk,
      recipientIdentityPublicKey: ks.identityPublicKey,
      recipientPqSharingPublicKey: ks.pqSharingPublicKey,
      sealed: raw.subarray(1, 1220),
      signature: raw.subarray(1220, 1284),
      pqSignature: raw.subarray(1284, 4593),
      recipientPqSharingSecretKey: ks.pqSharingSecretKey,
    });
  };
  const byOther = sharedEntry(signer, ks, 2, "wire/eph-shared-1");
  const bySelf = sharedEntry(ks, ks, 1, "wire/eph-shared-2");
  assert(
    hex(openShared(byOther, signer.identityPublicKey, signer.pqIdentityPublicKey, 2)) ===
      hex(sharedKey),
    "shared entry v3",
  );
  const sharedCases = [
    {
      name: "signed by another member",
      entry: byOther,
      signerEd: signer.identityPublicKey,
      signerPq: signer.pqIdentityPublicKey,
      epoch: 2,
    },
    {
      name: "self-signed (vault creator)",
      entry: bySelf,
      signerEd: ks.identityPublicKey,
      signerPq: ks.pqIdentityPublicKey,
      epoch: 1,
    },
  ].map((c) => ({
    name: c.name,
    vault_id: sharedVaultIdText,
    epoch: c.epoch,
    signer_identity_public_key: hex(c.signerEd),
    signer_pq_identity_public_key: hex(c.signerPq),
    entry: b64(c.entry),
    vault_key: hex(sharedKey),
  }));
  const badVerEntry = Uint8Array.from(byOther);
  badVerEntry[0] = 0x04;
  const sharedNeg = (
    name: string,
    entry: Uint8Array,
    signerEdPk: Uint8Array,
    signerPqPk: Uint8Array,
    epoch: number,
    vid = sharedVaultIdText,
  ) => ({
    name,
    vault_id: vid,
    epoch,
    signer_identity_public_key: hex(signerEdPk),
    signer_pq_identity_public_key: hex(signerPqPk),
    entry: b64(entry),
    error: errorOf(() => openShared(entry, signerEdPk, signerPqPk, epoch, L.uuidToBytes(vid))),
  });
  const sharedInvalid = [
    sharedNeg("wrong signer", byOther, ks.identityPublicKey, ks.pqIdentityPublicKey, 2),
    sharedNeg("wrong epoch", byOther, signer.identityPublicKey, signer.pqIdentityPublicKey, 3),
    sharedNeg(
      "wrong vault",
      byOther,
      signer.identityPublicKey,
      signer.pqIdentityPublicKey,
      2,
      vaultIdText,
    ),
    sharedNeg(
      "legacy v1 length rejected",
      byOther.subarray(0, 169),
      signer.identityPublicKey,
      signer.pqIdentityPublicKey,
      2,
    ),
    sharedNeg(
      "legacy v2 length rejected",
      byOther.subarray(0, 1284),
      signer.identityPublicKey,
      signer.pqIdentityPublicKey,
      2,
    ),
    sharedNeg(
      "wrong version byte",
      badVerEntry,
      signer.identityPublicKey,
      signer.pqIdentityPublicKey,
      2,
    ),
    sharedNeg(
      "flipped Ed25519 signature",
      flip(byOther, 1220),
      signer.identityPublicKey,
      signer.pqIdentityPublicKey,
      2,
    ),
    sharedNeg(
      "flipped ML-DSA-65 signature",
      flip(byOther, -1),
      signer.identityPublicKey,
      signer.pqIdentityPublicKey,
      2,
    ),
    sharedNeg(
      "flipped sealed byte",
      flip(byOther, 60),
      signer.identityPublicKey,
      signer.pqIdentityPublicKey,
      2,
    ),
  ];

  // Liso ID (v3: bound to both identity keys)
  const lisoDisplay = L.lisoId(ks.identityPublicKey, ks.pqIdentityPublicKey);
  const lisoWire = lisoDisplay.replaceAll("-", "");

  // QR pairing v2 (X-Wing, SPEC §15.7)
  const ephSeed = det("wire/pairing-eph-sk", 32);
  const ephKp = L.xwingKeyPairFromSeed(ephSeed);
  const ephPubHash = L.sha256(ephKp.publicKey);
  const pairingId = hex(det("wire/pairing-id", 32));
  const qr = {
    v: 2,
    kem: "xwing",
    pairing_id: pairingId,
    eph_pub_hash: b64(ephPubHash),
    server_url: "https://sync.example.com",
  };
  const transcript = {
    eph_pub_hash: b64(ephPubHash),
    kem: "xwing",
    pairing_id: pairingId,
    platform: "ios",
  };
  const codes = ["042517", "999999", "000000"].map((code) => ({
    code,
    mac: b64(L.hmacSha256(L.utf8(code), sigBytes("pairing_code", transcript))),
  }));
  const joinKey = det("wire/pairing-join-key", 32);
  const offerQr = {
    v: 2,
    mode: "offer",
    pairing_id: pairingId,
    join_key: b64(joinKey),
    server_url: "https://sync.example.com",
  };
  const joinMacMessage = sigBytes("pairing_join", transcript);
  const joinMac = b64(L.hmacSha256(joinKey, joinMacMessage));
  const account = {
    account_id: accountIdText,
    liso_id: lisoWire,
    identity_pubkey: b64(ks.identityPublicKey),
    pq_sharing_pubkey: b64(ks.pqSharingPublicKey),
    pq_identity_pubkey: b64(ks.pqIdentityPublicKey),
    recovery_auth_pubkey: b64(rauth.publicKey),
    pq_recovery_auth_pubkey: b64(pqRauth.publicKey),
    bundle,
    bundle_version: 3,
    is_admin: false,
    created_at: 1767225600000,
  };
  const grantObj = {
    v: 2,
    kind: "liso-pairing-grant",
    pairing_id: pairingId,
    account_id: accountIdText,
    amk: b64(amk),
    account,
  };
  const grantText = canon(grantObj);
  const grantContextAd = L.encodeTuple(["liso/v2/pairing-grant", L.fromHex(pairingId)]);
  const grantSealed = L.sealBoxPq(L.utf8(grantText), ephKp.publicKey, grantContextAd, {
    kemSeed: det("wire/eph-pairing-kem", 64),
    nonce: det("wire/eph-pairing-nonce", 24),
  });
  assert(
    L.fromUtf8(L.openSealedBoxPq(grantSealed, ephKp.publicKey, ephKp.secretKey, grantContextAd)) ===
      grantText,
    "pairing v2 grant opens",
  );
  const grantInvalid = [
    { name: "not JSON", plaintext: "not json" },
    { name: "version 1 rejected", plaintext: canon({ ...grantObj, v: 1 }) },
    { name: "missing kind", plaintext: canon({ ...grantObj, kind: undefined }) },
    { name: "wrong kind", plaintext: canon({ ...grantObj, kind: "liso-pairing" }) },
    { name: "pairing id mismatch", plaintext: canon({ ...grantObj, pairing_id: "00".repeat(32) }) },
    {
      name: "account id mismatch",
      plaintext: canon({ ...grantObj, account_id: "0192f7a8-3c4d-7e5f-8a9b-0c1d2e3f4a5c" }),
    },
    { name: "short AMK", plaintext: canon({ ...grantObj, amk: b64(amk.subarray(0, 31)) }) },
    { name: "missing account", plaintext: canon({ ...grantObj, account: undefined }) },
  ].map((c) => ({ ...c, error: "malformed" }));

  files["wire.json"] = doc(
    "wire",
    "JSON wire encodings of the binary constructions (SPEC §15): WrappedKey, slots, account bundle, sealed vault keys v3, hybrid Liso ID and QR pairing v2.",
    {
      account: {
        account_id: accountIdText,
        amk: hex(amk),
        recovery_kek: hex(rkek),
        password,
        identity_seed: hex(ks.identitySeed),
        identity_public_key: hex(ks.identityPublicKey),
        pq_sharing_seed: hex(ks.pqSharingSeed),
        pq_sharing_public_key: hex(ks.pqSharingPublicKey),
        pq_identity_seed: hex(ks.pqIdentitySeed),
        pq_identity_public_key: hex(ks.pqIdentityPublicKey),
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
        pq_identity_public_key: hex(ks.pqIdentityPublicKey),
        wire: lisoWire,
        display: lisoDisplay,
      },
      pairing: {
        eph_secret_key: hex(ephKp.secretKey),
        eph_public_key: hex(ephKp.publicKey),
        eph_pub_hash: b64(ephPubHash),
        qr,
        qr_text: canon(qr),
        transcript,
        mac_message: L.fromUtf8(sigBytes("pairing_code", transcript)),
        codes,
        join_key: b64(joinKey),
        offer_qr: offerQr,
        offer_qr_text: canon(offerQr),
        join_mac_message: L.fromUtf8(joinMacMessage),
        join_mac: joinMac,
        grant: {
          json: grantObj,
          plaintext: grantText,
          context_ad: hex(grantContextAd),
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

  // Armored Hybrid Signed Messages v2 (SPEC §17)
  const signKp = L.signingKeyPairFromSeed(det("armored-signing/identity-seed", 32));
  const signPqKp = L.mldsa65KeyPairFromSeed(det("armored-signing/pq-identity-seed", 32));
  const otherKp = L.signingKeyPairFromSeed(det("armored-signing/other-seed", 32));
  const otherPqKp = L.mldsa65KeyPairFromSeed(det("armored-signing/other-pq-seed", 32));
  const signerId = L.lisoId(signKp.publicKey, signPqKp.publicKey);
  const pubB64Url = L.toBase64Url(signKp.publicKey);
  const pqPubB64Url = L.toBase64Url(signPqKp.publicKey);

  const msgBasic = "Hello from Liso v2!\nLine 2 ✓";
  const armoredBasic = L.signArmoredTextV2(msgBasic, signKp.secretKey, signPqKp.secretKey, {
    signer: signerId,
    publicKey: signKp.publicKey,
    pqPublicKey: signPqKp.publicKey,
    deterministic: true,
  });
  const verifiedBasic = L.verifyArmoredText(armoredBasic, {
    expectedPublicKey: pubB64Url,
    expectedPqPublicKey: pqPubB64Url,
  });
  assert(
    verifiedBasic.message === msgBasic &&
      verifiedBasic.signer === signerId &&
      verifiedBasic.publicKey === pubB64Url &&
      verifiedBasic.pqPublicKey === pqPubB64Url,
    "armored v2 basic round-trip",
  );

  const msgCrlf = "Line one\nLine two\nLine three";
  const armoredCrlf = L.signArmoredTextV2(msgCrlf, signKp.secretKey, signPqKp.secretKey, {
    signer: signerId,
    publicKey: signKp.publicKey,
    pqPublicKey: signPqKp.publicKey,
    deterministic: true,
  }).replaceAll("\n", "\r\n");
  const verifiedCrlf = L.verifyArmoredText(armoredCrlf, {
    expectedPublicKey: pubB64Url,
    expectedPqPublicKey: pqPubB64Url,
  });
  assert(verifiedCrlf.message === msgCrlf, "armored v2 CRLF round-trip");

  const msgQuoted =
    'Here is an example:\n-----BEGIN LISO SIGNATURE-----\n{"fake":true}\nEnd of quote.';
  const armoredQuoted = L.signArmoredTextV2(msgQuoted, signKp.secretKey, signPqKp.secretKey, {
    signer: signerId,
    publicKey: signKp.publicKey,
    pqPublicKey: signPqKp.publicKey,
    deterministic: true,
  });
  const verifiedQuoted = L.verifyArmoredText(armoredQuoted, {
    expectedPublicKey: pubB64Url,
    expectedPqPublicKey: pqPubB64Url,
  });
  assert(verifiedQuoted.message === msgQuoted, "armored v2 quoted marker round-trip");

  const armoredTampered = armoredBasic.replace("Hello from Liso v2!", "Hello from Liso v3!");
  const legacyV1Meta = JSON.stringify({
    v: 1,
    alg: "ed25519",
    signer: signerId,
    pubkey: pubB64Url,
    sig: L.toBase64Url(L.signDetached(L.utf8(msgBasic), signKp.secretKey)),
  });
  const legacyV1Armored = `${L.ARMORED_SIGNED_MESSAGE_HEADER}\n${msgBasic}\n${L.ARMORED_SIGNATURE_BEGIN}\n${legacyV1Meta}\n${L.ARMORED_SIGNATURE_END}\n`;
  const armoredInvalid = [
    {
      name: "tampered message",
      armored: armoredTampered,
      expected_public_key: null as string | null,
      expected_pq_public_key: null as string | null,
    },
    {
      name: "wrong expected public key",
      armored: armoredBasic,
      expected_public_key: L.toBase64Url(otherKp.publicKey),
      expected_pq_public_key: null as string | null,
    },
    {
      name: "wrong expected pq public key",
      armored: armoredBasic,
      expected_public_key: null as string | null,
      expected_pq_public_key: L.toBase64Url(otherPqKp.publicKey),
    },
    {
      name: "legacy v1 block rejected as unsupported",
      armored: legacyV1Armored,
      expected_public_key: null as string | null,
      expected_pq_public_key: null as string | null,
    },
  ].map((c) => ({
    ...c,
    error: errorOf(() =>
      L.verifyArmoredText(c.armored, {
        ...(c.expected_public_key ? { expectedPublicKey: c.expected_public_key } : {}),
        ...(c.expected_pq_public_key ? { expectedPqPublicKey: c.expected_pq_public_key } : {}),
      }),
    ),
  }));

  files["send-and-signing.json"] = doc(
    "send-and-signing",
    "Liso Send v1 (SPEC §16) and Armored Hybrid Signed Messages v2 (SPEC §17).",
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
        pq_identity_seed: hex(signPqKp.seed),
        identity_public_key: hex(signKp.publicKey),
        pq_identity_public_key: hex(signPqKp.publicKey),
        public_key_b64url: pubB64Url,
        pq_public_key_b64url: pqPubB64Url,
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

// ------------------------------------------------------------------ pqc (X-Wing + ML-DSA-65)
{
  const alicePq = L.keysetFromSecrets(
    det("pqc/alice-id-seed", 32),
    det("pqc/alice-pq-sh-seed", 32),
    det("pqc/alice-pq-id-seed", 32),
  );
  const bobPq = L.keysetFromSecrets(
    det("pqc/bob-id-seed", 32),
    det("pqc/bob-pq-sh-seed", 32),
    det("pqc/bob-pq-id-seed", 32),
  );
  const sealMsg = L.utf8("liso post-quantum sealed payload");
  const sealAd = L.utf8("liso/v2/test-ad");
  const sealedPq = L.sealBoxPq(sealMsg, bobPq.pqSharingPublicKey, sealAd, {
    kemSeed: det("pqc/seal-kem-seed", 64),
    nonce: det("pqc/seal-nonce", 24),
  });
  assert(
    hex(L.openSealedBoxPq(sealedPq, bobPq.pqSharingPublicKey, bobPq.pqSharingSecretKey, sealAd)) ===
      hex(sealMsg),
    "sealBoxPq opens",
  );
  const badSealVer = Uint8Array.from(sealedPq);
  badSealVer[0] = 3;
  const badSealAlg = Uint8Array.from(sealedPq);
  badSealAlg[1] = 2;
  const sealPqInvalid = [
    {
      name: "wrong context AAD",
      sealed: hex(sealedPq),
      context_ad: hex(L.utf8("wrong")),
      error: errorOf(() =>
        L.openSealedBoxPq(
          sealedPq,
          bobPq.pqSharingPublicKey,
          bobPq.pqSharingSecretKey,
          L.utf8("wrong"),
        ),
      ),
    },
    {
      name: "tampered KEM ciphertext",
      sealed: hex(flip(sealedPq, 10)),
      context_ad: hex(sealAd),
      error: errorOf(() =>
        L.openSealedBoxPq(
          flip(sealedPq, 10),
          bobPq.pqSharingPublicKey,
          bobPq.pqSharingSecretKey,
          sealAd,
        ),
      ),
    },
    {
      name: "tampered AEAD tag",
      sealed: hex(flip(sealedPq, -1)),
      context_ad: hex(sealAd),
      error: errorOf(() =>
        L.openSealedBoxPq(
          flip(sealedPq, -1),
          bobPq.pqSharingPublicKey,
          bobPq.pqSharingSecretKey,
          sealAd,
        ),
      ),
    },
    {
      name: "unknown version",
      sealed: hex(badSealVer),
      context_ad: hex(sealAd),
      error: errorOf(() =>
        L.openSealedBoxPq(badSealVer, bobPq.pqSharingPublicKey, bobPq.pqSharingSecretKey, sealAd),
      ),
    },
    {
      name: "unknown algorithm",
      sealed: hex(badSealAlg),
      context_ad: hex(sealAd),
      error: errorOf(() =>
        L.openSealedBoxPq(badSealAlg, bobPq.pqSharingPublicKey, bobPq.pqSharingSecretKey, sealAd),
      ),
    },
    {
      name: "truncated",
      sealed: hex(sealedPq.subarray(0, 100)),
      context_ad: hex(sealAd),
      error: errorOf(() =>
        L.openSealedBoxPq(
          sealedPq.subarray(0, 100),
          bobPq.pqSharingPublicKey,
          bobPq.pqSharingSecretKey,
          sealAd,
        ),
      ),
    },
    ...[
      { name: "one byte", bytes: sealedPq.subarray(0, 1) },
      { name: "one byte below the minimum", bytes: sealedPq.subarray(0, L.SEAL_PQ_OVERHEAD - 1) },
    ].map((c) => ({
      name: c.name,
      sealed: hex(c.bytes),
      context_ad: hex(sealAd),
      error: errorOf(() =>
        L.openSealedBoxPq(c.bytes, bobPq.pqSharingPublicKey, bobPq.pqSharingSecretKey, sealAd),
      ),
    })),
  ];

  const vaultId = L.uuidToBytes("0192f7a8-4000-7000-8000-000000000099");
  const vaultKey = det("pqc/vault-key", 32);
  const inv3 = L.createVaultInviteV3({
    vaultId,
    keyEpoch: 3,
    vaultKey,
    inviterIdentityPublicKey: alicePq.identityPublicKey,
    inviterIdentitySecretKey: alicePq.identitySecretKey,
    inviterPqIdentityPublicKey: alicePq.pqIdentityPublicKey,
    inviterPqIdentitySecretKey: alicePq.pqIdentitySecretKey,
    recipientIdentityPublicKey: bobPq.identityPublicKey,
    recipientPqSharingPublicKey: bobPq.pqSharingPublicKey,
    testOpts: {
      kemSeed: det("pqc/inv3-kem-seed", 64),
      nonce: det("pqc/inv3-nonce", 24),
      deterministicSig: true,
    },
  });
  const storedEntryV3 = L.concatBytes(
    Uint8Array.of(0x03),
    inv3.sealed,
    inv3.signature,
    inv3.pqSignature,
  );
  const bipSeed = det("pqc/bip39-seed", 64);
  const pqRec = L.derivePqRecoveryAuthKeyPair(bipSeed);

  // 3 deterministic ML-DSA-65 keygen vectors
  const mldsa65Keygen = [
    det("pqc/mldsa65-seed-1", 32),
    det("pqc/mldsa65-seed-2", 32),
    det("pqc/mldsa65-seed-3", 32),
  ].map((seed, i) => {
    const kp = L.mldsa65KeyPairFromSeed(seed);
    return {
      name: `seed ${i + 1}`,
      seed: hex(seed),
      public_key: hex(kp.publicKey),
      secret_key_sha256: hex(L.sha256(kp.secretKey)),
    };
  });

  // Deterministic ML-DSA-65 signatures over empty, text, and canonical signingBytes("auth", ...)
  const canonicalAuthStmt = L.utf8(
    'liso/v2/sig/auth\n{"account_id":"0192f7a8-3c4d-7e5f-8a9b-0c1d2e3f4a5b","challenge":"abc","device_id":"0192f7a8-3c4d-7e5f-8a9b-0c1d2e3f4a5c","expires_at":1767225600000}',
  );
  const mldsa65SignCases = [
    { name: "empty message", message: new Uint8Array(0) },
    { name: "text message", message: L.utf8("liso post-quantum") },
    { name: "canonical auth statement", message: canonicalAuthStmt },
  ].map((c) => ({
    name: c.name,
    message: hex(c.message),
    signature: hex(L.mldsa65Sign(c.message, alicePq.pqIdentitySecretKey, { deterministic: true })),
  }));

  const snV2 = L.safetyNumberV2(
    alicePq.identityPublicKey,
    alicePq.pqIdentityPublicKey,
    bobPq.identityPublicKey,
    bobPq.pqIdentityPublicKey,
  );
  const aliceLisoId = L.lisoId(alicePq.identityPublicKey, alicePq.pqIdentityPublicKey);
  const armoredV2 = L.signArmoredTextV2(
    "Verified quantum-safe message.",
    alicePq.identitySecretKey,
    alicePq.pqIdentitySecretKey,
    {
      signer: aliceLisoId,
      publicKey: alicePq.identityPublicKey,
      pqPublicKey: alicePq.pqIdentityPublicKey,
      deterministic: true,
    },
  );

  // --- negative vectors: keysets
  const ks4Encoded = L.encodeAccountKeyset(alicePq);
  const ksV1 = Uint8Array.from(ks4Encoded.subarray(0, 65));
  ksV1[0] = 1;
  const ksV2 = Uint8Array.from(ks4Encoded);
  ksV2[0] = 2;
  const ksV3 = Uint8Array.from(ks4Encoded);
  ksV3[0] = 3;
  const ksV5 = Uint8Array.from(ks4Encoded);
  ksV5[0] = 5;
  const keysetPqInvalid = [
    { name: "v4 truncated to 96 bytes", bytes: ks4Encoded.subarray(0, 96) },
    { name: "v1 rejected as unsupported", bytes: ksV1 },
    { name: "v2 rejected as unsupported", bytes: ksV2 },
    { name: "v3 rejected as unsupported", bytes: ksV3 },
    { name: "unknown version 5", bytes: ksV5 },
    { name: "empty", bytes: new Uint8Array(0) },
  ].map((c) => ({
    name: c.name,
    encoded: hex(c.bytes),
    error: errorOf(() => L.decodeAccountKeyset(c.bytes)),
  }));

  // --- negative vectors: Invite v3 (recipient bob, inviter alice)
  const inv3Ctx = {
    vaultId,
    inviterIdentityPublicKey: alicePq.identityPublicKey,
    inviterPqIdentityPublicKey: alicePq.pqIdentityPublicKey,
    recipientIdentityPublicKey: bobPq.identityPublicKey,
    recipientPqSharingPublicKey: bobPq.pqSharingPublicKey,
    recipientPqSharingSecretKey: bobPq.pqSharingSecretKey,
  };
  const grantCtx3 = { ...inv3Ctx, keyEpoch: 3 };
  const mismatchSealed3 = L.sealBoxPq(
    L.encodeVaultKeyGrant(vaultId, 4, vaultKey),
    bobPq.pqSharingPublicKey,
    L.vaultGrantPqContextAd(vaultId, 3),
    { kemSeed: det("pqc/inv3-mismatch-kem-seed", 64), nonce: det("pqc/inv3-mismatch-nonce", 24) },
  );
  const mismatchMsg3 = L.vaultInviteV3Message(grantCtx3, mismatchSealed3);
  const mismatchSig3 = L.signDetached(mismatchMsg3, alicePq.identitySecretKey);
  const mismatchPqSig3 = L.mldsa65Sign(mismatchMsg3, alicePq.pqIdentitySecretKey, {
    deterministic: true,
  });
  assert(
    L.hybridVerify(
      { ed25519: mismatchSig3, mldsa65: mismatchPqSig3 },
      mismatchMsg3,
      alicePq.identityPublicKey,
      alicePq.pqIdentityPublicKey,
    ),
    "v3 grant-mismatch vector has valid signatures",
  );

  const invite3Invalid = [
    {
      name: "grant epoch differs from the signed epoch",
      keyEpoch: 3,
      sealed: mismatchSealed3,
      signature: mismatchSig3,
      pqSignature: mismatchPqSig3,
    },
    {
      name: "tampered Ed25519 signature",
      keyEpoch: 3,
      sealed: inv3.sealed,
      signature: flip(inv3.signature, 0),
      pqSignature: inv3.pqSignature,
    },
    {
      name: "tampered ML-DSA-65 signature",
      keyEpoch: 3,
      sealed: inv3.sealed,
      signature: inv3.signature,
      pqSignature: flip(inv3.pqSignature, 100),
    },
    {
      name: "truncated ML-DSA-65 signature",
      keyEpoch: 3,
      sealed: inv3.sealed,
      signature: inv3.signature,
      pqSignature: inv3.pqSignature.subarray(0, 3308),
    },
    {
      name: "missing ML-DSA-65 signature",
      keyEpoch: 3,
      sealed: inv3.sealed,
      signature: inv3.signature,
      pqSignature: new Uint8Array(0),
    },
    {
      name: "tampered sealed payload",
      keyEpoch: 3,
      sealed: flip(inv3.sealed, 50),
      signature: inv3.signature,
      pqSignature: inv3.pqSignature,
    },
    {
      name: "wrong key epoch",
      keyEpoch: 4,
      sealed: inv3.sealed,
      signature: inv3.signature,
      pqSignature: inv3.pqSignature,
    },
  ].map((c) => ({
    name: c.name,
    key_epoch: String(c.keyEpoch),
    sealed: hex(c.sealed),
    signature: hex(c.signature),
    pq_signature: hex(c.pqSignature),
    error: errorOf(() =>
      L.openVaultInviteV3({
        ...inv3Ctx,
        keyEpoch: c.keyEpoch,
        sealed: c.sealed,
        signature: c.signature,
        pqSignature: c.pqSignature,
      }),
    ),
  }));

  // --- negative vectors: Armored v2.
  const aliceEdB64 = L.toBase64Url(alicePq.identityPublicKey);
  const alicePqB64 = L.toBase64Url(alicePq.pqIdentityPublicKey);
  const bobPqB64 = L.toBase64Url(bobPq.pqIdentityPublicKey);
  const armoredMetaLine = (armored: string): string => {
    const lines = armored.split("\n");
    return must(lines.find((l) => l.startsWith("{")));
  };
  const withMeta = (armored: string, edit: (m: Record<string, unknown>) => void): string => {
    const line = armoredMetaLine(armored);
    const meta = JSON.parse(line) as Record<string, unknown>;
    edit(meta);
    return armored.replace(line, JSON.stringify(meta));
  };
  const legacyV1Block = `${L.ARMORED_SIGNED_MESSAGE_HEADER}\nClassical message.\n${L.ARMORED_SIGNATURE_BEGIN}\n${JSON.stringify({ v: 1, alg: "ed25519", signer: aliceLisoId, pubkey: aliceEdB64, sig: L.toBase64Url(L.signDetached(L.utf8("Classical message."), alicePq.identitySecretKey)) })}\n${L.ARMORED_SIGNATURE_END}\n`;
  const armoredV2Invalid = [
    {
      name: "tampered message",
      armored: armoredV2.replace(
        "Verified quantum-safe message.",
        "Verified quantum-safe massage.",
      ),
    },
    {
      name: "truncated pq_sig",
      armored: withMeta(armoredV2, (m) => {
        m.pq_sig = (m.pq_sig as string).slice(0, -8);
      }),
    },
    {
      name: "tampered Ed25519 sig",
      armored: withMeta(armoredV2, (m) => {
        m.sig = L.toBase64Url(flip(L.fromBase64Url(m.sig as string), 0));
      }),
    },
    {
      name: "tampered ML-DSA-65 sig",
      armored: withMeta(armoredV2, (m) => {
        m.pq_sig = L.toBase64Url(flip(L.fromBase64Url(m.pq_sig as string), 100));
      }),
    },
    {
      name: "pq_pubkey swapped for another key",
      armored: withMeta(armoredV2, (m) => {
        m.pq_pubkey = bobPqB64;
      }),
    },
    {
      name: "unknown algorithm",
      armored: withMeta(armoredV2, (m) => {
        m.alg = "ed25519+ml-dsa-87";
      }),
    },
    {
      name: "wrong expected PQ key",
      armored: armoredV2,
      expected_pq_public_key: bobPqB64,
    },
    {
      name: "legacy v1 block rejected as unsupported",
      armored: legacyV1Block,
    },
  ].map((c) => ({
    ...c,
    error: errorOf(() =>
      L.verifyArmoredText(c.armored, {
        ...(c.expected_pq_public_key ? { expectedPqPublicKey: c.expected_pq_public_key } : {}),
      }),
    ),
  }));

  files["pqc.json"] = doc(
    "pqc",
    "Post-quantum hybrid KEM (X-Wing), ML-DSA-65 (FIPS 204), Keyset v4, Invite v3, Safety Number v2, Liso ID v3, and Armored Signing v2.",
    {
      keyset_v4: {
        encoded: hex(ks4Encoded),
        pq_sharing_public_key: hex(alicePq.pqSharingPublicKey),
        pq_identity_public_key: hex(alicePq.pqIdentityPublicKey),
        liso_id: aliceLisoId,
      },
      bob_keyset_v4: {
        encoded: hex(L.encodeAccountKeyset(bobPq)),
        pq_sharing_public_key: hex(bobPq.pqSharingPublicKey),
        pq_identity_public_key: hex(bobPq.pqIdentityPublicKey),
        liso_id: L.lisoId(bobPq.identityPublicKey, bobPq.pqIdentityPublicKey),
      },
      seal_pq: {
        recipient_pq_public_key: hex(bobPq.pqSharingPublicKey),
        recipient_pq_secret_key: hex(bobPq.pqSharingSecretKey),
        plaintext: hex(sealMsg),
        context_ad: hex(sealAd),
        sealed: hex(sealedPq),
      },
      seal_pq_invalid: sealPqInvalid,
      mldsa65_keygen: mldsa65Keygen,
      mldsa65_sign: {
        seed: hex(alicePq.pqIdentitySeed),
        public_key: hex(alicePq.pqIdentityPublicKey),
        secret_key_sha256: hex(L.sha256(alicePq.pqIdentitySecretKey)),
        cases: mldsa65SignCases,
      },
      pq_recovery_auth: {
        seed: hex(bipSeed),
        pq_recovery_auth_public_key: hex(pqRec.publicKey),
      },
      invite_v3: {
        vault_id: hex(vaultId),
        key_epoch: "3",
        vault_key: hex(vaultKey),
        sealed: hex(inv3.sealed),
        signature: hex(inv3.signature),
        pq_signature: hex(inv3.pqSignature),
        stored_entry_b64url: L.toBase64Url(storedEntryV3),
      },
      safety_number_v2: {
        expected: snV2,
      },
      armored_v2: {
        message: "Verified quantum-safe message.",
        armored: armoredV2,
        public_key_b64url: aliceEdB64,
        pq_public_key_b64url: alicePqB64,
      },
      keyset_pq_invalid: keysetPqInvalid,
      invite_v3_invalid: invite3Invalid,
      armored_v2_invalid: armoredV2Invalid,
    },
  );
}

// ------------------------------------------------------------------ agent approvals (SPEC §15.11)
{
  const accountIdText = "0192f7a8-3c4d-7e5f-8a9b-0c1d2e3f4a5b";
  const approvalIdText = "0192f7a8-a000-7000-8000-0000000000a1";
  const requesterText = "0192f7a8-d000-7000-8000-0000000000c1";
  const approverText = "0192f7a8-d000-7000-8000-0000000000d2";
  const otherText = "0192f7a8-d000-7000-8000-0000000000e3";
  const requestedAt = 1764662400000;
  const expiresAt = requestedAt + 120000;
  const amk = det("approval/amk", 32);
  const approvalKey = L.deriveAgentApprovalKey(amk);
  const ctx: L.AgentApprovalContext = {
    accountId: L.uuidToBytes(accountIdText),
    approvalId: L.uuidToBytes(approvalIdText),
    requesterDeviceId: L.uuidToBytes(requesterText),
    expiresAtMs: expiresAt,
  };
  const ctxJson = (c: L.AgentApprovalContext) => ({
    account_id: L.uuidFromBytes(c.accountId),
    approval_id: L.uuidFromBytes(c.approvalId),
    requester_device_id: L.uuidFromBytes(c.requesterDeviceId),
    expires_at: Number(c.expiresAtMs),
  });
  const request = {
    v: 1,
    action: "read",
    tool: "get_field",
    profile: "claude-code",
    client: { name: "Claude Code", version: "2.1.0" },
    item: {
      id: "0192f7a8-1000-7000-8000-0000000000b1",
      title: "GitHub",
      vault_id: "0192f7a8-2000-7000-8000-0000000000b2",
      vault: "Personal",
    },
    field: "password",
    reason: 'Deploy the "site" — needs the token',
    requested_at: requestedAt,
    expires_at: expiresAt,
    nonce_b64: L.toBase64Url(det("approval/request-nonce", 16)),
    requester: { device_id: requesterText, hostname: "work-mac.local" },
    grantable: true,
    max_grant_seconds: 900,
  };
  const plaintext = L.encodeAgentApprovalRequest(request);
  const nonce = det("approval/nonce", 24);
  const sealed = L.sealAgentApprovalRequest({ ...ctx, approvalKey, plaintext, nonce });
  const opened = L.openAgentApprovalRequest({
    ...ctx,
    approvalKey,
    nonce,
    ciphertext: sealed.ciphertext,
  });
  assert(hex(opened.plaintext) === hex(plaintext), "approval request opens");
  assert(hex(sealed.requestHash) === hex(L.sha256(plaintext)), "request hash");

  const rawSeal = (obj: unknown, c: L.AgentApprovalContext = ctx) =>
    L.aeadEncrypt(approvalKey, nonce, L.utf8(JSON.stringify(obj)), L.agentApprovalAad(c));
  const openInvalid = [
    { name: "wrong key", key: det("approval/wrong-key", 32) },
    { name: "account_id edited", ctx: { ...ctx, accountId: L.uuidToBytes(otherText) } },
    { name: "approval_id edited", ctx: { ...ctx, approvalId: L.uuidToBytes(otherText) } },
    {
      name: "requester_device_id edited",
      ctx: { ...ctx, requesterDeviceId: L.uuidToBytes(otherText) },
    },
    { name: "expires_at edited", ctx: { ...ctx, expiresAtMs: expiresAt + 1 } },
    { name: "bit flip", ciphertext: flip(sealed.ciphertext, 5) },
    { name: "tag flip", ciphertext: flip(sealed.ciphertext, -1) },
    { name: "short nonce", nonce: nonce.subarray(0, 23) },
    { name: "short ciphertext", ciphertext: sealed.ciphertext.subarray(0, 15) },
    { name: "oversize ciphertext", ciphertext: pattern(8193) },
    { name: "plaintext v 2", ciphertext: rawSeal({ ...request, v: 2 }) },
    { name: "plaintext not an object", ciphertext: rawSeal([1]) },
    {
      name: "plaintext expires_at differs from AAD",
      ciphertext: rawSeal({ ...request, expires_at: expiresAt - 1 }),
    },
    {
      name: "plaintext requester differs from AAD",
      ciphertext: rawSeal({ ...request, requester: { device_id: otherText, hostname: "x" } }),
    },
    {
      name: "plaintext not JSON",
      ciphertext: L.aeadEncrypt(approvalKey, nonce, L.utf8("{"), L.agentApprovalAad(ctx)),
    },
  ].map((c) => {
    const key = c.key ?? approvalKey;
    const cc = c.ctx ?? ctx;
    const n = c.nonce ?? nonce;
    const ct = c.ciphertext ?? sealed.ciphertext;
    return {
      name: c.name,
      approval_key: hex(key),
      context: ctxJson(cc),
      nonce: hex(n),
      ciphertext: hex(ct),
      error: errorOf(() =>
        L.openAgentApprovalRequest({ ...cc, approvalKey: key, nonce: n, ciphertext: ct }),
      ),
    };
  });
  const sealInvalid = [
    { name: "plaintext too large", plaintext: pattern(8177) },
    { name: "plaintext v 2", plaintext: L.utf8(JSON.stringify({ ...request, v: 2 })) },
    {
      name: "plaintext expires_at differs from AAD",
      plaintext: L.utf8(JSON.stringify({ ...request, expires_at: 1 })),
    },
  ].map((c) => ({
    name: c.name,
    plaintext: hex(c.plaintext),
    error: errorOf(() =>
      L.sealAgentApprovalRequest({ ...ctx, approvalKey, plaintext: c.plaintext, nonce }),
    ),
  }));

  // Answers, signed by the approver device keys.
  const ed = L.signingKeyPairFromSeed(det("approval/device-ed-seed", 32));
  const pq = L.mldsa65KeyPairFromSeed(det("approval/device-pq-seed", 32));
  const otherEd = L.signingKeyPairFromSeed(det("approval/other-ed-seed", 32));
  const otherPq = L.mldsa65KeyPairFromSeed(det("approval/other-pq-seed", 32));
  const base: L.AgentApprovalAnswerStatement = {
    v: 1,
    account_id: accountIdText,
    approval_id: approvalIdText,
    request_hash: L.toBase64Url(sealed.requestHash),
    requester_device_id: requesterText,
    approver_device_id: approverText,
    decision: "approve",
    grant_seconds: 900,
    pause_seconds: 0,
    decided_at: requestedAt + 7000,
  };
  const answer = (name: string, s: L.AgentApprovalAnswerStatement) => {
    const sig = L.signAgentApprovalAnswer(s, ed.secretKey, pq.secretKey, { deterministic: true });
    assert(L.verifyAgentApprovalAnswer(s, sig, ed.publicKey, pq.publicKey), `${name} verifies`);
    return {
      name,
      statement: s,
      signing_string: L.fromUtf8(L.agentApprovalAnswerSigningBytes(s)),
      signature: hex(sig.ed25519),
      pq_signature: hex(sig.mldsa65),
    };
  };
  const answers = [
    answer("approve, allow for 15 min", base),
    answer("deny and pause 1 hour", {
      ...base,
      decision: "deny",
      grant_seconds: 0,
      pause_seconds: 3600,
    }),
    answer("approve and trust this agent for 8 hours", {
      ...base,
      grant_seconds: 0,
      trust_seconds: 28800,
    }),
  ];
  const trustBase: L.AgentApprovalAnswerStatement = { ...base, grant_seconds: 0, trust_seconds: 28800 };
  const trustSig = L.signAgentApprovalAnswer(trustBase, ed.secretKey, pq.secretKey, {
    deterministic: true,
  });
  const approveSig = L.signAgentApprovalAnswer(base, ed.secretKey, pq.secretKey, {
    deterministic: true,
  });
  const otherHash = L.toBase64Url(L.sha256(L.utf8("other")));
  const edits: [string, Partial<L.AgentApprovalAnswerStatement>][] = [
    ["account_id changed", { account_id: otherText }],
    ["approval_id changed", { approval_id: otherText }],
    ["request_hash changed", { request_hash: otherHash }],
    ["requester_device_id changed", { requester_device_id: otherText }],
    ["approver_device_id changed", { approver_device_id: otherText }],
    ["decision changed", { decision: "deny", grant_seconds: 0 }],
    ["grant_seconds changed", { grant_seconds: 901 }],
    ["decided_at changed", { decided_at: requestedAt + 7001 }],
  ];
  const verifyInvalid = edits.map(([name, e]) => {
    const s = { ...base, ...e };
    assert(!L.verifyAgentApprovalAnswer(s, approveSig, ed.publicKey, pq.publicKey), name);
    return { name, statement: s, valid: false };
  });
  // Changing or dropping trust_seconds breaks the trust answer's signature.
  const trustVerifyInvalid = (
    [
      ["trust_seconds changed", { ...trustBase, trust_seconds: 86400 }],
      ["trust_seconds removed", { ...trustBase, trust_seconds: undefined }],
    ] as [string, L.AgentApprovalAnswerStatement][]
  ).map(([name, s]) => {
    const clean = JSON.parse(JSON.stringify(s)) as L.AgentApprovalAnswerStatement;
    assert(!L.verifyAgentApprovalAnswer(clean, trustSig, ed.publicKey, pq.publicKey), name);
    return { name, statement: clean, valid: false };
  });
  const wrongSigner = {
    public_key: hex(otherEd.publicKey),
    pq_public_key: hex(otherPq.publicKey),
  };
  assert(
    !L.verifyAgentApprovalAnswer(base, approveSig, otherEd.publicKey, otherPq.publicKey),
    "wrong signer",
  );
  const ruleBreaks: [string, Partial<L.AgentApprovalAnswerStatement>][] = [
    ["v 2", { v: 2 as 1 }],
    ["uppercase account_id", { account_id: accountIdText.toUpperCase() }],
    ["request_hash 31 bytes", { request_hash: L.toBase64Url(new Uint8Array(31)) }],
    ["decision maybe", { decision: "maybe" as "approve" }],
    ["grant_seconds over 28800", { grant_seconds: 28801 }],
    ["grant_seconds negative", { grant_seconds: -1 }],
    ["pause_seconds on approve", { pause_seconds: 60 }],
    ["grant_seconds on deny", { decision: "deny", grant_seconds: 60 }],
    ["pause_seconds over 86400", { decision: "deny", grant_seconds: 0, pause_seconds: 86401 }],
    ["trust_seconds over 86400", { grant_seconds: 0, trust_seconds: 86401 }],
    ["trust_seconds with grant_seconds", { trust_seconds: 3600 }],
    [
      "trust_seconds on deny",
      { decision: "deny", grant_seconds: 0, trust_seconds: 3600 },
    ],
  ];
  const statementInvalid = ruleBreaks.map(([name, e]) => {
    const s = { ...base, ...e };
    return { name, statement: s, error: errorOf(() => L.agentApprovalAnswerSigningBytes(s)) };
  });

  files["agent-approval.json"] = doc(
    "agent-approval",
    "Agent approvals: approval key, request AEAD and request hash, signed answers (SPEC §15.11).",
    {
      amk: hex(amk),
      approval_key: hex(approvalKey),
      request: {
        context: ctxJson(ctx),
        aad: hex(L.agentApprovalAad(ctx)),
        json: request,
        plaintext_text: L.fromUtf8(plaintext),
        nonce: hex(nonce),
        ciphertext: hex(sealed.ciphertext),
        request_hash: hex(sealed.requestHash),
        request_hash_b64url: L.toBase64Url(sealed.requestHash),
      },
      open_invalid: openInvalid,
      seal_invalid: sealInvalid,
      approver: {
        ed25519_seed: hex(ed.seed),
        public_key: hex(ed.publicKey),
        pq_seed: hex(pq.seed),
        pq_public_key: hex(pq.publicKey),
      },
      answers,
      verify_invalid: verifyInvalid,
      wrong_signer: wrongSigner,
      statement_invalid: statementInvalid,
      trust_verify_invalid: {
        signature: hex(trustSig.ed25519),
        pq_signature: hex(trustSig.mldsa65),
        cases: trustVerifyInvalid,
      },
      trust: (() => {
        const trustKey = L.agentTrustKey(amk);
        const input = {
          accountId: ctx.accountId,
          profile: "agent",
          policyHash: "Zq3cX0b1Yp9Lr2Tw",
          untilMs: requestedAt + 28800 * 1000,
        };
        const mac = L.agentTrustMac(trustKey, input);
        assert(L.verifyAgentTrustMac(trustKey, mac, input), "trust mac verifies");
        assert(
          !L.verifyAgentTrustMac(trustKey, mac, { ...input, untilMs: input.untilMs + 1 }),
          "trust mac binds until",
        );
        return {
          label: L.AGENT_TRUST_LABEL,
          trust_key: hex(trustKey),
          account_id: hex(input.accountId),
          profile: input.profile,
          policy_hash: input.policyHash,
          until_ms: input.untilMs,
          mac: hex(mac),
          invalid: [
            { name: "until_ms changed", until_ms: input.untilMs + 1 },
            { name: "profile changed", profile: "agent2" },
            { name: "policy_hash changed", policy_hash: "Zq3cX0b1Yp9Lr2Tx" },
          ],
        };
      })(),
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
