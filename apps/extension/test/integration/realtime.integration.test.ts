// SPDX-License-Identifier: AGPL-3.0-only
// The extension background engine (in Node, fake-browser + fake-indexeddb) against the real
// sync server (`wrangler dev`): recovery-phrase sign-in, then a second client edits an item and
// the engine must receive it over the account socket in under 1 s. Skips without wrangler.
import { type ItemRecord, PairingQr } from "@liso/contracts";
import {
  buildItemFromTemplate,
  IndexedDbStorage,
  LisoVault,
  MemoryStorage,
  WEBCRYPTO_DEVICE_KEY_KIND,
} from "@liso/sync-ts";
import { afterAll, describe, expect, it } from "vitest";
import { BackgroundEngine } from "../../src/background/engine.ts";
import { KDF, packs } from "../helpers.ts";
import { type RunningServer, startServer } from "./server.ts";

const started = await startServer();
const server: RunningServer | null = typeof started === "string" ? null : started;
if (typeof started === "string")
  console.warn(`\n[extension] SKIPPING integration tests: ${started}\n`);

afterAll(async () => {
  await server?.stop();
});

const P = packs();
const PASSWORD = "integration master password";

function login(user: string, url: string): ItemRecord {
  return buildItemFromTemplate({
    template: P.template("liso.login") as never,
    templateRef: P.templateRef("liso.login") as ItemRecord["template"],
    values: { username: user, password: "pw-1", url },
    url,
  });
}

async function until<T>(fn: () => T | Promise<T>, ms = 10_000): Promise<NonNullable<T>> {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn();
    if (v) return v as NonNullable<T>;
    if (Date.now() > end) throw new Error("condition not met in time");
    await new Promise((r) => setTimeout(r, 10));
  }
}

describe.skipIf(!server)("integration: extension engine <-> real sync server", () => {
  it("signs in with the recovery phrase and receives another client's edit in < 1 s", async () => {
    const url = server?.url as string;
    // Client A: the "app" on another device.
    const a = await LisoVault.open({
      storage: new MemoryStorage(),
      serverUrl: url,
      kdf: KDF,
      flushDebounceMs: -1,
      platform: "web",
      deviceName: "App",
    });
    const { recoveryPhrase, personalVaultId } = await a.createAccount({ password: PASSWORD });
    const id = await a.put(personalVaultId, login("octocat", "https://github.com"));
    await a.flush();

    // The extension background: recovery login into IndexedDB, realtime on.
    const engine = new BackgroundEngine({
      clipboard: { write: async () => undefined },
      openVault: (serverUrl) =>
        LisoVault.open({
          storage: new IndexedDbStorage({ name: `liso-it-${Date.now()}` }),
          ...(serverUrl ? { serverUrl } : {}),
          kdf: KDF,
          platform: "extension",
          deviceName: "Extension (test)",
        }),
      packs: P,
    });
    await engine.init();
    const status = await engine.recover(url, recoveryPhrase);
    expect(status).toMatchObject({ enrolled: true, unlocked: true });
    expect(engine.search("octocat").map((s) => s.recordId)).toEqual([id]);
    await until(() => engine.current.realtimeConnected);

    // A edits the item; the extension must see it over the socket in under a second.
    const item = a.get(personalVaultId, id)?.payload as ItemRecord;
    const edited = { ...item, title: "GitHub (edited in app)", updated_at: item.updated_at + 1 };
    const seen = new Promise<number>((resolve) => {
      engine.current.on("change", (e) => {
        if (e.source !== "local" && e.recordIds.includes(id)) resolve(Date.now());
      });
    });
    await a.put(personalVaultId, edited);
    const t0 = Date.now();
    await a.flush();
    const t1 = await seen;
    console.info(`[extension] realtime latency ${t1 - t0} ms`);
    expect(t1 - t0).toBeLessThan(1000);
    expect(engine.search("edited").map((s) => s.title)).toEqual(["GitHub (edited in app)"]);
    expect(engine.siteMatches("https://github.com/login").matches.map((m) => m.title)).toEqual([
      "GitHub (edited in app)",
    ]);

    // Lock wipes keys; the locked engine still catches up (ciphertext only).
    await engine.lock();
    expect(engine.current.isUnlocked).toBe(false);
    expect(await engine.catchUp("manual")).toBe(true);
    // Unlock again with the account's master password (Argon2id in the background engine).
    await engine.unlock(PASSWORD);
    expect(engine.search("edited")).toHaveLength(1);
    await engine.lock();
    a.lock();
  });

  it("pairs by v2 QR into a non-extractable WebCrypto device key (default vault path)", async () => {
    const url = server?.url as string;
    const a = await LisoVault.open({
      storage: new MemoryStorage(),
      serverUrl: url,
      kdf: KDF,
      flushDebounceMs: -1,
      platform: "web",
      deviceName: "App",
    });
    await a.createAccount({ password: PASSWORD });
    // No openVault: the engine opens IndexedDB "liso-vault" with the WebCrypto key store.
    const engine = new BackgroundEngine({
      clipboard: { write: async () => undefined },
      kdf: KDF,
      packs: P,
    });
    await engine.init();
    const st = await engine.startPairing(url);
    const qrText = st.qrText as string;
    const qr = PairingQr.parse(JSON.parse(qrText));
    expect(qr.v).toBe(2);
    expect(qr.kem).toBe("xwing");
    expect(qrText.length).toBeLessThan(300);
    const { session, approve } = await a.approvePairing(qrText);
    const approved = approve();
    engine.submitPairingCode(session.code);
    await approved;
    await until(() => engine.pairingStatus().state === "done");
    const status = await engine.status();
    expect(status).toMatchObject({ enrolled: true, unlocked: true, postQuantum: true });
    expect(engine.current.account?.device_key).toBe(WEBCRYPTO_DEVICE_KEY_KIND);
    expect(engine.current.account?.device_seed).toBeUndefined();
    // A fresh token signed by the WebCrypto key is accepted by the server.
    engine.current.api.setSession(null);
    await engine.current.syncOnce();
    await engine.signOut();
    a.lock();
  });
});
