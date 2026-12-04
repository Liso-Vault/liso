// Cross-SDK interop against the real sync server (wrangler dev): the Dart SDK (dart/liso_sdk,
// driven through tool/interop_peer.dart) and this TS SDK create, recover, read, write and pair
// the same accounts, share vaults (v3 entries, Safety Number v2, Liso ID), sign messages (v2),
// grant emergency access, rotate recovery phrases, refuse a hostile proxy that swaps pinned PQ
// keys, and check that the server refuses classical-only input. Run with:
//
//     pnpm --filter @liso/sync-ts test:interop
//
// Skips with a message when wrangler or the Dart SDK is unavailable.
import { type ChildProcessWithoutNullStreams, spawn, spawnSync } from "node:child_process";
import { createServer as createHttpServer } from "node:http";
import type { AddressInfo } from "node:net";
import { createInterface } from "node:readline";
import {
  type AccountLookupResponse,
  type EmergencyGrant,
  type EmergencyKeyEntry,
  encodeRecordPlaintext,
  type FolderRecord,
  type ItemRecord,
  type RecordPayload,
  type VaultRecord,
} from "@liso/contracts";
import {
  type AccountKeyset,
  LisoCryptoError,
  uuidToBytes,
  wipeAccountKeyset,
} from "@liso/crypto-ts";
import { afterAll, describe, expect, it } from "vitest";
import {
  b64,
  buildItemFromTemplate,
  type FetchLike,
  LisoVault,
  type LisoVaultOptions,
  lisoId,
  MemoryStorage,
  openPersonalVaultKey,
  openSharedVaultKey,
  type PinnedIdentity,
  safetyNumberV2,
  sealSharedVaultKey,
  signAccountKeyBinding,
  totp,
  unb64,
  unwrapKeyset,
  uploadEmergencyKeys,
  uuidv7,
  VaultKeyring,
  verifyArmoredText,
} from "../../src/index.js";
import { corePacks, repoRoot } from "../helpers.js";
import { type RunningServer, startServer } from "../integration/server.js";

// ------------------------------------------------------------------ Dart peer

interface Reply {
  id: number;
  ok: boolean;
  result?: unknown;
  error?: string;
}

class DartPeer {
  private next = 1;
  private readonly waiting = new Map<number, (r: Reply) => void>();
  log = "";

  private constructor(private readonly proc: ChildProcessWithoutNullStreams) {
    createInterface({ input: proc.stdout }).on("line", (line) => {
      if (!line.startsWith("@@")) {
        this.log = `${this.log + line}\n`.slice(-4000);
        return;
      }
      const r = JSON.parse(line.slice(2)) as Reply;
      this.waiting.get(r.id)?.(r);
      this.waiting.delete(r.id);
    });
    proc.stderr.on("data", (d) => {
      this.log = (this.log + d).slice(-4000);
    });
  }

  static start(): DartPeer {
    const proc = spawn("dart", ["run", "tool/interop_peer.dart", repoRoot], {
      cwd: `${repoRoot}dart/liso_sdk`,
      stdio: ["pipe", "pipe", "pipe"],
    });
    return new DartPeer(proc);
  }

  call<T = unknown>(cmd: string, args: Record<string, unknown> = {}): Promise<T> {
    const id = this.next++;
    return new Promise<T>((resolve, reject) => {
      const t = setTimeout(() => {
        this.waiting.delete(id);
        reject(new Error(`dart ${cmd} timed out\n${this.log}`));
      }, 120_000);
      this.waiting.set(id, (r) => {
        clearTimeout(t);
        if (r.ok) resolve(r.result as T);
        else reject(new Error(`dart ${cmd}: ${r.error}`));
      });
      this.proc.stdin.write(`${JSON.stringify({ ...args, id, cmd })}\n`);
    });
  }

  async stop(): Promise<void> {
    if (this.proc.exitCode !== null) return;
    await this.call("exit").catch(() => undefined);
    await new Promise((r) => {
      const t = setTimeout(() => {
        this.proc.kill("SIGKILL");
        r(undefined);
      }, 5000);
      this.proc.once("exit", () => {
        clearTimeout(t);
        r(undefined);
      });
    });
  }
}

interface DartInfo {
  accountId: string;
  deviceId: string;
  personalVaultId: string;
  lisoId: string;
  phrase?: string;
}
interface DartRecord {
  vault_id: string;
  record_id: string;
  record_type: string;
  dirty: boolean;
  payload: RecordPayload;
}

// ------------------------------------------------------------------ setup

function unavailable(): string | null {
  if (process.env.LISO_SKIP_INTEGRATION === "1") return "LISO_SKIP_INTEGRATION=1";
  const d = spawnSync("dart", ["--version"], { encoding: "utf8" });
  if (d.status !== 0) return "the Dart SDK (dart) is not on PATH";
  return null;
}

const reason = unavailable();
const started = reason ? reason : await startServer();
const server: RunningServer | null = typeof started === "string" ? null : started;
if (typeof started === "string") {
  console.warn(`\n[liso-sync-ts] SKIPPING Dart interop tests: ${started}\n`);
}
const dart = server ? DartPeer.start() : null;

afterAll(async () => {
  if (process.env.LISO_IT_LOG === "1" && dart) console.log(dart.log);
  await dart?.stop();
  await server?.stop();
});

const packs = corePacks();
const KDF = { memKib: 8192, iterations: 1, allowWeakForTesting: true };
const SETUP_CODE = "IT-SETUP-CODE";
const TOTP_URI = "otpauth://totp/GitHub:octocat?secret=JBSWY3DPEHPK3PXP&issuer=GitHub";
const TOTP_JSON = { secret: "JBSWY3DPEHPK3PXP", algorithm: "sha1", digits: 6, period: 30 };
const AT = 1767225600000;

function vault(extra: Partial<LisoVaultOptions> = {}): Promise<LisoVault> {
  return LisoVault.open({
    storage: new MemoryStorage(),
    serverUrl: server?.url as string,
    kdf: KDF,
    flushDebounceMs: -1,
    clientVersion: "2.1.0",
    ...extra,
  });
}

function login(title: string, user: string, pw: string, url: string, folderId: string | null) {
  const item = buildItemFromTemplate({
    template: packs.template("liso.login") as never,
    templateRef: packs.templateRef("liso.login") as ItemRecord["template"],
    values: { username: user, password: pw, url, totp: TOTP_URI },
    url,
    title,
  });
  return { ...item, folder_id: folderId };
}

function folder(name: string): FolderRecord {
  const now = Date.now();
  return {
    type: "folder",
    schema: 1,
    id: uuidv7(),
    name,
    parent_id: null,
    icon: null,
    color: null,
    created_at: now,
    updated_at: now,
  } as FolderRecord;
}

const bytes = (p: RecordPayload) => new TextDecoder().decode(encodeRecordPlaintext(p));

function fieldValue(item: ItemRecord, id: string): unknown {
  const f = item.fields.find((x) => x.id === id) as { value?: unknown } | undefined;
  return f?.value;
}

/** Every record Dart holds must decode to the same canonical bytes on the TS side. */
function expectSameRecords(ts: LisoVault, records: DartRecord[]) {
  expect(records.length).toBeGreaterThan(0);
  for (const r of records) {
    const mine = ts.get(r.vault_id, r.record_id);
    expect(mine?.payload, `${r.record_type} ${r.record_id}`).toBeTruthy();
    expect(bytes(mine?.payload as RecordPayload)).toBe(bytes(r.payload));
  }
}

function itemsByTitle(records: DartRecord[]): Map<string, ItemRecord> {
  const m = new Map<string, ItemRecord>();
  for (const r of records) if (r.payload.type === "item") m.set(r.payload.title, r.payload);
  return m;
}

// ------------------------------------------------------------------ PQ helpers

interface DartKeys {
  identityPubkey: string;
  pqIdentityPubkey: string;
  pqSharingPubkey: string;
  lisoId: string;
}
interface DartIdentity {
  account_id: string;
  liso_id: string;
  identity_pubkey: string;
  pq_identity_pubkey: string;
  pq_sharing_pubkey: string;
  verified: boolean;
  trust: "unverified" | "verified" | "changed";
  changed_identity_pubkey?: string;
  changed_pq_identity_pubkey?: string;
  changed_pq_sharing_pubkey?: string;
}
interface DartPendingInvite {
  vaultId: string;
  inviterAccountId: string;
  inviterLisoId: string;
  safetyNumber: string;
  entries: Record<string, string>;
}
interface DartEmergencySnapshot {
  grantorLisoId: string;
  vaults: {
    vault_id: string;
    kind: string;
    name: string | null;
    unreadable: number;
    records: { record_id: string; payload: RecordPayload }[];
  }[];
}

const SAFETY_NUMBER = /^\d{5}( \d{5}){7}$/;
const V3_ENTRY_CHARS = 6124;

/** The unlocked account keyset of a TS vault (wipe it with `wipeAccountKeyset`). */
function keysetOf(v: LisoVault): AccountKeyset {
  const st = v.account;
  if (!st) throw new Error("no account");
  const amk = v.exportAmk();
  try {
    return unwrapKeyset(amk, st.bundle, uuidToBytes(st.account_id));
  } finally {
    amk.fill(0);
  }
}

function signerOf(p: { identity_pubkey: string; pq_identity_pubkey: string }) {
  return {
    identityPublicKey: unb64(p.identity_pubkey),
    pqIdentityPublicKey: unb64(p.pq_identity_pubkey),
  };
}

/**
 * Grantor side of SPEC §15.9 in TS: one v3 entry per (owned vault, epoch), sealed to the
 * contact's pinned X-Wing key and hybrid-signed by this account.
 */
async function emergencyEntriesFrom(
  v: LisoVault,
  contact: PinnedIdentity,
): Promise<EmergencyKeyEntry[]> {
  const keyset = keysetOf(v);
  const amk = v.exportAmk();
  const out: EmergencyKeyEntry[] = [];
  try {
    for (const sv of await v.storage.listVaults()) {
      if (sv.owner_account_id !== v.accountId) continue;
      const idBytes = uuidToBytes(sv.vault_id);
      for (const [ep, sealed] of Object.entries(sv.sealed_keys)) {
        const epoch = Number(ep);
        const vk =
          sv.kind === "personal"
            ? openPersonalVaultKey(amk, idBytes, sealed)
            : openSharedVaultKey(keyset, idBytes, epoch, sealed);
        out.push({
          vault_id: sv.vault_id,
          epoch,
          entry: sealSharedVaultKey(unb64(contact.pq_sharing_pubkey), idBytes, epoch, vk, {
            signer: keyset,
            recipientIdentityPublicKey: unb64(contact.identity_pubkey),
          }),
        });
        vk.fill(0);
      }
    }
  } finally {
    amk.fill(0);
    wipeAccountKeyset(keyset);
  }
  return out;
}

/**
 * Contact side of SPEC §15.9 in TS: opens every released entry with the grantor as the only
 * trusted signer and decrypts the latest record of every vault, in memory.
 */
async function openEmergencyFrom(
  v: LisoVault,
  grantId: string,
  grantor: PinnedIdentity,
): Promise<Map<string, Map<string, RecordPayload>>> {
  const keyset = keysetOf(v);
  const out = new Map<string, Map<string, RecordPayload>>();
  try {
    const released = await v.api.emergencyVaults(grantId);
    expect(released.grantor_account_id).toBe(grantor.account_id);
    for (const ev of released.vaults) {
      const ring = new VaultKeyring(ev.vault_id, "shared");
      try {
        for (const [ep, entry] of Object.entries(ev.sealed_vault_keys)) {
          expect(entry.length).toBe(V3_ENTRY_CHARS);
          const vk = openSharedVaultKey(keyset, ring.vaultIdBytes, Number(ep), entry, [
            signerOf(grantor),
          ]);
          ring.setVaultKey(Number(ep), vk);
          vk.fill(0);
        }
        const latest = new Map<string, VaultRecord>();
        let since = 0;
        for (;;) {
          const page = await v.api.emergencyChanges(grantId, ev.vault_id, since);
          for (const r of page.records) latest.set(r.record_id, r);
          if (!page.has_more || page.next_since <= since) break;
          since = page.next_since;
        }
        const recs = new Map<string, RecordPayload>();
        for (const r of latest.values()) {
          if (!r.ciphertext || r.deleted_at !== null) continue;
          recs.set(
            r.record_id,
            ring.decrypt(r.ciphertext, r.record_id, r.record_type, r.key_epoch, r.rev),
          );
        }
        out.set(ev.vault_id, recs);
      } finally {
        ring.wipe();
      }
    }
  } finally {
    wipeAccountKeyset(keyset);
  }
  return out;
}

// ------------------------------------------------------------------ raw HTTP probes

interface Probe {
  method: string;
  path: RegExp;
  variants: { name: string; mutate: (body: Record<string, unknown>) => void }[];
}
interface ProbeResult {
  name: string;
  status: number;
  code: string;
}

/**
 * A fetch that, the first time a request matches a probe, sends each variant of its JSON body
 * as a raw HTTP request (same URL and headers) and records the server's answer, then sends the
 * untouched original. The original succeeding afterwards proves each variant failed only
 * because of what it changed (and consumed nothing: challenge, device id, account id).
 */
function probingFetch(probes: Probe[], results: ProbeResult[]): FetchLike {
  return async (input, init) => {
    const path = new URL(input).pathname;
    const method = init?.method ?? "GET";
    const i = probes.findIndex((p) => p.method === method && p.path.test(path));
    if (i >= 0 && typeof init?.body === "string") {
      const [probe] = probes.splice(i, 1);
      for (const v of probe?.variants ?? []) {
        const body = JSON.parse(init.body) as Record<string, unknown>;
        v.mutate(body);
        const res = await fetch(input, { ...init, body: JSON.stringify(body) });
        const text = await res.text();
        let code = "";
        try {
          code = (JSON.parse(text) as { error: { code: string } }).error.code;
        } catch {}
        results.push({ name: `${method} ${path}: ${v.name}`, status: res.status, code });
      }
    }
    return fetch(input, init);
  };
}

/** Replaces every v3 shared vault key entry (6124 chars) anywhere in a JSON body. */
function replaceEntries(node: unknown, entry: string): void {
  if (!node || typeof node !== "object") return;
  const o = node as Record<string, unknown>;
  for (const [k, val] of Object.entries(o)) {
    if (typeof val === "string" && val.length === V3_ENTRY_CHARS) o[k] = entry;
    else replaceEntries(val, entry);
  }
}

const randomB64 = (n: number) => b64(crypto.getRandomValues(new Uint8Array(n)));
const zeroB64 = (n: number) => b64(new Uint8Array(n));

// ------------------------------------------------------------------ hostile proxy

interface HostileProxy {
  url: string;
  tampered: number;
  tamper: ((r: AccountLookupResponse) => AccountLookupResponse) | null;
  close(): Promise<void>;
}

/** A tiny HTTP proxy in front of wrangler dev that can rewrite account lookup responses. */
async function startProxy(target: string): Promise<HostileProxy> {
  const state: HostileProxy = {
    url: "",
    tampered: 0,
    tamper: null,
    close: async () => {},
  };
  const drop = new Set(["host", "connection", "content-length", "accept-encoding"]);
  const dropOut = new Set([
    "content-encoding",
    "content-length",
    "transfer-encoding",
    "connection",
  ]);
  const srv = createHttpServer(async (req, res) => {
    try {
      const chunks: Buffer[] = [];
      for await (const c of req) chunks.push(c as Buffer);
      const headers = new Headers();
      for (const [k, v] of Object.entries(req.headers)) {
        if (v === undefined || drop.has(k)) continue;
        headers.set(k, Array.isArray(v) ? v.join(", ") : v);
      }
      const r = await fetch(`${target}${req.url}`, {
        method: req.method ?? "GET",
        headers,
        ...(chunks.length ? { body: Buffer.concat(chunks) } : {}),
      });
      let body = Buffer.from(await r.arrayBuffer());
      if (state.tamper && r.ok && req.url?.startsWith("/v1/accounts/lookup")) {
        const forged = state.tamper(JSON.parse(body.toString("utf8")) as AccountLookupResponse);
        body = Buffer.from(JSON.stringify(forged));
        state.tampered++;
      }
      const out: Record<string, string> = {};
      r.headers.forEach((v, k) => {
        if (!dropOut.has(k)) out[k] = v;
      });
      out["content-length"] = String(body.length);
      res.writeHead(r.status, out);
      res.end(body);
    } catch (err) {
      res.writeHead(502);
      res.end(String(err));
    }
  });
  await new Promise<void>((r) => srv.listen(0, "127.0.0.1", () => r()));
  state.url = `http://127.0.0.1:${(srv.address() as AddressInfo).port}`;
  state.close = () =>
    new Promise<void>((r) => {
      srv.closeAllConnections();
      srv.close(() => r());
    });
  return state;
}

/**
 * Lookup forgeries for `victim`: `resigned` swaps in a whole attacker identity, validly
 * cross-signed for the victim's account id with a matching Liso ID (only pinning catches it);
 * `pq-identity` / `pq-sharing` swap one PQ key and keep everything else.
 */
function forgeLookup(
  mode: "resigned" | "pq-identity" | "pq-sharing",
  attacker: AccountKeyset,
): (r: AccountLookupResponse) => AccountLookupResponse {
  return (r) => {
    if (mode === "pq-identity")
      return { ...r, pq_identity_pubkey: b64(attacker.pqIdentityPublicKey) };
    if (mode === "pq-sharing") return { ...r, pq_sharing_pubkey: b64(attacker.pqSharingPublicKey) };
    return {
      ...r,
      liso_id: lisoId(attacker.identityPublicKey, attacker.pqIdentityPublicKey).replaceAll("-", ""),
      identity_pubkey: b64(attacker.identityPublicKey),
      pq_identity_pubkey: b64(attacker.pqIdentityPublicKey),
      pq_sharing_pubkey: b64(attacker.pqSharingPublicKey),
      ...signAccountKeyBinding(r.account_id, attacker),
    };
  };
}

// ------------------------------------------------------------------ tests

describe.skipIf(!server)("interop: Dart SDK <-> TS SDK on the real sync server", () => {
  const D = dart as DartPeer;
  let dartAccount: DartInfo;
  let tsOnDart: LisoVault; // TS device on the Dart-created account
  let tsAccount: LisoVault; // TS-created account
  let tsPhrase: string;
  let tsPersonal: string;
  const PW_D = "dart account password";
  const PW_T = "ts account password";

  it("(a) Dart creates an account, a folder, a TOTP login and a note", async () => {
    await D.call("open", { name: "d1", serverUrl: server?.url, deviceName: "dart-1" });
    dartAccount = await D.call<DartInfo>("create", {
      name: "d1",
      password: PW_D,
      setupCode: SETUP_CODE,
    });
    const folderId = await D.call<string>("createFolder", { name: "d1", folderName: "Work" });
    await D.call("createItem", {
      name: "d1",
      templateId: "liso.login",
      title: "GitHub",
      values: {
        username: "octocat",
        password: "gh-pw-1",
        website: "https://github.com/login",
        totp: TOTP_JSON,
      },
      urls: ["https://github.com/login"],
      folderId,
    });
    await D.call("createItem", {
      name: "d1",
      templateId: "liso.secure-note",
      title: "Dart note",
    });
    await D.call("sync", { name: "d1" });
    expect(dartAccount.lisoId).toMatch(/^[A-Z2-7]{4}(-[A-Z2-7]{4}){3}$/);
  });

  it("(a) TS recovers it with the phrase, decrypts every record byte for byte, edits and creates", async () => {
    tsOnDart = await vault({ platform: "web", deviceName: "ts-on-dart" });
    await tsOnDart.recoverAccount({ phrase: dartAccount.phrase as string });
    expect(tsOnDart.accountId).toBe(dartAccount.accountId);
    expect(tsOnDart.lisoId).toBe(dartAccount.lisoId.replaceAll("-", ""));
    expect(await tsOnDart.personalVaultId()).toBe(dartAccount.personalVaultId);
    const records = await D.call<DartRecord[]>("records", { name: "d1" });
    expectSameRecords(tsOnDart, records);
    const gh = tsOnDart.items().find((r) => r.payload.title === "GitHub");
    expect(gh).toBeTruthy();
    const item = gh?.payload as ItemRecord;
    expect(fieldValue(item, "username")).toBe("octocat");
    expect(fieldValue(item, "totp")).toMatchObject(TOTP_JSON);
    const work = tsOnDart.list().find((r) => r.payload?.type === "folder");
    expect((work?.payload as FolderRecord | undefined)?.name).toBe("Work");
    expect(item.folder_id).toBe(work?.recordId);
    // Same TOTP code from both SDKs.
    const dartCode = await D.call<string>("totp", {
      name: "d1",
      itemId: item.id,
      fieldId: "totp",
      atMs: AT,
    });
    expect(totp(fieldValue(item, "totp") as never, AT).code).toBe(dartCode);
    // The Dart-made password slot unlocks here too.
    tsOnDart.lock();
    await tsOnDart.unlock(PW_D);

    // Edit the login, create a new one.
    const edited: ItemRecord = {
      ...item,
      title: "GitHub (edited in TS)",
      fields: item.fields.map((f) =>
        f.id === "password" ? ({ ...f, value: "gh-pw-2" } as typeof f) : f,
      ),
      updated_at: Date.now(),
    };
    await tsOnDart.put(dartAccount.personalVaultId, edited);
    await tsOnDart.put(
      dartAccount.personalVaultId,
      login("GitLab", "tanuki", "gl-pw", "https://gitlab.com/users/sign_in", null),
    );
    expect(await tsOnDart.flush()).toBe(2);
  });

  it("(a) Dart syncs and sees both changes", async () => {
    await D.call("sync", { name: "d1" });
    const records = await D.call<DartRecord[]>("records", { name: "d1" });
    const items = itemsByTitle(records);
    expect(items.has("GitHub")).toBe(false);
    const gh = items.get("GitHub (edited in TS)") as ItemRecord;
    expect(fieldValue(gh, "password")).toBe("gh-pw-2");
    const gl = items.get("GitLab") as ItemRecord;
    expect(fieldValue(gl, "username")).toBe("tanuki");
    expect(fieldValue(gl, "totp")).toMatchObject(TOTP_JSON);
    expectSameRecords(tsOnDart, records);
  });

  it("(b) TS creates an account, a folder, a TOTP login and a note", async () => {
    tsAccount = await vault({ platform: "extension", deviceName: "ts-1" });
    const res = await tsAccount.createAccount({ password: PW_T });
    tsPhrase = res.recoveryPhrase;
    tsPersonal = res.personalVaultId;
    const f = folder("Personal stuff");
    await tsAccount.put(tsPersonal, f);
    await tsAccount.put(
      tsPersonal,
      login("Mail", "alice", "mail-pw-1", "https://mail.example.com", f.id),
    );
    const now = Date.now();
    const note = buildItemFromTemplate({
      template: packs.template("liso.secure-note") as never,
      templateRef: packs.templateRef("liso.secure-note") as ItemRecord["template"],
      values: {},
      title: "TS note",
      now,
    });
    await tsAccount.put(tsPersonal, note);
    expect(await tsAccount.flush()).toBe(4); // vault_meta, folder, login, note
  });

  it("(b) Dart recovers it, decrypts every record, edits one, creates one; TS sees both", async () => {
    await D.call("open", { name: "d2", serverUrl: server?.url, deviceName: "dart-2" });
    const info = await D.call<DartInfo>("recover", { name: "d2", phrase: tsPhrase });
    expect(info.accountId).toBe(tsAccount.accountId);
    expect(info.personalVaultId).toBe(tsPersonal);
    expect(info.lisoId.replaceAll("-", "")).toBe(tsAccount.lisoId);
    const records = await D.call<DartRecord[]>("records", { name: "d2" });
    expect(records.length).toBe(4);
    expectSameRecords(tsAccount, records);
    // The TS-made password slot unlocks on Dart.
    await D.call("unlock", { name: "d2", password: PW_T });
    const mail = itemsByTitle(records).get("Mail") as ItemRecord;
    const dartCode = await D.call<string>("totp", {
      name: "d2",
      itemId: mail.id,
      fieldId: "totp",
      atMs: AT,
    });
    expect(totp(fieldValue(mail, "totp") as never, AT).code).toBe(dartCode);

    await D.call("editItem", {
      name: "d2",
      itemId: mail.id,
      title: "Mail (edited in Dart)",
      fields: { password: "mail-pw-2" },
    });
    await D.call("createItem", {
      name: "d2",
      templateId: "liso.login",
      title: "Bank",
      values: { username: "alice-bank", password: "bank-pw", website: "https://bank.example" },
      urls: ["https://bank.example"],
      folderId: mail.folder_id,
    });
    await D.call("sync", { name: "d2" });

    await tsAccount.syncOnce();
    const titles = tsAccount.items().map((r) => r.payload.title);
    expect(titles).toContain("Mail (edited in Dart)");
    expect(titles).toContain("Bank");
    const edited = tsAccount.items().find((r) => r.payload.title === "Mail (edited in Dart)");
    expect(fieldValue(edited?.payload as ItemRecord, "password")).toBe("mail-pw-2");
    // Dart kept the old secret in the password history; TS decodes it.
    expect((edited?.payload as ItemRecord | undefined)?.password_history[0]?.value).toBe(
      "mail-pw-1",
    );
    expectSameRecords(tsAccount, await D.call<DartRecord[]>("records", { name: "d2" }));
  });

  it("(c) QR pairing: Dart approver -> TS new device", async () => {
    const t3 = await vault({ platform: "web", deviceName: "ts-paired" });
    const p = await t3.startPairing();
    const approver = await D.call<{ code: string; platform: string }>("approvePairing", {
      name: "d1",
      qrText: p.qrText,
    });
    expect(approver.platform).toBe("web");
    expect(approver.code).toMatch(/^\d{6}$/);
    const finished = t3.finishPairing(p);
    const verdicts: boolean[] = [];
    p.on("verdict", (v) => verdicts.push(v.ok));
    // One wrong code first, then the right one.
    const wrong = approver.code === "000000" ? "111111" : "000000";
    p.submitCode(wrong);
    await new Promise((r) => setTimeout(r, 500));
    p.submitCode(`${approver.code.slice(0, 3)} ${approver.code.slice(3)}`);
    await finished;
    await D.call("approveDone", { name: "d1" });
    expect(verdicts).toEqual([false, true]);
    expect(t3.accountId).toBe(dartAccount.accountId);
    expect(t3.items().map((r) => r.payload.title)).toContain("GitLab");
    expectSameRecords(t3, await D.call<DartRecord[]>("records", { name: "d1" }));
    t3.lock();
    await t3.unlock(PW_D);
  });

  it("(c) QR pairing: TS approver -> Dart new device", async () => {
    await D.call("open", {
      name: "d3",
      serverUrl: server?.url,
      deviceName: "dart-paired",
      platform: "macos",
    });
    const qrText = await D.call<string>("startPairing", { name: "d3" });
    const { session, approve } = await tsAccount.approvePairing(qrText);
    expect(session.peer.platform).toBe("macos");
    const approved = approve();
    const ok = await D.call<boolean>("submitCode", { name: "d3", code: session.code });
    expect(ok).toBe(true);
    const info = await D.call<DartInfo>("pairingDone", { name: "d3" });
    await approved;
    expect(info.accountId).toBe(tsAccount.accountId);
    expect(info.personalVaultId).toBe(tsPersonal);
    const records = await D.call<DartRecord[]>("records", { name: "d3" });
    expect(itemsByTitle(records).has("Bank")).toBe(true);
    expectSameRecords(tsAccount, records);
    await D.call("unlock", { name: "d3", password: PW_T });
  });

  it("(d) files: Dart uploads (2 parts), TS downloads; TS uploads, Dart downloads", async () => {
    const size = 9 * 1024 * 1024 + 12345;
    const data = new Uint8Array(size);
    for (let i = 0; i < size; i++) data[i] = (i * 31 + 7) & 0xff;
    const hex = (b: Uint8Array) => Buffer.from(b).toString("hex");
    const fileId = await D.call<string>("uploadFile", { name: "d1", fileName: "big.bin", size });
    await D.call("sync", { name: "d1" });
    await tsOnDart.syncOnce();
    const v = dartAccount.personalVaultId;
    expect(tsOnDart.listFiles(v).map((m) => m.file_id)).toContain(fileId);
    const got = await tsOnDart.downloadFile(v, fileId);
    expect(got.length).toBe(size);
    expect(hex(got)).toBe(hex(data));
    expect(hex(await tsOnDart.downloadFileRange(v, fileId, 70000, 100))).toBe(
      hex(data.subarray(70000, 70100)),
    );

    const mine = await tsOnDart.uploadFile(v, data, { name: "from-ts.bin" });
    expect(await tsOnDart.flush()).toBe(1);
    await D.call("sync", { name: "d1" });
    const d = await D.call<{ size: number; sha256: string; range: string }>("downloadFile", {
      name: "d1",
      fileId: mine.file_id,
    });
    expect(d.size).toBe(size);
    expect(d.sha256).toBe(mine.sha256_plaintext);
    expect(d.range).toBe(hex(data.subarray(70000, 70100)));
  });

  it("(e) TS-owned shared vault: Dart accepts the signed invite, both write, TS rotates the key", async () => {
    const shared = await tsAccount.createVault("shared", { name: "Family" });
    const first = await tsAccount.put(
      shared,
      login("Netflix", "family", "nf-pw", "https://netflix.com", null),
    );
    await tsAccount.flush();
    await tsAccount.inviteMember(shared, dartAccount.accountId, "editor");
    const accepted = await D.call<string[]>("acceptInvites", { name: "d1" });
    expect(accepted).toEqual([shared]);
    let records = (await D.call<DartRecord[]>("records", { name: "d1" })).filter(
      (r) => r.vault_id === shared,
    );
    expect(records.map((r) => r.record_id)).toContain(first);
    expectSameRecords(tsAccount, records);
    await D.call("createItem", {
      name: "d1",
      vaultId: shared,
      templateId: "liso.secure-note",
      title: "Note from Dart",
    });
    await D.call("sync", { name: "d1" });
    await tsAccount.pull(shared);
    expect(tsAccount.items({ vaultId: shared }).map((r) => r.payload.title)).toContain(
      "Note from Dart",
    );

    // TS (owner) rotates; old records are re-encrypted under epoch 2; Dart opens the new key,
    // signed by the owner, and reads everything.
    await tsAccount.rotateVaultKey(shared);
    await D.call("sync", { name: "d1" });
    expect(await D.call<number>("vaultEpoch", { name: "d1", vaultId: shared })).toBe(2);
    records = (await D.call<DartRecord[]>("records", { name: "d1" })).filter(
      (r) => r.vault_id === shared,
    );
    expect(records.length).toBe(3); // vault_meta, Netflix, note
    expectSameRecords(tsAccount, records);
    await D.call("createItem", {
      name: "d1",
      vaultId: shared,
      templateId: "liso.secure-note",
      title: "Epoch 2 note",
    });
    await D.call("sync", { name: "d1" });
    await tsAccount.pull(shared);
    expect(tsAccount.items({ vaultId: shared }).map((r) => r.payload.title)).toContain(
      "Epoch 2 note",
    );
  });

  it("(f) Dart-owned shared vault: TS accepts, Dart rotates the key, then removes TS", async () => {
    const team = await D.call<string>("createSharedVault", { name: "d1", vaultName: "Team" });
    await D.call("createItem", {
      name: "d1",
      vaultId: team,
      templateId: "liso.secure-note",
      title: "Team note",
    });
    await D.call("sync", { name: "d1" });
    await D.call("invite", { name: "d1", vaultId: team, lisoId: tsAccount.lisoId });
    const invites = await tsAccount.listInvites();
    const inv = invites.find((i) => i.vault_id === team);
    expect(inv).toBeTruthy();
    const inviter = await tsAccount.api.accountLookup({ account_id: dartAccount.accountId });
    expect(inviter.liso_id).toBe(dartAccount.lisoId.replaceAll("-", ""));
    await tsAccount.acceptInvite(inv as never, inviter.identity_pubkey);
    expect(tsAccount.items({ vaultId: team }).map((r) => r.payload.title)).toContain("Team note");
    const tsNote = await tsAccount.put(
      team,
      login("Team login", "team", "t-pw", "https://team.example", null),
    );
    await tsAccount.flush();

    await D.call("rotateKey", { name: "d1", vaultId: team });
    await tsAccount.syncOnce();
    const vi = (await tsAccount.vaultInfos()).find((v) => v.vaultId === team);
    expect(vi?.currentEpoch).toBe(2);
    expect(vi?.keysLoaded).toBe(true);
    expectSameRecords(
      tsAccount,
      (await D.call<DartRecord[]>("records", { name: "d1" })).filter((r) => r.vault_id === team),
    );
    expect(tsAccount.get(team, tsNote)?.payload).toBeTruthy();

    await D.call("removeMember", { name: "d1", vaultId: team, accountId: tsAccount.accountId });
    await tsAccount.syncOnce();
    expect((await tsAccount.vaultInfos()).some((v) => v.vaultId === team)).toBe(false);
    expect(await D.call<number>("vaultEpoch", { name: "d1", vaultId: team })).toBe(3);
  });

  // ---------------------------------------------------------------- post-quantum flows

  let dartPhrase2: string; // d1's phrase after rotation (j)
  let tsPhrase2: string; // tsAccount's phrase after rotation (j)
  let mallory: LisoVault; // an unrelated account whose keys a hostile proxy swaps in (k)

  it("(g) v3 invites: both SDKs compute the same Safety Number v2 and Liso ID, both ways", async () => {
    // Identity keys as each side sees them; Liso IDs recomputed from the keys on the other side.
    const dartKeys = await D.call<DartKeys>("keys", { name: "d1" });
    const dartWireId = dartAccount.lisoId.replaceAll("-", "");
    expect(dartKeys.lisoId).toBe(dartWireId);
    expect(lisoId(unb64(dartKeys.identityPubkey), unb64(dartKeys.pqIdentityPubkey))).toBe(
      dartAccount.lisoId,
    );
    const ts = tsAccount.account as NonNullable<LisoVault["account"]>;
    expect(ts.liso_id).toBe(tsAccount.lisoId);
    expect(
      lisoId(unb64(ts.identity_pubkey), unb64(ts.pq_identity_pubkey)).replaceAll("-", ""),
    ).toBe(tsAccount.lisoId);

    // TS -> Dart: TS looks Dart up by the Liso ID it was given, invites; Dart verifies the invite.
    const v1 = await tsAccount.createVault("shared", { name: "SN check" });
    await tsAccount.flush();
    const dartPinned = await tsAccount.lookupIdentity({ liso_id: dartAccount.lisoId });
    expect(dartPinned).toMatchObject({
      account_id: dartAccount.accountId,
      liso_id: dartWireId,
      identity_pubkey: dartKeys.identityPubkey,
      pq_identity_pubkey: dartKeys.pqIdentityPubkey,
      pq_sharing_pubkey: dartKeys.pqSharingPubkey,
    });
    const snTs = tsAccount.safetyNumber(dartPinned);
    expect(snTs).toMatch(SAFETY_NUMBER);
    expect(snTs.length).toBe(47);
    await tsAccount.inviteMember(v1, dartAccount.accountId, "viewer");
    const pending = await D.call<DartPendingInvite[]>("pendingInvites", { name: "d1" });
    const inv = pending.find((p) => p.vaultId === v1) as DartPendingInvite;
    expect(inv).toBeTruthy();
    expect(inv.inviterAccountId).toBe(tsAccount.accountId);
    expect(inv.inviterLisoId).toBe(tsAccount.lisoId);
    expect(inv.safetyNumber).toBe(snTs);
    expect(
      await D.call<string>("safetyNumber", { name: "d1", accountId: tsAccount.accountId }),
    ).toBe(snTs);
    for (const e of Object.values(inv.entries)) {
      expect(e.length).toBe(V3_ENTRY_CHARS);
      expect(unb64(e)[0]).toBe(0x03);
    }
    expect(await D.call<string[]>("acceptInvites", { name: "d1" })).toEqual([v1]);

    // Dart -> TS: Dart invites by TS's Liso ID; TS gets the same number from the invite's signer.
    const v2 = await D.call<string>("createSharedVault", { name: "d1", vaultName: "SN back" });
    await D.call("sync", { name: "d1" });
    await D.call("invite", { name: "d1", vaultId: v2, lisoId: tsAccount.lisoId, role: "viewer" });
    const tsInv = (await tsAccount.listInvites()).find((i) => i.vault_id === v2);
    expect(tsInv).toBeTruthy();
    for (const e of Object.values(tsInv?.sealed_vault_keys ?? {}))
      expect(e.length).toBe(V3_ENTRY_CHARS);
    const inviter = await tsAccount.lookupIdentity({
      account_id: tsInv?.inviter_account_id as string,
    });
    expect(inviter.liso_id).toBe(dartWireId);
    expect(tsAccount.safetyNumber(inviter)).toBe(snTs);
    expect(
      safetyNumberV2(
        unb64(inviter.identity_pubkey),
        unb64(inviter.pq_identity_pubkey),
        unb64(ts.identity_pubkey),
        unb64(ts.pq_identity_pubkey),
      ),
    ).toBe(snTs);
    const dartView = await D.call<DartIdentity>("identity", {
      name: "d1",
      accountId: tsAccount.accountId,
    });
    expect(dartView).toMatchObject({
      liso_id: tsAccount.lisoId,
      identity_pubkey: ts.identity_pubkey,
      pq_identity_pubkey: ts.pq_identity_pubkey,
      pq_sharing_pubkey: ts.pq_sharing_pubkey,
      trust: "verified",
    });
    await tsAccount.acceptInvite(
      tsInv as never,
      inviter.identity_pubkey,
      inviter.pq_identity_pubkey,
    );
    expect((await tsAccount.vaultInfos()).some((v) => v.vaultId === v2)).toBe(true);
  });

  it("(h) armored signed messages v2: TS signs -> Dart verifies, Dart signs -> TS verifies; tampering fails", async () => {
    const msg = "I, the owner of this Liso ID, approve transfer #42.\nLine two: ünïcødé ✓";
    const ts = tsAccount.account as NonNullable<LisoVault["account"]>;
    const dartKeys = await D.call<DartKeys>("keys", { name: "d1" });

    const fromTs = tsAccount.signMessage(msg);
    const vd = await D.call<{ message: string; signer: string; alg: string }>("verifyText", {
      armored: fromTs,
      expectedPublicKey: ts.identity_pubkey,
      expectedPqPublicKey: ts.pq_identity_pubkey,
    });
    expect(vd).toMatchObject({ message: msg, signer: tsAccount.lisoId, alg: "ed25519+ml-dsa-65" });
    // CRLF line endings verify too (SPEC §17.1 normalizes them).
    await D.call("verifyText", { armored: fromTs.replaceAll("\n", "\r\n") });

    const fromDart = await D.call<string>("signText", { name: "d1", message: msg });
    const vt = verifyArmoredText(fromDart, {
      expectedPublicKey: dartKeys.identityPubkey,
      expectedPqPublicKey: dartKeys.pqIdentityPubkey,
    });
    expect(vt.message).toBe(msg);
    expect(vt.signer).toBe(dartAccount.lisoId);
    expect(vt.quantumSafe).toBe(true);

    const meta = (armored: string) =>
      JSON.parse(armored.split("\n").find((l) => l.startsWith("{")) as string) as Record<
        string,
        unknown
      >;
    const withMeta = (armored: string, m: Record<string, unknown>) =>
      armored
        .split("\n")
        .map((l) => (l.startsWith("{") ? JSON.stringify(m) : l))
        .join("\n");
    const tamperings = (armored: string, other: string) => {
      const m = meta(armored);
      const o = meta(other);
      return {
        "message edited": armored.replace("#42", "#43"),
        "ed25519 signature from another signer": withMeta(armored, { ...m, sig: o.sig }),
        "ML-DSA-65 signature from another signer": withMeta(armored, { ...m, pq_sig: o.pq_sig }),
        "both keys and signatures swapped to another signer": withMeta(armored, {
          ...m,
          pubkey: o.pubkey,
          pq_pubkey: o.pq_pubkey,
        }),
        "classical v1 downgrade": withMeta(armored, {
          v: 1,
          alg: "ed25519",
          signer: m.signer,
          pubkey: m.pubkey,
          sig: m.sig,
        }),
        "ML-DSA-65 part stripped": withMeta(armored, {
          ...m,
          pq_pubkey: undefined,
          pq_sig: undefined,
        }),
      };
    };
    // A second signer (the Dart-created account signs a different message) for cross-splicing.
    const otherFromDart = await D.call<string>("signText", { name: "d1", message: "other" });
    const otherFromTs = tsAccount.signMessage("other");
    for (const [what, bad] of Object.entries(tamperings(fromTs, otherFromDart))) {
      await expect(D.call("verifyText", { armored: bad }), `dart: ${what}`).rejects.toThrow(
        /dart verifyText: Liso(Sdk|Unsupported)Exception/,
      );
    }
    for (const [what, bad] of Object.entries(tamperings(fromDart, otherFromTs))) {
      expect(() => verifyArmoredText(bad), `ts: ${what}`).toThrow(LisoCryptoError);
    }
    // Pinning the expected signer: a valid signature by someone else is refused on both sides.
    await expect(
      D.call("verifyText", { armored: otherFromDart, expectedPublicKey: ts.identity_pubkey }),
    ).rejects.toThrow(/does not match expected key/);
    expect(() =>
      verifyArmoredText(otherFromTs, { expectedPqPublicKey: dartKeys.pqIdentityPubkey }),
    ).toThrow(LisoCryptoError);
  });

  it("(i) emergency access: Dart grantor -> TS contact; confirm, request, approve, TS decrypts", async () => {
    const g = await D.call<EmergencyGrant>("emInvite", {
      name: "d1",
      lisoId: tsAccount.lisoId,
      waitDays: 7,
    });
    expect(g.status).toBe("invited");
    const mine = (await tsAccount.api.emergencyGranted()).grants.find(
      (x) => x.grant_id === g.grant_id,
    );
    expect(mine?.grantor_account_id).toBe(dartAccount.accountId);
    await expect(
      D.call("emConfirm", { name: "d1", grantId: g.grant_id }),
      "confirm before the contact accepted",
    ).rejects.toThrow(/conflict|confirmed/);
    expect((await tsAccount.api.emergencyAccept(g.grant_id)).grant.status).toBe("accepted");

    // Both sides compare the same Safety Number before keys move.
    const grantor = await tsAccount.lookupIdentity({ account_id: dartAccount.accountId });
    expect(
      await D.call<string>("emSafetyNumber", { name: "d1", accountId: tsAccount.accountId }),
    ).toBe(tsAccount.safetyNumber(grantor));

    const confirmed = await D.call<EmergencyGrant>("emConfirm", {
      name: "d1",
      grantId: g.grant_id,
    });
    expect(confirmed.status).toBe("confirmed");
    const owned = await D.call<string[]>("emOwnedVaults", { name: "d1" });
    expect(owned).toContain(dartAccount.personalVaultId);
    expect(new Set(confirmed.keys?.map((k) => k.vault_id))).toEqual(new Set(owned));

    // Nothing is released before a request is approved.
    await expect(tsAccount.api.emergencyVaults(g.grant_id)).rejects.toMatchObject({
      code: "forbidden",
    });
    expect((await tsAccount.api.emergencyRequest(g.grant_id)).grant.status).toBe(
      "recovery_requested",
    );
    await expect(tsAccount.api.emergencyVaults(g.grant_id)).rejects.toMatchObject({
      code: "forbidden",
    });
    const approved = await D.call<EmergencyGrant>("emApprove", { name: "d1", grantId: g.grant_id });
    expect(approved.status).toBe("recovery_approved");

    const opened = await openEmergencyFrom(tsAccount, g.grant_id, grantor);
    expect(new Set(opened.keys())).toEqual(new Set(owned));
    const dartRecords = (await D.call<DartRecord[]>("records", { name: "d1" })).filter((r) =>
      owned.includes(r.vault_id),
    );
    let n = 0;
    for (const r of dartRecords) {
      const got = opened.get(r.vault_id)?.get(r.record_id);
      expect(got, `${r.record_type} ${r.record_id}`).toBeTruthy();
      expect(bytes(got as RecordPayload)).toBe(bytes(r.payload));
      n++;
    }
    expect(n).toBe([...opened.values()].reduce((a, m) => a + m.size, 0));
    expect(
      [...(opened.get(dartAccount.personalVaultId)?.values() ?? [])].some(
        (p) => p.type === "item" && p.title === "GitLab",
      ),
    ).toBe(true);

    // The released entries open only with the grantor as signer (not with the contact's own key).
    const released = await tsAccount.api.emergencyVaults(g.grant_id);
    const [vaultId, entry] = (() => {
      const v = released.vaults[0] as (typeof released.vaults)[number];
      return [v.vault_id, Object.entries(v.sealed_vault_keys)[0] as [string, string]];
    })();
    const ks = keysetOf(tsAccount);
    try {
      expect(() =>
        openSharedVaultKey(ks, uuidToBytes(vaultId), Number(entry[0]), entry[1], [
          { identityPublicKey: ks.identityPublicKey, pqIdentityPublicKey: ks.pqIdentityPublicKey },
        ]),
      ).toThrow(LisoCryptoError);
    } finally {
      wipeAccountKeyset(ks);
    }
  });

  it("(i) emergency access: TS grantor -> Dart contact; confirm, request, approve, Dart decrypts", async () => {
    const { grant } = await tsAccount.api.emergencyInvite({
      grantee_account_id: dartAccount.accountId,
      wait_days: 3,
    });
    const seen = (await D.call<EmergencyGrant[]>("emGranted", { name: "d1" })).find(
      (x) => x.grant_id === grant.grant_id,
    );
    expect(seen?.grantor_account_id).toBe(tsAccount.accountId);
    await D.call("emAccept", { name: "d1", grantId: grant.grant_id });

    // TS verifies the contact by Liso ID and compares Safety Numbers with Dart.
    const contact = await tsAccount.lookupIdentity({ liso_id: dartAccount.lisoId });
    expect(
      await D.call<string>("emSafetyNumber", { name: "d1", accountId: tsAccount.accountId }),
    ).toBe(tsAccount.safetyNumber(contact));
    const entries = await emergencyEntriesFrom(tsAccount, contact);
    const owned = (await tsAccount.storage.listVaults())
      .filter((v) => v.owner_account_id === tsAccount.accountId)
      .map((v) => v.vault_id);
    expect(owned).toContain(tsPersonal);
    expect(new Set(entries.map((e) => e.vault_id))).toEqual(new Set(owned));
    for (const e of entries) expect(e.entry.length).toBe(V3_ENTRY_CHARS);
    const confirmed = await uploadEmergencyKeys(tsAccount.api, grant.grant_id, entries, {
      confirm: true,
    });
    expect(confirmed?.grant.status).toBe("confirmed");

    await expect(D.call("emOpen", { name: "d1", grantId: grant.grant_id })).rejects.toThrow(
      /forbidden|not been granted/,
    );
    expect(
      (await D.call<EmergencyGrant>("emRequest", { name: "d1", grantId: grant.grant_id })).status,
    ).toBe("recovery_requested");
    expect((await tsAccount.api.emergencyApprove(grant.grant_id)).grant.status).toBe(
      "recovery_approved",
    );

    const snap = await D.call<DartEmergencySnapshot>("emOpen", {
      name: "d1",
      grantId: grant.grant_id,
    });
    expect(snap.grantorLisoId).toBe(tsAccount.lisoId);
    expect(new Set(snap.vaults.map((v) => v.vault_id))).toEqual(new Set(owned));
    let n = 0;
    for (const v of snap.vaults) {
      expect(v.unreadable, v.vault_id).toBe(0);
      for (const r of v.records) {
        const mine = tsAccount.get(v.vault_id, r.record_id);
        expect(mine?.payload, `${v.vault_id}/${r.record_id}`).toBeTruthy();
        expect(bytes(mine?.payload as RecordPayload)).toBe(bytes(r.payload));
        n++;
      }
    }
    const tsCount = owned.reduce(
      (a, id) => a + tsAccount.list(id).filter((r) => r.payload).length,
      0,
    );
    expect(n).toBe(tsCount);
    expect(
      snap.vaults
        .find((v) => v.vault_id === tsPersonal)
        ?.records.some((r) => r.payload.type === "item" && r.payload.title === "Bank"),
    ).toBe(true);
  });

  it("(j) Dart rotates its recovery phrase: the old one is refused, the new one recovers in TS, TS devices keep working", async () => {
    const before = await D.call<{ recoveryAuthPubkey: string }>("refreshAccount", { name: "d1" });
    dartPhrase2 = await D.call<string>("rotateRecovery", { name: "d1" });
    expect(dartPhrase2.split(" ")).toHaveLength(24);
    expect(await D.call<boolean>("verifyRecovery", { name: "d1", phrase: dartPhrase2 })).toBe(true);
    expect(
      await D.call<boolean>("verifyRecovery", { name: "d1", phrase: dartAccount.phrase }),
    ).toBe(false);
    const after = await D.call<{ recoveryAuthPubkey: string; pqRecoveryAuthPubkey: string }>(
      "refreshAccount",
      { name: "d1" },
    );
    expect(after.recoveryAuthPubkey).not.toBe(before.recoveryAuthPubkey);

    const stale = await vault({ deviceName: "ts-old-phrase" });
    await expect(
      stale.recoverAccount({ phrase: dartAccount.phrase as string }),
    ).rejects.toMatchObject({ code: "unauthorized" });
    expect(stale.isEnrolled).toBe(false);

    const fresh = await vault({ deviceName: "ts-new-phrase" });
    await fresh.recoverAccount({ phrase: dartPhrase2 });
    expect(fresh.accountId).toBe(dartAccount.accountId);
    expectSameRecords(fresh, await D.call<DartRecord[]>("records", { name: "d1" }));
    expect(fresh.account?.recovery_auth_pubkey).toBe(after.recoveryAuthPubkey);
    expect(fresh.account?.pq_recovery_auth_pubkey).toBe(after.pqRecoveryAuthPubkey);

    // The TS device enrolled before the rotation keeps syncing, unlocking and writing.
    const info = await tsOnDart.refreshAccount();
    expect(info.recovery_auth_pubkey).toBe(after.recoveryAuthPubkey);
    tsOnDart.lock();
    await tsOnDart.unlock(PW_D);
    await tsOnDart.put(
      dartAccount.personalVaultId,
      login("After Dart rotation", "rot", "rot-pw", "https://rot.example", null),
    );
    expect(await tsOnDart.flush()).toBe(1);
    await D.call("sync", { name: "d1" });
    expect(
      itemsByTitle(await D.call<DartRecord[]>("records", { name: "d1" })).has(
        "After Dart rotation",
      ),
    ).toBe(true);
    await fresh.syncOnce();
    expect(fresh.items().map((r) => r.payload.title)).toContain("After Dart rotation");
  });

  it("(j) TS rotates its recovery phrase: Dart recovers with the new one, the old one is refused, Dart devices keep working", async () => {
    const { recoveryPhrase } = await tsAccount.rotateRecoveryPhrase({ words: 12 });
    tsPhrase2 = recoveryPhrase;
    expect(tsPhrase2.split(" ")).toHaveLength(12);

    await D.call("open", { name: "d4", serverUrl: server?.url, deviceName: "dart-old-phrase" });
    await expect(D.call("recover", { name: "d4", phrase: tsPhrase })).rejects.toThrow(
      /dart recover: LisoAuthException/,
    );
    await D.call("close", { name: "d4" });

    await D.call("open", { name: "d5", serverUrl: server?.url, deviceName: "dart-new-phrase" });
    const info = await D.call<DartInfo>("recover", { name: "d5", phrase: tsPhrase2 });
    expect(info.accountId).toBe(tsAccount.accountId);
    expectSameRecords(tsAccount, await D.call<DartRecord[]>("records", { name: "d5" }));
    await D.call("unlock", { name: "d5", password: PW_T });

    // d2 (enrolled before the rotation) keeps working and sees the new recovery slot.
    await D.call("sync", { name: "d2" });
    const acc = await D.call<{ recoveryAuthPubkey: string }>("refreshAccount", { name: "d2" });
    expect(acc.recoveryAuthPubkey).toBe(tsAccount.account?.recovery_auth_pubkey);
    expect(await D.call<boolean>("verifyRecovery", { name: "d2", phrase: tsPhrase2 })).toBe(true);
    expect(await D.call<boolean>("verifyRecovery", { name: "d2", phrase: tsPhrase })).toBe(false);
    await D.call("unlock", { name: "d2", password: PW_T });
    await D.call("createItem", {
      name: "d2",
      templateId: "liso.secure-note",
      title: "After TS rotation",
    });
    await D.call("sync", { name: "d2" });
    await tsAccount.syncOnce();
    expect(tsAccount.items().map((r) => r.payload.title)).toContain("After TS rotation");
    await D.call("sync", { name: "d5" });
    expect(
      itemsByTitle(await D.call<DartRecord[]>("records", { name: "d5" })).has("After TS rotation"),
    ).toBe(true);
    await D.call("close", { name: "d5" });
  });

  it("(k) a proxy swapping a pinned PQ identity or PQ sharing key in lookups: both SDKs refuse", async () => {
    mallory = await vault({ deviceName: "mallory" });
    await mallory.createAccount({ password: "mallory password" });
    const attacker = keysetOf(mallory);
    const proxy = await startProxy(server?.url as string);
    try {
      // --- TS client behind the proxy, observing the Dart-created account.
      const tsP = await vault({ serverUrl: proxy.url, deviceName: "ts-behind-proxy" });
      await tsP.recoverAccount({ phrase: tsPhrase2 });
      const pinned = await tsP.lookupIdentity({ account_id: dartAccount.accountId });
      expect(pinned.liso_id).toBe(dartAccount.lisoId.replaceAll("-", ""));
      for (const mode of ["pq-sharing", "pq-identity", "resigned"] as const) {
        proxy.tamper = forgeLookup(mode, attacker);
        const err = await tsP.lookupIdentity({ account_id: dartAccount.accountId }).catch((e) => e);
        expect(err, `ts ${mode} by account id`).toBeInstanceOf(LisoCryptoError);
        expect((err as LisoCryptoError).code).toBe("auth_failed");
        await expect(
          tsP.lookupIdentity({ liso_id: dartAccount.lisoId }),
          `ts ${mode} by Liso ID`,
        ).rejects.toMatchObject({ code: "auth_failed" });
        // The pinned keys are what stays in use: no silent re-pin.
        proxy.tamper = null;
        expect(await tsP.resolveIdentity(dartAccount.accountId)).toEqual(pinned);
      }
      // An account this device never pinned (here its own) is still refused when looked up by
      // Liso ID and the server swaps in other keys.
      proxy.tamper = forgeLookup("resigned", attacker);
      await expect(
        tsP.lookupIdentity({ liso_id: tsAccount.lisoId as string }),
      ).rejects.toMatchObject({
        code: "auth_failed",
      });
      proxy.tamper = null;
      expect(await tsP.lookupIdentity({ account_id: dartAccount.accountId })).toEqual(pinned);

      // --- Dart client behind the proxy, observing the TS-created account.
      await D.call("open", { name: "dp", serverUrl: proxy.url, deviceName: "dart-behind-proxy" });
      await D.call("recover", { name: "dp", phrase: dartPhrase2 });
      const ts = tsAccount.account as NonNullable<LisoVault["account"]>;
      const before = await D.call<DartIdentity>("refreshIdentity", {
        name: "dp",
        accountId: tsAccount.accountId,
      });
      expect(before).toMatchObject({
        liso_id: tsAccount.lisoId,
        identity_pubkey: ts.identity_pubkey,
        pq_identity_pubkey: ts.pq_identity_pubkey,
        pq_sharing_pubkey: ts.pq_sharing_pubkey,
      });
      for (const mode of ["pq-sharing", "pq-identity", "resigned"] as const) {
        proxy.tamper = forgeLookup(mode, attacker);
        await expect(
          D.call("refreshIdentity", { name: "dp", accountId: tsAccount.accountId }),
          `dart ${mode} by account id`,
        ).rejects.toThrow(/dart refreshIdentity: Liso(IdentityChanged|Security)Exception/);
        await expect(
          D.call("lookupLisoId", { name: "dp", lisoId: tsAccount.lisoId }),
          `dart ${mode} by Liso ID`,
        ).rejects.toThrow(/dart lookupLisoId: LisoSecurityException/);
        // Features that need the contact's keys refuse too.
        await expect(
          D.call("emInvite", { name: "dp", lisoId: tsAccount.lisoId }),
          `dart ${mode} emergency invite`,
        ).rejects.toThrow(/dart emInvite: LisoSecurityException/);
      }
      proxy.tamper = null;
      const after = await D.call<DartIdentity>("identity", {
        name: "dp",
        accountId: tsAccount.accountId,
      });
      // The pinned keys did not change; the swapped identity is recorded as `changed`, never adopted.
      expect(after).toMatchObject({
        identity_pubkey: ts.identity_pubkey,
        pq_identity_pubkey: ts.pq_identity_pubkey,
        pq_sharing_pubkey: ts.pq_sharing_pubkey,
        trust: "changed",
        changed_identity_pubkey: b64(attacker.identityPublicKey),
        changed_pq_identity_pubkey: b64(attacker.pqIdentityPublicKey),
        changed_pq_sharing_pubkey: b64(attacker.pqSharingPublicKey),
      });
      // The Safety Number Dart now shows is the one of the swapped keys, so it no longer matches
      // what the real account computes: the user sees the change instead of a silent re-pin.
      const shown = await D.call<string>("emSafetyNumber", {
        name: "dp",
        accountId: tsAccount.accountId,
      });
      const dartPinned = await tsAccount.resolveIdentity(dartAccount.accountId);
      expect(shown).toMatch(SAFETY_NUMBER);
      expect(shown).not.toBe(tsAccount.safetyNumber(dartPinned));
      expect(proxy.tampered).toBeGreaterThanOrEqual(13);
    } finally {
      await D.call("close", { name: "dp" }).catch(() => undefined);
      wipeAccountKeyset(attacker);
      await proxy.close();
    }
  });

  it("(l) the server refuses classical-only registration, enrollment, sessions and vault key entries", async () => {
    const results: ProbeResult[] = [];
    const PQ_REG = [
      "pq_sharing_pubkey",
      "pq_identity_pubkey",
      "pq_recovery_auth_pubkey",
      "pq_key_binding_sig",
      "pq_recovery_signature",
    ];
    const stripDevicePq = (d: Record<string, unknown>) => {
      delete (d.statement as Record<string, unknown>).pq_device_pubkey;
      delete d.pq_identity_signature;
      delete d.pq_device_signature;
    };

    // 1. Registration without PQ keys (all, each one, the device's) or with zeroed PQ signatures.
    const reg = await vault({
      deviceName: "classical-register",
      fetch: probingFetch(
        [
          {
            method: "POST",
            path: /^\/v1\/accounts$/,
            variants: [
              {
                name: "no PQ keys at all",
                mutate: (b) => {
                  for (const k of PQ_REG) delete b[k];
                  stripDevicePq(b.device as Record<string, unknown>);
                },
              },
              ...PQ_REG.map((k) => ({
                name: `without ${k}`,
                mutate: (b: Record<string, unknown>) => {
                  delete b[k];
                },
              })),
              {
                name: "device without a PQ device key",
                mutate: (b) => stripDevicePq(b.device as Record<string, unknown>),
              },
              {
                name: "zeroed pq_key_binding_sig",
                mutate: (b) => {
                  b.pq_key_binding_sig = zeroB64(3309);
                },
              },
              {
                name: "zeroed pq_recovery_signature",
                mutate: (b) => {
                  b.pq_recovery_signature = zeroB64(3309);
                },
              },
            ],
          },
        ],
        results,
      ),
    });
    await reg.createAccount({ password: "classical probe" });
    expect(reg.isEnrolled).toBe(true);

    // 2. Device enrollment without a PQ device key or PQ signatures.
    const storage = new MemoryStorage();
    const enr = await vault({
      storage,
      deviceName: "classical-enroll",
      fetch: probingFetch(
        [
          {
            method: "POST",
            path: /^\/v1\/devices\/enroll$/,
            variants: [
              { name: "no PQ device key or PQ signatures", mutate: stripDevicePq },
              {
                name: "without pq_device_pubkey",
                mutate: (b) => {
                  delete (b.statement as Record<string, unknown>).pq_device_pubkey;
                },
              },
              {
                name: "without the PQ signatures",
                mutate: (b) => {
                  delete b.pq_identity_signature;
                  delete b.pq_device_signature;
                },
              },
              {
                name: "zeroed pq_device_signature",
                mutate: (b) => {
                  b.pq_device_signature = zeroB64(3309);
                },
              },
              {
                name: "zeroed pq_identity_signature",
                mutate: (b) => {
                  b.pq_identity_signature = zeroB64(3309);
                },
              },
            ],
          },
        ],
        results,
      ),
    });
    await enr.recoverAccount({ phrase: tsPhrase2 });
    expect(enr.accountId).toBe(tsAccount.accountId);
    enr.dispose();

    // 3. Session renewal signed with Ed25519 only (the device key is enrolled and valid).
    const probes: Probe[] = [
      {
        method: "POST",
        path: /^\/v1\/auth\/session$/,
        variants: [
          {
            name: "Ed25519 signature only",
            mutate: (b) => {
              delete b.pq_signature;
            },
          },
          {
            name: "empty pq_signature",
            mutate: (b) => {
              b.pq_signature = "";
            },
          },
          {
            name: "zeroed pq_signature",
            mutate: (b) => {
              b.pq_signature = zeroB64(3309);
            },
          },
        ],
      },
    ];
    const ses = await vault({ storage, fetch: probingFetch(probes, results) });
    await ses.unlock(PW_T);
    await ses.syncOnce();
    expect(probes).toHaveLength(0);

    // 4. Old v1 (169-byte) and v2 (1284-byte) shared vault key entries in vault creation, invites,
    //    key rotation and emergency key uploads.
    const entryVariants = [169, 1284].map((n) => ({
      name: `${n}-byte vault key entry`,
      mutate: (b: Record<string, unknown>) => replaceEntries(b, randomB64(n)),
    }));
    probes.push(
      { method: "POST", path: /^\/v1\/vaults$/, variants: entryVariants },
      { method: "POST", path: /^\/v1\/vaults\/[^/]+\/invites$/, variants: entryVariants },
      { method: "POST", path: /^\/v1\/vaults\/[^/]+\/rotate$/, variants: entryVariants },
      {
        method: "POST",
        path: /^\/v1\/emergency\/contacts\/[^/]+\/confirm$/,
        variants: entryVariants,
      },
    );
    const shared = await ses.createVault("shared", { name: "Classical probe" });
    await ses.flush();
    await ses.inviteMember(shared, mallory.accountId as string, "viewer");
    await ses.rotateVaultKey(shared);
    const { grant } = await ses.api.emergencyInvite({
      grantee_account_id: mallory.accountId as string,
      wait_days: 1,
    });
    await mallory.api.emergencyAccept(grant.grant_id);
    const contact = await ses.lookupIdentity({ account_id: mallory.accountId as string });
    const entries = await emergencyEntriesFrom(ses, contact);
    expect(
      (await uploadEmergencyKeys(ses.api, grant.grant_id, entries, { confirm: true }))?.grant
        .status,
    ).toBe("confirmed");
    expect(probes).toHaveLength(0);
    await ses.api.emergencyRevoke(grant.grant_id);

    // Every classical-only or old-format variant was refused with a 4xx, and every original passed.
    expect(results).toHaveLength(9 + 5 + 3 + 8);
    for (const r of results) {
      // Missing or malformed PQ fields fail validation; zeroed PQ signatures fail verification.
      const expected = r.name.includes("vault key entry")
        ? ["validation_failed"]
        : r.name.includes("zeroed")
          ? ["invalid_signature", "unauthorized"]
          : ["validation_failed"];
      expect(r.status, r.name).toBeGreaterThanOrEqual(400);
      expect(r.status, r.name).toBeLessThan(500);
      expect(expected, `${r.name}: ${r.status} ${r.code}`).toContain(r.code);
    }
  });
});
