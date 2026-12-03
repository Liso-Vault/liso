import { createExecutionContext } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { MetaResponse } from "@liso/contracts";
import { describe, expect, it } from "vitest";
import { createSyncApp } from "../src/app.ts";
import { issueAccessToken } from "../src/lib/crypto.ts";
import {
  addDevice,
  b64,
  bundle,
  call,
  challenge,
  deviceEnrollment,
  json,
  keypair,
  newAccount,
  sign,
} from "./helpers.ts";

describe("meta", () => {
  it("serves /v1/meta with capabilities and min_client_version header", async () => {
    const res = await call("/v1/meta");
    expect(res.status).toBe(200);
    expect(res.headers.get("X-Liso-Min-Client-Version")).toBe("2.0.0");
    expect(res.headers.get("X-Content-Type-Options")).toBe("nosniff");
    expect(res.headers.get("Cache-Control")).toBe("no-store");
    const body = MetaResponse.parse(await res.json());
    expect(body.capabilities.files).toBe(true);
    expect(body.capabilities.registration_mode).toBe("owner");
  });

  it("reports files: false without an R2 binding", async () => {
    const app = createSyncApp();
    const res = await app.fetch(
      new Request("https://x/v1/meta"),
      { ...env, FILES: undefined },
      createExecutionContext(),
    );
    expect((await res.json<any>()).capabilities.files).toBe(false);
  });

  it("rejects outdated clients with 426 and typed error", async () => {
    const res = await call("/v1/auth/challenge", {
      body: {},
      headers: { "X-Liso-Client-Version": "1.9.9" },
    });
    expect(res.status).toBe(426);
    expect((await res.json<any>()).error.code).toBe("client_outdated");
  });

  it("returns typed 404s and validation errors", async () => {
    expect((await json(call("/v1/nope"), 404)).error.code).toBe("not_found");
    const bad = await json(call("/v1/auth/session", { body: { account_id: "x" } }), 400);
    expect(bad.error.code).toBe("validation_failed");
  });

  it("enforces the JSON body size limit", async () => {
    const res = await call("/v1/auth/challenge", {
      raw: JSON.stringify({ pad: "x".repeat(1_100_000) }),
      method: "POST",
    });
    expect(res.status).toBe(413);
  });

  it("applies the CORS allowlist", async () => {
    const app = createSyncApp();
    const e = { ...env, CORS_ORIGINS: "https://app.lisovault.com" };
    const ok = await app.fetch(
      new Request("https://x/v1/meta", {
        method: "OPTIONS",
        headers: { Origin: "https://app.lisovault.com", "Access-Control-Request-Method": "GET" },
      }),
      e,
      createExecutionContext(),
    );
    expect(ok.headers.get("Access-Control-Allow-Origin")).toBe("https://app.lisovault.com");
    const no = await app.fetch(
      new Request("https://x/v1/meta", { headers: { Origin: "https://evil.example" } }),
      e,
      createExecutionContext(),
    );
    expect(no.headers.get("Access-Control-Allow-Origin")).toBeNull();
  });

  it("lets the local web app call the API, including error responses", async () => {
    const app = createSyncApp();
    const e = { ...env, CORS_ORIGINS: "http://localhost:8686, http://127.0.0.1:8686" };
    const origin = "http://localhost:8686";
    const pre = await app.fetch(
      new Request("https://x/v1/vaults", {
        method: "OPTIONS",
        headers: {
          Origin: origin,
          "Access-Control-Request-Method": "PUT",
          "Access-Control-Request-Headers": "authorization,content-type,x-liso-client-version",
        },
      }),
      e,
      createExecutionContext(),
    );
    expect(pre.status).toBe(204);
    expect(pre.headers.get("Access-Control-Allow-Origin")).toBe(origin);
    expect(pre.headers.get("Access-Control-Allow-Methods")).toContain("PUT");
    expect(pre.headers.get("Access-Control-Allow-Headers")?.toLowerCase()).toContain(
      "x-liso-client-version",
    );
    // Bearer tokens, never cookies: no credentialed CORS.
    expect(pre.headers.get("Access-Control-Allow-Credentials")).toBeNull();

    const meta = await app.fetch(
      new Request("https://x/v1/meta", { headers: { Origin: origin } }),
      e,
      createExecutionContext(),
    );
    expect(meta.headers.get("Access-Control-Allow-Origin")).toBe(origin);
    expect(meta.headers.get("Access-Control-Expose-Headers")).toContain(
      "X-Liso-Min-Client-Version",
    );

    // A 401 must stay readable by the page so the client can refresh its token.
    const denied = await app.fetch(
      new Request("https://x/v1/vaults", { headers: { Origin: origin } }),
      e,
      createExecutionContext(),
    );
    expect(denied.status).toBe(401);
    expect(denied.headers.get("Access-Control-Allow-Origin")).toBe(origin);
  });

  it("never allows credentials, even with a wildcard allowlist", async () => {
    const app = createSyncApp();
    const res = await app.fetch(
      new Request("https://x/v1/meta", { headers: { Origin: "https://any.example" } }),
      { ...env, CORS_ORIGINS: "*" },
      createExecutionContext(),
    );
    expect(res.headers.get("Access-Control-Allow-Origin")).toBe("https://any.example");
    expect(res.headers.get("Access-Control-Allow-Credentials")).toBeNull();
  });
});

describe("device auth", () => {
  it("exchanges a device-signed challenge for a 5-minute token, single use", async () => {
    const acc = await newAccount();
    const ch = await challenge();
    const sig = await sign(acc.device.key, "auth", {
      challenge: ch,
      account_id: acc.accountId,
      device_id: acc.device.deviceId,
    });
    const body = {
      account_id: acc.accountId,
      device_id: acc.device.deviceId,
      challenge: ch,
      signature: sig,
    };
    const s = await json(call("/v1/auth/session", { body }), 200);
    expect(s.token_type).toBe("Bearer");
    expect(s.expires_at - Date.now()).toBeLessThanOrEqual(300_000);
    expect(s.expires_at - Date.now()).toBeGreaterThan(290_000);
    const me = await json(call("/v1/account", { token: s.access_token }), 200);
    expect(me.account_id).toBe(acc.accountId);
    // replaying the same challenge fails
    expect((await json(call("/v1/auth/session", { body }), 401)).error.code).toBe(
      "challenge_invalid",
    );
  });

  it("rejects a signature by the wrong key and forged challenges", async () => {
    const acc = await newAccount();
    const other = await keypair();
    const ch = await challenge();
    const sig = await sign(other, "auth", {
      challenge: ch,
      account_id: acc.accountId,
      device_id: acc.device.deviceId,
    });
    const r = await json(
      call("/v1/auth/session", {
        body: {
          account_id: acc.accountId,
          device_id: acc.device.deviceId,
          challenge: ch,
          signature: sig,
        },
      }),
      401,
    );
    expect(r.error.code).toBe("invalid_signature");
    const forged = b64(64, 9);
    const r2 = await json(
      call("/v1/auth/session", {
        body: {
          account_id: acc.accountId,
          device_id: acc.device.deviceId,
          challenge: forged,
          signature: sig,
        },
      }),
      401,
    );
    expect(r2.error.code).toBe("challenge_invalid");
  });

  it("rejects expired and tampered tokens", async () => {
    const acc = await newAccount();
    const { token } = await issueAccessToken(
      env.TOKEN_SECRET as string,
      acc.accountId,
      acc.device.deviceId,
      Date.now() - 301_000,
    );
    expect((await json(call("/v1/account", { token }), 401)).error.code).toBe("token_expired");
    const tampered = `${acc.device.token.slice(0, -2)}AA`;
    expect((await json(call("/v1/account", { token: tampered }), 401)).error.code).toBe(
      "unauthorized",
    );
    expect((await json(call("/v1/account"), 401)).error.code).toBe("unauthorized");
  });
});

describe("recovery login and enrollment", () => {
  it("returns the bundle for the recovery auth key, then enrolls a new device", async () => {
    const acc = await newAccount();
    const ch = await challenge();
    const sig = await sign(acc.recovery, "recovery_auth", {
      challenge: ch,
      recovery_auth_pubkey: acc.recovery.pub,
    });
    const r = await json(
      call("/v1/auth/recovery", {
        body: { recovery_auth_pubkey: acc.recovery.pub, challenge: ch, signature: sig },
      }),
      200,
    );
    expect(r.account.account_id).toBe(acc.accountId);
    expect(r.account.bundle).toEqual(bundle());
    const dev = await addDevice(acc, "android");
    const devices = await json(call("/v1/devices", { token: dev.token }), 200);
    expect(devices.devices).toHaveLength(2);
  });

  it("rejects recovery login with the wrong key", async () => {
    const acc = await newAccount();
    const ch = await challenge();
    const sig = await sign(acc.identity, "recovery_auth", {
      challenge: ch,
      recovery_auth_pubkey: acc.recovery.pub,
    });
    const r = await json(
      call("/v1/auth/recovery", {
        body: { recovery_auth_pubkey: acc.recovery.pub, challenge: ch, signature: sig },
      }),
      401,
    );
    expect(r.error.code).toBe("invalid_signature");
    const unknown = await keypair();
    const ch2 = await challenge();
    const sig2 = await sign(unknown, "recovery_auth", {
      challenge: ch2,
      recovery_auth_pubkey: unknown.pub,
    });
    expect(
      (
        await json(
          call("/v1/auth/recovery", {
            body: { recovery_auth_pubkey: unknown.pub, challenge: ch2, signature: sig2 },
          }),
          401,
        )
      ).error.code,
    ).toBe("unauthorized");
  });

  it("verifies enrollment statements: identity signature, device possession, account, freshness", async () => {
    const acc = await newAccount();
    const imposter = await keypair();
    const e1 = await deviceEnrollment(acc.accountId, imposter);
    expect((await json(call("/v1/devices/enroll", { body: e1.request }), 401)).error.code).toBe(
      "invalid_signature",
    );

    const e2 = await deviceEnrollment(acc.accountId, acc.identity);
    const wrongPossession = {
      ...e2.request,
      device_signature: await sign(imposter, "device_possession", e2.statement as never),
    };
    expect(
      (await json(call("/v1/devices/enroll", { body: wrongPossession }), 401)).error.code,
    ).toBe("invalid_signature");

    const e3 = await deviceEnrollment(acc.accountId, acc.identity);
    const swapped = { ...e3.request, statement: { ...e3.statement, platform: "linux" } };
    expect((await json(call("/v1/devices/enroll", { body: swapped }), 401)).error.code).toBe(
      "invalid_signature",
    );

    const key = await keypair();
    const stale = {
      account_id: acc.accountId,
      device_id: crypto.randomUUID(),
      device_pubkey: key.pub,
      platform: "web",
      created_at: Date.now() - 3_600_000,
    };
    const staleReq = {
      statement: stale,
      identity_signature: await sign(acc.identity, "device_enroll", stale),
      device_signature: await sign(key, "device_possession", stale),
    };
    expect((await json(call("/v1/devices/enroll", { body: staleReq }), 400)).error.code).toBe(
      "bad_request",
    );

    const ok = await deviceEnrollment(acc.accountId, acc.identity);
    await json(call("/v1/devices/enroll", { body: ok.request }), 201);
    // idempotent retry
    await json(call("/v1/devices/enroll", { body: ok.request }), 201);
  });

  it("updates the bundle with optimistic concurrency and rotates the recovery key", async () => {
    const acc = await newAccount();
    const me = await json(call("/v1/account", { token: acc.device.token }), 200);
    const updated = await json(
      call("/v1/account/bundle", {
        method: "PUT",
        token: acc.device.token,
        body: { expected_version: me.bundle_version, bundle: bundle("v2") },
      }),
      200,
    );
    expect(updated.bundle_version).toBe(me.bundle_version + 1);
    const stale = await json(
      call("/v1/account/bundle", {
        method: "PUT",
        token: acc.device.token,
        body: { expected_version: me.bundle_version, bundle: bundle("v3") },
      }),
      409,
    );
    expect(stale.error.code).toBe("conflict");

    const newRecovery = await keypair();
    const ch = await challenge();
    const rotation = {
      new_recovery_auth_pubkey: newRecovery.pub,
      challenge: ch,
      signature: await sign(newRecovery, "recovery_rotate", {
        challenge: ch,
        account_id: acc.accountId,
        new_recovery_auth_pubkey: newRecovery.pub,
      }),
    };
    const rotated = await json(
      call("/v1/account/bundle", {
        method: "PUT",
        token: acc.device.token,
        body: {
          expected_version: updated.bundle_version,
          bundle: bundle("v4"),
          recovery_rotation: rotation,
        },
      }),
      200,
    );
    expect(rotated.recovery_auth_pubkey).toBe(newRecovery.pub);
    // old recovery key no longer logs in; new one does
    const ch2 = await challenge();
    const oldSig = await sign(acc.recovery, "recovery_auth", {
      challenge: ch2,
      recovery_auth_pubkey: acc.recovery.pub,
    });
    await json(
      call("/v1/auth/recovery", {
        body: { recovery_auth_pubkey: acc.recovery.pub, challenge: ch2, signature: oldSig },
      }),
      401,
    );
    const ch3 = await challenge();
    const newSig = await sign(newRecovery, "recovery_auth", {
      challenge: ch3,
      recovery_auth_pubkey: newRecovery.pub,
    });
    await json(
      call("/v1/auth/recovery", {
        body: { recovery_auth_pubkey: newRecovery.pub, challenge: ch3, signature: newSig },
      }),
      200,
    );
  });

  it("looks up public keys by Liso ID", async () => {
    const a = await newAccount();
    const b = await newAccount();
    const r = await json(
      call(`/v1/accounts/lookup?liso_id=${b.lisoId}`, { token: a.device.token }),
      200,
    );
    expect(r).toEqual({
      account_id: b.accountId,
      liso_id: b.lisoId,
      identity_pubkey: b.identity.pub,
      sharing_pubkey: b.sharingPub,
    });
  });
});
