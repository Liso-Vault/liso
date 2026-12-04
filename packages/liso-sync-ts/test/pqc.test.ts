// Unit tests for PQC 2.1 SDK requirements: DeviceSeed v2, leftover 2.0 data handling,
// KDF caps (Audit C4c), identity directory key-binding & pinning, signed messages v2,
// safetyNumberV2, and secret wiping on lock/dispose.
import {
  ARGON2_CLIENT_MAX_ITERATIONS,
  ARGON2_CLIENT_MAX_MEM_KIB,
  concatBytes,
  createPasswordSlot,
  createRecoverySlot,
  generateAccountKeyset,
  generateKey,
  LisoCryptoError,
  newKdfParams,
  randomBytes,
  ready,
  SLOT_KEYSET,
  uuidToBytes,
  wrapKey,
} from "@liso/crypto-ts";
import { beforeAll, describe, expect, it } from "vitest";
import {
  type AccountState,
  b64,
  buildBundle,
  DEVICE_SEED_LENGTH,
  DEVICE_SEED_VERSION,
  decodeDeviceSeed,
  deviceKeyPairFromSeed,
  encodeDeviceSeed,
  generateDeviceKeyPair,
  LisoSyncError,
  LisoVault,
  lisoId,
  MemoryStorage,
  safetyNumberV2,
  signAccountKeyBinding,
  signArmoredTextV2,
  unb64,
  verifyAccountKeyBinding,
  verifyArmoredText,
  wipeDeviceKeyPair,
  wrapKeyset,
} from "../src/index.js";

beforeAll(async () => {
  await ready();
});

const ACC = "0193a5c0-0000-7abc-8def-000000000aaa";
const ACC2 = "0193a5c0-0000-7abc-8def-000000000bbb";
const DEV = "0193a5c0-0000-7abc-8def-000000000ddd";

function makeAccountState(opts?: {
  kdf?: { memKib: number; iterations: number };
  legacyKeysetVersion?: number;
}) {
  const ks = generateAccountKeyset();
  const amk = generateKey();
  const accBytes = uuidToBytes(ACC);
  const dev = generateDeviceKeyPair();
  const binding = signAccountKeyBinding(ACC, ks);
  const id = lisoId(ks.identityPublicKey, ks.pqIdentityPublicKey).replaceAll("-", "");

  const wrappedKeyset =
    opts?.legacyKeysetVersion !== undefined
      ? wrapKey({
          wrappingKey: amk,
          key: concatBytes(Uint8Array.of(opts.legacyKeysetVersion), randomBytes(64)),
          kid: "amk",
          slotType: SLOT_KEYSET,
          scopeId: accBytes,
        })
      : wrapKeyset(amk, ks, accBytes);

  const kdf = newKdfParams(opts?.kdf ?? { memKib: 8192, iterations: 1 });
  const bundle = buildBundle({
    recoverySlot: createRecoverySlot({ recoveryKek: randomBytes(32), amk, accountId: accBytes }),
    passwordSlot: createPasswordSlot({
      password: "secret-password",
      amk,
      accountId: accBytes,
      params: kdf,
      allowWeakForTesting: true,
    }),
    wrappedKeyset,
  });

  const state: AccountState = {
    v: 2,
    server_url: "https://sync.test",
    account_id: ACC,
    device_id: DEV,
    device_seed: b64(dev.seed),
    device_public_key: b64(dev.publicKey),
    pq_device_public_key: b64(dev.pqPublicKey),
    platform: "extension",
    liso_id: id,
    identity_pubkey: b64(ks.identityPublicKey),
    pq_sharing_pubkey: b64(ks.pqSharingPublicKey),
    pq_identity_pubkey: b64(ks.pqIdentityPublicKey),
    recovery_auth_pubkey: b64(ks.identityPublicKey),
    pq_recovery_auth_pubkey: b64(ks.pqIdentityPublicKey),
    ...binding,
    bundle,
    bundle_version: 1,
  };
  return { state, ks, amk, dev };
}

describe("DeviceSeed v2", () => {
  it("encodes, decodes, generates deterministically and wipes secrets", () => {
    const edSeed = new Uint8Array(32).fill(0x11);
    const pqSeed = new Uint8Array(32).fill(0x22);
    const raw = encodeDeviceSeed(edSeed, pqSeed);
    expect(raw.length).toBe(DEVICE_SEED_LENGTH);
    expect(raw[0]).toBe(DEVICE_SEED_VERSION);

    const decoded = decodeDeviceSeed(raw);
    expect(decoded.edSeed).toEqual(edSeed);
    expect(decoded.pqSeed).toEqual(pqSeed);

    const kp1 = deviceKeyPairFromSeed(raw);
    const kp2 = deviceKeyPairFromSeed(raw);
    expect(kp1.publicKey).toEqual(kp2.publicKey);
    expect(kp1.pqPublicKey).toEqual(kp2.pqPublicKey);

    wipeDeviceKeyPair(kp1);
    expect(kp1.seed.every((b) => b === 0)).toBe(true);
    expect(kp1.secretKey.every((b) => b === 0)).toBe(true);
    expect(kp1.pqSecretKey.every((b) => b === 0)).toBe(true);
  });

  it("rejects 32-byte v1 device seed and wrong version as unsupported, wrong length as malformed", () => {
    expect(() => decodeDeviceSeed(new Uint8Array(32).fill(1))).toThrow(LisoCryptoError);
    try {
      decodeDeviceSeed(new Uint8Array(32).fill(1));
    } catch (err) {
      expect((err as LisoCryptoError).code).toBe("unsupported");
    }
    const badVer = new Uint8Array(65);
    badVer[0] = 0x01;
    expect(() => decodeDeviceSeed(badVer)).toThrow(/unsupported/);
    const badLen = new Uint8Array(50);
    badLen[0] = 0x02;
    expect(() => decodeDeviceSeed(badLen)).toThrow(/malformed/);
  });
});

describe("leftover 2.0 data handling", () => {
  it("clears storage and throws legacy_data_cleared on v1 AccountState in open()", async () => {
    const storage = new MemoryStorage();
    await storage.setMeta("account", {
      v: 1,
      server_url: "https://sync.test",
      account_id: ACC,
      device_id: DEV,
      device_secret_key: b64(new Uint8Array(64).fill(1)),
      device_public_key: b64(new Uint8Array(32).fill(2)),
      platform: "extension",
      liso_id: "AAAAAAAAAAAAAAAA",
      identity_pubkey: b64(new Uint8Array(32).fill(3)),
      sharing_pubkey: b64(new Uint8Array(32).fill(4)),
      recovery_auth_pubkey: b64(new Uint8Array(32).fill(5)),
      bundle: { format: 1, slots: [], wrapped_keyset: {} },
      bundle_version: 1,
    });
    await expect(LisoVault.open({ storage })).rejects.toMatchObject({
      code: "legacy_data_cleared",
    });
    expect(await storage.getMeta("account")).toBeUndefined();
  });

  it("clears storage and throws legacy_data_cleared on a 32-byte v1 device seed in open()", async () => {
    const storage = new MemoryStorage();
    const { state } = makeAccountState();
    await storage.setMeta("account", {
      ...state,
      device_seed: b64(new Uint8Array(32).fill(7)),
    });
    await expect(LisoVault.open({ storage })).rejects.toMatchObject({
      code: "legacy_data_cleared",
    });
    expect(await storage.getMeta("account")).toBeUndefined();
  });

  it("clears storage and throws legacy_data_cleared if wrapped_keyset decodes as unsupported (v1/v2/v3)", async () => {
    const storage = new MemoryStorage();
    const { state } = makeAccountState({ legacyKeysetVersion: 0x01 });
    await storage.setMeta("account", state);
    const v = await LisoVault.open({ storage });
    await expect(v.unlock("secret-password")).rejects.toMatchObject({
      code: "legacy_data_cleared",
    });
    expect(v.isEnrolled).toBe(false);
    expect(await storage.getMeta("account")).toBeUndefined();
  });
});

describe("KDF bounds and client caps (Audit C4a / C4c)", () => {
  it("rejects password slots exceeding client memory or iteration caps as unsupported", async () => {
    const storageMem = new MemoryStorage();
    const { state: sMem } = makeAccountState({
      kdf: { memKib: ARGON2_CLIENT_MAX_MEM_KIB + 1024, iterations: 2 },
    });
    await storageMem.setMeta("account", sMem);
    const vMem = await LisoVault.open({ storage: storageMem });
    await expect(vMem.unlock("secret-password")).rejects.toMatchObject({
      code: "unsupported",
    });

    const storageIter = new MemoryStorage();
    const { state: sIter } = makeAccountState({
      kdf: { memKib: 65536, iterations: ARGON2_CLIENT_MAX_ITERATIONS + 1 },
    });
    await storageIter.setMeta("account", sIter);
    const vIter = await LisoVault.open({ storage: storageIter });
    await expect(vIter.unlock("secret-password")).rejects.toMatchObject({
      code: "unsupported",
    });
  });

  it("enforces writer KDF floor (>= 65536 KiB, t >= 2) when allowWeakForTesting is not set", async () => {
    const v = await LisoVault.open({
      storage: new MemoryStorage(),
      serverUrl: "https://sync.test",
      kdf: { memKib: 8192, iterations: 1 },
      fetch: async () => new Response("{}", { status: 200 }),
    });
    await expect(v.createAccount({ password: "pw" })).rejects.toMatchObject({
      code: "invalid_argument",
    });
  });
});

describe("Identity directory key-binding verification & pinning", () => {
  function lookupPayload(accountId: string, ks = generateAccountKeyset()) {
    const binding = signAccountKeyBinding(accountId, ks);
    return {
      ks,
      body: {
        account_id: accountId,
        liso_id: lisoId(ks.identityPublicKey, ks.pqIdentityPublicKey).replaceAll("-", ""),
        identity_pubkey: b64(ks.identityPublicKey),
        pq_sharing_pubkey: b64(ks.pqSharingPublicKey),
        pq_identity_pubkey: b64(ks.pqIdentityPublicKey),
        ...binding,
      },
    };
  }

  it("verifies both key_binding_sig and pq_key_binding_sig and rejects tampering", () => {
    const { body } = lookupPayload(ACC2);
    expect(() => verifyAccountKeyBinding(body)).not.toThrow();

    const badEd = { ...body, key_binding_sig: b64(new Uint8Array(64).fill(1)) };
    expect(() => verifyAccountKeyBinding(badEd)).toThrow(/auth_failed/);

    const badPq = { ...body, pq_key_binding_sig: b64(new Uint8Array(3309).fill(1)) };
    expect(() => verifyAccountKeyBinding(badPq)).toThrow(/auth_failed/);

    const badLisoId = { ...body, liso_id: "AAAAAAAAAAAAAAAA" };
    expect(() => verifyAccountKeyBinding(badLisoId)).toThrow(/auth_failed/);
  });

  it("pins both identity keys + pq_sharing_pubkey and refuses if the server swaps a pinned key", async () => {
    const peer1 = lookupPayload(ACC2);
    const peerSwapped = lookupPayload(ACC2);
    let current = peer1.body;

    const { state } = makeAccountState();
    const storage = new MemoryStorage();
    await storage.setMeta("account", state);

    const fetch = async (url: string) => {
      const p = new URL(url).pathname;
      if (p === "/v1/auth/challenge") {
        return new Response(
          JSON.stringify({ challenge: b64(new Uint8Array(64).fill(3)), expires_at: 9e15 }),
          { status: 200, headers: { "Content-Type": "application/json" } },
        );
      }
      if (p === "/v1/auth/session") {
        return new Response(
          JSON.stringify({
            access_token: "t".repeat(24),
            token_type: "Bearer",
            expires_at: 9e15,
            account_id: ACC,
            device_id: DEV,
          }),
          { status: 200, headers: { "Content-Type": "application/json" } },
        );
      }
      if (p === "/v1/accounts/lookup") {
        return new Response(JSON.stringify(current), {
          status: 200,
          headers: { "Content-Type": "application/json" },
        });
      }
      return new Response("{}", { status: 404 });
    };

    const v = await LisoVault.open({ storage, fetch });
    const pinned = await v.lookupIdentity({ account_id: ACC2 });
    expect(pinned.identity_pubkey).toBe(peer1.body.identity_pubkey);
    expect(pinned.pq_identity_pubkey).toBe(peer1.body.pq_identity_pubkey);
    expect(pinned.pq_sharing_pubkey).toBe(peer1.body.pq_sharing_pubkey);

    // Same keys again: succeeds.
    expect(await v.lookupIdentity({ account_id: ACC2 })).toEqual(pinned);

    // Server swaps keys to a different (even validly self-bound!) keyset: MUST refuse!
    current = peerSwapped.body;
    await expect(v.lookupIdentity({ account_id: ACC2 })).rejects.toMatchObject({
      code: "auth_failed",
    });

    // A typed Liso ID (dashes, spaces, lowercase) is sent in its wire form (SPEC §15.6).
    current = peer1.body;
    let sentLisoId: string | null = null;
    const v2 = await LisoVault.open({
      storage,
      fetch: async (url: string) => {
        const u = new URL(url);
        if (u.pathname === "/v1/accounts/lookup") sentLisoId = u.searchParams.get("liso_id");
        return fetch(url);
      },
    });
    const typed = lisoId(unb64(peer1.body.identity_pubkey), unb64(peer1.body.pq_identity_pubkey));
    expect(
      await v2.lookupIdentity({ liso_id: ` ${typed.toLowerCase().replace("-", " - ")} ` }),
    ).toEqual(pinned);
    expect(sentLisoId).toBe(peer1.body.liso_id);
    v2.dispose();

    // Safety number v2 is symmetric and matches crypto-ts.
    expect(v.safetyNumber(pinned)).toBe(
      safetyNumberV2(
        unb64(state.identity_pubkey),
        unb64(state.pq_identity_pubkey),
        unb64(pinned.identity_pubkey),
        unb64(pinned.pq_identity_pubkey),
      ),
    );
    v.dispose();
  });
});

describe("Signed messages v2 & secret wiping", () => {
  it("signs and verifies v2 armored messages and rejects v1", async () => {
    const storage = new MemoryStorage();
    const { state } = makeAccountState();
    await storage.setMeta("account", state);
    const v = await LisoVault.open({ storage });
    await v.unlock("secret-password");

    const armored = v.signMessage("release 2.1.0");
    const verified = verifyArmoredText(armored, {
      expectedPublicKey: state.identity_pubkey,
      expectedPqPublicKey: state.pq_identity_pubkey,
    });
    expect(verified.message).toBe("release 2.1.0");
    expect(verified.signer).toBe(state.liso_id);
    expect(verified.quantumSafe).toBe(true);

    // Tampered message fails auth.
    expect(() => verifyArmoredText(armored.replace("2.1.0", "2.0.0"))).toThrow(/auth_failed/);

    // v1 armored message is rejected as unsupported.
    const v1Block = [
      "-----BEGIN LISO SIGNED MESSAGE-----",
      "legacy",
      "-----BEGIN LISO SIGNATURE-----",
      JSON.stringify({
        v: 1,
        alg: "ed25519",
        signer: state.liso_id,
        pubkey: state.identity_pubkey,
        sig: b64(new Uint8Array(64)),
      }),
      "-----END LISO SIGNATURE-----",
    ].join("\n");
    expect(() => verifyArmoredText(v1Block)).toThrow(/unsupported/);

    // Direct signArmoredTextV2 export works too.
    const ks = generateAccountKeyset();
    const direct = signArmoredTextV2("hi", ks.identitySecretKey, ks.pqIdentitySecretKey, {
      signer: "TEST",
      pqPublicKey: ks.pqIdentityPublicKey,
    });
    expect(verifyArmoredText(direct).message).toBe("hi");

    // dispose() locks and wipes device keys.
    v.dispose();
    expect(v.isUnlocked).toBe(false);
    expect(v.api.hasCredential).toBe(false);
    expect(() => v.signMessage("after dispose")).toThrow(LisoSyncError);
  });
});
