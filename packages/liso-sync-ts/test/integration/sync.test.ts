// Integration suite against the real sync server (wrangler dev). Skips with a message when the
// server cannot start (no wrangler, no workerd for this platform, sandbox without sockets).
import "fake-indexeddb/auto";
import type { ItemRecord } from "@liso/contracts";
import { afterAll, describe, expect, it } from "vitest";
import {
  buildItemFromTemplate,
  credentialFields,
  type FetchLike,
  IndexedDbStorage,
  LisoApiError,
  LisoVault,
  type LisoVaultOptions,
  MemoryStorage,
  saveLogin,
  unb64,
  verifyArmoredText,
  WEBCRYPTO_DEVICE_KEY_KIND,
  WEBCRYPTO_DEVICE_KEY_META,
  WebCryptoDeviceKeyStore,
  withNewPassword,
} from "../../src/index.js";
import { corePacks } from "../helpers.js";
import { type RunningServer, startServer } from "./server.js";

const started = await startServer();
const server: RunningServer | null = typeof started === "string" ? null : started;
if (typeof started === "string") {
  console.warn(`\n[liso-sync-ts] SKIPPING integration tests: ${started}\n`);
}

afterAll(async () => {
  await server?.stop();
});

const packs = corePacks();
const KDF = { memKib: 8192, iterations: 1, allowWeakForTesting: true };

async function vault(extra: Partial<LisoVaultOptions> = {}): Promise<LisoVault> {
  return LisoVault.open({
    storage: new MemoryStorage(),
    serverUrl: server?.url as string,
    kdf: KDF,
    flushDebounceMs: -1,
    clientVersion: "2.1.0",
    ...extra,
  });
}

function login(user: string, pw: string, url = "https://github.com/login"): ItemRecord {
  return buildItemFromTemplate({
    template: packs.template("liso.login") as never,
    templateRef: packs.templateRef("liso.login") as ItemRecord["template"],
    values: { username: user, password: pw, url },
    url,
  });
}

async function until<T>(fn: () => T | Promise<T>, ms = 8000): Promise<NonNullable<T>> {
  const end = Date.now() + ms;
  for (;;) {
    const v = await fn();
    if (v) return v as NonNullable<T>;
    if (Date.now() > end) throw new Error("condition not met in time");
    await new Promise((r) => setTimeout(r, 50));
  }
}

function itemOf(v: LisoVault, vaultId: string, id: string): ItemRecord {
  const r = v.get(vaultId, id);
  if (r?.payload?.type !== "item") throw new Error(`no item ${id}`);
  return r.payload;
}

describe.skipIf(!server)("integration: real sync server", () => {
  let a: LisoVault;
  let phrase: string;
  let personal: string;
  const PASSWORD = "correct horse battery staple";

  it("creates an account (recovery + password slots, personal vault) and writes records", async () => {
    a = await vault({ platform: "web", deviceName: "A" });
    const res = await a.createAccount({ password: PASSWORD });
    phrase = res.recoveryPhrase;
    personal = res.personalVaultId;
    expect(phrase.split(" ")).toHaveLength(24);
    expect(a.lisoId).toMatch(/^[A-Z2-7]{16}$/);
    const id = await a.put(personal, login("octocat", "pw-1"));
    expect(await a.pendingCount()).toBe(2); // vault_meta + item
    expect(await a.flush()).toBe(2);
    expect(await a.pendingCount()).toBe(0);
    expect(a.get(personal, id)?.rev).toBe(1);
    expect(a.search("octocat")[0]?.record.recordId).toBe(id);
    expect(a.get(personal, LisoVault.SINGLETONS.vault_meta)?.payload).toMatchObject({
      name: "Personal",
    });
  });

  it("lock wipes keys and index; unlock with the password slot restores them", async () => {
    a.lock();
    expect(a.isUnlocked).toBe(false);
    expect(a.list()).toEqual([]);
    await expect(a.put(personal, login("x", "y"))).rejects.toMatchObject({ code: "locked" });
    await expect(a.unlock("wrong password")).rejects.toMatchObject({ code: "auth_failed" });
    await a.unlock(PASSWORD);
    expect(a.search("octocat")).toHaveLength(1);
  });

  it("files: upload into a folder, list by folder, rename, move", async () => {
    const folderId = "0193a5c1-0000-7abc-8def-0000000000aa";
    await a.put(personal, {
      type: "folder",
      schema: 1,
      id: folderId,
      name: "Docs",
      parent_id: null,
      icon: null,
      color: null,
      created_at: 1,
      updated_at: 1,
    });
    const data = new TextEncoder().encode("folder file");
    const root = await a.uploadFile(personal, data, { name: "root.txt" });
    const inFolder = await a.uploadFile(personal, data, { name: "doc.txt", folderId });
    expect(root.schema).toBe(2);
    expect("folder_id" in root).toBe(false);
    expect(inFolder.folder_id).toBe(folderId);
    const ids = (o?: { folderId?: string | null; allFolders?: boolean }) =>
      a.listFiles(personal, o).map((m) => m.file_id);
    expect(ids()).toEqual(expect.arrayContaining([root.file_id, inFolder.file_id]));
    expect(ids({ folderId, allFolders: false })).toEqual([inFolder.file_id]);
    expect(ids({ allFolders: false })).toContain(root.file_id);
    expect(ids({ allFolders: false })).not.toContain(inFolder.file_id);
    await expect(
      a.uploadFile(personal, data, { name: "x", folderId: "0193a5c1-0000-7abc-8def-0000000000ff" }),
    ).rejects.toMatchObject({ code: "not_found" });

    const renamed = await a.renameFile(personal, inFolder.file_id, "renamed.txt");
    expect(renamed).toMatchObject({ name: "renamed.txt", folder_id: folderId });
    await expect(a.renameFile(personal, inFolder.file_id, "")).rejects.toMatchObject({
      code: "invalid_argument",
    });
    const moved = await a.moveFile(personal, inFolder.file_id, null);
    expect("folder_id" in moved).toBe(false);
    await a.moveFile(personal, root.file_id, folderId);
    await a.flush();
    expect(ids({ folderId, allFolders: false })).toEqual([root.file_id]);
    expect(await a.downloadFile(personal, inFolder.file_id)).toEqual(data);
    await a.deleteFile(personal, root.file_id);
    await a.deleteFile(personal, inFolder.file_id);
    await a.delete(personal, folderId);
    await a.flush();
  });

  it("recovery login enrolls a new device that syncs everything (IndexedDB storage)", async () => {
    const b = await vault({
      platform: "extension",
      storage: new IndexedDbStorage({ name: "it-b" }),
    });
    await b.recoverAccount({ phrase: `  ${phrase.toUpperCase()}  ` });
    expect(b.accountId).toBe(a.accountId);
    expect(b.deviceId).not.toBe(a.deviceId);
    expect(b.search("octocat")).toHaveLength(1);
    // The password slot came with the bundle: unlock works offline after a restart.
    b.lock();
    const b2 = await vault({ storage: new IndexedDbStorage({ name: "it-b" }) });
    expect(b2.isEnrolled).toBe(true);
    await b2.unlock(PASSWORD);
    expect(b2.search("octocat")).toHaveLength(1);
    const devices = await a.api.devices();
    expect(devices.devices.map((d) => d.device_id)).toContain(b.deviceId);
    await b2.signOut();
  });

  it("delivers changes in realtime over the account socket", async () => {
    const b = await vault({ platform: "cli" });
    await b.recoverAccount({ phrase });
    const changes: string[] = [];
    b.on("change", (e) => {
      if (e.source === "remote") changes.push(...e.recordIds);
    });
    b.startRealtime();
    await until(() => b.realtimeConnected);
    const id = await a.put(personal, login("realtime-user", "pw"));
    await a.flush();
    await until(() => changes.includes(id));
    expect(itemOf(b, personal, id).title).toBe("github.com");
    // Deletes travel too.
    await a.delete(personal, id);
    await a.flush();
    await until(() => !b.get(personal, id));
    b.stopRealtime();
  });

  it("merges concurrent edits (3-way) and records same-field conflicts", async () => {
    const b = await vault({ platform: "cli" });
    await b.recoverAccount({ phrase });
    const id = await a.put(personal, login("merge-me", "pw-0"));
    await a.flush();
    await b.pull(personal);
    // A changes the title; B changes the password, both from rev 1.
    await a.put(personal, {
      ...itemOf(a, personal, id),
      title: "Renamed by A",
      updated_at: Date.now(),
    });
    await b.put(personal, withNewPassword(itemOf(b, personal, id), "pw-B"));
    expect(await a.flush()).toBe(1);
    const conflicts: unknown[] = [];
    b.on("conflict", (e) => conflicts.push(e));
    expect(await b.flush()).toBe(1);
    const merged = itemOf(b, personal, id);
    expect(merged.title).toBe("Renamed by A");
    expect(credentialFields(merged).password).toBe("pw-B");
    expect(merged.password_history[0]?.value).toBe("pw-0");
    expect(merged.conflicts).toBeUndefined();
    expect(conflicts).toHaveLength(1);
    await a.pull(personal);
    expect(itemOf(a, personal, id)).toEqual(merged);

    // Both change the same field: local wins in the record, the other value is kept as a conflict.
    await a.put(personal, { ...itemOf(a, personal, id), title: "A title" });
    await b.put(personal, { ...itemOf(b, personal, id), title: "B title" });
    await a.flush();
    await b.flush();
    const c = itemOf(b, personal, id);
    expect(c.title).toBe("B title");
    expect(c.conflicts).toEqual([
      { path: ["title"], base: "Renamed by A", local: "B title", remote: "A title" },
    ]);
  });

  it("retries idempotently when a response is lost, and rebases its own lost write", async () => {
    let dropNext = false;
    const flaky: FetchLike = async (url, init) => {
      const res = await fetch(url, init);
      if (dropNext && url.includes("/mutations")) {
        dropNext = false;
        throw new TypeError("connection reset");
      }
      return res;
    };
    const c = await vault({ platform: "cli", fetch: flaky });
    await c.recoverAccount({ phrase });
    const id = await c.put(personal, login("lost", "pw-1"));
    dropNext = true;
    await expect(c.flush()).rejects.toMatchObject({ code: "network" });
    expect(await c.pendingCount()).toBe(1);
    expect(await c.flush()).toBe(1); // replayed by mutation_id
    expect(c.get(personal, id)?.rev).toBe(1);

    // Lost response, then another local edit before the retry: no false conflict.
    await c.put(personal, { ...itemOf(c, personal, id), title: "edit 1" });
    dropNext = true;
    await expect(c.flush()).rejects.toMatchObject({ code: "network" });
    await c.put(personal, { ...itemOf(c, personal, id), title: "edit 2" });
    const conflicts: unknown[] = [];
    c.on("conflict", (e) => conflicts.push(e));
    expect(await c.flush()).toBe(1);
    expect(conflicts).toEqual([]);
    expect(itemOf(c, personal, id).title).toBe("edit 2");
    expect(itemOf(c, personal, id).conflicts).toBeUndefined();
    expect(c.get(personal, id)?.rev).toBe(3);
  });

  it("catches up while locked (ciphertext only) and decrypts on unlock", async () => {
    const b = await vault({ platform: "cli" });
    await b.recoverAccount({ phrase, password: PASSWORD });
    b.lock();
    const id = await a.put(personal, login("while-locked", "pw"));
    await a.flush();
    const st = await b.syncOnce();
    expect(st.pending).toBe(0);
    expect(await b.storage.getRecord(personal, id)).toBeDefined();
    expect(b.list()).toEqual([]);
    await b.unlock(PASSWORD);
    expect(itemOf(b, personal, id).title).toBe("github.com");
  });

  it("saves and updates logins through the save flow", async () => {
    const r1 = await saveLogin(a, packs, {
      vaultId: personal,
      pageUrl: "https://news.example.com/login",
      username: "reader",
      password: "one",
    });
    expect(r1.plan.kind).toBe("new");
    const r2 = await saveLogin(a, packs, {
      vaultId: personal,
      pageUrl: "https://example.com/account",
      username: "reader",
      password: "two",
    });
    expect(r2.plan.kind).toBe("update");
    expect(r2.recordId).toBe(r1.recordId);
    const r3 = await saveLogin(a, packs, {
      vaultId: personal,
      pageUrl: "https://example.com/",
      username: "reader",
      password: "two",
    });
    expect(r3.plan.kind).toBe("unchanged");
    await a.flush();
    expect(credentialFields(itemOf(a, personal, r1.recordId as string)).password).toBe("two");
  });

  it("pairs a new device by QR (wrong code first, then the right one)", async () => {
    const d = await vault({ platform: "extension", deviceName: "Paired" });
    const p = await d.startPairing();
    const { session, approve } = await a.approvePairing(p.qrText);
    expect(session.peer).toMatchObject({ platform: "extension", deviceName: "Paired" });
    const verdicts: boolean[] = [];
    p.on("verdict", (v) => verdicts.push(v.ok));
    const approved = approve();
    p.submitCode(session.code === "000000" ? "111111" : "000000");
    await until(() => verdicts.length === 1);
    p.submitCode(session.code);
    await approved;
    await d.finishPairing(p);
    expect(verdicts).toEqual([false, true]);
    expect(d.accountId).toBe(a.accountId);
    expect(d.search("octocat")).toHaveLength(1);
    // The paired device can unlock with the account password from the synced bundle.
    d.lock();
    await d.unlock(PASSWORD);
  });

  it("enrolls with non-extractable WebCrypto device keys (recovery and pairing, Audit E1b)", async () => {
    const deviceKeyStore = new WebCryptoDeviceKeyStore();
    const name = `it-webcrypto-${Date.now()}`;
    const r = await vault({
      platform: "extension",
      storage: new IndexedDbStorage({ name }),
      deviceKeyStore,
    });
    await r.recoverAccount({ phrase });
    expect(r.account?.device_key).toBe(WEBCRYPTO_DEVICE_KEY_KIND);
    expect(r.account?.device_seed).toBeUndefined();
    expect(unb64(r.account?.device_public_key as string)).toHaveLength(32);
    const stored = await r.storage.getMeta<{ ed_private: CryptoKey }>(WEBCRYPTO_DEVICE_KEY_META);
    expect(stored?.ed_private.extractable).toBe(false);
    // A restarted worker reloads the key and the server accepts its hybrid challenge signatures.
    r.lock();
    const r2 = await vault({ storage: new IndexedDbStorage({ name }), deviceKeyStore });
    r2.api.setSession(null);
    await r2.api.renewSession();
    await r2.unlock(PASSWORD);
    expect(r2.search("octocat")).toHaveLength(1);
    const listed = (await a.api.devices()).devices.find((d) => d.device_id === r2.deviceId);
    expect(listed?.device_pubkey).toBe(r2.account?.device_public_key);

    // Pairing v2 with a store-held key.
    const d = await vault({
      platform: "extension",
      deviceName: "Paired (WebCrypto)",
      storage: new IndexedDbStorage({ name: `${name}-paired` }),
      deviceKeyStore,
    });
    const p = await d.startPairing();
    expect(p.qrText.length).toBeLessThan(300);
    const { session, approve } = await a.approvePairing(p.qrText);
    const approved = approve();
    p.submitCode(session.code);
    await approved;
    await d.finishPairing(p);
    expect(d.account?.device_key).toBe(WEBCRYPTO_DEVICE_KEY_KIND);
    d.api.setSession(null);
    await d.syncOnce();
    expect(d.search("octocat")).toHaveLength(1);

    // Sign-out wipes the stored key with the rest of local storage.
    await r2.signOut();
    expect(await r2.storage.getMeta(WEBCRYPTO_DEVICE_KEY_META)).toBeUndefined();
    await d.signOut();
  });

  it("shares a vault with another account through a signed invite and sealed grants", async () => {
    const shared = await a.createVault("shared", { name: "Family" });
    const id = await a.put(shared, login("family", "pw", "https://netflix.com"));
    await a.flush();
    const e = await vault({ platform: "web" });
    await e.createAccount({ password: "other account" });
    await a.inviteMember(shared, e.accountId as string, "editor");
    const invites = await e.listInvites();
    expect(invites).toHaveLength(1);
    const inviter = await e.lookupIdentity({ account_id: a.accountId as string });
    expect(a.safetyNumber(inviter)).toBe(
      a.safetyNumber({
        identity_pubkey: inviter.identity_pubkey,
        pq_identity_pubkey: inviter.pq_identity_pubkey,
      }),
    );
    expect(e.safetyNumber(inviter)).toBe(
      a.safetyNumber({
        identity_pubkey: e.account!.identity_pubkey,
        pq_identity_pubkey: e.account!.pq_identity_pubkey,
      }),
    );
    await e.acceptInvite(invites[0] as never, inviter.identity_pubkey, inviter.pq_identity_pubkey);
    expect(itemOf(e, shared, id).title).toBe("netflix.com");
    // E writes, A reads.
    const eid = await e.put(shared, login("from-e", "pw", "https://disneyplus.com"));
    await e.flush();
    await a.pull(shared);
    expect(itemOf(a, shared, eid).title).toBe("disneyplus.com");

    // Key rotation: A rotates the shared vault key; E pulls epoch 2 and can read new records.
    await a.rotateVaultKey(shared);
    const id2 = await a.put(shared, login("epoch2", "pw2", "https://hulu.com"));
    await a.flush();
    await e.pull(shared);
    expect(itemOf(e, shared, id2).title).toBe("hulu.com");

    // Signed message v2 round-trip.
    const signed = a.signMessage("hello post-quantum world");
    const verified = verifyArmoredText(signed, {
      expectedPublicKey: inviter.identity_pubkey,
      expectedPqPublicKey: inviter.pq_identity_pubkey,
    });
    expect(verified.message).toBe("hello post-quantum world");
    expect(verified.quantumSafe).toBe(true);
  });

  it("supports 12-word recovery phrases, recovery rotation, and hybrid-signed account deletion", async () => {
    const tmp = await vault({ platform: "web", deviceName: "Temp" });
    const created = await tmp.createAccount({ password: "pw", words: 12 });
    expect(created.recoveryPhrase.split(" ")).toHaveLength(12);

    // Recover with the 12-word phrase on a second device.
    const dev2 = await vault({ platform: "cli" });
    await dev2.recoverAccount({ phrase: created.recoveryPhrase });
    expect(dev2.accountId).toBe(tmp.accountId);

    // Rotate to a new 24-word recovery phrase.
    const rotated = await tmp.rotateRecoveryPhrase();
    expect(rotated.recoveryPhrase.split(" ")).toHaveLength(24);
    expect(rotated.recoveryPhrase).not.toBe(created.recoveryPhrase);

    // Old phrase no longer works; new phrase recovers cleanly.
    const dev3 = await vault({ platform: "cli" });
    await expect(dev3.recoverAccount({ phrase: created.recoveryPhrase })).rejects.toThrow();
    await dev3.recoverAccount({ phrase: rotated.recoveryPhrase });
    expect(dev3.accountId).toBe(tmp.accountId);

    // Delete account with hybrid signatures.
    const del = await tmp.deleteAccount();
    expect(del.deleted).toBe(true);
    expect(tmp.isEnrolled).toBe(false);
    dev2.dispose();
    dev3.dispose();
  });

  it("revocation closes the socket and wipes the revoked device; HTTP renewal is refused", async () => {
    const b = await vault({ platform: "cli" });
    await b.recoverAccount({ phrase });
    const c = await vault({ platform: "cli" });
    await c.recoverAccount({ phrase });
    let revoked = false;
    b.on("revoked", () => {
      revoked = true;
    });
    b.startRealtime();
    await until(() => b.realtimeConnected);
    await a.api.revokeDevice(b.deviceId as string);
    await until(() => revoked);
    expect(b.isEnrolled).toBe(false);
    expect(b.isUnlocked).toBe(false);
    expect(await b.storage.getMeta("account")).toBeUndefined();
    expect(await b.storage.listVaults()).toEqual([]);

    // C has no socket: its next request (token renewal) is refused and it wipes itself too.
    await a.api.revokeDevice(c.deviceId as string);
    c.api.setSession(null);
    const err = await c.syncOnce().catch((x) => x);
    expect(err).toBeInstanceOf(LisoApiError);
    expect(err.code).toBe("device_revoked");
    expect(c.isEnrolled).toBe(false);
  });
});
