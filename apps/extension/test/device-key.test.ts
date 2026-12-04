// SPDX-License-Identifier: AGPL-3.0-only
// Audit E1b: the background engine's default vault keeps the device key as a non-extractable
// WebCrypto key in IndexedDB, signs token challenges with it, and reports post-quantum status.
import { signingBytes } from "@liso/contracts";
import { mldsa65Verify, verifyDetached } from "@liso/crypto-ts";
import {
  IndexedDbStorage,
  MemoryStorage,
  unb64,
  WEBCRYPTO_DEVICE_KEY_KIND,
  WEBCRYPTO_DEVICE_KEY_META,
  WebCryptoDeviceKeyStore,
} from "@liso/sync-ts";
import { IDBFactory } from "fake-indexeddb";
import { beforeEach, describe, expect, it } from "vitest";
import { BackgroundEngine } from "../src/background/engine.ts";
import { KDF, offlineAccount, offlineVaultFactory, PASSWORD, packs } from "./helpers.ts";

const CH = "CQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQkJCQk";

beforeEach(() => {
  // A fresh IndexedDB per test (the default engine path always opens "liso-vault").
  globalThis.indexedDB = new IDBFactory();
});

function sessionServer() {
  const sessions: Record<string, string>[] = [];
  const fetch = async (url: string, init?: RequestInit): Promise<Response> => {
    const json = (status: number, body: unknown) =>
      new Response(JSON.stringify(body), {
        status,
        headers: { "Content-Type": "application/json" },
      });
    if (url.endsWith("/v1/auth/challenge")) return json(200, { challenge: CH, expires_at: 9e15 });
    if (url.endsWith("/v1/auth/session")) {
      const body = JSON.parse(String(init?.body)) as Record<string, string>;
      sessions.push(body);
      return json(200, {
        access_token: "t".repeat(20),
        token_type: "Bearer",
        expires_at: 9e15,
        account_id: body.account_id,
        device_id: body.device_id,
      });
    }
    return json(503, { error: { code: "unavailable", message: "offline test" } });
  };
  return { fetch, sessions };
}

describe("extension device key (E1b)", () => {
  it("opens a WebCrypto-held enrollment on the default path and signs challenges with it", async () => {
    const storage = new IndexedDbStorage({ name: "liso-vault" });
    await offlineAccount(storage, { deviceKeyStore: new WebCryptoDeviceKeyStore() });
    const stored = await storage.getMeta<{ ed_private: CryptoKey; storage_key: CryptoKey }>(
      WEBCRYPTO_DEVICE_KEY_META,
    );
    expect(stored?.ed_private.extractable).toBe(false);
    expect(stored?.storage_key.extractable).toBe(false);
    await storage.close();

    const srv = sessionServer();
    const e = new BackgroundEngine({
      clipboard: { write: async () => undefined },
      fetch: srv.fetch,
      webSocket: () => {
        throw new Error("no sockets in this test");
      },
      kdf: KDF,
      packs: packs(),
    });
    await e.init();
    const st = await e.status();
    expect(st).toMatchObject({ enrolled: true, unlocked: false, postQuantum: true });
    const account = e.current.account;
    expect(account?.device_key).toBe(WEBCRYPTO_DEVICE_KEY_KIND);
    expect(account?.device_seed).toBeUndefined();
    expect(JSON.stringify(account)).not.toContain("device_seed");
    await e.unlock(PASSWORD);

    await e.current.api.renewSession();
    const body = srv.sessions.at(-1) as Record<string, string>;
    const msg = signingBytes("auth", {
      challenge: CH,
      account_id: account?.account_id as string,
      device_id: account?.device_id as string,
    });
    expect(
      verifyDetached(
        unb64(body.signature as string),
        msg,
        unb64(account?.device_public_key as string),
      ),
    ).toBe(true);
    expect(
      mldsa65Verify(
        unb64(body.pq_signature as string),
        msg,
        unb64(account?.pq_device_public_key as string),
      ),
    ).toBe(true);
  });

  it("keeps working with a dual-seed enrollment (fallback path)", async () => {
    const storage = new MemoryStorage();
    await offlineAccount(storage);
    const e = new BackgroundEngine({
      clipboard: { write: async () => undefined },
      openVault: offlineVaultFactory(storage),
      packs: packs(),
    });
    await e.init();
    expect(e.current.account?.device_seed).toMatch(/^[A-Za-z0-9_-]{87}$/);
    expect(await e.status()).toMatchObject({ enrolled: true, postQuantum: true });
  });

  it("reports no post-quantum status before an account exists", async () => {
    const e = new BackgroundEngine({
      clipboard: { write: async () => undefined },
      openVault: offlineVaultFactory(new MemoryStorage()),
      packs: packs(),
    });
    await e.init();
    expect(await e.status()).toMatchObject({ enrolled: false, postQuantum: false });
  });
});
