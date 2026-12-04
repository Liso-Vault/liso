import { type AccountInfo, signingBytes } from "@liso/contracts";
import {
  createRecoverySlot,
  generateAccountKeyset,
  generateMldsa65KeyPair,
  generateSigningKeyPair,
  lisoId,
  mldsa65Verify,
  randomBytes,
  ready,
  sha256,
  uuidToBytes,
  verifyDetached,
} from "@liso/crypto-ts";
import { beforeAll, describe, expect, it } from "vitest";
import {
  AccountSocket,
  ApiClient,
  b64,
  buildBundle,
  decodePairingGrant,
  encodePairingGrant,
  generateDeviceKeyPair,
  LisoApiError,
  newPairingCode,
  pairingCodeMac,
  RecordIndex,
  signAccountKeyBinding,
  unb64,
  type WebSocketLike,
  wrapKeyset,
} from "../src/index.js";

beforeAll(async () => {
  await ready();
});

const ACC = "0193a5c0-0000-7abc-8def-000000000aaa";
const DEV = "0193a5c0-0000-7abc-8def-000000000ddd";
const CH = b64(new Uint8Array(64).fill(3));

function jsonRes(status: number, body: unknown, headers: Record<string, string> = {}) {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "Content-Type": "application/json", ...headers },
  });
}

describe("ApiClient", () => {
  it("signs challenges with both device keys, renews expired tokens, retries once and wipes on dispose", async () => {
    const kp = generateDeviceKeyPair();
    let now = 1_000_000;
    let sessions = 0;
    const calls: string[] = [];
    const fetch = async (url: string, init?: RequestInit) => {
      const path = new URL(url).pathname;
      calls.push(`${init?.method} ${path}`);
      if (path === "/v1/auth/challenge")
        return jsonRes(200, { challenge: CH, expires_at: now + 120_000 });
      if (path === "/v1/auth/session") {
        const body = JSON.parse(String(init?.body));
        const msg = signingBytes("auth", { challenge: CH, account_id: ACC, device_id: DEV });
        expect(verifyDetached(unb64(body.signature), msg, kp.publicKey)).toBe(true);
        expect(mldsa65Verify(unb64(body.pq_signature), msg, kp.pqPublicKey)).toBe(true);
        sessions++;
        return jsonRes(200, {
          access_token: `token-number-${sessions}-xxxxxxxx`,
          token_type: "Bearer",
          expires_at: now + 300_000,
          account_id: ACC,
          device_id: DEV,
        });
      }
      if (path === "/v1/devices") {
        const auth = (init?.headers as Record<string, string> | undefined)?.Authorization;
        if (auth === "Bearer token-number-1-xxxxxxxx" && sessions === 1 && now > 1_100_000)
          return jsonRes(401, { error: { code: "token_expired", message: "expired" } });
        return jsonRes(200, { devices: [] }, { "X-Liso-Min-Client-Version": "2.1.0" });
      }
      return jsonRes(404, { error: { code: "not_found", message: "nope" } });
    };
    const api = new ApiClient({
      serverUrl: "https://sync.test/",
      fetch,
      now: () => now,
      renewMarginMs: 0,
    });
    api.setCredential({
      accountId: ACC,
      deviceId: DEV,
      deviceSecretKey: kp.secretKey,
      pqDeviceSecretKey: kp.pqSecretKey,
    });
    expect(await api.devices()).toEqual({ devices: [] });
    expect(sessions).toBe(1);
    await api.devices(); // token still valid: no new session
    expect(sessions).toBe(1);
    now = 1_200_000; // server says expired although the client thinks it is valid
    await api.devices();
    expect(sessions).toBe(2);
    expect(api.minClientVersion).toBe("2.1.0");
    await expect(api.vault("0193a5c0-0000-7abc-8def-000000000001")).rejects.toMatchObject({
      code: "not_found",
      status: 404,
    });
    api.dispose();
    expect(api.hasCredential).toBe(false);
    expect(kp.secretKey.every((b) => b === 0)).toBe(true);
    expect(kp.pqSecretKey.every((b) => b === 0)).toBe(true);
  });

  it("returns 409 mutation batches as data, maps network errors and bad bodies", async () => {
    const batch = { vault_id: ACC, seq: 3, results: [] };
    let mode = "ok";
    const fetch = async (url: string) => {
      if (mode === "net") throw new TypeError("offline");
      if (mode === "html") return new Response("<html>", { status: 502 });
      if (url.includes("/challenge")) return jsonRes(200, { challenge: CH, expires_at: 9e15 });
      if (url.includes("/session"))
        return jsonRes(200, {
          access_token: "t".repeat(20),
          token_type: "Bearer",
          expires_at: 9e15,
          account_id: ACC,
          device_id: DEV,
        });
      return jsonRes(409, batch);
    };
    const api = new ApiClient({ serverUrl: "https://sync.test", fetch });
    api.setCredential({
      accountId: ACC,
      deviceId: DEV,
      deviceSecretKey: generateSigningKeyPair().secretKey,
      pqDeviceSecretKey: generateMldsa65KeyPair().secretKey,
    });
    expect(await api.mutate(ACC, { mutations: [] as never })).toEqual(batch);
    mode = "net";
    await expect(api.meta()).rejects.toMatchObject({ code: "network" });
    mode = "html";
    const err = await api.meta().catch((e) => e);
    expect(err).toBeInstanceOf(LisoApiError);
    expect(err.code).toBe("bad_response");
  });

  it("builds ws URLs", () => {
    const api = new ApiClient({
      serverUrl: "https://sync.test",
      fetch: async () => jsonRes(200, {}),
    });
    expect(api.accountSocketUrl(ACC, DEV)).toBe(
      `wss://sync.test/v1/ws?account_id=${ACC}&device_id=${DEV}`,
    );
    expect(api.pairingSocketUrl("ab")).toBe("wss://sync.test/v1/pairing/ab/ws");
  });
});

class FakeWs implements WebSocketLike {
  static all: FakeWs[] = [];
  readyState = 0;
  sent: unknown[] = [];
  private l: Record<string, ((e: never) => void)[]> = {};
  constructor(readonly url: string) {
    FakeWs.all.push(this);
    setTimeout(() => {
      this.readyState = 1;
      this.fire("open", undefined);
    }, 0);
  }
  addEventListener(t: string, fn: (e: never) => void) {
    const list = this.l[t] ?? [];
    list.push(fn);
    this.l[t] = list;
  }
  fire(t: string, e: unknown) {
    for (const f of this.l[t] ?? []) f(e as never);
  }
  send(d: string) {
    this.sent.push(JSON.parse(d));
  }
  close(code = 1000, reason = "") {
    this.readyState = 3;
    this.fire("close", { code, reason });
  }
  serverSend(m: unknown) {
    this.fire("message", { data: JSON.stringify(m) });
  }
}

const tick = (ms = 5) => new Promise((r) => setTimeout(r, ms));

describe("AccountSocket", () => {
  it("authenticates first, emits events, reconnects, stops on revocation", async () => {
    FakeWs.all = [];
    const api = {
      accessToken: async () => "tok",
      accountSocketUrl: () => "wss://x/v1/ws",
    } as unknown as ApiClient;
    const s = new AccountSocket({
      api,
      accountId: ACC,
      deviceId: DEV,
      webSocket: (u) => new FakeWs(u),
      minBackoffMs: 5,
      maxBackoffMs: 10,
    });
    const events: string[] = [];
    s.on("open", () => events.push("open"));
    s.on("event", (e) => events.push(e.type));
    s.on("revoked", () => events.push("revoked"));
    s.start();
    await tick();
    const ws1 = FakeWs.all[0] as FakeWs;
    expect(ws1.sent[0]).toEqual({ type: "auth", token: "tok" });
    ws1.serverSend({ type: "auth_ok", account_id: ACC, device_id: DEV });
    expect(s.connected).toBe(true);
    ws1.serverSend({ type: "vault_changed", vault_id: ACC, seq: 1, records: [], pull: true });
    ws1.close(1006, "gone");
    await tick(30);
    expect(FakeWs.all.length).toBe(2);
    const ws2 = FakeWs.all[1] as FakeWs;
    ws2.serverSend({ type: "auth_ok", account_id: ACC, device_id: DEV });
    ws2.serverSend({ type: "device_revoked", device_id: DEV, revoked_at: 5 });
    ws2.close(4001, "device revoked");
    await tick(30);
    expect(FakeWs.all.length).toBe(2);
    expect(events).toEqual(["open", "vault_changed", "open", "revoked", "device_revoked"]);
    s.stop();
  });
});

describe("RecordIndex search", () => {
  it("matches every term, ranks title over notes, skips sensitive fields", () => {
    const idx = new RecordIndex();
    const mk = (id: string, title: string, extra: Record<string, unknown> = {}) =>
      idx.set({
        vaultId: "v",
        recordId: id,
        recordType: "item",
        rev: 1,
        pending: false,
        payload: {
          type: "item",
          schema: 1,
          id,
          template: {
            pack_id: "dev.liso.core-vault",
            template_id: "liso.login",
            template_version: 1,
          },
          title,
          fields: [
            { type: "textField", id: "username", sensitive: false, value: "octocat" },
            { type: "password", id: "password", sensitive: true, value: "hunter2" },
          ],
          urls: [{ url: "https://github.com/login", match: "domain" }],
          app_ids: [],
          tags: ["work"],
          folder_id: null,
          favorite: false,
          protected: false,
          trashed_at: null,
          notes: "",
          attachments: [],
          password_history: [],
          created_at: 1,
          updated_at: 1,
          ...extra,
        } as never,
      });
    mk("a", "GitHub");
    mk("b", "Bank", { notes: "github recovery codes" });
    mk("c", "Old github", { trashed_at: 3 });
    expect(idx.search("github").map((h) => h.record.recordId)).toEqual(["a", "b"]);
    expect(idx.search("octocat work").map((h) => h.record.recordId)).toEqual(["b", "a"]); // tie: by title
    expect(idx.search("hunter2")).toEqual([]);
    expect(idx.search("github", { includeTrashed: true }).length).toBe(3);
    idx.clear();
    expect(idx.list()).toEqual([]);
  });
});

describe("pairing helpers", () => {
  it("makes 6-digit codes, binds the MAC to the v2 transcript, round-trips the v2 grant", () => {
    for (let i = 0; i < 50; i++) expect(newPairingCode()).toMatch(/^\d{6}$/);
    const pid = "a".repeat(64);
    const t = {
      pairing_id: pid,
      kem: "xwing" as const,
      eph_pub_hash: b64(sha256(new Uint8Array(1216).fill(1))),
      platform: "extension" as const,
    };
    const mac = pairingCodeMac("123456", t);
    expect(b64(mac)).toBe(b64(pairingCodeMac("123456", { ...t })));
    expect(b64(mac)).not.toBe(b64(pairingCodeMac("123457", t)));
    expect(b64(mac)).not.toBe(b64(pairingCodeMac("123456", { ...t, platform: "ios" })));
    const ks = generateAccountKeyset();
    const amk = randomBytes(32);
    const binding = signAccountKeyBinding(ACC, ks);
    const account: AccountInfo = {
      account_id: ACC,
      liso_id: lisoId(ks.identityPublicKey, ks.pqIdentityPublicKey).replaceAll("-", ""),
      identity_pubkey: b64(ks.identityPublicKey),
      recovery_auth_pubkey: b64(ks.identityPublicKey),
      pq_sharing_pubkey: b64(ks.pqSharingPublicKey),
      pq_identity_pubkey: b64(ks.pqIdentityPublicKey),
      pq_recovery_auth_pubkey: b64(ks.pqIdentityPublicKey),
      ...binding,
      bundle: buildBundle({
        recoverySlot: createRecoverySlot({
          recoveryKek: randomBytes(32),
          amk,
          accountId: uuidToBytes(ACC),
        }),
        wrappedKeyset: wrapKeyset(amk, ks, uuidToBytes(ACC)),
      }),
      bundle_version: 1,
      is_admin: false,
      created_at: 1,
    };
    // The account is required to encode (the approver fetches it when left out).
    expect(() => encodePairingGrant({ pairingId: pid, accountId: ACC, amk, keyset: ks })).toThrow();
    const g = decodePairingGrant(
      encodePairingGrant({ pairingId: pid, accountId: ACC, amk, keyset: ks, account }),
      pid,
    );
    expect(g.pairingId).toBe(pid);
    expect(g.accountId).toBe(ACC);
    expect(b64(g.amk)).toBe(b64(amk));
    expect(b64(g.keyset.identityPublicKey)).toBe(b64(ks.identityPublicKey));
    expect(b64(g.keyset.pqIdentityPublicKey)).toBe(b64(ks.pqIdentityPublicKey));
    expect(g.account?.bundle_version).toBe(1);
    expect(() =>
      decodePairingGrant(
        encodePairingGrant({ pairingId: pid, accountId: ACC, amk, keyset: ks, account }),
        "b".repeat(64),
      ),
    ).toThrow(/pairing_failed/);
  });
});
