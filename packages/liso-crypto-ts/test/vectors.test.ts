import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { beforeAll, describe, expect, it } from "vitest";
import * as L from "../src/index.js";

// biome-ignore lint/suspicious/noExplicitAny: vector files are untyped JSON
type V = any;

const vectorsDir = join(
  dirname(fileURLToPath(import.meta.url)),
  "..",
  "..",
  "crypto-spec",
  "vectors",
);
const load = (name: string): V => JSON.parse(readFileSync(join(vectorsDir, name), "utf8"));
const h = L.fromHex;
const hex = L.toHex;
const pattern = (n: number) => Uint8Array.from({ length: n }, (_, i) => i % 251);
const params = (c: V): L.KdfParams => ({
  alg: "argon2id13",
  memKib: c.mem_kib,
  iterations: c.iterations,
  parallelism: c.parallelism,
  salt: h(c.salt),
});
const queue = (list: string[]) => list.map(h);

function expectError(fn: () => unknown, code: string): void {
  let caught: unknown;
  try {
    fn();
  } catch (e) {
    caught = e;
  }
  expect(caught, `expected ${code}`).toBeInstanceOf(L.LisoCryptoError);
  expect((caught as L.LisoCryptoError).code).toBe(code);
}

beforeAll(async () => {
  await L.ready();
});

describe("encoding.json", () => {
  const v = load("encoding.json");
  it.each(v.tuple as V[])("tuple: $name", (c) => {
    const parts = c.parts.map((p: V) => {
      if ("str" in p) return p.str;
      if ("hex" in p) return h(p.hex);
      if ("u8" in p) return L.u8(p.u8);
      if ("u32" in p) return L.u32(p.u32);
      return L.u64(BigInt(p.u64));
    });
    expect(hex(L.encodeTuple(parts))).toBe(c.expected);
  });
  it.each(v.base64url as V[])("base64url $hex", (c) => {
    expect(L.toBase64Url(h(c.hex))).toBe(c.base64url);
    expect(hex(L.fromBase64Url(c.base64url))).toBe(c.hex);
  });
  it.each(v.base64url_invalid as V[])("base64url invalid: $name", (c) => {
    expectError(() => L.fromBase64Url(c.base64url), c.error);
  });
  it.each(v.base32 as V[])("base32 $hex", (c) => expect(L.toBase32(h(c.hex))).toBe(c.base32));
  it.each(v.uuid as V[])("uuid $uuid", (c) => {
    expect(hex(L.uuidToBytes(c.uuid))).toBe(c.hex);
    expect(L.uuidFromBytes(h(c.hex))).toBe(c.uuid);
  });
});

describe("bip39.json", () => {
  const v = load("bip39.json");
  it("wordlist hash", () => {
    expect(hex(L.sha256(L.utf8(`${L.BIP39_ENGLISH_WORDLIST.join("\n")}\n`)))).toBe(
      v.wordlist_sha256,
    );
  });
  it.each([...v.official, ...v.liso] as V[])("$mnemonic", (c) => {
    const pass = c.passphrase ?? v.official_passphrase;
    expect(L.entropyToMnemonic(h(c.entropy))).toBe(c.mnemonic);
    expect(hex(L.mnemonicToEntropy(c.mnemonic))).toBe(c.entropy);
    expect(L.validateMnemonic(c.mnemonic)).toBe(true);
    expect(hex(L.mnemonicToSeed(c.mnemonic, pass))).toBe(c.seed);
  });
  it.each(v.normalize as V[])("normalize", (c) =>
    expect(L.normalizeMnemonic(c.input)).toBe(c.normalized),
  );
  it.each(v.invalid as V[])("invalid: $name", (c) => {
    expectError(() => L.mnemonicToEntropy(c.mnemonic), c.error);
    expect(L.validateMnemonic(c.mnemonic)).toBe(false);
  });
  it("generates valid 12 and 24 word phrases", () => {
    expect(L.generateMnemonic().split(" ")).toHaveLength(12);
    const m24 = L.generateMnemonic(24);
    expect(m24.split(" ")).toHaveLength(24);
    expect(L.validateMnemonic(m24)).toBe(true);
  });
});

describe("derive.json", () => {
  const v = load("derive.json");
  it.each(v.hkdf as V[])("$name", (c) => {
    expect(hex(L.hkdfSha256(h(c.ikm), h(c.info), c.length, h(c.salt)))).toBe(c.okm);
  });
  it.each(v.seed as V[])("seed derivations", (c) => {
    const seed = L.mnemonicToSeed(c.mnemonic);
    expect(hex(seed)).toBe(c.seed);
    expect(hex(L.deriveRecoveryKek(seed))).toBe(c.recovery_kek);
    const kp = L.deriveRecoveryAuthKeyPair(seed);
    expect(hex(kp.seed)).toBe(c.recovery_auth_seed);
    expect(hex(kp.publicKey)).toBe(c.recovery_auth_public_key);
  });
  it.each(v.vault_key as V[])("vault key derivations", (c) => {
    expect(hex(L.deriveRecordKey(h(c.vault_key)))).toBe(c.record_key);
    expect(hex(L.deriveFileWrapKey(h(c.vault_key)))).toBe(c.file_wrap_key);
  });
  it.each(v.amk as V[])("cipher tool key", (c) => {
    expect(hex(L.deriveCipherToolKey(h(c.amk)))).toBe(c.cipher_tool_key);
  });
});

describe("argon2id.json", () => {
  const v = load("argon2id.json");
  it.each(v.cases as V[])("$name", (c) => {
    const p = params(c);
    expect(hex(L.encodeKdfParams(p))).toBe(c.encoded_params);
    expect(L.decodeKdfParams(h(c.encoded_params))).toEqual(p);
    expect(hex(L.deriveArgon2idKey(c.password, p))).toBe(c.key);
  });
  it.each(v.invalid as V[])("invalid: $name", (c) => {
    expectError(() => L.decodeKdfParams(h(c.encoded_params)), c.error);
  });
});

describe("keywrap.json", () => {
  const v = load("keywrap.json");
  it.each(v.wrap as V[])("wrap: $name", (c) => {
    const wrapped = L.wrapKey({
      wrappingKey: h(c.wrapping_key),
      key: h(c.key),
      kid: c.kid,
      slotType: c.slot_type,
      scopeId: h(c.scope_id),
      nonce: h(c.nonce),
    });
    expect(hex(wrapped)).toBe(c.wrapped);
    expect(L.parseWrappedKeyHeader(wrapped).kid).toBe(c.kid);
    const key = L.unwrapKey({
      wrappingKey: h(c.wrapping_key),
      wrapped,
      slotType: c.slot_type,
      scopeId: h(c.scope_id),
    });
    expect(hex(key)).toBe(c.key);
  });
  it.each(v.wrap_invalid as V[])("wrap invalid: $name", (c) => {
    expectError(
      () =>
        L.unwrapKey({
          wrappingKey: h(c.wrapping_key),
          wrapped: h(c.wrapped),
          slotType: c.slot_type,
          scopeId: h(c.scope_id),
        }),
      c.error,
    );
  });
  it.each(v.password_slot as V[])("$name", (c) => {
    const slot = L.createPasswordSlot({
      password: c.password,
      amk: h(c.amk),
      accountId: h(c.account_id),
      params: params(c),
      nonce: h(c.nonce),
    });
    expect(hex(slot)).toBe(c.slot);
    expect(
      hex(L.openPasswordSlot({ password: c.password, slot, accountId: h(c.account_id) })),
    ).toBe(c.amk);
  });
  it.each(v.password_slot_invalid as V[])("password slot invalid: $name", (c) => {
    expectError(
      () =>
        L.openPasswordSlot({ password: c.password, slot: h(c.slot), accountId: h(c.account_id) }),
      c.error,
    );
  });
  it.each(v.pin_slot as V[])("$name", (c) => {
    const slot = L.createPinSlot({
      pin: c.pin,
      amk: h(c.amk),
      accountId: h(c.account_id),
      params: params(c),
      nonce: h(c.nonce),
    });
    expect(hex(slot)).toBe(c.slot);
    expect(hex(L.openPinSlot({ pin: c.pin, slot, accountId: h(c.account_id) }))).toBe(c.amk);
  });
  it.each(v.pin_slot_invalid as V[])("pin slot invalid: $name", (c) => {
    expectError(
      () => L.openPinSlot({ pin: c.pin, slot: h(c.slot), accountId: h(c.account_id) }),
      c.error,
    );
  });
  it.each(v.passkey_slot as V[])("$name", (c) => {
    expect(hex(L.derivePasskeyKek(h(c.prf_output)))).toBe(c.kek);
    const slot = L.createPasskeySlot({
      prfOutput: h(c.prf_output),
      prfSalt: h(c.prf_salt),
      rpId: c.rp_id,
      credentialId: h(c.credential_id),
      amk: h(c.amk),
      accountId: h(c.account_id),
      nonce: h(c.nonce),
    });
    expect(hex(slot)).toBe(c.slot);
    const parsed = L.parsePasskeySlot(slot);
    expect(hex(parsed.prfSalt)).toBe(c.prf_salt);
    expect(parsed.rpId).toBe(c.rp_id);
    expect(hex(parsed.credentialId)).toBe(c.credential_id);
    expect(
      hex(L.openPasskeySlot({ prfOutput: h(c.prf_output), slot, accountId: h(c.account_id) })),
    ).toBe(c.amk);
  });
  it.each(v.passkey_slot_invalid as V[])("passkey slot invalid: $name", (c) => {
    expectError(
      () =>
        L.openPasskeySlot({
          prfOutput: h(c.prf_output),
          slot: h(c.slot),
          accountId: h(c.account_id),
        }),
      c.error,
    );
  });
  it.each(v.recovery_slot as V[])("$name", (c) => {
    const rkek = L.deriveRecoveryKek(L.mnemonicToSeed(c.mnemonic));
    expect(hex(rkek)).toBe(c.recovery_kek);
    const slot = L.createRecoverySlot({
      recoveryKek: rkek,
      amk: h(c.amk),
      accountId: h(c.account_id),
      nonce: h(c.nonce),
    });
    expect(hex(slot)).toBe(c.slot);
    expect(hex(L.openRecoverySlot({ recoveryKek: rkek, slot, accountId: h(c.account_id) }))).toBe(
      c.amk,
    );
  });
  it.each(v.keyset as V[])("$name", (c) => {
    const ks = L.decodeAccountKeyset(h(c.encoded));
    expect(hex(ks.identitySeed)).toBe(c.identity_seed);
    expect(hex(ks.identityPublicKey)).toBe(c.identity_public_key);
    expect(hex(ks.identitySecretKey)).toBe(c.identity_secret_key);
    expect(hex(ks.sharingSecretKey)).toBe(c.sharing_secret_key);
    expect(hex(ks.sharingPublicKey)).toBe(c.sharing_public_key);
    expect(hex(L.encodeAccountKeyset(ks))).toBe(c.encoded);
    const wrapped = L.wrapKey({
      wrappingKey: h(c.amk),
      key: h(c.encoded),
      kid: "amk",
      slotType: "keyset",
      scopeId: h(c.account_id),
      nonce: h(c.nonce),
    });
    expect(hex(wrapped)).toBe(c.wrapped);
  });
  it.each(v.keyset_invalid as V[])("keyset invalid: $name", (c) => {
    expectError(() => L.decodeAccountKeyset(h(c.encoded)), c.error);
  });
});

describe("record.json", () => {
  const v = load("record.json");
  const ctx = (c: V): L.RecordContext => ({
    vaultId: h(c.vault_id),
    recordId: h(c.record_id),
    recordType: c.record_type,
    keyEpoch: BigInt(c.key_epoch),
    rev: BigInt(c.rev),
  });
  it.each(v.cases as V[])("$name", (c) => {
    expect(hex(L.deriveRecordKey(h(c.vault_key)))).toBe(c.record_key);
    expect(hex(L.recordAad(ctx(c)))).toBe(c.aad);
    const blob = L.encryptRecord({
      ...ctx(c),
      recordKey: h(c.record_key),
      plaintext: h(c.plaintext),
      nonce: h(c.nonce),
    });
    expect(hex(blob)).toBe(c.blob);
    expect(hex(L.decryptRecord({ ...ctx(c), recordKey: h(c.record_key), blob }))).toBe(c.plaintext);
  });
  it.each(v.invalid as V[])("invalid: $name", (c) => {
    expectError(
      () => L.decryptRecord({ ...ctx(c), recordKey: h(c.record_key), blob: h(c.blob) }),
      c.error,
    );
  });
  it("size limit", () => {
    const c = v.cases[0];
    L.encryptRecord({
      ...ctx(c),
      recordKey: h(c.record_key),
      plaintext: new Uint8Array(v.max_plaintext_length),
    });
    for (const e of v.encrypt_invalid) {
      expectError(
        () =>
          L.encryptRecord({
            ...ctx(c),
            recordKey: h(c.record_key),
            plaintext: new Uint8Array(e.plaintext_length),
          }),
        e.error,
      );
    }
  });
});

describe("file.json", () => {
  const v = load("file.json");
  it.each(v.cases as V[])("$name", (c) => {
    const data = L.encryptFile({
      dek: h(c.dek),
      fileId: h(c.file_id),
      plaintext: h(c.plaintext),
      chunkSize: c.chunk_size,
      nonces: queue(c.nonces),
    });
    expect(hex(data)).toBe(c.data);
    expect(hex(L.encodeFileHeader(h(c.file_id), c.chunk_size))).toBe(c.header);
    const r = L.decryptFile({ dek: h(c.dek), data });
    expect(hex(r.plaintext)).toBe(c.plaintext);
    expect(hex(r.fileId)).toBe(c.file_id);
    expect(r.chunkSize).toBe(c.chunk_size);
  });
  it.each(v.large as V[])("$name", (c) => {
    const plaintext = pattern(c.plaintext_pattern_length);
    const data = L.encryptFile({
      dek: h(c.dek),
      fileId: h(c.file_id),
      plaintext,
      chunkSize: c.chunk_size,
      nonces: queue(c.nonces),
    });
    expect(data.length).toBe(c.data_length);
    expect(hex(L.sha256(data))).toBe(c.data_sha256);
    expect(hex(L.decryptFile({ dek: h(c.dek), data }).plaintext)).toBe(hex(plaintext));
  });
  it.each(v.invalid as V[])("invalid: $name", (c) => {
    expectError(() => L.decryptFile({ dek: h(c.dek), data: h(c.data) }), c.error);
  });
  const ca = v.chunk_access;
  it.each(ca.cases as V[])("chunk access $index", (c) => {
    expect(
      hex(
        L.decryptFileChunk({
          dek: h(ca.dek),
          header: h(ca.header),
          index: c.index,
          isFinal: c.is_final,
          chunk: h(c.chunk),
        }),
      ),
    ).toBe(c.plaintext);
    expect(L.fileChunkOffset(L.parseFileHeader(h(ca.header)).chunkSize, c.index)).toBe(c.offset);
    const nonce = h(c.chunk).subarray(0, 24);
    expect(
      hex(
        L.encryptFileChunk({
          dek: h(ca.dek),
          header: h(ca.header),
          index: c.index,
          isFinal: c.is_final,
          chunk: h(c.plaintext),
          nonce,
        }),
      ),
    ).toBe(c.chunk);
  });
  it.each(ca.invalid as V[])("chunk access invalid: $name", (c) => {
    expectError(
      () =>
        L.decryptFileChunk({
          dek: h(ca.dek),
          header: h(ca.header),
          index: c.index,
          isFinal: c.is_final,
          chunk: h(c.chunk),
        }),
      c.error,
    );
  });
  it("random DEK round trip with default chunk size", () => {
    const dek = L.generateKey();
    const pt = L.randomBytes(200_000);
    const data = L.encryptFile({ dek, fileId: L.randomBytes(16), plaintext: pt });
    expect(hex(L.decryptFile({ dek, data }).plaintext)).toBe(hex(pt));
  });
});

describe("sharing.json", () => {
  const v = load("sharing.json");
  it.each(v.seal as V[])("$name", (c) => {
    expect(
      hex(L.openSealedBox(h(c.sealed), h(c.recipient_public_key), h(c.recipient_secret_key))),
    ).toBe(c.plaintext);
    const fresh = L.sealBox(h(c.plaintext), h(c.recipient_public_key));
    expect(hex(L.openSealedBox(fresh, h(c.recipient_public_key), h(c.recipient_secret_key)))).toBe(
      c.plaintext,
    );
  });
  it.each(v.seal_invalid as V[])("seal invalid: $name", (c) => {
    expectError(
      () => L.openSealedBox(h(c.sealed), h(c.recipient_public_key), h(c.recipient_secret_key)),
      c.error,
    );
  });
  const ctx = (c: V): L.VaultInviteContext => ({
    vaultId: h(c.vault_id),
    keyEpoch: BigInt(c.key_epoch),
    inviterIdentityPublicKey: h(c.inviter_identity_public_key),
    recipientIdentityPublicKey: h(c.recipient_identity_public_key),
    recipientSharingPublicKey: h(c.recipient_sharing_public_key),
  });
  it.each(v.invite as V[])("$name", (c) => {
    expect(hex(L.encodeVaultKeyGrant(h(c.vault_id), BigInt(c.key_epoch), h(c.vault_key)))).toBe(
      c.grant,
    );
    expect(hex(L.vaultInviteMessage(ctx(c), h(c.sealed)))).toBe(c.message);
    expect(hex(L.signDetached(h(c.message), h(c.inviter_identity_secret_key)))).toBe(c.signature);
    const key = L.openVaultInvite({
      ...ctx(c),
      sealed: h(c.sealed),
      signature: h(c.signature),
      recipientSharingSecretKey: h(c.recipient_sharing_secret_key),
    });
    expect(hex(key)).toBe(c.vault_key);
    const fresh = L.createVaultInvite({
      ...ctx(c),
      vaultKey: h(c.vault_key),
      inviterIdentitySecretKey: h(c.inviter_identity_secret_key),
    });
    const key2 = L.openVaultInvite({
      ...ctx(c),
      ...fresh,
      recipientSharingSecretKey: h(c.recipient_sharing_secret_key),
    });
    expect(hex(key2)).toBe(c.vault_key);
  });
  it.each(v.invite_invalid as V[])("invite invalid: $name", (c) => {
    expectError(
      () =>
        L.openVaultInvite({
          ...ctx(c),
          sealed: h(c.sealed),
          signature: h(c.signature),
          recipientSharingSecretKey: h(c.recipient_sharing_secret_key),
        }),
      c.error,
    );
  });
});

describe("identity.json", () => {
  const v = load("identity.json");
  it.each(v.safety_number as V[])("safety number $safety_number", (c) => {
    expect(L.safetyNumber(h(c.key_a), h(c.key_b))).toBe(c.safety_number);
  });
  it.each(v.liso_id as V[])("liso id $liso_id", (c) => {
    expect(L.lisoId(h(c.identity_public_key))).toBe(c.liso_id);
  });
});

describe("signatures.json", () => {
  const v = load("signatures.json");
  it.each(v.rfc8032 as V[])("$name", (c) => {
    const kp = L.signingKeyPairFromSeed(h(c.seed));
    expect(hex(kp.publicKey)).toBe(c.public_key);
    expect(hex(L.signDetached(h(c.message), kp.secretKey))).toBe(c.signature);
    expect(L.verifyDetached(h(c.signature), h(c.message), kp.publicKey)).toBe(true);
  });
  const stmt = (c: V): L.EnrollmentStatement => ({
    accountId: h(c.account_id),
    deviceId: h(c.device_id),
    devicePublicKey: h(c.device_public_key),
    platform: c.platform,
    createdAtMs: BigInt(c.created_at_ms),
  });
  it.each(v.enrollment as V[])("$name", (c) => {
    const kp = L.signingKeyPairFromSeed(h(c.identity_seed));
    expect(hex(kp.publicKey)).toBe(c.identity_public_key);
    expect(hex(L.enrollmentStatementBytes(stmt(c)))).toBe(c.message);
    expect(hex(L.signEnrollment(stmt(c), kp.secretKey))).toBe(c.signature);
    expect(L.verifyEnrollment(stmt(c), h(c.signature), kp.publicKey)).toBe(true);
  });
  it.each(v.enrollment_invalid as V[])("enrollment invalid: $name", (c) => {
    expect(L.verifyEnrollment(stmt(c), h(c.signature), h(c.identity_public_key))).toBe(c.valid);
  });
  const ch = (c: V): L.AuthChallenge => ({
    purpose: c.purpose,
    serverOrigin: c.server_origin,
    subjectId: h(c.subject_id),
    challenge: h(c.challenge),
    expiresAtMs: BigInt(c.expires_at_ms),
  });
  it.each(v.challenge as V[])("$name", (c) => {
    const kp = L.signingKeyPairFromSeed(h(c.signer_seed));
    expect(hex(kp.publicKey)).toBe(c.public_key);
    expect(hex(L.challengeBytes(ch(c)))).toBe(c.message);
    expect(hex(L.signChallenge(ch(c), kp.secretKey))).toBe(c.signature);
    expect(L.verifyChallenge(ch(c), h(c.signature), kp.publicKey)).toBe(true);
  });
  it.each(v.challenge_invalid as V[])("challenge invalid: $name", (c) => {
    expect(L.verifyChallenge(ch(c), h(c.signature), h(c.public_key))).toBe(c.valid);
  });
});

describe("export.json", () => {
  const v = load("export.json");
  it.each(v.cases as V[])("$name", (c) => {
    const data = L.encryptExport({
      passphrase: c.passphrase,
      params: params(c),
      exportId: h(c.export_id),
      plaintext: h(c.plaintext),
      chunkSize: c.chunk_size,
      nonces: queue(c.nonces),
    });
    expect(hex(data)).toBe(c.data);
    expect(hex(L.encodeExportHeader(params(c), h(c.export_id), c.chunk_size))).toBe(c.header);
    const r = L.decryptExport({ passphrase: c.passphrase, data });
    expect(hex(r.plaintext)).toBe(c.plaintext);
    expect(hex(r.exportId)).toBe(c.export_id);
  });
  it.each(v.invalid as V[])("invalid: $name", (c) => {
    expectError(() => L.decryptExport({ passphrase: c.passphrase, data: h(c.data) }), c.error);
  });
});

describe("cipher-tool.json", () => {
  const v = load("cipher-tool.json");
  const key = (c: V): L.CipherToolKey =>
    c.mode === "amk" ? { amk: h(c.amk) } : { passphrase: c.passphrase, params: params(c) };
  const secrets = (c: V): L.CipherToolSecrets => ({
    ...(c.amk ? { amk: h(c.amk) } : {}),
    ...(c.passphrase !== undefined ? { passphrase: c.passphrase } : {}),
  });
  it.each(v.text as V[])("text: $name", (c) => {
    const armored = L.cipherToolEncryptText({ key: key(c), text: c.text, nonce: h(c.nonce) });
    expect(armored).toBe(c.armored);
    expect(L.cipherToolDecryptText({ armored, ...secrets(c) })).toBe(c.text);
  });
  it.each(v.text_invalid as V[])("text invalid: $name", (c) => {
    expectError(() => L.cipherToolDecryptText({ armored: c.armored, ...secrets(c) }), c.error);
  });
  it.each(v.file as V[])("file: $name", (c) => {
    const data = L.cipherToolEncryptFile({
      key: key(c),
      fileId: h(c.file_id),
      plaintext: h(c.plaintext),
      chunkSize: c.chunk_size,
      nonces: queue(c.nonces),
    });
    expect(hex(data)).toBe(c.data);
    const r = L.cipherToolDecryptFile({ data, ...secrets(c) });
    expect(hex(r.plaintext)).toBe(c.plaintext);
    expect(hex(r.fileId)).toBe(c.file_id);
  });
  it.each(v.file_invalid as V[])("file invalid: $name", (c) => {
    expectError(() => L.cipherToolDecryptFile({ data: h(c.data), ...secrets(c) }), c.error);
  });
  it.each(v.detect as V[])("detect $format", (c) => {
    expect(L.detectFormat("input_text" in c ? c.input_text : h(c.input_hex))).toBe(c.format);
  });
});

describe("emergency-kit.json", () => {
  const v = load("emergency-kit.json");
  it.each(v.cases as V[])("$name", (c) => {
    const kit = L.encodeEmergencyKit({
      accountId: h(c.account_id),
      entropy: h(c.entropy),
      serverUrl: c.server_url,
    });
    expect(kit).toBe(c.kit);
    const d = L.decodeEmergencyKit(kit);
    expect(hex(d.accountId)).toBe(c.account_id);
    expect(hex(d.entropy)).toBe(c.entropy);
    expect(d.serverUrl).toBe(c.server_url);
    expect(d.mnemonic).toBe(c.mnemonic);
  });
  it.each(v.invalid as V[])("invalid: $name", (c) => {
    expectError(() => L.decodeEmergencyKit(c.kit), c.error);
  });
});
