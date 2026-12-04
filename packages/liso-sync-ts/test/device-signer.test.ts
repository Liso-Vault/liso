// Audit E1b: the DeviceSigner abstraction, non-extractable WebCrypto device keys, and
// byte-compatibility of WebCrypto Ed25519 with libsodium.
import "fake-indexeddb/auto";
import { signingBytes } from "@liso/contracts";
import {
  createRecoverySlot,
  generateAccountKeyset,
  generateKey,
  mldsa65Verify,
  randomBytes,
  ready,
  signDetached,
  signingKeyPairFromSeed,
  utf8,
  uuidToBytes,
  verifyDetached,
} from "@liso/crypto-ts";
import { afterEach, beforeAll, describe, expect, it, vi } from "vitest";
import {
  type AccountState,
  ApiClient,
  b64,
  buildBundle,
  type DeviceSigner,
  generateDeviceKeyPair,
  IndexedDbStorage,
  LisoVault,
  lisoId,
  MemoryStorage,
  seedDeviceSigner,
  signAccountKeyBinding,
  unb64,
  WEBCRYPTO_DEVICE_KEY_KIND,
  WEBCRYPTO_DEVICE_KEY_META,
  WebCryptoDeviceKeyStore,
  wrapKeyset,
} from "../src/index.js";

beforeAll(async () => {
  await ready();
});
afterEach(() => {
  vi.restoreAllMocks();
});

const ACC = "0193a5c0-0000-7abc-8def-000000000aaa";
const DEV = "0193a5c0-0000-7abc-8def-000000000ddd";
const CH = b64(new Uint8Array(32).fill(9));
let dbn = 0;
const idb = () => new IndexedDbStorage({ name: `device-signer-${dbn++}` });
const subtle = globalThis.crypto.subtle;

/** PKCS#8 wrapper for a raw 32-byte Ed25519 seed (RFC 8410). */
function pkcs8Ed25519(seed: Uint8Array): Uint8Array<ArrayBuffer> {
  const prefix = [0x30, 0x2e, 0x02, 0x01, 0x00, 0x30, 0x05, 0x06, 0x03, 0x2b, 0x65, 0x70, 0x04];
  return Uint8Array.from([...prefix, 0x22, 0x04, 0x20, ...seed]);
}

function expectValid(
  signer: DeviceSigner,
  msg: Uint8Array,
  sigs: { signature: Uint8Array; pqSignature: Uint8Array },
) {
  expect(sigs.signature).toHaveLength(64);
  expect(verifyDetached(sigs.signature, msg, signer.publicKey)).toBe(true);
  expect(mldsa65Verify(sigs.pqSignature, msg, signer.pqPublicKey)).toBe(true);
}

describe("WebCrypto Ed25519 is byte-compatible with libsodium", () => {
  it("same seed -> same raw public key and identical signatures", async () => {
    for (let i = 0; i < 8; i++) {
      const seed = randomBytes(32);
      const sodium = signingKeyPairFromSeed(seed);
      const priv = await subtle.importKey("pkcs8", pkcs8Ed25519(seed), "Ed25519", false, ["sign"]);
      expect(priv.extractable).toBe(false);
      const msg = signingBytes("auth", { challenge: CH, account_id: ACC, device_id: DEV });
      const web = new Uint8Array(await subtle.sign("Ed25519", priv, Uint8Array.from(msg)));
      expect(b64(web)).toBe(b64(signDetached(msg, sodium.secretKey)));
      // And libsodium verifies a WebCrypto signature with the raw public key (and vice versa).
      const jwkPub = await subtle.importKey(
        "raw",
        Uint8Array.from(sodium.publicKey),
        "Ed25519",
        true,
        ["verify"],
      );
      expect(new Uint8Array(await subtle.exportKey("raw", jwkPub))).toEqual(sodium.publicKey);
      expect(verifyDetached(web, msg, sodium.publicKey)).toBe(true);
    }
  });
});

describe("seedDeviceSigner", () => {
  it("signs with copies and wipes them on dispose", async () => {
    const kp = generateDeviceKeyPair();
    const s = seedDeviceSigner(kp);
    const msg = utf8("hello");
    expectValid(s, msg, await s.sign(msg));
    s.dispose();
    s.dispose();
    await expect(s.sign(msg)).rejects.toThrow();
    // The caller's keypair is untouched (copies were wiped, not the originals).
    expect(kp.secretKey.some((b) => b !== 0)).toBe(true);
  });
});

describe("WebCryptoDeviceKeyStore", () => {
  it("creates non-extractable keys in IndexedDB that survive a reopen", async () => {
    const name = `device-signer-reopen-${dbn++}`;
    const store = new WebCryptoDeviceKeyStore();
    const storage = new IndexedDbStorage({ name });
    const signer = await store.create(storage, DEV);
    if (!signer) throw new Error("WebCrypto Ed25519 should be available in Node");
    expect(signer.publicKey).toHaveLength(32);
    expect(signer.pqPublicKey).toHaveLength(1952);
    const msg = utf8("possession");
    expectValid(signer, msg, await signer.sign(msg));

    const rec = await storage.getMeta<Record<string, unknown>>(WEBCRYPTO_DEVICE_KEY_META);
    const edPriv = rec?.ed_private as CryptoKey;
    const aes = rec?.storage_key as CryptoKey;
    expect(edPriv).toBeInstanceOf(CryptoKey);
    expect(edPriv.extractable).toBe(false);
    expect(aes.extractable).toBe(false);
    await expect(subtle.exportKey("pkcs8", edPriv)).rejects.toThrow();
    await expect(subtle.exportKey("raw", aes)).rejects.toThrow();
    // ML-DSA seed only as AES-GCM ciphertext (32-byte seed + 16-byte tag).
    expect(rec?.pq_seed_ct).toHaveLength(48);
    expect(Object.keys(rec ?? {})).not.toContain("pq_seed");

    // A restarted worker loads the same identity from a fresh connection.
    const again = await store.load(new IndexedDbStorage({ name }), DEV);
    expect(again.publicKey).toEqual(signer.publicKey);
    expect(again.pqPublicKey).toEqual(signer.pqPublicKey);
    const sigs = await again.sign(msg);
    expectValid(signer, msg, sigs);
    // Deterministic Ed25519: the reloaded key gives the same signature bytes.
    expect(sigs.signature).toEqual((await signer.sign(msg)).signature);

    await expect(store.load(storage, "another-device")).rejects.toThrow();
    await store.remove(storage, "another-device");
    expect(await storage.getMeta(WEBCRYPTO_DEVICE_KEY_META)).toBeDefined();
    await store.remove(storage, DEV);
    expect(await storage.getMeta(WEBCRYPTO_DEVICE_KEY_META)).toBeUndefined();
  });

  it("binds the wrapped ML-DSA seed to the device id (AAD)", async () => {
    const store = new WebCryptoDeviceKeyStore();
    const storage = idb();
    await store.create(storage, DEV);
    const rec = await storage.getMeta<Record<string, unknown>>(WEBCRYPTO_DEVICE_KEY_META);
    await storage.setMeta(WEBCRYPTO_DEVICE_KEY_META, { ...rec, device_id: "other" });
    const s = await store.load(storage, "other");
    await expect(s.sign(utf8("x"))).rejects.toThrow();
  });

  it("falls back (null) when Ed25519 is not supported", async () => {
    vi.spyOn(subtle, "generateKey").mockRejectedValueOnce(
      new DOMException("Unrecognized algorithm name", "NotSupportedError"),
    );
    const storage = idb();
    expect(await new WebCryptoDeviceKeyStore().create(storage, DEV)).toBeNull();
    expect(await storage.getMeta(WEBCRYPTO_DEVICE_KEY_META)).toBeUndefined();
  });

  it("rethrows other WebCrypto failures", async () => {
    vi.spyOn(subtle, "generateKey").mockRejectedValueOnce(
      new DOMException("boom", "OperationError"),
    );
    await expect(new WebCryptoDeviceKeyStore().create(idb(), DEV)).rejects.toThrow("boom");
  });

  it("falls back (null) on storage that cannot hold CryptoKeys, leaving nothing behind", async () => {
    const storage = new MemoryStorage();
    expect(await new WebCryptoDeviceKeyStore().create(storage, DEV)).toBeNull();
    expect(await storage.getMeta(WEBCRYPTO_DEVICE_KEY_META)).toBeUndefined();
  });
});

/** An enrolled account state whose device key lives in the WebCrypto store. */
async function seedExternalAccount(storage: IndexedDbStorage) {
  const signer = await new WebCryptoDeviceKeyStore().create(storage, DEV);
  if (!signer) throw new Error("no WebCrypto");
  const ks = generateAccountKeyset();
  const amk = generateKey();
  const state: AccountState = {
    v: 2,
    server_url: "https://sync.test",
    account_id: ACC,
    device_id: DEV,
    device_key: WEBCRYPTO_DEVICE_KEY_KIND,
    device_public_key: b64(signer.publicKey),
    pq_device_public_key: b64(signer.pqPublicKey),
    platform: "extension",
    liso_id: lisoId(ks.identityPublicKey, ks.pqIdentityPublicKey).replaceAll("-", ""),
    identity_pubkey: b64(ks.identityPublicKey),
    pq_sharing_pubkey: b64(ks.pqSharingPublicKey),
    pq_identity_pubkey: b64(ks.pqIdentityPublicKey),
    recovery_auth_pubkey: b64(randomBytes(32)),
    pq_recovery_auth_pubkey: b64(randomBytes(1952)),
    ...signAccountKeyBinding(ACC, ks),
    bundle: buildBundle({
      recoverySlot: createRecoverySlot({
        recoveryKek: randomBytes(32),
        amk,
        accountId: uuidToBytes(ACC),
      }),
      wrappedKeyset: wrapKeyset(amk, ks, uuidToBytes(ACC)),
    }),
    bundle_version: 1,
  };
  await storage.setMeta("account", state);
  return { signer, state };
}

function sessionServer() {
  const seen: Record<string, string>[] = [];
  const fetch = async (url: string, init?: RequestInit) => {
    const json = (status: number, body: unknown) =>
      new Response(JSON.stringify(body), {
        status,
        headers: { "Content-Type": "application/json" },
      });
    if (url.endsWith("/v1/auth/challenge")) return json(200, { challenge: CH, expires_at: 9e15 });
    if (url.endsWith("/v1/auth/session")) {
      seen.push(JSON.parse(String(init?.body)));
      return json(200, {
        access_token: "t".repeat(20),
        token_type: "Bearer",
        expires_at: 9e15,
        account_id: ACC,
        device_id: DEV,
      });
    }
    return json(200, { devices: [] });
  };
  return { fetch, seen };
}

describe("LisoVault with a DeviceKeyStore", () => {
  it("loads the stored key and hybrid-signs token challenges with it", async () => {
    const storage = idb();
    const { state } = await seedExternalAccount(storage);
    const srv = sessionServer();
    const v = await LisoVault.open({
      storage,
      fetch: srv.fetch,
      deviceKeyStore: new WebCryptoDeviceKeyStore(),
    });
    expect(v.isEnrolled).toBe(true);
    expect(v.account?.device_seed).toBeUndefined();
    await v.api.renewSession();
    expect(srv.seen).toHaveLength(1);
    const body = srv.seen[0] as Record<string, string>;
    const msg = signingBytes("auth", { challenge: CH, account_id: ACC, device_id: DEV });
    expect(
      verifyDetached(unb64(body.signature as string), msg, unb64(state.device_public_key)),
    ).toBe(true);
    expect(
      mldsa65Verify(unb64(body.pq_signature as string), msg, unb64(state.pq_device_public_key)),
    ).toBe(true);
    // signOut clears the storage, and with it the stored device key.
    await v.signOut();
    expect(await storage.getMeta(WEBCRYPTO_DEVICE_KEY_META)).toBeUndefined();
  });

  it("refuses to open a store-held enrollment without the matching store", async () => {
    const storage = idb();
    await seedExternalAccount(storage);
    await expect(LisoVault.open({ storage })).rejects.toMatchObject({
      code: "device_key_unavailable",
    });
  });
});

describe("ApiClient with a DeviceSigner credential", () => {
  it("signs through the signer and disposes it on replace and dispose", async () => {
    const srv = sessionServer();
    const api = new ApiClient({ serverUrl: "https://sync.test", fetch: srv.fetch });
    const a = seedDeviceSigner(generateDeviceKeyPair());
    const b = seedDeviceSigner(generateDeviceKeyPair());
    const disposeA = vi.spyOn(a, "dispose");
    const disposeB = vi.spyOn(b, "dispose");
    api.setCredential({ accountId: ACC, deviceId: DEV, signer: a });
    api.setCredential({ accountId: ACC, deviceId: DEV, signer: a }); // same object: kept
    expect(disposeA).not.toHaveBeenCalled();
    api.setCredential({ accountId: ACC, deviceId: DEV, signer: b });
    expect(disposeA).toHaveBeenCalledOnce();
    await api.renewSession();
    const body = srv.seen[0] as Record<string, string>;
    const msg = signingBytes("auth", { challenge: CH, account_id: ACC, device_id: DEV });
    expect(verifyDetached(unb64(body.signature as string), msg, b.publicKey)).toBe(true);
    api.dispose();
    expect(disposeB).toHaveBeenCalledOnce();
    expect(api.hasCredential).toBe(false);
  });
});
