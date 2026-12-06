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
    expect(hex(L.derivePqRecoveryAuthSeed(seed))).toBe(c.pq_recovery_auth_seed);
    const pqKp = L.derivePqRecoveryAuthKeyPair(seed);
    expect(hex(pqKp.seed)).toBe(c.pq_recovery_auth_seed);
    expect(hex(pqKp.publicKey)).toBe(c.pq_recovery_auth_public_key);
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
      allowWeakForTesting: true,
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
  it.each(v.windows_hello_item as V[])("$name", (c) => {
    expect(hex(L.deriveWindowsHelloKek(h(c.signature)))).toBe(c.kek);
    const item = L.createWindowsHelloItem({
      signature: h(c.signature),
      challenge: h(c.challenge),
      secret: h(c.secret),
      nonce: h(c.nonce),
    });
    expect(hex(item)).toBe(c.item);
    expect(hex(L.parseWindowsHelloItem(item).challenge)).toBe(c.challenge);
    expect(hex(L.openWindowsHelloItem({ signature: h(c.signature), item }))).toBe(c.secret);
  });
  it.each(v.windows_hello_item_invalid as V[])("windows hello item invalid: $name", (c) => {
    expectError(
      () => L.openWindowsHelloItem({ signature: h(c.signature), item: h(c.item) }),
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
    expect(hex(ks.pqSharingSeed)).toBe(c.pq_sharing_seed);
    expect(hex(ks.pqIdentitySeed)).toBe(c.pq_identity_seed);
    expect(hex(ks.identityPublicKey)).toBe(c.identity_public_key);
    expect(hex(ks.identitySecretKey)).toBe(c.identity_secret_key);
    expect(hex(ks.pqSharingPublicKey)).toBe(c.pq_sharing_public_key);
    expect(hex(ks.pqIdentityPublicKey)).toBe(c.pq_identity_public_key);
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
  it.each(v.seal_pq as V[])("$name", (c) => {
    expect(
      hex(
        L.openSealedBoxPq(
          h(c.sealed),
          h(c.recipient_pq_public_key),
          h(c.recipient_pq_secret_key),
          h(c.context_ad),
        ),
      ),
    ).toBe(c.plaintext);
    const fresh = L.sealBoxPq(h(c.plaintext), h(c.recipient_pq_public_key), h(c.context_ad));
    expect(
      hex(
        L.openSealedBoxPq(
          fresh,
          h(c.recipient_pq_public_key),
          h(c.recipient_pq_secret_key),
          h(c.context_ad),
        ),
      ),
    ).toBe(c.plaintext);
  });
  it.each(v.seal_pq_invalid as V[])("seal_pq invalid: $name", (c) => {
    expectError(
      () =>
        L.openSealedBoxPq(
          h(c.sealed),
          h(c.recipient_pq_public_key),
          h(c.recipient_pq_secret_key),
          h(c.context_ad),
        ),
      c.error,
    );
  });
  const ctx = (c: V): L.VaultInviteV3Context => ({
    vaultId: h(c.vault_id),
    keyEpoch: BigInt(c.key_epoch),
    inviterIdentityPublicKey: h(c.inviter_identity_public_key),
    inviterPqIdentityPublicKey: h(c.inviter_pq_identity_public_key),
    recipientIdentityPublicKey: h(c.recipient_identity_public_key),
    recipientPqSharingPublicKey: h(c.recipient_pq_sharing_public_key),
  });
  it.each(v.invite as V[])("$name", (c) => {
    expect(hex(L.encodeVaultKeyGrant(h(c.vault_id), BigInt(c.key_epoch), h(c.vault_key)))).toBe(
      c.grant,
    );
    expect(hex(L.vaultInviteV3Message(ctx(c), h(c.sealed)))).toBe(c.message);
    expect(hex(L.signDetached(h(c.message), h(c.inviter_identity_secret_key)))).toBe(c.signature);
    expect(
      hex(
        L.mldsa65Sign(h(c.message), h(c.inviter_pq_identity_secret_key), { deterministic: true }),
      ),
    ).toBe(c.pq_signature);
    const key = L.openVaultInviteV3({
      ...ctx(c),
      sealed: h(c.sealed),
      signature: h(c.signature),
      pqSignature: h(c.pq_signature),
      recipientPqSharingSecretKey: h(c.recipient_pq_sharing_secret_key),
    });
    expect(hex(key)).toBe(c.vault_key);
    const fresh = L.createVaultInviteV3({
      ...ctx(c),
      vaultKey: h(c.vault_key),
      inviterIdentitySecretKey: h(c.inviter_identity_secret_key),
      inviterPqIdentitySecretKey: h(c.inviter_pq_identity_secret_key),
    });
    const key2 = L.openVaultInviteV3({
      ...ctx(c),
      ...fresh,
      recipientPqSharingSecretKey: h(c.recipient_pq_sharing_secret_key),
    });
    expect(hex(key2)).toBe(c.vault_key);
  });
  it.each(v.invite_invalid as V[])("invite invalid: $name", (c) => {
    expectError(
      () =>
        L.openVaultInviteV3({
          ...ctx(c),
          sealed: h(c.sealed),
          signature: h(c.signature),
          pqSignature: h(c.pq_signature),
          recipientPqSharingSecretKey: h(c.recipient_pq_sharing_secret_key),
        }),
      c.error,
    );
  });
});

describe("identity.json", () => {
  const v = load("identity.json");
  it.each(v.safety_number as V[])("safety number $safety_number", (c) => {
    expect(L.safetyNumberV2(h(c.key_a), h(c.pq_key_a), h(c.key_b), h(c.pq_key_b))).toBe(
      c.safety_number,
    );
  });
  it.each(v.liso_id as V[])("liso id $liso_id", (c) => {
    expect(L.lisoId(h(c.identity_public_key), h(c.pq_identity_public_key))).toBe(c.liso_id);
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
      allowWeakForTesting: true,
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
    const armored = L.cipherToolEncryptText({
      key: key(c),
      text: c.text,
      nonce: h(c.nonce),
      allowWeakForTesting: true,
    });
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
      allowWeakForTesting: true,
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

describe("pqc.json", () => {
  const v = load("pqc.json");
  it("decodes keyset v4 and bob_keyset_v4 with exact PQ public keys and Liso IDs", () => {
    const alice = L.decodeAccountKeyset(h(v.keyset_v4.encoded));
    expect(hex(alice.pqSharingPublicKey)).toBe(v.keyset_v4.pq_sharing_public_key);
    expect(hex(alice.pqIdentityPublicKey)).toBe(v.keyset_v4.pq_identity_public_key);
    expect(L.lisoId(alice.identityPublicKey, alice.pqIdentityPublicKey)).toBe(v.keyset_v4.liso_id);

    const bob = L.decodeAccountKeyset(h(v.bob_keyset_v4.encoded));
    expect(hex(bob.pqSharingPublicKey)).toBe(v.bob_keyset_v4.pq_sharing_public_key);
    expect(hex(bob.pqIdentityPublicKey)).toBe(v.bob_keyset_v4.pq_identity_public_key);
    expect(L.lisoId(bob.identityPublicKey, bob.pqIdentityPublicKey)).toBe(v.bob_keyset_v4.liso_id);
  });
  it("opens committed SealPQ vector", () => {
    const s = v.seal_pq;
    const pt = L.openSealedBoxPq(
      h(s.sealed),
      h(s.recipient_pq_public_key),
      h(s.recipient_pq_secret_key),
      h(s.context_ad),
    );
    expect(hex(pt)).toBe(s.plaintext);
  });
  it.each(v.seal_pq_invalid as V[])("seal_pq invalid: $name", (c) => {
    expectError(
      () =>
        L.openSealedBoxPq(
          h(c.sealed),
          h(v.seal_pq.recipient_pq_public_key),
          h(v.seal_pq.recipient_pq_secret_key),
          h(c.context_ad),
        ),
      c.error,
    );
  });
  it.each(v.mldsa65_keygen as V[])("ML-DSA-65 keygen: $name", (c) => {
    const kp = L.mldsa65KeyPairFromSeed(h(c.seed));
    expect(hex(kp.publicKey)).toBe(c.public_key);
    expect(hex(L.sha256(kp.secretKey))).toBe(c.secret_key_sha256);
  });
  it.each(v.mldsa65_sign.cases as V[])("ML-DSA-65 deterministic sign: $name", (c) => {
    const kp = L.mldsa65KeyPairFromSeed(h(v.mldsa65_sign.seed));
    expect(hex(kp.publicKey)).toBe(v.mldsa65_sign.public_key);
    expect(hex(L.sha256(kp.secretKey))).toBe(v.mldsa65_sign.secret_key_sha256);
    const sig = L.mldsa65Sign(h(c.message), kp.secretKey, { deterministic: true });
    expect(hex(sig)).toBe(c.signature);
    expect(L.mldsa65Verify(sig, h(c.message), kp.publicKey)).toBe(true);
  });
  it("derives PQ recovery auth keypair", () => {
    expect(hex(L.derivePqRecoveryAuthKeyPair(h(v.pq_recovery_auth.seed)).publicKey)).toBe(
      v.pq_recovery_auth.pq_recovery_auth_public_key,
    );
  });
  it("opens Invite v3 (including stored_entry_b64url), Safety Number v2, and Armored v2", () => {
    const alice = L.decodeAccountKeyset(h(v.keyset_v4.encoded));
    const bob = L.decodeAccountKeyset(h(v.bob_keyset_v4.encoded));
    expect(
      hex(
        L.openVaultInviteV3({
          vaultId: h(v.invite_v3.vault_id),
          keyEpoch: Number(v.invite_v3.key_epoch),
          inviterIdentityPublicKey: alice.identityPublicKey,
          inviterPqIdentityPublicKey: alice.pqIdentityPublicKey,
          recipientIdentityPublicKey: bob.identityPublicKey,
          recipientPqSharingPublicKey: bob.pqSharingPublicKey,
          recipientPqSharingSecretKey: bob.pqSharingSecretKey,
          sealed: h(v.invite_v3.sealed),
          signature: h(v.invite_v3.signature),
          pqSignature: h(v.invite_v3.pq_signature),
        }),
      ),
    ).toBe(v.invite_v3.vault_key);
    expect(
      L.toBase64Url(
        L.concatBytes(
          Uint8Array.of(0x03),
          h(v.invite_v3.sealed),
          h(v.invite_v3.signature),
          h(v.invite_v3.pq_signature),
        ),
      ),
    ).toBe(v.invite_v3.stored_entry_b64url);
    expect(
      L.safetyNumberV2(
        alice.identityPublicKey,
        alice.pqIdentityPublicKey,
        bob.identityPublicKey,
        bob.pqIdentityPublicKey,
      ),
    ).toBe(v.safety_number_v2.expected);
    const verified = L.verifyArmoredText(v.armored_v2.armored, {
      expectedPublicKey: alice.identityPublicKey,
      expectedPqPublicKey: alice.pqIdentityPublicKey,
    });
    expect(verified.quantumSafe).toBe(true);
    expect(verified.message).toBe(v.armored_v2.message);
    expect(verified.publicKey).toBe(v.armored_v2.public_key_b64url);
    expect(verified.pqPublicKey).toBe(v.armored_v2.pq_public_key_b64url);
  });
  it.each(v.keyset_pq_invalid as V[])("keyset pq invalid: $name", (c) => {
    expectError(() => L.decodeAccountKeyset(h(c.encoded)), c.error);
  });
  it.each(v.invite_v3_invalid as V[])("invite v3 invalid: $name", (c) => {
    const alice = L.decodeAccountKeyset(h(v.keyset_v4.encoded));
    const bob = L.decodeAccountKeyset(h(v.bob_keyset_v4.encoded));
    expectError(
      () =>
        L.openVaultInviteV3({
          vaultId: h(v.invite_v3.vault_id),
          keyEpoch: Number(c.key_epoch),
          inviterIdentityPublicKey: alice.identityPublicKey,
          inviterPqIdentityPublicKey: alice.pqIdentityPublicKey,
          recipientIdentityPublicKey: bob.identityPublicKey,
          recipientPqSharingPublicKey: bob.pqSharingPublicKey,
          recipientPqSharingSecretKey: bob.pqSharingSecretKey,
          sealed: h(c.sealed),
          signature: h(c.signature),
          pqSignature: h(c.pq_signature),
        }),
      c.error,
    );
  });
  it.each(v.armored_v2_invalid as V[])("armored v2 invalid: $name", (c) => {
    expectError(
      () =>
        L.verifyArmoredText(c.armored, {
          ...(c.expected_public_key ? { expectedPublicKey: c.expected_public_key } : {}),
          ...(c.expected_pq_public_key ? { expectedPqPublicKey: c.expected_pq_public_key } : {}),
        }),
      c.error,
    );
  });
});

describe("agent-approval.json", () => {
  const v = load("agent-approval.json");
  const ctxOf = (c: V): L.AgentApprovalContext => ({
    accountId: L.uuidToBytes(c.account_id),
    approvalId: L.uuidToBytes(c.approval_id),
    requesterDeviceId: L.uuidToBytes(c.requester_device_id),
    expiresAtMs: c.expires_at,
  });
  const sig = (c: V): L.HybridSignature => ({
    ed25519: h(c.signature),
    mldsa65: h(c.pq_signature),
  });

  it("derives the approval key", () => {
    expect(hex(L.deriveAgentApprovalKey(h(v.amk)))).toBe(v.approval_key);
  });

  it("seals and opens the request", () => {
    const r = v.request;
    const ctx = ctxOf(r.context);
    expect(hex(L.agentApprovalAad(ctx))).toBe(r.aad);
    const plaintext = L.encodeAgentApprovalRequest(r.json);
    expect(L.fromUtf8(plaintext)).toBe(r.plaintext_text);
    const sealed = L.sealAgentApprovalRequest({
      ...ctx,
      approvalKey: h(v.approval_key),
      plaintext,
      nonce: h(r.nonce),
    });
    expect(hex(sealed.ciphertext)).toBe(r.ciphertext);
    expect(hex(sealed.requestHash)).toBe(r.request_hash);
    const opened = L.openAgentApprovalRequest({
      ...ctx,
      approvalKey: h(v.approval_key),
      nonce: h(r.nonce),
      ciphertext: h(r.ciphertext),
    });
    expect(L.fromUtf8(opened.plaintext)).toBe(r.plaintext_text);
    expect(opened.request).toEqual(r.json);
    expect(hex(opened.requestHash)).toBe(r.request_hash);
  });

  it.each(v.open_invalid as V[])("open invalid: $name", (c) => {
    expectError(
      () =>
        L.openAgentApprovalRequest({
          ...ctxOf(c.context),
          approvalKey: h(c.approval_key),
          nonce: h(c.nonce),
          ciphertext: h(c.ciphertext),
        }),
      c.error,
    );
  });

  it.each(v.seal_invalid as V[])("seal invalid: $name", (c) => {
    expectError(
      () =>
        L.sealAgentApprovalRequest({
          ...ctxOf(v.request.context),
          approvalKey: h(v.approval_key),
          plaintext: h(c.plaintext),
          nonce: h(v.request.nonce),
        }),
      c.error,
    );
  });

  it("approver keys come from the seeds", () => {
    expect(hex(L.signingKeyPairFromSeed(h(v.approver.ed25519_seed)).publicKey)).toBe(
      v.approver.public_key,
    );
    expect(hex(L.mldsa65KeyPairFromSeed(h(v.approver.pq_seed)).publicKey)).toBe(
      v.approver.pq_public_key,
    );
  });

  it.each(v.answers as V[])("answer: $name", (c) => {
    const ed = L.signingKeyPairFromSeed(h(v.approver.ed25519_seed));
    const pq = L.mldsa65KeyPairFromSeed(h(v.approver.pq_seed));
    expect(L.fromUtf8(L.agentApprovalAnswerSigningBytes(c.statement))).toBe(c.signing_string);
    const s = L.signAgentApprovalAnswer(c.statement, ed.secretKey, pq.secretKey, {
      deterministic: true,
    });
    expect(hex(s.ed25519)).toBe(c.signature);
    expect(hex(s.mldsa65)).toBe(c.pq_signature);
    const pub = h(v.approver.public_key);
    const pqPub = h(v.approver.pq_public_key);
    expect(L.verifyAgentApprovalAnswer(c.statement, sig(c), pub, pqPub)).toBe(true);
    expect(
      L.verifyAgentApprovalAnswer(
        c.statement,
        sig(c),
        h(v.wrong_signer.public_key),
        h(v.wrong_signer.pq_public_key),
      ),
    ).toBe(false);
    expect(L.agentApprovalRequestHashMatches(c.statement, h(v.request.request_hash))).toBe(true);
  });

  it.each(v.verify_invalid as V[])("verify invalid: $name", (c) => {
    const approve = v.answers[0];
    expect(
      L.verifyAgentApprovalAnswer(
        c.statement,
        sig(approve),
        h(v.approver.public_key),
        h(v.approver.pq_public_key),
      ),
    ).toBe(c.valid);
  });

  it.each(v.statement_invalid as V[])("statement invalid: $name", (c) => {
    expectError(() => L.agentApprovalAnswerSigningBytes(c.statement), c.error);
    expect(
      L.verifyAgentApprovalAnswer(
        c.statement,
        sig(v.answers[0]),
        h(v.approver.public_key),
        h(v.approver.pq_public_key),
      ),
    ).toBe(false);
  });

  it.each(v.trust_verify_invalid.cases as V[])("trust answer invalid: $name", (c) => {
    expect(
      L.verifyAgentApprovalAnswer(
        c.statement,
        sig(v.trust_verify_invalid),
        h(v.approver.public_key),
        h(v.approver.pq_public_key),
      ),
    ).toBe(false);
  });

  it("stored agent trust: key and MAC (SPEC §15.12)", () => {
    const t = v.trust;
    expect(t.label).toBe(L.AGENT_TRUST_LABEL);
    const key = L.agentTrustKey(h(v.amk));
    expect(L.toHex(key)).toBe(t.trust_key);
    const input = {
      accountId: h(t.account_id),
      profile: t.profile,
      policyHash: t.policy_hash,
      untilMs: t.until_ms,
    };
    const mac = L.agentTrustMac(key, input);
    expect(L.toHex(mac)).toBe(t.mac);
    for (const c of t.invalid as V[]) {
      expect(
        L.verifyAgentTrustMac(key, mac, {
          ...input,
          profile: c.profile ?? input.profile,
          policyHash: c.policy_hash ?? input.policyHash,
          untilMs: c.until_ms ?? input.untilMs,
        }),
        c.name,
      ).toBe(false);
    }
  });
});
