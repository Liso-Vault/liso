// Cross-language conformance: the engine's crypto path against the shared crypto-spec vectors
// and the contracts record fixtures (the same inputs the Dart SDK runs).
import { readFileSync } from "node:fs";
import { fileURLToPath } from "node:url";
import {
  AccountBundle,
  canonicalJson,
  encodeRecordPlaintext,
  type RecordPayload,
  signingBytes,
} from "@liso/contracts";
import {
  concatBytes,
  deriveRecoveryKek,
  encryptRecord,
  fromHex,
  keysetFromSecrets,
  lisoId,
  mnemonicToSeed,
  openPasswordSlot,
  openRecoverySlot,
  openSealedBoxPq,
  ready,
  toHex,
  unwrapKey,
  utf8,
  uuidFromBytes,
  uuidToBytes,
} from "@liso/crypto-ts";
import { beforeAll, describe, expect, it } from "vitest";
import {
  b64,
  buildBundle,
  decodePairingGrant,
  encodePairingGrant,
  findSlot,
  LisoSyncError,
  normalizePairingCode,
  openPersonalVaultKey,
  openSharedVaultKey,
  pairingCodeMac,
  pairingGrantContextAd,
  parsePairingQr,
  passwordSlotFromJson,
  passwordSlotToJson,
  recoverySlotToJson,
  SHARED_ENTRY_V3_BYTES,
  SHARED_ENTRY_V3_VERSION,
  sealSharedVaultKey,
  unb64,
  unwrapKeyset,
  VaultKeyring,
  wrappedKeyFromJson,
  wrappedKeyToJson,
} from "../src/index.js";

const root = fileURLToPath(new URL("../../", import.meta.url));
const load = (p: string) => JSON.parse(readFileSync(root + p, "utf8"));
const keywrap = load("crypto-spec/vectors/keywrap.json");
const recordVec = load("crypto-spec/vectors/record.json");
const sharing = load("crypto-spec/vectors/sharing.json");
const fixtures = load("contracts/fixtures/records.json");
const wire = load("crypto-spec/vectors/wire.json");

beforeAll(async () => {
  await ready();
});

describe("crypto-spec vectors through the contract JSON bundle", () => {
  it("maps every WrappedKey vector to contract JSON and back byte for byte", () => {
    for (const w of keywrap.wrap) {
      const bin = fromHex(w.wrapped);
      const json = wrappedKeyToJson(bin);
      expect(json.alg).toBe("xchacha20poly1305-ietf");
      expect(json.kid).toBe(w.kid);
      expect(toHex(wrappedKeyFromJson(json))).toBe(w.wrapped);
    }
  });

  it("opens the password slot vector after the JSON round trip", () => {
    for (const v of keywrap.password_slot) {
      const json = passwordSlotToJson(fromHex(v.slot));
      expect(json.kdf).toMatchObject({ alg: "argon2id", m_kib: v.mem_kib, t: v.iterations, p: 1 });
      const bin = passwordSlotFromJson(json);
      expect(toHex(bin)).toBe(v.slot);
      const amk = openPasswordSlot({
        password: v.password,
        slot: bin,
        accountId: fromHex(v.account_id),
      });
      expect(toHex(amk)).toBe(v.amk);
    }
  });

  it("opens the recovery slot vector from the phrase via the JSON bundle", () => {
    for (const v of keywrap.recovery_slot) {
      const kek = deriveRecoveryKek(mnemonicToSeed(v.mnemonic));
      expect(toHex(kek)).toBe(v.recovery_kek);
      const json = recoverySlotToJson(fromHex(v.slot));
      const amk = openRecoverySlot({
        recoveryKek: kek,
        slot: wrappedKeyFromJson(json.wrapped_amk),
        accountId: fromHex(v.account_id),
      });
      expect(toHex(amk)).toBe(v.amk);
    }
  });

  it("unwraps the v4 keyset vector from a contract AccountBundle", () => {
    const v = keywrap.keyset[0];
    const rec = keywrap.recovery_slot[0];
    const bundle = buildBundle({
      recoverySlot: fromHex(rec.slot),
      wrappedKeyset: fromHex(v.wrapped),
    });
    expect(AccountBundle.safeParse(bundle).success).toBe(true);
    const ks = unwrapKeyset(fromHex(v.amk), bundle, fromHex(v.account_id));
    expect(toHex(ks.identityPublicKey)).toBe(v.identity_public_key);
    expect(toHex(ks.pqSharingPublicKey)).toBe(v.pq_sharing_public_key);
    expect(toHex(ks.pqIdentityPublicKey)).toBe(v.pq_identity_public_key);
  });

  it("opens the personal vault-key vector", () => {
    const w = keywrap.wrap.find((x: { slot_type: string }) => x.slot_type === "vault-key");
    const vk = openPersonalVaultKey(
      fromHex(w.wrapping_key),
      fromHex(w.scope_id),
      b64(fromHex(w.wrapped)),
    );
    expect(toHex(vk)).toBe(w.key);
  });

  it("opens a SPEC §8.3 v3 signed invite as a shared vault key entry", () => {
    const v = sharing.invite[0];
    const ks = keysetFromSecrets(
      new Uint8Array(32).fill(1),
      fromHex(v.recipient_pq_sharing_secret_key),
      new Uint8Array(32).fill(2),
    );
    // The vector's recipient identity key belongs to another seed; rebuild the keyset view.
    const recipient = { ...ks, identityPublicKey: fromHex(v.recipient_identity_public_key) };
    const entry = b64(
      concatBytes(
        Uint8Array.of(SHARED_ENTRY_V3_VERSION),
        fromHex(v.sealed),
        fromHex(v.signature),
        fromHex(v.pq_signature),
      ),
    );
    const signer = {
      identityPublicKey: fromHex(v.inviter_identity_public_key),
      pqIdentityPublicKey: fromHex(v.inviter_pq_identity_public_key),
    };
    const vk = openSharedVaultKey(recipient, fromHex(v.vault_id), Number(v.key_epoch), entry, [
      signer,
    ]);
    expect(toHex(vk)).toBe(v.vault_key);
    expect(() =>
      openSharedVaultKey(recipient, fromHex(v.vault_id), Number(v.key_epoch) + 1, entry, [signer]),
    ).toThrow(/auth_failed/);
    // Without the hybrid signatures (wrong length) the entry is rejected as malformed.
    expect(() =>
      openSharedVaultKey(
        recipient,
        fromHex(v.vault_id),
        Number(v.key_epoch),
        b64(fromHex(v.sealed)),
        [signer],
      ),
    ).toThrow(/malformed/);
  });

  it("derives the record key of the record vectors", () => {
    for (const c of recordVec.cases) {
      const ring = new VaultKeyring(uuidFromBytes(fromHex(c.vault_id)), "personal");
      ring.setVaultKey(Number(c.key_epoch), fromHex(c.vault_key));
      expect(toHex(ring.recordKey(Number(c.key_epoch)))).toBe(c.record_key);
    }
  });
});

describe("contracts record fixtures through the engine's record path", () => {
  const c = recordVec.cases[0];
  const vaultId = uuidFromBytes(fromHex(c.vault_id));
  const ring = new VaultKeyring(vaultId, "shared");

  it("encodes every fixture to its canonical bytes, decrypts a spec-built blob of them", () => {
    ring.setVaultKey(3, fromHex(c.vault_key));
    for (const f of fixtures.records) {
      const payload = f.payload as RecordPayload;
      expect(new TextDecoder().decode(encodeRecordPlaintext(payload))).toBe(f.canonical);
      // A blob exactly as any spec implementation (e.g. Dart) builds it from the canonical bytes.
      const blob = encryptRecord({
        recordKey: ring.recordKey(3),
        vaultId: uuidToBytes(vaultId),
        recordId: uuidToBytes(f.record_id),
        recordType: f.record_type,
        keyEpoch: 3,
        rev: 11,
        plaintext: utf8(f.canonical),
        nonce: fromHex(c.nonce),
      });
      const out = ring.decrypt(b64(blob), f.record_id, f.record_type, 3, 11);
      expect(out).toEqual(payload);
      // And the engine's own encryption decrypts back to the same payload.
      const mine = ring.encrypt(payload, f.record_id, 3, 12);
      expect(ring.decrypt(mine, f.record_id, f.record_type, 3, 12)).toEqual(payload);
      // Wrong rev / type is rejected (AAD binding).
      expect(() => ring.decrypt(mine, f.record_id, f.record_type, 3, 13)).toThrow(/auth_failed/);
    }
  });
});

describe("crypto-spec wire.json (SPEC §15)", () => {
  const acc = wire.account;
  const accountId = uuidToBytes(acc.account_id);
  const ks = () =>
    keysetFromSecrets(
      fromHex(acc.identity_seed),
      fromHex(acc.pq_sharing_seed),
      fromHex(acc.pq_identity_seed),
    );

  it("maps WrappedKeys to the exact contract JSON and back", () => {
    for (const c of wire.wrapped_key) {
      const json = wrappedKeyToJson(fromHex(c.binary));
      expect(json).toEqual(c.json);
      expect(canonicalJson(json)).toBe(c.canonical);
      expect(toHex(wrappedKeyFromJson(c.json))).toBe(c.binary);
      const key = unwrapKey({
        wrappingKey: fromHex(c.wrapping_key),
        wrapped: wrappedKeyFromJson(c.json),
        slotType: c.slot_type,
        scopeId: fromHex(c.scope_id),
      });
      expect(toHex(key)).toBe(c.key);
    }
    for (const c of wire.wrapped_key_invalid) {
      expect(() => wrappedKeyFromJson(c.json), c.name).toThrow(new RegExp(c.error));
    }
  });

  it("encodes the password slot, recovery slot and bundle exactly", () => {
    expect(passwordSlotToJson(fromHex(wire.password_slot.binary))).toEqual(wire.password_slot.json);
    expect(canonicalJson(wire.password_slot.json)).toBe(wire.password_slot.canonical);
    expect(toHex(passwordSlotFromJson(wire.password_slot.json))).toBe(wire.password_slot.binary);
    expect(recoverySlotToJson(fromHex(wire.recovery_slot.binary))).toEqual(wire.recovery_slot.json);
    const bundle = buildBundle({
      recoverySlot: fromHex(wire.recovery_slot.binary),
      passwordSlot: fromHex(wire.password_slot.binary),
      wrappedKeyset: wrappedKeyFromJson(wire.bundle.json.wrapped_keyset),
    });
    expect(canonicalJson(bundle)).toBe(wire.bundle.canonical);
    expect(AccountBundle.safeParse(bundle).success).toBe(true);
    const amk = openPasswordSlot({
      password: acc.password,
      slot: passwordSlotFromJson(findSlot(bundle, "password") as never),
      accountId,
    });
    expect(toHex(amk)).toBe(acc.amk);
    const rec = openRecoverySlot({
      recoveryKek: fromHex(acc.recovery_kek),
      slot: wrappedKeyFromJson(findSlot(bundle, "recovery")?.wrapped_amk as never),
      accountId,
    });
    expect(toHex(rec)).toBe(acc.amk);
    expect(toHex(unwrapKeyset(amk, bundle, accountId).identityPublicKey)).toBe(
      acc.identity_public_key,
    );
  });

  it("opens the personal vault key entry", () => {
    const p = wire.personal_vault_key;
    const vk = openPersonalVaultKey(fromHex(acc.amk), uuidToBytes(p.vault_id), p.entry);
    expect(toHex(vk)).toBe(p.vault_key);
  });

  it("opens v3 signed shared vault key entries and rejects the negative cases", () => {
    const me = ks();
    for (const c of wire.shared_vault_key) {
      const vk = openSharedVaultKey(me, uuidToBytes(c.vault_id), c.epoch, c.entry, [
        {
          identityPublicKey: fromHex(c.signer_identity_public_key),
          pqIdentityPublicKey: fromHex(c.signer_pq_identity_public_key),
        },
      ]);
      expect(toHex(vk)).toBe(c.vault_key);
    }
    // The self-signed entry opens with the default signer (own hybrid keys).
    const self = wire.shared_vault_key[1];
    expect(toHex(openSharedVaultKey(me, uuidToBytes(self.vault_id), self.epoch, self.entry))).toBe(
      self.vault_key,
    );
    for (const c of wire.shared_vault_key_invalid) {
      expect(
        () =>
          openSharedVaultKey(me, uuidToBytes(c.vault_id), c.epoch, c.entry, [
            {
              identityPublicKey: fromHex(c.signer_identity_public_key),
              pqIdentityPublicKey: fromHex(c.signer_pq_identity_public_key),
            },
          ]),
        c.name,
      ).toThrow(new RegExp(c.error));
    }
    // What this SDK writes has the exact v3 shape (4593 bytes / 6124 chars) and opens with the signer's hybrid keys.
    const signer = keysetFromSecrets(
      new Uint8Array(32).fill(9),
      new Uint8Array(32).fill(8),
      new Uint8Array(32).fill(7),
    );
    const e = sealSharedVaultKey(
      me.pqSharingPublicKey,
      uuidToBytes(self.vault_id),
      4,
      fromHex(self.vault_key),
      {
        signer,
        recipientIdentityPublicKey: me.identityPublicKey,
      },
    );
    expect(unb64(e).length).toBe(SHARED_ENTRY_V3_BYTES);
    expect(e.length).toBe(6124);
    expect(
      toHex(
        openSharedVaultKey(me, uuidToBytes(self.vault_id), 4, e, [
          {
            identityPublicKey: signer.identityPublicKey,
            pqIdentityPublicKey: signer.pqIdentityPublicKey,
          },
        ]),
      ),
    ).toBe(self.vault_key);
    expect(() =>
      sealSharedVaultKey(
        me.pqSharingPublicKey,
        uuidToBytes(self.vault_id),
        4,
        fromHex(self.vault_key),
      ),
    ).toThrow(/invalid_argument/);
  });

  it("writes the hybrid Liso ID without dashes", () => {
    expect(
      lisoId(
        fromHex(wire.liso_id.identity_public_key),
        fromHex(wire.liso_id.pq_identity_public_key),
      ),
    ).toBe(wire.liso_id.display);
    expect(wire.liso_id.display.replaceAll("-", "")).toBe(wire.liso_id.wire);
  });

  it("matches the pairing v2 QR text, code MACs and SealPQ grant", () => {
    const p = wire.pairing;
    expect(canonicalJson(p.qr)).toBe(p.qr_text);
    expect(parsePairingQr(p.qr_text)).toEqual(p.qr);
    expect(new TextDecoder().decode(signingBytes("pairing_code", p.transcript))).toBe(
      p.mac_message,
    );
    for (const c of p.codes) {
      expect(b64(pairingCodeMac(c.code, p.transcript))).toBe(c.mac);
      expect(
        b64(
          pairingCodeMac(
            normalizePairingCode(` ${c.code.slice(0, 3)} ${c.code.slice(3)}\n`),
            p.transcript,
          ),
        ),
      ).toBe(c.mac);
    }
    const me = ks();
    const plaintext = encodePairingGrant({
      pairingId: p.qr.pairing_id,
      accountId: acc.account_id,
      amk: fromHex(acc.amk),
      keyset: me,
      account: p.grant.json.account,
    });
    expect(new TextDecoder().decode(plaintext)).toBe(p.grant.plaintext);
    const opened = openSealedBoxPq(
      unb64(p.grant.sealed),
      fromHex(p.eph_public_key),
      fromHex(p.eph_secret_key),
      pairingGrantContextAd(p.qr.pairing_id),
    );
    const g = decodePairingGrant(opened, p.qr.pairing_id);
    expect(g.pairingId).toBe(p.qr.pairing_id);
    expect(g.accountId).toBe(acc.account_id);
    expect(toHex(g.amk)).toBe(acc.amk);
    expect(toHex(g.keyset.identityPublicKey)).toBe(acc.identity_public_key);
    expect(toHex(g.keyset.pqIdentityPublicKey)).toBe(acc.pq_identity_public_key);
    expect(g.account).toEqual(p.grant.json.account);
    for (const c of p.grant_invalid) {
      expect(() => decodePairingGrant(utf8(c.plaintext), p.qr.pairing_id), c.name).toThrow(
        LisoSyncError,
      );
    }
  });
});
