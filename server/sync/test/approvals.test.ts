import { runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { LIMITS, toB64Url } from "@liso/contracts";
import { describe, expect, it } from "vitest";
import type { AccountDO } from "../src/durable/account.ts";
import type { PushHook, PushPayload, PushResult, PushTarget } from "../src/hooks/push.ts";
import {
  accountSocket,
  addDevice,
  b64,
  call,
  json,
  newAccount,
  pqSign,
  sign,
  type TestAccount,
  type TestDevice,
} from "./helpers.ts";

function accountDO(acc: TestAccount) {
  return env.ACCOUNT.get(env.ACCOUNT.idFromName(acc.accountId));
}

/** A recording PushHook installed on the account's live AccountDO instance. */
class RecordingPush implements PushHook {
  calls: { target: PushTarget; payload: PushPayload }[] = [];
  result: PushResult = { status: "sent" };
  providers() {
    return ["socket" as const, "apns" as const, "fcm" as const];
  }
  async send(target: PushTarget, payload: PushPayload): Promise<PushResult> {
    this.calls.push({ target, payload });
    return this.result;
  }
}

async function installPush(acc: TestAccount): Promise<RecordingPush> {
  const rec = new RecordingPush();
  await runInDurableObject(accountDO(acc), (instance: AccountDO) => {
    (instance as unknown as { push: PushHook }).push = rec;
  });
  return rec;
}

/** Shifts the AccountDO clock by `ms` (expiry and cleanup). */
async function shiftClock(acc: TestAccount, ms: number): Promise<void> {
  await runInDurableObject(accountDO(acc), (instance: AccountDO) => {
    (instance as unknown as { clock: { now(): number } }).clock = { now: () => Date.now() + ms };
  });
}

function createBody(overrides: Record<string, unknown> = {}) {
  return {
    approval_id: crypto.randomUUID(),
    nonce: b64(24, 3),
    ciphertext: b64(200, 4),
    expires_at: Date.now() + 120_000,
    ...overrides,
  };
}

async function create(dev: TestDevice, overrides: Record<string, unknown> = {}) {
  const body = createBody(overrides);
  const res = await json(call("/v1/approvals", { token: dev.token, body }), 201);
  return { id: body.approval_id as string, res };
}

async function answerBody(
  acc: TestAccount,
  approvalId: string,
  requester: TestDevice,
  approver: TestDevice,
  opts: {
    decision?: "approve" | "deny";
    signer?: TestDevice;
    grant?: number;
    pause?: number;
    trust?: number;
  } = {},
) {
  const decision = opts.decision ?? "approve";
  const statement: { [k: string]: string | number } = {
    v: 1,
    account_id: acc.accountId,
    approval_id: approvalId,
    request_hash: toB64Url(new Uint8Array(32).fill(9)),
    requester_device_id: requester.deviceId,
    approver_device_id: approver.deviceId,
    decision,
    grant_seconds: opts.grant ?? (decision === "approve" ? 900 : 0),
    pause_seconds: opts.pause ?? 0,
    decided_at: Date.now(),
    ...(opts.trust ? { trust_seconds: opts.trust } : {}),
  };
  const signer = opts.signer ?? approver;
  return {
    statement,
    signature: await sign(signer.key, "agent_approval", statement),
    pq_signature: pqSign(signer.pqKey, "agent_approval", statement),
  };
}

function answer(dev: TestDevice, approvalId: string, body: unknown) {
  return call(`/v1/approvals/${approvalId}/answer`, { token: dev.token, body });
}

async function setup() {
  const acc = await newAccount();
  const cli = await addDevice(acc, "cli");
  const phone = await addDevice(acc, "ios");
  return { acc, cli, phone };
}

describe("agent approvals", () => {
  it("reports the capability and socket-only push", async () => {
    const meta = await json(call("/v1/meta"), 200);
    expect(meta.capabilities.agent_approvals).toBe(true);
    expect(meta.capabilities.push).toEqual(["socket"]);
  });

  it("creates, gets and answers; the first valid answer wins", async () => {
    const { acc, cli, phone } = await setup();
    const mac = acc.device;
    const { id, res } = await create(cli);
    expect(res.approval).toMatchObject({
      approval_id: id,
      state: "pending",
      requester_device_id: cli.deviceId,
    });
    expect(res.approval.ciphertext).toBe(b64(200, 4));

    const got = await json(call(`/v1/approvals/${id}`, { token: phone.token }), 200);
    expect(got.approval.state).toBe("pending");
    expect(got.approval.nonce).toBe(b64(24, 3));

    const body = await answerBody(acc, id, cli, phone);
    const answered = await json(answer(phone, id, body), 200);
    expect(answered.approval.state).toBe("answered");
    expect(answered.approval.ciphertext).toBeNull();
    expect(answered.approval.nonce).toBeNull();
    expect(answered.approval.answer.statement).toEqual(body.statement);

    const second = await answerBody(acc, id, cli, mac, { decision: "deny" });
    expect((await json(answer(mac, id, second), 409)).error.code).toBe("conflict");

    const after = await json(call(`/v1/approvals/${id}`, { token: cli.token }), 200);
    expect(after.approval.answer.signature).toBe(body.signature);
    expect(
      await json(
        call("/v1/approvals", { token: cli.token, body: createBody({ approval_id: id }) }),
        409,
      ),
    ).toMatchObject({ error: { code: "conflict" } });
  });

  it("relays a signed trust_seconds answer intact", async () => {
    const { acc, cli, phone } = await setup();
    const { id } = await create(cli);
    // Trust only with approve and grant 0.
    const trustWithGrant = await answerBody(acc, id, cli, phone, { trust: 3600 });
    expect((await json(answer(phone, id, trustWithGrant), 400)).error.code).toBe(
      "validation_failed",
    );
    const tooLong = await answerBody(acc, id, cli, phone, { grant: 0, trust: 86401 });
    expect((await json(answer(phone, id, tooLong), 400)).error.code).toBe("validation_failed");

    const body = await answerBody(acc, id, cli, phone, { grant: 0, trust: 3600 });
    const answered = await json(answer(phone, id, body), 200);
    expect(answered.approval.answer.statement).toEqual(body.statement);
    expect(answered.approval.answer.statement.trust_seconds).toBe(3600);
  });

  it("rejects bad signatures and broken statements", async () => {
    const { acc, cli, phone } = await setup();
    const { id } = await create(cli);
    const forged = await answerBody(acc, id, cli, phone, { signer: acc.device });
    expect((await json(answer(phone, id, forged), 401)).error.code).toBe("invalid_signature");

    const otherId = await answerBody(acc, crypto.randomUUID(), cli, phone);
    expect((await json(answer(phone, id, otherId), 400)).error.code).toBe("bad_request");

    const notMine = await answerBody(acc, id, cli, acc.device);
    expect((await json(answer(phone, id, notMine), 403)).error.code).toBe("forbidden");

    const grantOnDeny = await answerBody(acc, id, cli, phone, { decision: "deny", grant: 60 });
    expect((await json(answer(phone, id, grantOnDeny), 400)).error.code).toBe("validation_failed");
    // Still pending: nothing above counted as an answer.
    const got = await json(call(`/v1/approvals/${id}`, { token: phone.token }), 200);
    expect(got.approval.state).toBe("pending");
  });

  it("refuses revoked and CLI approvers", async () => {
    const { acc, cli, phone } = await setup();
    const { id } = await create(cli);
    const cli2 = await addDevice(acc, "cli");
    const fromCli = await answerBody(acc, id, cli, cli2);
    expect((await json(answer(cli2, id, fromCli), 403)).error.code).toBe("forbidden");

    await json(
      call(`/v1/devices/${phone.deviceId}/revoke`, { token: acc.device.token, body: {} }),
      200,
    );
    const fromRevoked = await answerBody(acc, id, cli, phone);
    expect((await json(answer(phone, id, fromRevoked), 403)).error.code).toBe("device_revoked");
  });

  it("lists pending, unexpired requests to approver-capable devices only", async () => {
    const { acc, cli, phone } = await setup();
    const empty = await json(call("/v1/approvals?state=pending", { token: phone.token }), 200);
    expect(empty).toEqual({ approvals: [] });

    const a = await create(cli);
    const b = await create(cli, { expires_at: Date.now() + 30_000 });
    const c = await create(cli);
    // Answered and cancelled requests drop out of the list.
    await json(answer(phone, c.id, await answerBody(acc, c.id, cli, phone)), 200);
    const d = await create(cli);
    await json(call(`/v1/approvals/${d.id}`, { method: "DELETE", token: cli.token }), 200);

    const list = await json(call("/v1/approvals?state=pending", { token: phone.token }), 200);
    expect(list.approvals.map((x: { approval_id: string }) => x.approval_id)).toEqual([a.id, b.id]);
    expect(list.approvals[0]).toMatchObject({
      state: "pending",
      requester_device_id: cli.deviceId,
      ciphertext: b64(200, 4),
      nonce: b64(24, 3),
    });
    // The default state is pending; nothing else is listable.
    const dflt = await json(call("/v1/approvals", { token: acc.device.token }), 200);
    expect(dflt.approvals).toHaveLength(2);
    expect(
      (await json(call("/v1/approvals?state=answered", { token: phone.token }), 400)).error.code,
    ).toBe("validation_failed");

    // Expired requests are left out (and closed).
    await shiftClock(acc, 60_000);
    const later = await json(call("/v1/approvals?state=pending", { token: phone.token }), 200);
    expect(later.approvals.map((x: { approval_id: string }) => x.approval_id)).toEqual([a.id]);
    expect(
      (await json(call(`/v1/approvals/${b.id}`, { token: phone.token }), 200)).approval.state,
    ).toBe("expired");

    // CLI devices, revoked devices, other accounts and anonymous callers can't list.
    expect(
      (await json(call("/v1/approvals?state=pending", { token: cli.token }), 403)).error.code,
    ).toBe("forbidden");
    const other = await newAccount();
    expect(
      (await json(call("/v1/approvals?state=pending", { token: other.device.token }), 200))
        .approvals,
    ).toEqual([]);
    expect((await json(call("/v1/approvals?state=pending"), 401)).error.code).toBe("unauthorized");
    await json(
      call(`/v1/devices/${phone.deviceId}/revoke`, { token: acc.device.token, body: {} }),
      200,
    );
    expect(
      (await json(call("/v1/approvals?state=pending", { token: phone.token }), 403)).error.code,
    ).toBe("device_revoked");
  });

  it("hides requests from other accounts", async () => {
    const { cli } = await setup();
    const other = await newAccount();
    const { id } = await create(cli);
    expect(
      (await json(call(`/v1/approvals/${id}`, { token: other.device.token }), 404)).error.code,
    ).toBe("not_found");
    const body = await answerBody(other, id, cli, other.device);
    expect((await json(answer(other.device, id, body), 404)).error.code).toBe("not_found");
    expect(
      (
        await json(
          call(`/v1/approvals/${id}`, { method: "DELETE", token: other.device.token }),
          404,
        )
      ).error.code,
    ).toBe("not_found");
  });

  it("long-polls until the answer arrives", async () => {
    const { acc, cli, phone } = await setup();
    const { id } = await create(cli);
    const started = Date.now();
    const waiting = json(call(`/v1/approvals/${id}/wait?timeout=20`, { token: cli.token }), 200);
    await new Promise((r) => setTimeout(r, 100));
    await json(
      answer(phone, id, await answerBody(acc, id, cli, phone, { decision: "deny", pause: 3600 })),
      200,
    );
    const out = await waiting;
    expect(Date.now() - started).toBeLessThan(5000);
    expect(out.state).toBe("answered");
    expect(out.answer.statement.decision).toBe("deny");
    expect(out.answer.statement.pause_seconds).toBe(3600);
  });

  it("returns pending when the long-poll times out, and only to the requester", async () => {
    const { cli, phone } = await setup();
    const { id } = await create(cli);
    const out = await json(call(`/v1/approvals/${id}/wait?timeout=1`, { token: cli.token }), 200);
    expect(out).toEqual({ state: "pending" });
    expect(
      (await json(call(`/v1/approvals/${id}/wait?timeout=1`, { token: phone.token }), 403)).error
        .code,
    ).toBe("forbidden");
    expect(
      (await json(call(`/v1/approvals/${id}`, { method: "DELETE", token: phone.token }), 403)).error
        .code,
    ).toBe("forbidden");
  });

  it("cancels: approval_closed to registered devices, the wait returns cancelled", async () => {
    const { acc, cli, phone } = await setup();
    await json(
      call(`/v1/devices/${phone.deviceId}/push`, {
        method: "PUT",
        token: phone.token,
        body: { provider: "socket" },
      }),
      200,
    );
    const sock = await accountSocket(acc, phone);
    const { id } = await create(cli);
    await sock.next((m) => m.type === "approval_requested" && m.approval_id === id);
    const waiting = json(call(`/v1/approvals/${id}/wait`, { token: cli.token }), 200);
    await new Promise((r) => setTimeout(r, 50));
    await json(call(`/v1/approvals/${id}`, { method: "DELETE", token: cli.token }), 200);
    expect(await waiting).toEqual({ state: "cancelled" });
    const closed = await sock.next((m) => m.type === "approval_closed");
    expect(closed).toEqual({
      type: "approval_closed",
      approval_id: id,
      outcome: "cancelled",
      approver_device_id: null,
    });
    // Idempotent for the requester; answering a cancelled request is a conflict.
    await json(call(`/v1/approvals/${id}`, { method: "DELETE", token: cli.token }), 200);
    expect(
      (await json(answer(phone, id, await answerBody(acc, id, cli, phone)), 409)).error.code,
    ).toBe("conflict");
    sock.ws.close();
  });

  it("expires at the deadline (lazily and by alarm), then drops the row", async () => {
    const { acc, cli, phone } = await setup();
    await json(
      call(`/v1/devices/${phone.deviceId}/push`, {
        method: "PUT",
        token: phone.token,
        body: { provider: "socket" },
      }),
      200,
    );
    const sock = await accountSocket(acc, phone);
    const a = await create(cli);
    const b = await create(cli);
    await shiftClock(acc, 121_000);
    // Alarm path.
    await runDurableObjectAlarm(accountDO(acc));
    const closedA = await sock.next((m) => m.type === "approval_closed" && m.approval_id === a.id);
    expect(closedA.outcome).toBe("expired");
    const got = await json(call(`/v1/approvals/${b.id}`, { token: phone.token }), 200);
    expect(got.approval.state).toBe("expired");
    expect(got.approval.ciphertext).toBeNull();
    expect(
      (await json(answer(phone, b.id, await answerBody(acc, b.id, cli, phone)), 409)).error.code,
    ).toBe("conflict");
    // 10 minutes after expiry the rows are gone.
    await shiftClock(acc, 120_000 + 11 * 60_000);
    await runDurableObjectAlarm(accountDO(acc));
    expect(
      (await json(call(`/v1/approvals/${a.id}`, { token: phone.token }), 404)).error.code,
    ).toBe("not_found");
    sock.ws.close();
  });

  it("enforces size, expiry, pending and per-minute limits", async () => {
    const { cli } = await setup();
    const tooBig = createBody({ ciphertext: b64(LIMITS.maxApprovalCiphertextBytes + 1) });
    expect(
      (await json(call("/v1/approvals", { token: cli.token, body: tooBig }), 400)).error.code,
    ).toBe("validation_failed");
    const tooFar = createBody({ expires_at: Date.now() + 10 * 60_000 });
    expect(
      (await json(call("/v1/approvals", { token: cli.token, body: tooFar }), 400)).error.code,
    ).toBe("validation_failed");
    const past = createBody({ expires_at: Date.now() - 1000 });
    expect(
      (await json(call("/v1/approvals", { token: cli.token, body: past }), 400)).error.code,
    ).toBe("validation_failed");

    const ids: string[] = [];
    for (let i = 0; i < LIMITS.maxPendingApprovals; i++) ids.push((await create(cli)).id);
    expect(
      (await json(call("/v1/approvals", { token: cli.token, body: createBody() }), 429)).error.code,
    ).toBe("rate_limited");
    for (const id of ids)
      await json(call(`/v1/approvals/${id}`, { method: "DELETE", token: cli.token }), 200);
    for (let i = ids.length; i < LIMITS.approvalsPerMinute; i++) {
      const { id } = await create(cli);
      await json(call(`/v1/approvals/${id}`, { method: "DELETE", token: cli.token }), 200);
    }
    expect(
      (await json(call("/v1/approvals", { token: cli.token, body: createBody() }), 429)).error.code,
    ).toBe("rate_limited");
  });
});

describe("approval delivery", () => {
  it("validates push registrations and refuses other devices and CLI devices", async () => {
    const { acc, cli, phone } = await setup();
    const put = (dev: TestDevice, id: string, body: unknown, status: number) =>
      json(call(`/v1/devices/${id}/push`, { method: "PUT", token: dev.token, body }), status);
    expect((await put(phone, acc.device.deviceId, { provider: "socket" }, 403)).error.code).toBe(
      "forbidden",
    );
    expect((await put(cli, cli.deviceId, { provider: "socket" }, 403)).error.code).toBe(
      "forbidden",
    );
    expect((await put(phone, phone.deviceId, { provider: "apns" }, 400)).error.code).toBe(
      "validation_failed",
    );
    expect(
      (
        await put(
          phone,
          phone.deviceId,
          { provider: "webpush", endpoint: "https://push.example/x" },
          400,
        )
      ).error.code,
    ).toBe("validation_failed");
    expect(
      (
        await put(
          phone,
          phone.deviceId,
          { provider: "unifiedpush", endpoint: "http://push.example/x" },
          400,
        )
      ).error.code,
    ).toBe("validation_failed");
    await put(phone, phone.deviceId, { provider: "apns", token: "abcd", env: "sandbox" }, 200);
    await runInDurableObject(accountDO(acc), async (instance: AccountDO) => {
      expect(await instance.pushProviderOf(phone.deviceId)).toBe("apns");
    });
    await json(
      call(`/v1/devices/${phone.deviceId}/push`, { method: "DELETE", token: phone.token }),
      200,
    );
    await runInDurableObject(accountDO(acc), async (instance: AccountDO) => {
      expect(await instance.pushProviderOf(phone.deviceId)).toBeNull();
    });
  });

  it("fans out to registered sockets and pushes only to offline registered devices", async () => {
    const { acc, cli, phone } = await setup();
    const tablet = await addDevice(acc, "android");
    const desktop = await addDevice(acc, "linux");
    const mac = acc.device; // online, never registered
    const putPush = (dev: TestDevice, body: unknown) =>
      json(
        call(`/v1/devices/${dev.deviceId}/push`, { method: "PUT", token: dev.token, body }),
        200,
      );
    await putPush(phone, { provider: "apns", token: "phone-token", env: "sandbox" }); // online
    await putPush(tablet, { provider: "fcm", token: "tablet-token" }); // offline
    await putPush(desktop, { provider: "socket" }); // offline, socket only
    const rec = await installPush(acc);

    const phoneSock = await accountSocket(acc, phone);
    const macSock = await accountSocket(acc, mac);
    const { id, res } = await create(cli);
    const ev = await phoneSock.next((m) => m.type === "approval_requested");
    expect(ev).toEqual({
      type: "approval_requested",
      approval_id: id,
      expires_at: res.approval.expires_at,
      requester_device_id: cli.deviceId,
    });
    await new Promise((r) => setTimeout(r, 100));
    expect(macSock.messages.some((m) => m.type === "approval_requested")).toBe(false);
    expect(rec.calls).toEqual([
      {
        target: { device_id: tablet.deviceId, provider: "fcm", token: "tablet-token" },
        payload: { t: "aa", id, x: res.approval.expires_at },
      },
    ]);

    // A second request within pushIntervalSeconds is coalesced, then sent by the alarm.
    const second = await create(cli);
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls).toHaveLength(1);
    await shiftClock(acc, LIMITS.pushIntervalSeconds * 1000 + 100);
    await runDurableObjectAlarm(accountDO(acc));
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls).toHaveLength(2);
    expect(rec.calls[1]?.payload).toEqual({
      t: "aa",
      id: second.id,
      x: second.res.approval.expires_at,
    });

    // The answer closes it for everyone but the approver; the offline tablet that was pushed
    // gets a silent close push.
    await shiftClock(acc, 0);
    await json(answer(phone, id, await answerBody(acc, id, cli, phone)), 200);
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls).toHaveLength(3);
    expect(rec.calls[2]).toEqual({
      target: { device_id: tablet.deviceId, provider: "fcm", token: "tablet-token" },
      payload: { t: "ac", id },
    });
    phoneSock.ws.close();
    macSock.ws.close();
  });

  it("sends a close push when a pushed request is cancelled or expires, not before", async () => {
    const { acc, cli } = await setup();
    const tablet = await addDevice(acc, "android");
    const laptop = await addDevice(acc, "linux");
    await json(
      call(`/v1/devices/${tablet.deviceId}/push`, {
        method: "PUT",
        token: tablet.token,
        body: { provider: "fcm", token: "tablet-token" },
      }),
      200,
    );
    await json(
      call(`/v1/devices/${laptop.deviceId}/push`, {
        method: "PUT",
        token: laptop.token,
        body: {
          provider: "webpush",
          endpoint: "https://push.example/x",
          keys: { p256dh: "AAAA", auth: "BBBB" },
        },
      }),
      200,
    );
    const rec = await installPush(acc);
    const { id, res } = await create(cli);
    const x = res.approval.expires_at;
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls.map((c) => c.payload)).toEqual([
      { t: "aa", id, x },
      { t: "aa", id, x },
    ]);

    // The laptop comes online: it hears about the close over its socket, so no push.
    const laptopSock = await accountSocket(acc, laptop);
    await json(call(`/v1/approvals/${id}`, { method: "DELETE", token: cli.token }), 200);
    await laptopSock.next((m) => m.type === "approval_closed");
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls.slice(2)).toEqual([
      {
        target: { device_id: tablet.deviceId, provider: "fcm", token: "tablet-token" },
        payload: { t: "ac", id },
      },
    ]);
    // Cancelling again sends nothing more.
    await json(call(`/v1/approvals/${id}`, { method: "DELETE", token: cli.token }), 200);
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls).toHaveLength(3);
    laptopSock.ws.close();
  });

  it("sends a close push when a pushed request expires", async () => {
    const { acc, cli } = await setup();
    const tablet = await addDevice(acc, "android");
    await json(
      call(`/v1/devices/${tablet.deviceId}/push`, {
        method: "PUT",
        token: tablet.token,
        body: { provider: "fcm", token: "tablet-token" },
      }),
      200,
    );
    const rec = await installPush(acc);
    const { id, res } = await create(cli);
    const x = res.approval.expires_at;
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls.map((c) => c.payload)).toEqual([{ t: "aa", id, x }]);
    await shiftClock(acc, (LIMITS.approvalSeconds + 5) * 1000);
    await runDurableObjectAlarm(accountDO(acc));
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls.map((c) => c.payload)).toEqual([
      { t: "aa", id, x },
      { t: "ac", id },
    ]);
  });

  it("drops a registration the provider reports as invalid", async () => {
    const { acc, cli } = await setup();
    const tablet = await addDevice(acc, "android");
    await json(
      call(`/v1/devices/${tablet.deviceId}/push`, {
        method: "PUT",
        token: tablet.token,
        body: { provider: "fcm", token: "gone" },
      }),
      200,
    );
    const rec = await installPush(acc);
    rec.result = { status: "invalid_token" };
    await create(cli);
    let provider: string | null = "fcm";
    for (let i = 0; i < 20 && provider !== null; i++) {
      await new Promise((r) => setTimeout(r, 25));
      provider = await runInDurableObject(accountDO(acc), (instance: AccountDO) =>
        instance.pushProviderOf(tablet.deviceId),
      );
    }
    expect(rec.calls).toHaveLength(1);
    expect(provider).toBeNull();
  });

  it("stores a normalized client_hint and sends it with the expiry in the aa push", async () => {
    const { acc, cli } = await setup();
    const tablet = await addDevice(acc, "android");
    await json(
      call(`/v1/devices/${tablet.deviceId}/push`, {
        method: "PUT",
        token: tablet.token,
        body: { provider: "fcm", token: "tablet-token" },
      }),
      200,
    );
    const rec = await installPush(acc);
    const { id, res } = await create(cli, {
      client_hint: "  \u202EClaude\u200B\n  Code  An Extremely Long MCP Client Name",
    });
    expect(res.approval).not.toHaveProperty("client_hint");
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls.map((c) => c.payload)).toEqual([
      { t: "aa", id, x: res.approval.expires_at, c: "Claude Code An Extremely Long MCP Client" },
    ]);
    // Close pushes carry no hint; the hint is dropped from the row on close.
    await json(call(`/v1/approvals/${id}`, { method: "DELETE", token: cli.token }), 200);
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls[1]?.payload).toEqual({ t: "ac", id });
    const hint = await runInDurableObject(
      accountDO(acc),
      (instance: AccountDO) =>
        (
          instance as unknown as { getApproval(id: string): { client_hint: string | null } }
        ).getApproval(id).client_hint,
    );
    expect(hint).toBeNull();

    // A hint that normalizes to nothing is dropped; over-long or empty input is refused.
    await shiftClock(acc, LIMITS.pushIntervalSeconds * 1000 + 100);
    const blank = await create(cli, { client_hint: "\u200B \u0007" });
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls[2]?.payload).toEqual({
      t: "aa",
      id: blank.id,
      x: blank.res.approval.expires_at,
    });
    for (const client_hint of ["x".repeat(65), "😀".repeat(33), ""]) {
      const body = createBody({ client_hint });
      const err = await json(call("/v1/approvals", { token: cli.token, body }), 400);
      expect(err.error.code).toBe("validation_failed");
    }
  });

  it("stores the Live Activity token for apns only and clears it on re-registration", async () => {
    const { acc, cli, phone } = await setup();
    const tablet = await addDevice(acc, "android");
    const put = (dev: TestDevice, body: unknown, status = 200) =>
      json(
        call(`/v1/devices/${dev.deviceId}/push`, { method: "PUT", token: dev.token, body }),
        status,
      );
    const la = "ab12".repeat(16);
    for (const body of [
      { provider: "fcm", token: "t", live_activity_token: la },
      { provider: "socket", live_activity_token: la },
      { provider: "apns", token: "abcd", live_activity_token: "not-hex!" },
    ]) {
      expect((await put(tablet, body, 400)).error.code).toBe("validation_failed");
    }
    await put(phone, { provider: "apns", token: "phone-token", live_activity_token: la });
    const rec = await installPush(acc);
    const first = await create(cli, { client_hint: "Cursor" });
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls[0]?.target).toEqual({
      device_id: phone.deviceId,
      provider: "apns",
      token: "phone-token",
      env: "prod",
      live_activity_token: la,
    });
    expect(rec.calls[0]?.payload).toEqual({
      t: "aa",
      id: first.id,
      x: first.res.approval.expires_at,
      c: "Cursor",
    });

    // Re-registering without the field clears it.
    await put(phone, { provider: "apns", token: "phone-token" });
    await shiftClock(acc, LIMITS.pushIntervalSeconds * 1000 + 100);
    await create(cli);
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls[1]?.target).toEqual({
      device_id: phone.deviceId,
      provider: "apns",
      token: "phone-token",
      env: "prod",
    });
  });

  it("clears only the Live Activity token when the sender reports it invalid", async () => {
    const { acc, cli, phone } = await setup();
    const la = "cd34".repeat(16);
    await json(
      call(`/v1/devices/${phone.deviceId}/push`, {
        method: "PUT",
        token: phone.token,
        body: { provider: "apns", token: "phone-token", env: "sandbox", live_activity_token: la },
      }),
      200,
    );
    const rec = await installPush(acc);
    rec.result = { status: "sent", clear_live_activity_token: true };
    const { id } = await create(cli);
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls[0]?.target.live_activity_token).toBe(la);
    // The close push goes to the same registration, now without the Live Activity token.
    rec.result = { status: "sent" };
    await json(call(`/v1/approvals/${id}`, { method: "DELETE", token: cli.token }), 200);
    await new Promise((r) => setTimeout(r, 50));
    expect(rec.calls[1]).toEqual({
      target: { device_id: phone.deviceId, provider: "apns", token: "phone-token", env: "sandbox" },
      payload: { t: "ac", id },
    });
    await runInDurableObject(accountDO(acc), async (instance: AccountDO) => {
      expect(await instance.pushProviderOf(phone.deviceId)).toBe("apns");
    });
  });

  it("wipes a device's registration and pending requests on revoke", async () => {
    const { acc, cli, phone } = await setup();
    await json(
      call(`/v1/devices/${phone.deviceId}/push`, {
        method: "PUT",
        token: phone.token,
        body: { provider: "apns", token: "t" },
      }),
      200,
    );
    const { id } = await create(cli);
    await json(
      call(`/v1/devices/${phone.deviceId}/revoke`, { token: acc.device.token, body: {} }),
      200,
    );
    await json(
      call(`/v1/devices/${cli.deviceId}/revoke`, { token: acc.device.token, body: {} }),
      200,
    );
    await runInDurableObject(accountDO(acc), async (instance: AccountDO) => {
      expect(await instance.pushProviderOf(phone.deviceId)).toBeNull();
    });
    const got = await json(call(`/v1/approvals/${id}`, { token: acc.device.token }), 200);
    expect(got.approval.state).toBe("cancelled");
  });
});
