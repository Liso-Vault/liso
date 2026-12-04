import { beforeAll, describe, expect, it } from "vitest";
import * as L from "../src/index.js";

beforeAll(async () => {
  await L.ready();
});

describe("account flow round trip", () => {
  it("creates and opens every slot of a new account", () => {
    const accountId = L.randomBytes(16);
    const phrase = L.generateMnemonic();
    const seed = L.mnemonicToSeed(phrase);
    const amk = L.generateKey();
    const recovery = L.createRecoverySlot({
      recoveryKek: L.deriveRecoveryKek(seed),
      amk,
      accountId,
    });
    expect(
      L.openRecoverySlot({ recoveryKek: L.deriveRecoveryKek(seed), slot: recovery, accountId }),
    ).toEqual(amk);

    const params = L.newKdfParams({ memKib: 1024, iterations: 2 });
    const pw = L.createPasswordSlot({
      password: "pw",
      amk,
      accountId,
      params,
      allowWeakForTesting: true,
    });
    expect(L.openPasswordSlot({ password: "pw", slot: pw, accountId })).toEqual(amk);

    const ks = L.generateAccountKeyset();
    const wrappedKs = L.wrapKey({
      wrappingKey: amk,
      key: L.encodeAccountKeyset(ks),
      kid: "amk",
      slotType: L.SLOT_KEYSET,
      scopeId: accountId,
    });
    const ks2 = L.decodeAccountKeyset(
      L.unwrapKey({
        wrappingKey: amk,
        wrapped: wrappedKs,
        slotType: L.SLOT_KEYSET,
        scopeId: accountId,
      }),
    );
    expect(ks2.identityPublicKey).toEqual(ks.identityPublicKey);
    expect(ks2.pqSharingPublicKey).toEqual(ks.pqSharingPublicKey);
    expect(ks2.pqIdentityPublicKey).toEqual(ks.pqIdentityPublicKey);

    const stmt: L.EnrollmentStatement = {
      accountId,
      deviceId: L.randomBytes(16),
      devicePublicKey: L.generateSigningKeyPair().publicKey,
      platform: "web",
      createdAtMs: Date.now(),
    };
    expect(
      L.verifyEnrollment(stmt, L.signEnrollment(stmt, ks.identitySecretKey), ks.identityPublicKey),
    ).toBe(true);

    const kit = L.decodeEmergencyKit(
      L.encodeEmergencyKit({ accountId, entropy: L.mnemonicToEntropy(phrase), serverUrl: "" }),
    );
    expect(kit.mnemonic).toBe(phrase);
  });

  it("cipher tool text round trip in both modes", () => {
    const amk = L.generateKey();
    const a = L.cipherToolEncryptText({ key: { amk }, text: "hi" });
    expect(L.cipherToolDecryptText({ armored: a, amk })).toBe("hi");
    const params = L.newKdfParams({ memKib: 256, iterations: 1 });
    const b = L.cipherToolEncryptText({
      key: { passphrase: "p", params },
      text: "yo",
      allowWeakForTesting: true,
    });
    expect(L.cipherToolDecryptText({ armored: b, passphrase: "p" })).toBe("yo");
    expect(L.detectFormat(b)).toBe("liso2t");
  });

  it("rejects calls with wrong argument sizes", () => {
    expect(() => L.deriveRecordKey(new Uint8Array(31))).toThrow(L.LisoCryptoError);
    expect(() => L.generateMnemonic(15 as 12)).toThrow(L.LisoCryptoError);
  });
});
