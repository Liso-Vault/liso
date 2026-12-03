// SPDX-License-Identifier: AGPL-3.0-only
// "Unlock with Passkey" (SPEC §4.6): enrolment, unlock, missing PRF, the 14-day rule, wipe on
// sign-out and sender checks. MOCK: `navigator.credentials` is a fake authenticator whose PRF is
// HMAC-SHA256(per-credential secret, salt); the slot crypto and the engine are real.
import { createHmac, randomBytes } from "node:crypto";
import { MemoryStorage } from "@liso/sync-ts";
import { beforeEach, describe, expect, it } from "vitest";
import { fakeBrowser } from "wxt/testing/fake-browser";
import { BackgroundEngine } from "../src/background/engine.ts";
import { type RuntimeSender, route } from "../src/background/router.ts";
import type { StatusData, UiRequest } from "../src/lib/messages.ts";
import {
  PASSWORD_MAX_AGE_MS,
  type PasskeyListData,
  passwordFresh,
  rpIdCandidates,
  rpIdForServer,
} from "../src/lib/passkeys.ts";
import { ApiError } from "../src/ui/api.ts";
import { type Call, enrollPasskey, unlockWithPasskey } from "../src/ui/passkey-flow.ts";
import { b64, type CredentialsLike, passkeySupported } from "../src/ui/webauthn.ts";
import { offlineAccount, offlineVaultFactory, PASSWORD, packs } from "./helpers.ts";

type PrfMode = "results" | "enabled" | "none" | "short";

type Any = any;

/** MOCK authenticator: one secret per credential; PRF = HMAC(secret, salt). */
class FakeAuthenticator implements CredentialsLike {
  readonly secrets = new Map<string, Buffer>();
  mode: PrfMode = "results";
  /** Which credential the user "picks" on get (default: the first allowed). */
  pick: string | null = null;
  /** False simulates a different authenticator (e.g. a security key) for each create. */
  honourExclude = true;
  /** Override the PRF output returned by get (attack / bug simulation). */
  forcePrf: Uint8Array | null = null;
  createCalls: Any[] = [];
  getCalls: Any[] = [];

  private prf(id: string, salt: Uint8Array): ArrayBuffer {
    const out = createHmac("sha256", this.secrets.get(id) as Buffer)
      .update(salt)
      .digest();
    return new Uint8Array(out).buffer;
  }

  private cred(id: string, prf: Any) {
    const raw = Buffer.from(id, "base64url");
    return {
      rawId: new Uint8Array(raw).buffer,
      authenticatorAttachment: "platform",
      response: { getTransports: () => ["internal"] },
      getClientExtensionResults: () => ({ prf }),
    };
  }

  async create(options: unknown): Promise<unknown> {
    const pk = (options as Any).publicKey;
    this.createCalls.push(pk);
    for (const ex of pk.excludeCredentials as { id: Uint8Array }[]) {
      if (this.honourExclude && this.secrets.has(b64(ex.id)))
        throw Object.assign(new Error("exists"), { name: "InvalidStateError" });
    }
    const id = b64(new Uint8Array(randomBytes(16)));
    this.secrets.set(id, randomBytes(32));
    const salt = pk.extensions.prf.eval.first as Uint8Array;
    const prf =
      this.mode === "results"
        ? { enabled: true, results: { first: this.prf(id, salt) } }
        : this.mode === "enabled"
          ? { enabled: true }
          : this.mode === "short"
            ? { enabled: true, results: { first: new Uint8Array(16).buffer } }
            : {};
    return this.cred(id, prf);
  }

  async get(options: unknown): Promise<unknown> {
    const pk = (options as Any).publicKey;
    this.getCalls.push(pk);
    const allowed = (pk.allowCredentials as { id: Uint8Array }[]).map((c) => b64(c.id));
    const id = this.pick ?? allowed.find((a) => this.secrets.has(a));
    if (!id || !allowed.includes(id) || !this.secrets.has(id))
      throw Object.assign(new Error("no credential"), { name: "NotAllowedError" });
    if (this.mode === "none") return this.cred(id, {});
    if (this.mode === "short") return this.cred(id, { results: { first: new ArrayBuffer(16) } });
    const prfIn = pk.extensions.prf;
    const salt = (prfIn.evalByCredential?.[id]?.first ?? prfIn.eval?.first) as Uint8Array;
    const first = this.forcePrf ? new Uint8Array(this.forcePrf).buffer : this.prf(id, salt);
    return this.cred(id, { results: { first } });
  }
}

let storage: MemoryStorage;
let pkStore: MemoryStorage;
let now: number;
let engine: BackgroundEngine;
let auth: FakeAuthenticator;

const page = (): RuntimeSender => ({
  id: fakeBrowser.runtime.id,
  url: fakeBrowser.runtime.getURL("/options.html"),
});
const content = (): RuntimeSender => ({
  id: fakeBrowser.runtime.id,
  url: "https://evil.example/",
  frameId: 0,
  tab: { id: 1, url: "https://evil.example/" },
});

const call: Call = async <T>(req: UiRequest): Promise<T> => {
  const r = await route(engine, req, page());
  if (!r.ok) throw new ApiError(r.error);
  return r.data as T;
};

function newEngine(): BackgroundEngine {
  return new BackgroundEngine({
    clipboard: { write: async () => undefined },
    openVault: offlineVaultFactory(storage),
    passkeyStore: pkStore,
    now: () => now,
    packs: packs(),
  });
}

async function unlockedWithPasskey(): Promise<PasskeyListData> {
  await engine.init();
  await engine.unlock(PASSWORD);
  return enrollPasskey(auth, call, PASSWORD);
}

beforeEach(async () => {
  storage = new MemoryStorage();
  pkStore = new MemoryStorage();
  await offlineAccount(storage);
  now = Date.UTC(2026, 11, 1, 12);
  auth = new FakeAuthenticator();
  engine = newEngine();
});

describe("policy helpers", () => {
  it("uses the server host as rp id and refuses IP addresses", () => {
    expect(rpIdForServer("https://api.lisovault.com")).toBe("api.lisovault.com");
    expect(rpIdForServer("https://Sync.Example.com:8443/x")).toBe("sync.example.com");
    expect(rpIdForServer("http://localhost:8787")).toBe("localhost");
    expect(rpIdForServer("http://127.0.0.1:8787")).toBeNull();
    expect(rpIdForServer("https://[::1]/")).toBeNull();
    expect(rpIdForServer(null)).toBeNull();
    expect(rpIdForServer("not a url")).toBeNull();
  });

  it("applies the 14-day rule with a 5-minute clock-skew guard", () => {
    const t0 = 1_000_000_000_000;
    expect(passwordFresh(t0, t0)).toBe(true);
    expect(passwordFresh(t0, t0 + PASSWORD_MAX_AGE_MS)).toBe(true);
    expect(passwordFresh(t0, t0 + PASSWORD_MAX_AGE_MS + 1)).toBe(false);
    expect(passwordFresh(t0 + 4 * 60_000, t0)).toBe(true);
    expect(passwordFresh(t0 + 6 * 60_000, t0)).toBe(false);
    expect(passwordFresh(null, t0)).toBe(false);
  });
});

describe("rp id on lisovault.com", () => {
  async function onServer(url: string) {
    const acct = (await storage.getMeta<Record<string, unknown>>("account")) as Record<
      string,
      unknown
    >;
    await storage.setMeta("account", { ...acct, server_url: url });
  }
  function grant(granted: boolean) {
    (fakeBrowser.permissions as unknown as { contains: unknown }).contains = async (p: {
      origins?: string[];
    }) => granted && (p.origins ?? []).every((o) => o === "https://lisovault.com/*");
  }

  it("lists the candidates for a lisovault.com subdomain", () => {
    expect(rpIdCandidates("https://api.lisovault.com")).toEqual([
      "api.lisovault.com",
      "lisovault.com",
    ]);
    expect(rpIdCandidates("https://lisovault.com")).toEqual(["lisovault.com"]);
    expect(rpIdCandidates("https://notlisovault.com")).toEqual(["notlisovault.com"]);
    expect(rpIdCandidates("http://127.0.0.1")).toEqual([]);
  });

  it("uses lisovault.com only when the extension already holds that host permission", async () => {
    await onServer("https://api.lisovault.com");
    grant(true);
    expect((await unlockedWithPasskey()).rpId).toBe("lisovault.com");
    expect(auth.createCalls[0].rp.id).toBe("lisovault.com");
    await engine.lock();
    expect((await unlockWithPasskey(auth, call)).unlocked).toBe(true);
    expect(auth.getCalls.at(-1).rpId).toBe("lisovault.com");
  });

  it("falls back to the server host without that permission", async () => {
    await onServer("https://api.lisovault.com");
    grant(false);
    expect((await unlockedWithPasskey()).rpId).toBe("api.lisovault.com");
    expect(auth.createCalls[0].rp.id).toBe("api.lisovault.com");
  });
});

describe("feature detection", () => {
  it("follows getClientCapabilities, then the platform authenticator check", async () => {
    const creds = { credentials: {} };
    expect(await passkeySupported({ navigator: creds })).toBe(false);
    expect(await passkeySupported({ PublicKeyCredential: {}, navigator: {} })).toBe(false);
    const caps = (prf: boolean | undefined, uvpa = true) => ({
      PublicKeyCredential: {
        getClientCapabilities: async () => (prf === undefined ? {} : { "extension:prf": prf }),
        isUserVerifyingPlatformAuthenticatorAvailable: async () => uvpa,
      },
      navigator: creds,
    });
    expect(await passkeySupported(caps(true))).toBe(true);
    expect(await passkeySupported(caps(false))).toBe(false);
    expect(await passkeySupported(caps(undefined, true))).toBe(true);
    expect(await passkeySupported(caps(undefined, false))).toBe(false);
  });
});

describe("enrolment", () => {
  it("adds a passkey after the master password, with PRF requested at create", async () => {
    const list = await unlockedWithPasskey();
    expect(list.rpId).toBe("sync.invalid");
    expect(list.passwordFresh).toBe(true);
    expect(list.passkeys).toHaveLength(1);
    expect(list.passkeys[0]?.attachment).toBe("platform");
    const pk = auth.createCalls[0];
    expect(pk.rp.id).toBe("sync.invalid");
    expect(pk.authenticatorSelection).toEqual({
      userVerification: "required",
      residentKey: "preferred",
    });
    expect(pk.pubKeyCredParams.map((p: { alg: number }) => p.alg)).toEqual([-7, -257]);
    expect(pk.challenge).toHaveLength(32);
    expect(pk.user.id).toHaveLength(32);
    expect(pk.extensions.prf.eval.first).toHaveLength(32);
    expect(auth.getCalls).toHaveLength(0);
    // The enrolment ticket is single-use and gone.
    expect(await fakeBrowser.storage.session.get("liso.passkeyEnroll")).toEqual({});
  });

  it("excludes credentials already enrolled and uses a fresh salt per passkey", async () => {
    await unlockedWithPasskey();
    // The same authenticator refuses (excludeCredentials), and nothing is stored.
    await expect(enrollPasskey(auth, call, PASSWORD)).rejects.toMatchObject({
      code: "passkey_exists",
    });
    expect((await call<PasskeyListData>({ type: "passkey.list" })).passkeys).toHaveLength(1);
    auth.honourExclude = false; // another authenticator
    const list = await enrollPasskey(auth, call, PASSWORD);
    expect(list.passkeys).toHaveLength(2);
    const [a, b] = [auth.createCalls[0], auth.createCalls[2]];
    expect(b.excludeCredentials).toHaveLength(1);
    expect(b64(b.excludeCredentials[0].id)).toBe(list.passkeys[0]?.id);
    expect(b64(a.extensions.prf.eval.first)).not.toBe(b64(b.extensions.prf.eval.first));
  });

  it("refuses a wrong master password and needs the vault unlocked", async () => {
    await engine.init();
    await expect(enrollPasskey(auth, call, PASSWORD)).rejects.toMatchObject({ code: "locked" });
    await engine.unlock(PASSWORD);
    await expect(enrollPasskey(auth, call, "nope")).rejects.toMatchObject({
      code: "wrong_password",
    });
    expect(auth.createCalls).toHaveLength(0);
  });

  it("falls back to get() when create reports prf.enabled without results", async () => {
    auth.mode = "enabled";
    await engine.init();
    await engine.unlock(PASSWORD);
    auth.mode = "enabled";
    const list = await (async () => {
      // create: enabled only; the follow-up get returns results.
      const orig = auth.get.bind(auth);
      auth.get = async (o) => {
        auth.mode = "results";
        return orig(o);
      };
      return enrollPasskey(auth, call, PASSWORD);
    })();
    expect(list.passkeys).toHaveLength(1);
    expect(auth.getCalls).toHaveLength(1);
    const g = auth.getCalls[0];
    expect(g.userVerification).toBe("required");
    expect(b64(g.allowCredentials[0].id)).toBe(list.passkeys[0]?.id);
    expect(b64(g.extensions.prf.eval.first)).toBe(
      b64(auth.createCalls[0].extensions.prf.eval.first),
    );
    // And it unlocks.
    await engine.lock();
    expect((await unlockWithPasskey(auth, call)).unlocked).toBe(true);
  });

  it("stores nothing when the authenticator gives no PRF output", async () => {
    await engine.init();
    await engine.unlock(PASSWORD);
    for (const mode of ["none", "short"] as const) {
      auth.mode = mode;
      await expect(enrollPasskey(auth, call, PASSWORD)).rejects.toMatchObject({
        code: "passkey_no_prf",
      });
    }
    expect((await call<PasskeyListData>({ type: "passkey.list" })).passkeys).toEqual([]);
    expect(await pkStore.getMeta("passkeys")).toBeUndefined();
    expect(await fakeBrowser.storage.session.get("liso.passkeyEnroll")).toEqual({});
  });

  it("refuses a finish without a fresh ticket", async () => {
    await engine.init();
    await engine.unlock(PASSWORD);
    const begin = await call<{ ticket: string }>({
      type: "passkey.enrollBegin",
      password: PASSWORD,
    });
    now += 6 * 60_000;
    await expect(
      call({
        type: "passkey.enrollFinish",
        ticket: begin.ticket,
        credentialId: "AAAA",
        prfOutput: b64(new Uint8Array(32)),
        attachment: null,
      }),
    ).rejects.toMatchObject({ code: "passkey_ticket" });
    await expect(
      call({
        type: "passkey.enrollFinish",
        ticket: "forged",
        credentialId: "AAAA",
        prfOutput: b64(new Uint8Array(32)),
        attachment: null,
      }),
    ).rejects.toMatchObject({ code: "passkey_ticket" });
  });

  it("keeps slots device-local: never in storage.local or storage.sync", async () => {
    await unlockedWithPasskey();
    const rec = (await pkStore.getMeta<{ slots: { slot: string }[] }>("passkeys")) as {
      slots: { slot: string }[];
    };
    const slot = rec.slots[0]?.slot as string;
    expect(slot.length).toBeGreaterThan(40);
    expect(JSON.stringify(await fakeBrowser.storage.local.get(null))).not.toContain(slot);
    expect(JSON.stringify(await fakeBrowser.storage.sync.get(null))).not.toContain(slot);
    expect(JSON.stringify(await storage.getMeta("account"))).not.toContain(slot);
  });
});

describe("unlock", () => {
  it("unlocks with the passkey through the AMK path (and survives a worker restart)", async () => {
    await unlockedWithPasskey();
    await engine.lock();
    expect((await engine.status()).unlocked).toBe(false);
    const st = await unlockWithPasskey(auth, call);
    expect(st.unlocked).toBe(true);
    const g = auth.getCalls.at(-1);
    expect(g.userVerification).toBe("required");
    expect(g.rpId).toBe("sync.invalid");
    // The session blob is written like a password unlock: a restarted worker resumes.
    engine = newEngine();
    await engine.init();
    expect((await engine.status()).unlocked).toBe(true);
  });

  it("uses evalByCredential with each credential's own salt when several are enrolled", async () => {
    await unlockedWithPasskey();
    auth.honourExclude = false; // a second authenticator
    const list = await enrollPasskey(auth, call, PASSWORD);
    await engine.lock();
    auth.pick = list.passkeys[1]?.id as string;
    expect((await unlockWithPasskey(auth, call)).unlocked).toBe(true);
    const g = auth.getCalls.at(-1);
    expect(g.allowCredentials).toHaveLength(2);
    expect(g.extensions.prf.eval).toBeUndefined();
    const keys = Object.keys(g.extensions.prf.evalByCredential).sort();
    expect(keys).toEqual(list.passkeys.map((p) => p.id).sort());
    expect(b64(g.extensions.prf.evalByCredential[keys[0] as string].first)).not.toBe(
      b64(g.extensions.prf.evalByCredential[keys[1] as string].first),
    );
  });

  it("refuses a wrong PRF output and stays locked", async () => {
    await unlockedWithPasskey();
    await engine.lock();
    auth.forcePrf = new Uint8Array(32).fill(7);
    await expect(unlockWithPasskey(auth, call)).rejects.toMatchObject({ code: "passkey_failed" });
    expect((await engine.status()).unlocked).toBe(false);
    expect(await fakeBrowser.storage.session.get("liso.session")).toEqual({});
  });

  it("reports a missing PRF output on get", async () => {
    await unlockedWithPasskey();
    await engine.lock();
    auth.mode = "none";
    await expect(unlockWithPasskey(auth, call)).rejects.toMatchObject({ code: "passkey_no_prf" });
  });

  it("says when no passkey is enrolled", async () => {
    await engine.init();
    await expect(unlockWithPasskey(auth, call)).rejects.toMatchObject({ code: "passkey_none" });
  });
});

describe("14-day master-password rule", () => {
  it("refuses passkey unlock after 14 days without the master password", async () => {
    await unlockedWithPasskey();
    await engine.lock();
    now += PASSWORD_MAX_AGE_MS + 60_000;
    expect((await call<PasskeyListData>({ type: "passkey.list" })).passwordFresh).toBe(false);
    await expect(unlockWithPasskey(auth, call)).rejects.toMatchObject({ code: "passkey_expired" });
    // A direct unlock message (skipping unlockBegin) is refused too.
    await expect(
      call({
        type: "passkey.unlock",
        credentialId: (await call<PasskeyListData>({ type: "passkey.list" })).passkeys[0]
          ?.id as string,
        prfOutput: b64(new Uint8Array(32)),
      }),
    ).rejects.toMatchObject({ code: "passkey_expired" });
    // The master password resets the clock.
    await engine.unlock(PASSWORD);
    await engine.lock();
    expect((await unlockWithPasskey(auth, call)).unlocked).toBe(true);
  });

  it("refuses passkey unlock when the clock moved back more than 5 minutes", async () => {
    await unlockedWithPasskey();
    await engine.lock();
    now -= 10 * 60_000;
    await expect(unlockWithPasskey(auth, call)).rejects.toMatchObject({ code: "passkey_expired" });
  });

  it("passkey unlock does not reset the clock", async () => {
    await unlockedWithPasskey();
    await engine.lock();
    now += PASSWORD_MAX_AGE_MS - 60_000;
    await unlockWithPasskey(auth, call);
    await engine.lock();
    now += 2 * 60_000;
    await expect(unlockWithPasskey(auth, call)).rejects.toMatchObject({ code: "passkey_expired" });
  });
});

describe("wipe", () => {
  it("deletes every passkey slot and the last-password time on sign-out", async () => {
    await unlockedWithPasskey();
    auth.honourExclude = false; // a second authenticator
    await enrollPasskey(auth, call, PASSWORD);
    expect(await pkStore.getMeta("passkeys")).toBeDefined();
    await call({ type: "signout" });
    expect(await pkStore.getMeta("passkeys")).toBeUndefined();
    expect(await pkStore.getMeta("lastPasswordAt")).toBeUndefined();
  });

  it("wipes leftover slots when the device holds no account (revoked or cleared)", async () => {
    await unlockedWithPasskey();
    await storage.clear();
    engine = newEngine();
    await engine.init();
    expect(await pkStore.getMeta("passkeys")).toBeUndefined();
  });

  it("removes one passkey (unlocked only)", async () => {
    await unlockedWithPasskey();
    auth.honourExclude = false; // a second authenticator
    const list = await enrollPasskey(auth, call, PASSWORD);
    const id = list.passkeys[0]?.id as string;
    const after = await call<PasskeyListData>({ type: "passkey.remove", id });
    expect(after.passkeys.map((p) => p.id)).not.toContain(id);
    await engine.lock();
    await expect(
      call({ type: "passkey.remove", id: after.passkeys[0]?.id as string }),
    ).rejects.toMatchObject({ code: "locked" });
  });
});

describe("message sender checks", () => {
  const msgs: UiRequest[] = [
    { type: "passkey.list" },
    { type: "passkey.enrollBegin", password: PASSWORD },
    { type: "passkey.unlockBegin" },
    { type: "passkey.unlock", credentialId: "AAAA", prfOutput: b64(new Uint8Array(32)) },
    { type: "passkey.remove", id: "AAAA" },
    { type: "passkey.enrollCancel" },
  ];

  it("refuses passkey messages from content scripts and foreign senders", async () => {
    await engine.init();
    await engine.unlock(PASSWORD);
    for (const m of msgs) {
      expect(await route(engine, m, content())).toEqual({ ok: false, error: "forbidden" });
      expect(
        await route(engine, m, { id: "other-extension", url: "chrome-extension://x/" }),
      ).toEqual({ ok: false, error: "forbidden" });
    }
  });

  it("rejects malformed PRF outputs and credential ids", async () => {
    await engine.init();
    for (const prfOutput of ["", "short", `${b64(new Uint8Array(32))}=`, "!".repeat(43)]) {
      expect(
        await route(engine, { type: "passkey.unlock", credentialId: "AAAA", prfOutput }, page()),
      ).toEqual({ ok: false, error: "bad_request" });
    }
    expect(
      await route(
        engine,
        {
          type: "passkey.unlock",
          credentialId: "a".repeat(2000),
          prfOutput: b64(new Uint8Array(32)),
        },
        page(),
      ),
    ).toEqual({ ok: false, error: "bad_request" });
  });

  it("answers status unchanged for a passkey unlock when already unlocked", async () => {
    await unlockedWithPasskey();
    const st = await call<StatusData>({
      type: "passkey.unlock",
      credentialId: "AAAA",
      prfOutput: b64(new Uint8Array(32)),
    });
    expect(st.unlocked).toBe(true);
  });
});
