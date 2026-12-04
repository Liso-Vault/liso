// Approver-side pairing gate (SPEC §15.7): the grant is released only on a local MAC match, and
// the approver enforces its own attempt limit whatever a (possibly hostile) server reports.
import type { AccountInfo } from "@liso/contracts";
import {
  createRecoverySlot,
  generateAccountKeyset,
  generateXWingKeyPair,
  lisoId,
  randomBytes,
  ready,
  sha256,
  uuidToBytes,
} from "@liso/crypto-ts";
import { beforeAll, describe, expect, it } from "vitest";
import {
  type ApiClient,
  ApproverPairing,
  b64,
  buildBundle,
  PAIRING_MAX_CODE_ATTEMPTS,
  type PairingGrantPayload,
  pairingCodeMac,
  signAccountKeyBinding,
  verifyPairingProof,
  type WebSocketLike,
  wrapKeyset,
} from "../src/index.js";

beforeAll(async () => {
  await ready();
});

const ACC = "0193a5c0-0000-7abc-8def-000000000aaa";
const PID = "a".repeat(64);

type Sent = { type: string; [k: string]: unknown };

/** A scripted pairing server: `onSend` sees every client message and may reply. */
class ScriptedWs implements WebSocketLike {
  readyState = 0;
  sent: Sent[] = [];
  closedWith: { code: number; reason: string } | null = null;
  private l: Record<string, ((e: never) => void)[]> = {};
  constructor(private readonly onSend: (m: Sent, ws: ScriptedWs) => void) {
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
    const m = JSON.parse(d) as Sent;
    this.sent.push(m);
    queueMicrotask(() => this.onSend(m, this));
  }
  close(code = 1000, reason = "") {
    if (this.readyState === 3) return;
    this.readyState = 3;
    this.closedWith = { code, reason };
    this.fire("close", { code, reason });
  }
  reply(m: unknown) {
    queueMicrotask(() => this.fire("message", { data: JSON.stringify(m) }));
  }
}

function fixture() {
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
  const grant: PairingGrantPayload = { pairingId: PID, accountId: ACC, amk, keyset: ks, account };
  const eph = generateXWingKeyPair();
  const ephPub = b64(eph.publicKey);
  const ephPubHash = b64(sha256(eph.publicKey));
  const qr = {
    v: 2 as const,
    pairing_id: PID,
    kem: "xwing" as const,
    eph_pub_hash: ephPubHash,
    server_url: "https://sync.test",
  };
  return { grant, qr, ephPub, ephPubHash };
}

const api = {
  accessToken: async () => "tok",
  pairingSocketUrl: (id: string) => `wss://sync.test/v1/pairing/${id}/ws`,
  account: async () => {
    throw new Error("unused");
  },
} as unknown as ApiClient;

/**
 * Starts an approver against a hostile server that relays `proofs` one at a time and answers
 * every `code_result` with `verdict(ok, n)`.
 */
async function run(opts: {
  proofs: (code: string, ephPubHash: string) => string[];
  verdict: (localOk: boolean, n: number) => { ok: boolean; attempts_left: number };
}) {
  const { grant, qr, ephPub, ephPubHash } = fixture();
  let approver: ApproverPairing | null = null;
  let proofs: string[] = [];
  let n = 0;
  let ws!: ScriptedWs;
  const sendNextProof = (s: ScriptedWs) => {
    const mac = proofs.shift();
    if (mac) s.reply({ type: "code_proof", mac });
  };
  const factory = () => {
    ws = new ScriptedWs((m, s) => {
      if (m.type === "hello_approver") {
        s.reply({ type: "hello_ok", role: "approver", expires_at: Date.now() + 60_000 });
        s.reply({
          type: "peer_info",
          pairing_id: PID,
          kem: "xwing",
          eph_pub: ephPub,
          platform: "extension",
          device_name: null,
          country: null,
          city: null,
        });
      } else if (m.type === "code_result") {
        n += 1;
        s.reply({ type: "code_verdict", ...opts.verdict(m.ok as boolean, n) });
        sendNextProof(s);
      } else if (m.type === "grant") {
        s.reply({ type: "closed", reason: "completed" });
      }
    });
    return ws;
  };
  approver = await ApproverPairing.start({ api, qr, webSocket: factory });
  proofs = opts.proofs(approver.code, ephPubHash);
  const done = approver.approve(grant);
  sendNextProof(ws);
  const result = await done.then(
    () => null,
    (e: unknown) => e,
  );
  return { result, ws, grantSent: ws.sent.some((m) => m.type === "grant") };
}

const goodMac = (code: string, ephPubHash: string) =>
  b64(
    pairingCodeMac(code, {
      pairing_id: PID,
      kem: "xwing",
      eph_pub_hash: ephPubHash,
      platform: "extension",
    }),
  );
const wrongCode = (code: string) => String((Number(code) + 1) % 1_000_000).padStart(6, "0");

describe("ApproverPairing.approve", () => {
  it("sends the grant after a correct proof the server also accepts", async () => {
    const r = await run({
      proofs: (c, e) => [goodMac(c, e)],
      verdict: (ok) => ({ ok, attempts_left: 2 }),
    });
    expect(r.result).toBeNull();
    expect(r.grantSent).toBe(true);
  });

  it("C6a: never sends the grant when the server says ok for a wrong code", async () => {
    const r = await run({
      proofs: (c, e) => [goodMac(wrongCode(c), e)],
      verdict: () => ({ ok: true, attempts_left: 3 }),
    });
    expect(r.grantSent).toBe(false);
    expect((r.result as { code?: string }).code).toBe("pairing_mismatch");
    expect(r.ws.sent.find((m) => m.type === "code_result")?.ok).toBe(false);
    expect(r.ws.sent.some((m) => m.type === "cancel")).toBe(true);
  });

  it("C6b: cancels after the local attempt limit even if the server keeps allowing guesses", async () => {
    const r = await run({
      proofs: (c, e) => Array.from({ length: 10 }, () => goodMac(wrongCode(c), e)),
      verdict: () => ({ ok: false, attempts_left: 1_000_000 }),
    });
    expect(r.grantSent).toBe(false);
    expect((r.result as { code?: string }).code).toBe("pairing_failed");
    expect(r.ws.sent.filter((m) => m.type === "code_result")).toHaveLength(
      PAIRING_MAX_CODE_ATTEMPTS,
    );
    expect(r.ws.sent.some((m) => m.type === "cancel")).toBe(true);
  });

  it("C6b: a correct code after the local limit is never accepted", async () => {
    const r = await run({
      proofs: (c, e) => [
        goodMac(wrongCode(c), e),
        goodMac(wrongCode(c), e),
        goodMac(wrongCode(c), e),
        goodMac(c, e),
      ],
      verdict: () => ({ ok: false, attempts_left: 99 }),
    });
    expect(r.grantSent).toBe(false);
  });

  it("refuses when the server rejects a proof that verified locally", async () => {
    const r = await run({
      proofs: (c, e) => [goodMac(c, e)],
      verdict: () => ({ ok: false, attempts_left: 2 }),
    });
    expect(r.grantSent).toBe(false);
    expect((r.result as { code?: string }).code).toBe("pairing_failed");
  });

  it("treats a malformed MAC as a failed attempt, not a crash", () => {
    const expected = new Uint8Array(32).fill(7);
    expect(verifyPairingProof("!!!", expected)).toBe(false);
    expect(verifyPairingProof(b64(new Uint8Array(31).fill(7)), expected)).toBe(false);
    expect(verifyPairingProof(b64(new Uint8Array(32).fill(7)), expected)).toBe(true);
  });

  it("refuses peer_info when eph_pub does not hash to qr.eph_pub_hash", async () => {
    const { qr } = fixture();
    const swappedEph = b64(generateXWingKeyPair().publicKey);
    let ws!: ScriptedWs;
    const factory = () => {
      ws = new ScriptedWs((m, s) => {
        if (m.type === "hello_approver") {
          s.reply({ type: "hello_ok", role: "approver", expires_at: Date.now() + 60_000 });
          s.reply({
            type: "peer_info",
            pairing_id: PID,
            kem: "xwing",
            eph_pub: swappedEph,
            platform: "extension",
            device_name: null,
            country: null,
            city: null,
          });
        }
      });
      return ws;
    };
    await expect(ApproverPairing.start({ api, qr, webSocket: factory })).rejects.toMatchObject({
      code: "pairing_mismatch",
    });
    expect(ws.sent.some((m) => m.type === "cancel")).toBe(true);
  });
});
