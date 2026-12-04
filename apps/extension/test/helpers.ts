// SPDX-License-Identifier: AGPL-3.0-only
import { readFileSync } from "node:fs";
import { dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import type { ItemRecord } from "@liso/contracts";
import {
  createPasswordSlot,
  createRecoverySlot,
  generateAccountKeyset,
  generateKey,
  lisoId,
  newKdfParams,
  randomBytes,
  ready,
  uuidToBytes,
} from "@liso/crypto-ts";
import {
  type AccountState,
  b64,
  buildBundle,
  buildItemFromTemplate,
  type DeviceKeyPair,
  type DeviceKeyStore,
  generateDeviceKeyPair,
  type ItemEntry,
  LisoVault,
  MemoryStorage,
  type PackRegistry,
  type StorageAdapter,
  sealPersonalVaultKey,
  signAccountKeyBinding,
  uuidv7,
  type WebSocketLike,
  wrapKeyset,
} from "@liso/sync-ts";
import { bundledPacks } from "../src/lib/packs.ts";

export const KDF = { memKib: 8192, iterations: 1, allowWeakForTesting: true };

export function fixture(name: string): string {
  return readFileSync(join(dirname(fileURLToPath(import.meta.url)), "fixtures", name), "utf8");
}

/** Loads a fixture page into the current (happy-dom) document. */
export function loadPage(name: string): Document {
  const html = fixture(name);
  const body = /<body[^>]*>([\s\S]*)<\/body>/i.exec(html)?.[1] ?? html;
  document.body.innerHTML = body;
  return document;
}

let n = 0;
export function login(
  packs: PackRegistry,
  user: string,
  pw: string,
  url: string,
  extra: Partial<ItemRecord> = {},
): ItemEntry {
  const payload = {
    ...buildItemFromTemplate({
      template: packs.template("liso.login") as never,
      templateRef: packs.templateRef("liso.login") as ItemRecord["template"],
      values: { username: user, password: pw, url },
      url,
    }),
    ...extra,
  };
  return {
    vaultId: "v1",
    recordId: `r${++n}`,
    recordType: "item",
    rev: 1,
    payload,
    pending: false,
  };
}

export function itemWithUrls(packs: PackRegistry, title: string, urls: string[]): ItemEntry {
  const e = login(packs, "user", "pw", urls[0] ?? "https://example.com");
  e.payload = { ...e.payload, title, urls: urls.map((url) => ({ url, match: "domain" as const })) };
  return e;
}

export const packs = (): PackRegistry => bundledPacks();

/** A WebSocket that never opens (no live network in unit tests). */
export function deadSocket(): WebSocketLike {
  return {
    readyState: 0,
    send() {},
    close() {},
    addEventListener() {},
  };
}

/** A fetch that always fails (unit tests never reach a network). */
export const offlineFetch = async (): Promise<Response> => {
  throw new TypeError("offline (unit test)");
};

export const PASSWORD = "correct horse battery staple";

/**
 * MOCK: an enrolled account written straight into storage (real crypto: password slot, wrapped
 * keyset and a sealed personal vault key), so unlock / lock / session logic can be tested
 * offline. The live-server path is covered by test/integration.
 */
export async function offlineAccount(
  storage: StorageAdapter,
  opts: { deviceKeyStore?: DeviceKeyStore } = {},
): Promise<{ accountId: string; vaultId: string }> {
  await ready();
  const amk = generateKey();
  const keyset = generateAccountKeyset();
  const accountId = uuidv7();
  const idBytes = uuidToBytes(accountId);
  const bundle = buildBundle({
    recoverySlot: createRecoverySlot({ recoveryKek: randomBytes(32), amk, accountId: idBytes }),
    passwordSlot: createPasswordSlot({
      password: PASSWORD,
      amk,
      accountId: idBytes,
      params: newKdfParams(KDF),
      allowWeakForTesting: true,
    }),
    wrappedKeyset: wrapKeyset(amk, keyset, idBytes),
  });
  const deviceId = uuidv7();
  const signer = opts.deviceKeyStore ? await opts.deviceKeyStore.create(storage, deviceId) : null;
  if (opts.deviceKeyStore && !signer) throw new Error("device key store unavailable");
  const device = signer ? null : generateDeviceKeyPair();
  const keyFields =
    signer && opts.deviceKeyStore
      ? { device_key: opts.deviceKeyStore.kind }
      : { device_seed: b64((device as DeviceKeyPair).seed) };
  const state: AccountState = {
    v: 2,
    server_url: "https://sync.invalid",
    account_id: accountId,
    device_id: deviceId,
    ...keyFields,
    device_public_key: b64((signer ?? (device as DeviceKeyPair)).publicKey),
    pq_device_public_key: b64((signer ?? (device as DeviceKeyPair)).pqPublicKey),
    platform: "extension",
    liso_id: lisoId(keyset.identityPublicKey, keyset.pqIdentityPublicKey).replaceAll("-", ""),
    identity_pubkey: b64(keyset.identityPublicKey),
    pq_sharing_pubkey: b64(keyset.pqSharingPublicKey),
    pq_identity_pubkey: b64(keyset.pqIdentityPublicKey),
    pq_recovery_auth_pubkey: b64(randomBytes(1952)),
    ...signAccountKeyBinding(accountId, keyset),
    recovery_auth_pubkey: b64(randomBytes(32)),
    bundle,
    bundle_version: 1,
  };
  await storage.setMeta("account", state);
  const vaultId = uuidv7();
  const vk = generateKey();
  await storage.putVault({
    vault_id: vaultId,
    kind: "personal",
    role: "owner",
    status: "active",
    owner_account_id: accountId,
    current_epoch: 1,
    sealed_keys: { "1": sealPersonalVaultKey(amk, uuidToBytes(vaultId), vk) },
    cursor: 0,
    updated_at: 0,
  });
  amk.fill(0);
  return { accountId, vaultId };
}

/** Opens a vault for the engine with no network (fetch fails, sockets never open). */
export function offlineVaultFactory(storage: StorageAdapter) {
  return (serverUrl: string | undefined) =>
    LisoVault.open({
      storage,
      ...(serverUrl ? { serverUrl } : {}),
      fetch: offlineFetch,
      webSocket: () => deadSocket(),
      kdf: KDF,
      flushDebounceMs: -1,
    });
}

export { MemoryStorage };
