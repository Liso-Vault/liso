// RelayPushHook (approvals plan Phase 8) with a mocked fetch. No network, no real keys.
import { env, runInDurableObject } from "cloudflare:test";
import { describe, expect, it } from "vitest";
import { createSyncApp } from "../src/app.ts";
import type { Env } from "../src/env.ts";
import { SocketOnlyPushHook } from "../src/hooks/push.ts";
import {
  defaultPushHook,
  type PushRelaySendRequest,
  PushRelaySendRequestSchema,
  type RelayFetch,
  RelayPushHook,
  relayPushHookFromEnv,
} from "../src/hooks/push-relay.ts";

const KEY = "lpr_test-installation-key-0123456789abcdef";
const ID = "0b6f6c1e-8a4b-4c62-9d1e-2f3a4b5c6d7e";

function recorder(respond: () => Response | Promise<Response>) {
  const calls: { url: string; init: RequestInit }[] = [];
  const fetch: RelayFetch = async (url, init) => {
    calls.push({ url, init });
    return respond();
  };
  return { calls, fetch };
}

const relayEnv = (extra: Partial<Env> = {}) =>
  ({ ...env, PUSH_RELAY_URL: "https://relay.example/", PUSH_RELAY_KEY: KEY, ...extra }) as Env;

describe("RelayPushHook", () => {
  it("is used only when both PUSH_RELAY_URL and PUSH_RELAY_KEY are set", () => {
    expect(defaultPushHook(env as Env)).toBeInstanceOf(SocketOnlyPushHook);
    expect(defaultPushHook(relayEnv({ PUSH_RELAY_KEY: " " }))).toBeInstanceOf(SocketOnlyPushHook);
    expect(defaultPushHook(relayEnv())).toBeInstanceOf(RelayPushHook);
  });

  it("reports the relay's providers, narrowed by PUSH_RELAY_PROVIDERS", () => {
    expect(relayPushHookFromEnv(relayEnv())?.providers()).toEqual([
      "socket",
      "apns",
      "fcm",
      "webpush",
      "unifiedpush",
    ]);
    expect(
      relayPushHookFromEnv(
        relayEnv({ PUSH_RELAY_PROVIDERS: "fcm, apns,bogus,socket" }),
      )?.providers(),
    ).toEqual(["socket", "fcm", "apns"]);
  });

  it("GET /v1/meta reports the relay's providers", async () => {
    const app = createSyncApp();
    const res = await app.fetch(new Request("https://sync.test/v1/meta"), relayEnv());
    const meta = (await res.json()) as { capabilities: { push: string[] } };
    expect(meta.capabilities.push).toEqual(["socket", "apns", "fcm", "webpush", "unifiedpush"]);
  });

  it("POSTs a content-free wake-up with the installation key", async () => {
    const r = recorder(() => Response.json({ status: "sent" }));
    const hook = relayPushHookFromEnv(relayEnv(), { fetch: r.fetch }) as RelayPushHook;
    const token = "ab".repeat(32);
    const res = await hook.send(
      { device_id: "device-should-not-leak", provider: "apns", token, env: "sandbox" },
      { t: "aa", id: ID },
    );
    expect(res).toEqual({ status: "sent" });
    expect(r.calls[0]?.url).toBe("https://relay.example/v1/push-relay/send");
    const headers = r.calls[0]?.init.headers as Record<string, string>;
    expect(headers.authorization).toBe(`Bearer ${KEY}`);
    const body = JSON.parse(r.calls[0]?.init.body as string) as PushRelaySendRequest;
    expect(body).toEqual({ provider: "apns", token, env: "sandbox", payload: { t: "aa", id: ID } });
    expect(r.calls[0]?.init.body as string).not.toContain("device-should-not-leak");

    await hook.send(
      {
        device_id: "d",
        provider: "webpush",
        endpoint: "https://push.example/sub",
        keys: { p256dh: "AAAA", auth: "BBBB" },
      },
      { t: "aa", id: ID },
    );
    expect(JSON.parse(r.calls[1]?.init.body as string)).toEqual({
      provider: "webpush",
      endpoint: "https://push.example/sub",
      keys: { p256dh: "AAAA", auth: "BBBB" },
      payload: { t: "aa", id: ID },
    });

    // The close wake-up goes through the relay the same way.
    await hook.send({ device_id: "d", provider: "fcm", token: "tok" }, { t: "ac", id: ID });
    expect(JSON.parse(r.calls[2]?.init.body as string)).toEqual({
      provider: "fcm",
      token: "tok",
      payload: { t: "ac", id: ID },
    });
  });

  it("the relay contract accepts only the aa and ac wake-ups", () => {
    const base = { provider: "fcm", token: "tok" };
    expect(
      PushRelaySendRequestSchema.safeParse({ ...base, payload: { t: "ac", id: ID } }).success,
    ).toBe(true);
    expect(
      PushRelaySendRequestSchema.safeParse({ ...base, payload: { t: "zz", id: ID } }).success,
    ).toBe(false);
  });

  it("maps relay answers and failures to push results", async () => {
    const target = { device_id: "d", provider: "fcm" as const, token: "fcm-token" };
    const payload = { t: "aa" as const, id: ID };
    const send = (respond: () => Response | Promise<Response>) =>
      relayPushHookFromEnv(relayEnv(), { fetch: recorder(respond).fetch })?.send(target, payload);

    expect(await send(() => Response.json({ status: "invalid_token" }))).toEqual({
      status: "invalid_token",
    });
    expect(await send(() => Response.json({ status: "failed", reason: "fcm 500" }))).toEqual({
      status: "failed",
      reason: "fcm 500",
    });
    expect(await send(() => new Response(null, { status: 401 }))).toMatchObject({
      status: "failed",
      reason: "push relay rejected the installation key",
    });
    expect(await send(() => new Response(null, { status: 429 }))).toMatchObject({
      status: "failed",
      reason: "push relay rate limited",
    });
    expect(await send(() => new Response("oops", { status: 200 }))).toMatchObject({
      status: "failed",
    });
    expect(
      await send(() => {
        throw new Error("network down");
      }),
    ).toEqual({ status: "failed", reason: "push relay unreachable" });
  });

  it("skips socket and providers left out of PUSH_RELAY_PROVIDERS without calling out", async () => {
    const r = recorder(() => Response.json({ status: "sent" }));
    const hook = relayPushHookFromEnv(relayEnv({ PUSH_RELAY_PROVIDERS: "apns" }), {
      fetch: r.fetch,
    }) as RelayPushHook;
    const payload = { t: "aa" as const, id: ID };
    expect(await hook.send({ device_id: "d", provider: "socket" }, payload)).toMatchObject({
      status: "skipped",
    });
    expect(await hook.send({ device_id: "d", provider: "fcm", token: "x" }, payload)).toMatchObject(
      { status: "skipped" },
    );
    expect(r.calls).toHaveLength(0);
  });

  it("the AccountDO default hook stays socket-only without relay settings", async () => {
    const stub = env.ACCOUNT.get(env.ACCOUNT.idFromName(crypto.randomUUID()));
    await runInDurableObject(stub, (instance) => {
      const h = (instance as unknown as { pushHook(): unknown }).pushHook();
      expect(h).toBeInstanceOf(SocketOnlyPushHook);
    });
  });
});
