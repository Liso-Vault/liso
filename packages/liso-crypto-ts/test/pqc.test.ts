import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { ml_dsa65 } from "@noble/post-quantum/ml-dsa.js";
import { beforeAll, describe, expect, it } from "vitest";
import {
  ARGON2_CLIENT_MAX_ITERATIONS,
  ARGON2_CLIENT_MAX_MEM_KIB,
  ARMORED_SIGNATURE_BEGIN,
  ARMORED_SIGNATURE_END,
  ARMORED_SIGNED_MESSAGE_HEADER,
  assertClientKdfParams,
  assertWriterKdfParams,
  CIPHER_FILE_MAGIC,
  CIPHER_MODE_PASSPHRASE,
  CIPHER_TEXT_PREFIX,
  CIPHER_VERSION,
  cipherToolDecryptFile,
  cipherToolDecryptText,
  cipherToolEncryptFile,
  cipherToolEncryptText,
  concatBytes,
  createPasswordSlot,
  createVaultInviteV3,
  decodeAccountKeyset,
  decryptExport,
  derivePqRecoveryAuthKeyPair,
  encodeAccountKeyset,
  encodeExportHeader,
  encodeKdfParams,
  encryptExport,
  fromHex,
  generateAccountKeyset,
  generateKey,
  generateMldsa65KeyPair,
  generateXWingKeyPair,
  hybridSign,
  hybridVerify,
  KEYSET_LENGTH,
  KEYSET_VERSION,
  LisoCryptoError,
  lisoId,
  MLDSA65_PUBLIC_KEY_BYTES,
  MLDSA65_SECRET_KEY_BYTES,
  MLDSA65_SEED_BYTES,
  MLDSA65_SIGNATURE_BYTES,
  mldsa65KeyPairFromSeed,
  mldsa65Sign,
  mldsa65Verify,
  newKdfParams,
  openPasswordSlot,
  openSealedBoxPq,
  openVaultInviteV3,
  PASSWORD_SLOT_VERSION,
  randomBytes,
  ready,
  SEAL_PQ_OVERHEAD,
  safetyNumberV2,
  sealBoxPq,
  sha256,
  signArmoredTextV2,
  toBase64Url,
  toHex,
  verifyArmoredText,
  wipeAccountKeyset,
  XWING_PUBLIC_KEY_BYTES,
  XWING_SECRET_KEY_BYTES,
  xwingKeyPairFromSeed,
} from "../src/index.js";

const vectorsDir = join(
  dirname(fileURLToPath(import.meta.url)),
  "..",
  "..",
  "crypto-spec",
  "vectors",
);

function expectErrorCode(fn: () => unknown, code: string): void {
  let caught: unknown;
  try {
    fn();
  } catch (e) {
    caught = e;
  }
  expect(caught, `expected LisoCryptoError(${code})`).toBeInstanceOf(LisoCryptoError);
  expect((caught as LisoCryptoError).code).toBe(code);
}

describe("Post-Quantum Crypto (X-Wing KEM + ML-DSA-65)", () => {
  beforeAll(async () => {
    await ready();
  });

  it("derives deterministic X-Wing keypairs and round-trips SealPQ with context AAD", () => {
    const seed = new Uint8Array(32).fill(0x11);
    const kp1 = xwingKeyPairFromSeed(seed);
    const kp2 = xwingKeyPairFromSeed(seed);
    expect(kp1.publicKey.length).toBe(XWING_PUBLIC_KEY_BYTES);
    expect(kp1.secretKey.length).toBe(XWING_SECRET_KEY_BYTES);
    expect(kp1.publicKey).toEqual(kp2.publicKey);
    expect(kp1.secretKey).toEqual(kp2.secretKey);

    const msg = new TextEncoder().encode("quantum-resistant secret");
    const ad = new TextEncoder().encode("ctx-1");
    const sealed = sealBoxPq(msg, kp1.publicKey, ad);
    expect(sealed.length).toBe(SEAL_PQ_OVERHEAD + msg.length);
    expect(openSealedBoxPq(sealed, kp1.publicKey, kp1.secretKey, ad)).toEqual(msg);

    expectErrorCode(
      () =>
        openSealedBoxPq(sealed, kp1.publicKey, kp1.secretKey, new TextEncoder().encode("wrong")),
      "auth_failed",
    );

    const tampered = sealed.slice();
    tampered[20] = (tampered[20] as number) ^ 1;
    expectErrorCode(
      () => openSealedBoxPq(tampered, kp1.publicKey, kp1.secretKey, ad),
      "auth_failed",
    );

    const badVer = sealed.slice();
    badVer[0] = 0x03;
    expectErrorCode(() => openSealedBoxPq(badVer, kp1.publicKey, kp1.secretKey, ad), "unsupported");

    const other = generateXWingKeyPair();
    expectErrorCode(
      () => openSealedBoxPq(sealed, other.publicKey, other.secretKey, ad),
      "auth_failed",
    );
  });

  it("produces exact FIPS 204 ML-DSA-65 key and signature sizes", () => {
    const seed = new Uint8Array(MLDSA65_SEED_BYTES).fill(0x42);
    const kp1 = mldsa65KeyPairFromSeed(seed);
    const kp2 = mldsa65KeyPairFromSeed(seed);
    expect(kp1.publicKey.length).toBe(MLDSA65_PUBLIC_KEY_BYTES);
    expect(kp1.secretKey.length).toBe(MLDSA65_SECRET_KEY_BYTES);
    expect(kp1.publicKey).toEqual(kp2.publicKey);

    const msg = new TextEncoder().encode("liso post-quantum");
    const det1 = mldsa65Sign(msg, kp1.secretKey, { deterministic: true });
    const det2 = mldsa65Sign(msg, kp1.secretKey, { deterministic: true });
    expect(det1.length).toBe(MLDSA65_SIGNATURE_BYTES);
    expect(det1).toEqual(det2);
    expect(mldsa65Verify(det1, msg, kp1.publicKey)).toBe(true);

    const h1 = mldsa65Sign(msg, kp1.secretKey);
    const h2 = mldsa65Sign(msg, kp1.secretKey);
    expect(h1).not.toEqual(h2);
    expect(mldsa65Verify(h1, msg, kp1.publicKey)).toBe(true);
    expect(mldsa65Verify(h2, msg, kp1.publicKey)).toBe(true);

    const flipped = h1.slice();
    flipped[0] = (flipped[0] as number) ^ 1;
    expect(mldsa65Verify(flipped, msg, kp1.publicKey)).toBe(false);
  });

  it("hybridVerify requires BOTH Ed25519 and ML-DSA-65 signatures", () => {
    const ks = generateAccountKeyset();
    const msg = new TextEncoder().encode("hybrid-statement");
    const sig = hybridSign(msg, ks.identitySecretKey, ks.pqIdentitySecretKey);
    expect(hybridVerify(sig, msg, ks.identityPublicKey, ks.pqIdentityPublicKey)).toBe(true);

    const badEd = { ...sig, ed25519: sig.ed25519.slice() };
    badEd.ed25519[0] = (badEd.ed25519[0] as number) ^ 0xff;
    expect(hybridVerify(badEd, msg, ks.identityPublicKey, ks.pqIdentityPublicKey)).toBe(false);

    const badPq = { ...sig, mldsa65: sig.mldsa65.slice() };
    badPq.mldsa65[100] = (badPq.mldsa65[100] as number) ^ 0xff;
    expect(hybridVerify(badPq, msg, ks.identityPublicKey, ks.pqIdentityPublicKey)).toBe(false);
  });

  it("encodes/decodes AccountKeyset v4 (97B) and rejects legacy v1/v2/v3", () => {
    const ks = generateAccountKeyset();
    const enc = encodeAccountKeyset(ks);
    expect(enc.length).toBe(KEYSET_LENGTH);
    expect(enc[0]).toBe(KEYSET_VERSION);

    const dec = decodeAccountKeyset(enc);
    expect(dec.identityPublicKey).toEqual(ks.identityPublicKey);
    expect(dec.pqSharingPublicKey).toEqual(ks.pqSharingPublicKey);
    expect(dec.pqIdentityPublicKey).toEqual(ks.pqIdentityPublicKey);
    expect(encodeAccountKeyset(dec)).toEqual(enc);

    wipeAccountKeyset(ks);
    expect(ks.identitySeed.every((b) => b === 0)).toBe(true);
    expect(ks.pqSharingSeed.every((b) => b === 0)).toBe(true);
    expect(ks.pqIdentitySeed.every((b) => b === 0)).toBe(true);
    // Decoded copy is independent.
    expect(dec.identitySeed.some((b) => b !== 0)).toBe(true);

    for (const legacyVersion of [0x01, 0x02, 0x03, 0x05]) {
      const bad = enc.slice();
      bad[0] = legacyVersion;
      expectErrorCode(() => decodeAccountKeyset(bad), "unsupported");
    }
    expectErrorCode(() => decodeAccountKeyset(enc.subarray(0, 96)), "malformed");
    expectErrorCode(() => decodeAccountKeyset(new Uint8Array(0)), "malformed");
  });

  it("reports a malformed ML-DSA-65 secret key and mismatched armored keys as invalid_argument", () => {
    const badSk = new Uint8Array(MLDSA65_SECRET_KEY_BYTES).fill(0xff);
    expectErrorCode(() => mldsa65Sign(new Uint8Array(1), badSk), "invalid_argument");

    const a = generateAccountKeyset();
    const b = generateAccountKeyset();
    expectErrorCode(
      () =>
        signArmoredTextV2("hi", a.identitySecretKey, a.pqIdentitySecretKey, {
          signer: "x",
          pqPublicKey: b.pqIdentityPublicKey,
        }),
      "invalid_argument",
    );
    expectErrorCode(
      () =>
        signArmoredTextV2("hi", a.identitySecretKey, a.pqIdentitySecretKey, {
          signer: "x",
          publicKey: b.identityPublicKey,
          pqPublicKey: a.pqIdentityPublicKey,
        }),
      "invalid_argument",
    );
  });

  it("derives deterministic PQ recovery auth keypair from BIP-39 seed", () => {
    const seed = new Uint8Array(64).fill(0xab);
    const kp1 = derivePqRecoveryAuthKeyPair(seed);
    const kp2 = derivePqRecoveryAuthKeyPair(seed);
    expect(kp1.publicKey).toEqual(kp2.publicKey);
    expect(kp1.publicKey.length).toBe(MLDSA65_PUBLIC_KEY_BYTES);
  });

  it("round-trips Invite v3 (1219B + 64B + 3309B) and rejects tampered signatures", () => {
    const alice = generateAccountKeyset();
    const bob = generateAccountKeyset();
    const vaultId = randomBytes(16);
    const vaultKey = randomBytes(32);

    const inv3 = createVaultInviteV3({
      vaultId,
      keyEpoch: 3,
      vaultKey,
      inviterIdentityPublicKey: alice.identityPublicKey,
      inviterIdentitySecretKey: alice.identitySecretKey,
      inviterPqIdentityPublicKey: alice.pqIdentityPublicKey,
      inviterPqIdentitySecretKey: alice.pqIdentitySecretKey,
      recipientIdentityPublicKey: bob.identityPublicKey,
      recipientPqSharingPublicKey: bob.pqSharingPublicKey,
    });
    expect(inv3.sealed.length).toBe(1219);
    expect(inv3.signature.length).toBe(64);
    expect(inv3.pqSignature.length).toBe(3309);
    expect(
      openVaultInviteV3({
        vaultId,
        keyEpoch: 3,
        inviterIdentityPublicKey: alice.identityPublicKey,
        inviterPqIdentityPublicKey: alice.pqIdentityPublicKey,
        recipientIdentityPublicKey: bob.identityPublicKey,
        recipientPqSharingPublicKey: bob.pqSharingPublicKey,
        recipientPqSharingSecretKey: bob.pqSharingSecretKey,
        sealed: inv3.sealed,
        signature: inv3.signature,
        pqSignature: inv3.pqSignature,
      }),
    ).toEqual(vaultKey);

    const badEd = inv3.signature.slice();
    badEd[0] = (badEd[0] as number) ^ 1;
    expectErrorCode(
      () =>
        openVaultInviteV3({
          vaultId,
          keyEpoch: 3,
          inviterIdentityPublicKey: alice.identityPublicKey,
          inviterPqIdentityPublicKey: alice.pqIdentityPublicKey,
          recipientIdentityPublicKey: bob.identityPublicKey,
          recipientPqSharingPublicKey: bob.pqSharingPublicKey,
          recipientPqSharingSecretKey: bob.pqSharingSecretKey,
          sealed: inv3.sealed,
          signature: badEd,
          pqSignature: inv3.pqSignature,
        }),
      "auth_failed",
    );

    const badPq = inv3.pqSignature.slice();
    badPq[0] = (badPq[0] as number) ^ 1;
    expectErrorCode(
      () =>
        openVaultInviteV3({
          vaultId,
          keyEpoch: 3,
          inviterIdentityPublicKey: alice.identityPublicKey,
          inviterPqIdentityPublicKey: alice.pqIdentityPublicKey,
          recipientIdentityPublicKey: bob.identityPublicKey,
          recipientPqSharingPublicKey: bob.pqSharingPublicKey,
          recipientPqSharingSecretKey: bob.pqSharingSecretKey,
          sealed: inv3.sealed,
          signature: inv3.signature,
          pqSignature: badPq,
        }),
      "auth_failed",
    );
  });

  it("computes symmetric Safety Number v2, hybrid Liso ID, and Armored Signed Message v2", () => {
    const a = generateAccountKeyset();
    const b = generateAccountKeyset();
    const s1 = safetyNumberV2(
      a.identityPublicKey,
      a.pqIdentityPublicKey,
      b.identityPublicKey,
      b.pqIdentityPublicKey,
    );
    const s2 = safetyNumberV2(
      b.identityPublicKey,
      b.pqIdentityPublicKey,
      a.identityPublicKey,
      a.pqIdentityPublicKey,
    );
    expect(s1).toBe(s2);
    expect(s1).toMatch(/^(\d{5} ){7}\d{5}$/);
    const otherPq = generateMldsa65KeyPair();
    expect(
      safetyNumberV2(
        a.identityPublicKey,
        otherPq.publicKey,
        b.identityPublicKey,
        b.pqIdentityPublicKey,
      ),
    ).not.toBe(s1);

    const idA = lisoId(a.identityPublicKey, a.pqIdentityPublicKey);
    expect(idA).toMatch(/^[A-Z2-7]{4}-[A-Z2-7]{4}-[A-Z2-7]{4}-[A-Z2-7]{4}$/);
    expect(lisoId(a.identityPublicKey, otherPq.publicKey)).not.toBe(idA);

    const v2 = signArmoredTextV2(
      "hello quantum world",
      a.identitySecretKey,
      a.pqIdentitySecretKey,
      {
        signer: idA,
        publicKey: a.identityPublicKey,
        pqPublicKey: a.pqIdentityPublicKey,
      },
    );
    const res = verifyArmoredText(v2, {
      expectedPublicKey: a.identityPublicKey,
      expectedPqPublicKey: a.pqIdentityPublicKey,
    });
    expect(res.quantumSafe).toBe(true);
    expect(res.message).toBe("hello quantum world");

    // Legacy v1 armored blocks are rejected as unsupported.
    const legacyV1 = [
      ARMORED_SIGNED_MESSAGE_HEADER,
      "hello classical",
      ARMORED_SIGNATURE_BEGIN,
      JSON.stringify({
        v: 1,
        alg: "ed25519",
        signer: idA,
        pubkey: toBase64Url(a.identityPublicKey),
        sig: toBase64Url(new Uint8Array(64)),
      }),
      ARMORED_SIGNATURE_END,
      "",
    ].join("\n");
    expectErrorCode(() => verifyArmoredText(legacyV1), "unsupported");
  });
});

describe("NIST ACVP FIPS 204 ML-DSA-65 KAT vectors", () => {
  // biome-ignore lint/suspicious/noExplicitAny: vector file is untyped JSON
  const acvp: any = JSON.parse(readFileSync(join(vectorsDir, "nist-acvp-mldsa65.json"), "utf8"));

  beforeAll(async () => {
    await ready();
  });

  it.each(
    acvp.keygen as Array<{ tcId: number; seed: string; pk_sha256: string; sk_sha256: string }>,
  )("keyGen tcId=$tcId", (c) => {
    const seed = fromHex(c.seed);
    const kp = mldsa65KeyPairFromSeed(seed);
    expect(toHex(sha256(kp.publicKey))).toBe(c.pk_sha256);
    expect(toHex(sha256(kp.secretKey))).toBe(c.sk_sha256);

    const nobleKp = ml_dsa65.keygen(seed);
    expect(nobleKp.publicKey).toEqual(kp.publicKey);
    expect(nobleKp.secretKey).toEqual(kp.secretKey);
  });

  it.each(
    acvp.siggen as Array<{
      tcId: number;
      sk: string;
      message: string;
      context: string;
      signature_sha256: string;
    }>,
  )("sigGen tcId=$tcId", (c) => {
    const sk = fromHex(c.sk);
    const msg = fromHex(c.message);
    const context = fromHex(c.context);
    const sig = ml_dsa65.sign(msg, sk, { context, extraEntropy: false });
    expect(toHex(sha256(sig))).toBe(c.signature_sha256);

    if (context.length === 0) {
      const lisoSig = mldsa65Sign(msg, sk, { deterministic: true });
      expect(toHex(sha256(lisoSig))).toBe(c.signature_sha256);
    }
  });

  it.each(
    acvp.sigver as Array<{
      tcId: number;
      pk: string;
      message: string;
      context: string;
      signature: string;
      testPassed: boolean;
    }>,
  )("sigVer tcId=$tcId (expected=$testPassed)", (c) => {
    const pk = fromHex(c.pk);
    const msg = fromHex(c.message);
    const context = fromHex(c.context);
    const sig = fromHex(c.signature);
    expect(ml_dsa65.verify(sig, msg, pk, { context })).toBe(c.testPassed);

    if (context.length === 0) {
      expect(mldsa65Verify(sig, msg, pk)).toBe(c.testPassed);
    }
  });
});

describe("Argon2id KDF enforcement (Audit C4a & C4c)", () => {
  beforeAll(async () => {
    await ready();
  });

  it("enforces writer floor (Audit C4a) on password slot, export, and cipher tool", () => {
    expect(() => assertWriterKdfParams(newKdfParams())).not.toThrow();

    const weakMem = newKdfParams({ memKib: 8192, iterations: 3 });
    const weakIter = newKdfParams({ memKib: 65536, iterations: 1 });
    expectErrorCode(() => assertWriterKdfParams(weakMem), "invalid_argument");
    expectErrorCode(() => assertWriterKdfParams(weakIter), "invalid_argument");

    const amk = generateKey();
    const accountId = randomBytes(16);
    const exportId = randomBytes(16);
    const fileId = randomBytes(16);

    for (const weak of [weakMem, weakIter]) {
      expectErrorCode(
        () => createPasswordSlot({ password: "pw", amk, accountId, params: weak }),
        "invalid_argument",
      );
      expectErrorCode(
        () =>
          encryptExport({
            passphrase: "pw",
            params: weak,
            exportId,
            plaintext: new Uint8Array([1, 2, 3]),
          }),
        "invalid_argument",
      );
      expectErrorCode(
        () => cipherToolEncryptText({ key: { passphrase: "pw", params: weak }, text: "hi" }),
        "invalid_argument",
      );
      expectErrorCode(
        () =>
          cipherToolEncryptFile({
            key: { passphrase: "pw", params: weak },
            fileId,
            plaintext: new Uint8Array([1, 2, 3]),
          }),
        "invalid_argument",
      );
    }

    // Escape hatch `allowWeakForTesting: true` succeeds on all four writers.
    const tiny = newKdfParams({ memKib: 256, iterations: 1 });
    const slot = createPasswordSlot({
      password: "pw",
      amk,
      accountId,
      params: tiny,
      allowWeakForTesting: true,
    });
    expect(openPasswordSlot({ password: "pw", slot, accountId })).toEqual(amk);

    const exp = encryptExport({
      passphrase: "pw",
      params: tiny,
      exportId,
      plaintext: new Uint8Array([1, 2, 3]),
      allowWeakForTesting: true,
    });
    expect(decryptExport({ passphrase: "pw", data: exp }).plaintext).toEqual(
      new Uint8Array([1, 2, 3]),
    );

    const ctText = cipherToolEncryptText({
      key: { passphrase: "pw", params: tiny },
      text: "hi",
      allowWeakForTesting: true,
    });
    expect(cipherToolDecryptText({ armored: ctText, passphrase: "pw" })).toBe("hi");

    const ctFile = cipherToolEncryptFile({
      key: { passphrase: "pw", params: tiny },
      fileId,
      plaintext: new Uint8Array([1, 2, 3]),
      allowWeakForTesting: true,
    });
    expect(cipherToolDecryptFile({ data: ctFile, passphrase: "pw" }).plaintext).toEqual(
      new Uint8Array([1, 2, 3]),
    );
  });

  it("enforces client DoS cap (Audit C4c: memKib <= 262144, iterations <= 6) on readers", () => {
    const highMem = newKdfParams({ memKib: ARGON2_CLIENT_MAX_MEM_KIB + 1, iterations: 2 });
    const highIter = newKdfParams({ memKib: 65536, iterations: ARGON2_CLIENT_MAX_ITERATIONS + 1 });
    const atCap = newKdfParams({
      memKib: ARGON2_CLIENT_MAX_MEM_KIB,
      iterations: ARGON2_CLIENT_MAX_ITERATIONS,
    });
    expect(() => assertClientKdfParams(atCap)).not.toThrow();
    expectErrorCode(() => assertClientKdfParams(highMem), "unsupported");
    expectErrorCode(() => assertClientKdfParams(highIter), "unsupported");

    const accountId = randomBytes(16);
    const exportId = randomBytes(16);
    const dummyBody = new Uint8Array(64);

    for (const badParams of [highMem, highIter]) {
      const encodedKdf = encodeKdfParams(badParams);

      // 1. openPasswordSlot
      const fakeSlot = concatBytes(Uint8Array.of(PASSWORD_SLOT_VERSION), encodedKdf, dummyBody);
      expectErrorCode(
        () => openPasswordSlot({ password: "pw", slot: fakeSlot, accountId }),
        "unsupported",
      );

      // 2. decryptExport
      const fakeExport = concatBytes(encodeExportHeader(badParams, exportId), dummyBody);
      expectErrorCode(() => decryptExport({ passphrase: "pw", data: fakeExport }), "unsupported");

      // 3. cipherToolDecryptText
      const fakeTextBody = concatBytes(
        Uint8Array.of(CIPHER_VERSION, CIPHER_MODE_PASSPHRASE),
        encodedKdf,
        dummyBody,
      );
      const fakeArmored = CIPHER_TEXT_PREFIX + toBase64Url(fakeTextBody);
      expectErrorCode(
        () => cipherToolDecryptText({ armored: fakeArmored, passphrase: "pw" }),
        "unsupported",
      );

      // 4. cipherToolDecryptFile
      const fakeFile = concatBytes(
        CIPHER_FILE_MAGIC,
        Uint8Array.of(0x00, CIPHER_VERSION, CIPHER_MODE_PASSPHRASE),
        encodedKdf,
        dummyBody,
      );
      expectErrorCode(
        () => cipherToolDecryptFile({ data: fakeFile, passphrase: "pw" }),
        "unsupported",
      );
    }
  });
});
