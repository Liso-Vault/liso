// Cross-SDK interop against the real sync server (wrangler dev): the Dart SDK (dart/liso_sdk,
// driven through tool/interop_peer.dart) and this TS SDK create, recover, read, write and pair
// the same accounts. Run with:
//
//     pnpm --filter @liso/sync-ts test:interop
//
// Skips with a message when wrangler or the Dart SDK is unavailable.
import { type ChildProcessWithoutNullStreams, spawn, spawnSync } from "node:child_process";
import { createInterface } from "node:readline";
import {
  encodeRecordPlaintext,
  type FolderRecord,
  type ItemRecord,
  type RecordPayload,
} from "@liso/contracts";
import { afterAll, describe, expect, it } from "vitest";
import {
  buildItemFromTemplate,
  LisoVault,
  type LisoVaultOptions,
  MemoryStorage,
  totp,
  uuidv7,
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
const KDF = { memKib: 8192, iterations: 1 };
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
    clientVersion: "2.0.0",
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
});
