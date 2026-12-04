import { createExecutionContext } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { MetaResponse, WS_CLOSE } from "@liso/contracts";
import { describe, expect, it } from "vitest";
import { createSyncApp } from "../src/app.ts";
import { type RateBucket, UnrestrictedSelfHostPolicy } from "../src/hooks/policy.ts";
import { issueAccessToken } from "../src/lib/crypto.ts";
import {
  addDevice,
  BASE,
  b64,
  bundle,
  call,
  challenge,
  deviceEnrollment,
  json,
  keypair,
  newAccount,
  openSocket,
  pqKeypair,
  pqSign,
  sign,
  withTimeout,
} from "./helpers.ts";

describe("meta", () => {
  it("serves /v1/meta with capabilities and min_client_version header", async () => {
    const res = await call("/v1/meta");
    expect(res.status).toBe(200);
    expect(res.headers.get("X-Liso-Min-Client-Version")).toBe("2.1.0");
    expect(res.headers.get("X-Content-Type-Options")).toBe("nosniff");
    expect(res.headers.get("Cache-Control")).toBe("no-store");
    const body = MetaResponse.parse(await res.json());
    expect(body.capabilities.files).toBe(true);
    expect(body.capabilities.registration_mode).toBe("owner");
    expect("pqc_kem" in body.capabilities).toBe(false);
    expect("pqc_sig" in body.capabilities).toBe(false);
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
      headers: { "X-Liso-Client-Version": "2.0.0" },
    });
    expect(res.status).toBe(426);
    expect((await res.json<any>()).error.code).toBe("client_outdated");
  });

  it("returns typed 404s and validation errors", async () => {
    expect((await json(call("/v1/nope"), 404)).error.code).toBe("not_found");
    const bad = await json(call("/v1/auth/session", { body: { account_id: "x" } }), 400);
    expect(bad.error.code).toBe("validation_failed");
  });

  it("enforces the JSON body size limit in UTF-8 bytes and rate-limits first (S11b)", async () => {
    const res = await call("/v1/auth/challenge", {
      raw: JSON.stringify({ pad: "x".repeat(1_100_000) }),
      method: "POST",
    });
    expect(res.status).toBe(413);

    // Multi-byte UTF-8: 400k 4-byte emoji chars = 1.6 MiB > 1 MiB, even though JS string.length is 800k.
    const utf8Big = await call("/v1/auth/challenge", {
      raw: JSON.stringify({ pad: "\u{1F600}".repeat(300_000) }),
      method: "POST",
    });
    expect(utf8Big.status).toBe(413);

    // Rate limit runs before parseJson: an oversized body from a rate-limited IP gets 429, not 413.
    class Limited extends UnrestrictedSelfHostPolicy {
      override async rateLimit() {
        return false;
      }
    }
    const limited = await createSyncApp({ policy: new Limited() }).fetch(
      new Request(`${BASE}/v1/auth/challenge`, {
        method: "POST",
        headers: { "Content-Type": "application/json", "CF-Connecting-IP": "1.2.3.4" },
        body: JSON.stringify({ pad: "x".repeat(1_100_000) }),
      }),
      env,
      createExecutionContext(),
    );
    expect(limited.status).toBe(429);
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
    const stmt = {
      challenge: ch,
      account_id: acc.accountId,
      device_id: acc.device.deviceId,
    };
    const body = {
      account_id: acc.accountId,
      device_id: acc.device.deviceId,
      challenge: ch,
      signature: await sign(acc.device.key, "auth", stmt),
      pq_signature: pqSign(acc.device.pqKey, "auth", stmt),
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

  it("answers /v1/ws for an unknown account like a bad token on a real one (S4b, S14)", async () => {
    const acc = await newAccount();
    const other = await newAccount();
    const unknown = crypto.randomUUID();
    const dev = acc.device.deviceId;
    // Runs one exchange and returns what the client saw: frames plus the close code/reason.
    const exchange = async (accountId: string, deviceId: string, msg: unknown) => {
      const s = await openSocket(`/v1/ws?account_id=${accountId}&device_id=${deviceId}`);
      if (typeof msg === "string") s.ws.send(msg);
      else s.send(msg);
      const closed = await withTimeout(s.closed);
      return { messages: s.messages, code: closed.code, reason: closed.reason };
    };
    const cases: unknown[] = [
      { type: "auth", token: "v1.bad.token" },
      { type: "auth", token: "garbage" },
      { type: "auth", token: other.device.token },
      { type: "ping" },
      "not json",
    ];
    for (const msg of cases) {
      const real = await exchange(acc.accountId, dev, msg);
      const fake = await exchange(unknown, dev, msg);
      expect(fake).toEqual(real);
      expect([WS_CLOSE.authFailed, WS_CLOSE.badMessage]).toContain(fake.code);
    }
    // Unknown device on a real account vs unknown account: same frames too.
    const fakeDev = crypto.randomUUID();
    expect(await exchange(unknown, fakeDev, { type: "auth", token: acc.device.token })).toEqual(
      await exchange(acc.accountId, fakeDev, { type: "auth", token: acc.device.token }),
    );
    // S14: still no account row was created for the unknown id.
    expect(
      await env.DB.prepare("SELECT 1 FROM accounts WHERE account_id = ?").bind(unknown).first(),
    ).toBeNull();
  });

  it("returns uniform unauthorized for unknown account, unknown device, or bad signature (S4b, S14)", async () => {
    const acc = await newAccount();
    const other = await keypair();
    const otherPq = pqKeypair();

    // Wrong signature on existing device -> uniform unauthorized (not invalid_signature)
    const ch1 = await challenge();
    const st1 = { challenge: ch1, account_id: acc.accountId, device_id: acc.device.deviceId };
    const rBadSig = await json(
      call("/v1/auth/session", {
        body: {
          account_id: acc.accountId,
          device_id: acc.device.deviceId,
          challenge: ch1,
          signature: await sign(other, "auth", st1),
          pq_signature: pqSign(otherPq, "auth", st1),
        },
      }),
      401,
    );
    expect(rBadSig.error.code).toBe("unauthorized");

    // Unknown device on existing account -> same uniform unauthorized
    const ch2 = await challenge();
    const unknownDev = crypto.randomUUID();
    const st2 = { challenge: ch2, account_id: acc.accountId, device_id: unknownDev };
    const rBadDev = await json(
      call("/v1/auth/session", {
        body: {
          account_id: acc.accountId,
          device_id: unknownDev,
          challenge: ch2,
          signature: await sign(other, "auth", st2),
          pq_signature: pqSign(otherPq, "auth", st2),
        },
      }),
      401,
    );
    expect(rBadDev.error.code).toBe("unauthorized");
    expect(rBadDev.error.message).toBe(rBadSig.error.message);

    // Unknown account -> same uniform unauthorized (rejected via D1 before DO, S14)
    const ch3 = await challenge();
    const unknownAcc = crypto.randomUUID();
    const st3 = { challenge: ch3, account_id: unknownAcc, device_id: unknownDev };
    const rBadAcc = await json(
      call("/v1/auth/session", {
        body: {
          account_id: unknownAcc,
          device_id: unknownDev,
          challenge: ch3,
          signature: await sign(other, "auth", st3),
          pq_signature: pqSign(otherPq, "auth", st3),
        },
      }),
      401,
    );
    expect(rBadAcc.error.code).toBe("unauthorized");
    expect(rBadAcc.error.message).toBe(rBadSig.error.message);

    // Forged challenge still fails with challenge_invalid
    const forged = b64(64, 9);
    const r2 = await json(
      call("/v1/auth/session", {
        body: {
          account_id: acc.accountId,
          device_id: acc.device.deviceId,
          challenge: forged,
          signature: await sign(other, "auth", st1),
          pq_signature: pqSign(otherPq, "auth", st1),
        },
      }),
      401,
    );
    expect(r2.error.code).toBe("challenge_invalid");
  });

  it("keys session renewal and enroll rate limits with IP (S12a)", async () => {
    const acc = await newAccount();
    const keys: { bucket: RateBucket; key: string }[] = [];
    class Recording extends UnrestrictedSelfHostPolicy {
      override async rateLimit(bucket: RateBucket, key: string) {
        keys.push({ bucket, key });
        return true;
      }
    }
    const app = createSyncApp({ policy: new Recording() });
    const ch = await challenge();
    const st = { challenge: ch, account_id: acc.accountId, device_id: acc.device.deviceId };
    await app.fetch(
      new Request(`${BASE}/v1/auth/session`, {
        method: "POST",
        headers: { "Content-Type": "application/json", "CF-Connecting-IP": "198.51.100.7" },
        body: JSON.stringify({
          account_id: acc.accountId,
          device_id: acc.device.deviceId,
          challenge: ch,
          signature: await sign(acc.device.key, "auth", st),
          pq_signature: pqSign(acc.device.pqKey, "auth", st),
        }),
      }),
      env,
      createExecutionContext(),
    );
    expect(keys).toEqual([
      { bucket: "auth", key: "198.51.100.7" },
      { bucket: "auth", key: `198.51.100.7:${acc.device.deviceId}` },
    ]);

    keys.length = 0;
    const e = await deviceEnrollment(acc.accountId, acc.identity, acc.pqIdentity);
    await app.fetch(
      new Request(`${BASE}/v1/devices/enroll`, {
        method: "POST",
        headers: { "Content-Type": "application/json", "CF-Connecting-IP": "198.51.100.8" },
        body: JSON.stringify(e.request),
      }),
      env,
      createExecutionContext(),
    );
    expect(keys).toEqual([
      { bucket: "enroll", key: "198.51.100.8" },
      { bucket: "enroll", key: `198.51.100.8:${acc.accountId}` },
    ]);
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
    const stmt = { challenge: ch, recovery_auth_pubkey: acc.recovery.pub };
    const r = await json(
      call("/v1/auth/recovery", {
        body: {
          recovery_auth_pubkey: acc.recovery.pub,
          pq_recovery_auth_pubkey: acc.pqRecovery.pub,
          challenge: ch,
          signature: await sign(acc.recovery, "recovery_auth", stmt),
          pq_signature: pqSign(acc.pqRecovery, "recovery_auth", stmt),
        },
      }),
      200,
    );
    expect(r.account.account_id).toBe(acc.accountId);
    expect(r.account.bundle).toEqual(bundle());
    const dev = await addDevice(acc, "android");
    const devices = await json(call("/v1/devices", { token: dev.token }), 200);
    expect(devices.devices).toHaveLength(2);
  });

  it("returns uniform unauthorized for unknown recovery key or bad signature (S4b)", async () => {
    const acc = await newAccount();
    const ch = await challenge();
    const stmt = { challenge: ch, recovery_auth_pubkey: acc.recovery.pub };
    const rBadSig = await json(
      call("/v1/auth/recovery", {
        body: {
          recovery_auth_pubkey: acc.recovery.pub,
          pq_recovery_auth_pubkey: acc.pqRecovery.pub,
          challenge: ch,
          signature: await sign(acc.identity, "recovery_auth", stmt),
          pq_signature: pqSign(acc.pqIdentity, "recovery_auth", stmt),
        },
      }),
      401,
    );
    expect(rBadSig.error.code).toBe("unauthorized");

    const unknown = await keypair();
    const unknownPq = pqKeypair();
    const ch2 = await challenge();
    const stmt2 = { challenge: ch2, recovery_auth_pubkey: unknown.pub };
    const rUnknown = await json(
      call("/v1/auth/recovery", {
        body: {
          recovery_auth_pubkey: unknown.pub,
          pq_recovery_auth_pubkey: unknownPq.pub,
          challenge: ch2,
          signature: await sign(unknown, "recovery_auth", stmt2),
          pq_signature: pqSign(unknownPq, "recovery_auth", stmt2),
        },
      }),
      401,
    );
    expect(rUnknown.error.code).toBe("unauthorized");
    expect(rUnknown.error.message).toBe(rBadSig.error.message);
  });

  it("verifies enrollment statements and rejects enroll replay (S3c, S14)", async () => {
    const acc = await newAccount();
    const imposter = await keypair();
    const imposterPq = pqKeypair();
    const e1 = await deviceEnrollment(acc.accountId, imposter, imposterPq);
    expect((await json(call("/v1/devices/enroll", { body: e1.request }), 401)).error.code).toBe(
      "invalid_signature",
    );

    const e2 = await deviceEnrollment(acc.accountId, acc.identity, acc.pqIdentity);
    const wrongPossession = {
      ...e2.request,
      device_signature: await sign(imposter, "device_possession", e2.statement as never),
    };
    expect(
      (await json(call("/v1/devices/enroll", { body: wrongPossession }), 401)).error.code,
    ).toBe("invalid_signature");

    const e3 = await deviceEnrollment(acc.accountId, acc.identity, acc.pqIdentity);
    const swapped = { ...e3.request, statement: { ...e3.statement, platform: "linux" } };
    expect((await json(call("/v1/devices/enroll", { body: swapped }), 401)).error.code).toBe(
      "invalid_signature",
    );

    const key = await keypair();
    const pqKey = pqKeypair();
    const stale = {
      account_id: acc.accountId,
      device_id: crypto.randomUUID(),
      device_pubkey: key.pub,
      pq_device_pubkey: pqKey.pub,
      platform: "web",
      created_at: Date.now() - 3_600_000,
    };
    const staleReq = {
      statement: stale,
      identity_signature: await sign(acc.identity, "device_enroll", stale),
      device_signature: await sign(key, "device_possession", stale),
      pq_identity_signature: pqSign(acc.pqIdentity, "device_enroll", stale),
      pq_device_signature: pqSign(pqKey, "device_possession", stale),
    };
    expect((await json(call("/v1/devices/enroll", { body: staleReq }), 400)).error.code).toBe(
      "bad_request",
    );

    // S14 + S4b: an unknown account is rejected via D1 before instantiating AccountDO, with the
    // same answer as a wrong identity signature on a real account (no enumeration).
    const realBad = await json(call("/v1/devices/enroll", { body: e1.request }), 401);
    const unknownEnroll = await deviceEnrollment(crypto.randomUUID(), imposter, imposterPq);
    const unknownBad = await json(call("/v1/devices/enroll", { body: unknownEnroll.request }), 401);
    expect(unknownBad).toEqual(realBad);
    expect(unknownBad.error.code).toBe("invalid_signature");
    // A stale statement reads the same whether or not the account exists.
    const staleUnknown = { ...staleReq, statement: { ...stale, account_id: crypto.randomUUID() } };
    expect(await json(call("/v1/devices/enroll", { body: staleUnknown }), 400)).toEqual(
      await json(call("/v1/devices/enroll", { body: staleReq }), 400),
    );

    // S3c: replaying an enroll request does NOT mint a fresh session.
    const ok = await deviceEnrollment(acc.accountId, acc.identity, acc.pqIdentity);
    await json(call("/v1/devices/enroll", { body: ok.request }), 201);
    const replay = await json(call("/v1/devices/enroll", { body: ok.request }), 409);
    expect(replay.error.code).toBe("device_exists");
  });

  it("updates the bundle with optimistic concurrency, rotates recovery keys, and rolls back D1 on DO conflict (S7b)", async () => {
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
    const newPqRecovery = pqKeypair();

    // S7b: a stale expected_version during recovery rotation must roll back D1 so the old key still works.
    const chStale = await challenge();
    const staleRotStmt = {
      challenge: chStale,
      account_id: acc.accountId,
      new_recovery_auth_pubkey: newRecovery.pub,
      new_pq_recovery_auth_pubkey: newPqRecovery.pub,
    };
    const staleRot = await json(
      call("/v1/account/bundle", {
        method: "PUT",
        token: acc.device.token,
        body: {
          expected_version: me.bundle_version, // stale!
          bundle: bundle("v-stale"),
          recovery_rotation: {
            new_recovery_auth_pubkey: newRecovery.pub,
            new_pq_recovery_auth_pubkey: newPqRecovery.pub,
            challenge: chStale,
            signature: await sign(newRecovery, "recovery_rotate", staleRotStmt),
            pq_signature: pqSign(newPqRecovery, "recovery_rotate", staleRotStmt),
          },
        },
      }),
      409,
    );
    expect(staleRot.error.code).toBe("conflict");
    const d1AfterStale = await env.DB.prepare(
      "SELECT recovery_auth_pubkey, pq_recovery_auth_pubkey FROM accounts WHERE account_id = ?",
    )
      .bind(acc.accountId)
      .first<{ recovery_auth_pubkey: string; pq_recovery_auth_pubkey: string }>();
    expect(d1AfterStale).toEqual({
      recovery_auth_pubkey: acc.recovery.pub,
      pq_recovery_auth_pubkey: acc.pqRecovery.pub,
    });

    // Now rotate with the right expected_version.
    const ch = await challenge();
    const rotStmt = {
      challenge: ch,
      account_id: acc.accountId,
      new_recovery_auth_pubkey: newRecovery.pub,
      new_pq_recovery_auth_pubkey: newPqRecovery.pub,
    };
    const rotation = {
      new_recovery_auth_pubkey: newRecovery.pub,
      new_pq_recovery_auth_pubkey: newPqRecovery.pub,
      challenge: ch,
      signature: await sign(newRecovery, "recovery_rotate", rotStmt),
      pq_signature: pqSign(newPqRecovery, "recovery_rotate", rotStmt),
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
    expect(rotated.pq_recovery_auth_pubkey).toBe(newPqRecovery.pub);

    // old recovery key no longer logs in; new one does
    const ch2 = await challenge();
    const oldStmt = { challenge: ch2, recovery_auth_pubkey: acc.recovery.pub };
    await json(
      call("/v1/auth/recovery", {
        body: {
          recovery_auth_pubkey: acc.recovery.pub,
          pq_recovery_auth_pubkey: acc.pqRecovery.pub,
          challenge: ch2,
          signature: await sign(acc.recovery, "recovery_auth", oldStmt),
          pq_signature: pqSign(acc.pqRecovery, "recovery_auth", oldStmt),
        },
      }),
      401,
    );
    const ch3 = await challenge();
    const newStmt = { challenge: ch3, recovery_auth_pubkey: newRecovery.pub };
    await json(
      call("/v1/auth/recovery", {
        body: {
          recovery_auth_pubkey: newRecovery.pub,
          pq_recovery_auth_pubkey: newPqRecovery.pub,
          challenge: ch3,
          signature: await sign(newRecovery, "recovery_auth", newStmt),
          pq_signature: pqSign(newPqRecovery, "recovery_auth", newStmt),
        },
      }),
      200,
    );
  });

  it("looks up public keys by Liso ID without classical sharing_pubkey", async () => {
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
      pq_sharing_pubkey: b.pqSharingPub,
      pq_identity_pubkey: b.pqIdentity.pub,
      key_binding_sig: b.keyBindingSig,
      pq_key_binding_sig: b.pqKeyBindingSig,
    });
  });
});
