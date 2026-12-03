import { applyD1Migrations, createExecutionContext, reset } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { beforeAll, describe, expect, it } from "vitest";
import { createSyncApp } from "../src/app.ts";
import { UnrestrictedSelfHostPolicy } from "../src/hooks/policy.ts";
import { BASE, call, json, registerBody } from "./helpers.ts";

async function direct(
  path: string,
  body: unknown,
  overrides: Record<string, unknown> = {},
  app = createSyncApp(),
  token?: string,
) {
  const headers: Record<string, string> = { "Content-Type": "application/json" };
  if (token) headers.Authorization = `Bearer ${token}`;
  return app.fetch(
    new Request(`${BASE}${path}`, { method: "POST", headers, body: JSON.stringify(body) }),
    { ...env, ...overrides },
    createExecutionContext(),
  );
}

describe("registration modes (PLAN §6.7)", () => {
  beforeAll(async () => {
    await reset();
    await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);
  });

  let adminToken = "";

  it("owner mode: the setup code is required and makes the first account admin", async () => {
    const meta = await json(call("/v1/meta"), 200);
    expect(meta.capabilities.setup_required).toBe(true);

    const none = await registerBody();
    expect((await json(call("/v1/accounts", { body: none.body }), 403)).error.code).toBe(
      "registration_closed",
    );
    const wrong = await registerBody({ setupCode: "WRONG-CODE" });
    expect((await json(call("/v1/accounts", { body: wrong.body }), 403)).error.code).toBe(
      "invalid_setup_code",
    );

    const ok = await registerBody({ setupCode: env.SETUP_CODE as string });
    const res = await json(call("/v1/accounts", { body: ok.body }), 201);
    expect(res.account.is_admin).toBe(true);
    expect(res.device.device_id).toBe(ok.enrollment.statement.device_id);
    adminToken = res.session.access_token;
    expect((await json(call("/v1/meta"), 200)).capabilities.setup_required).toBe(false);

    // the setup code is single use
    const again = await registerBody({ setupCode: env.SETUP_CODE as string });
    expect((await json(call("/v1/accounts", { body: again.body }), 403)).error.code).toBe(
      "registration_closed",
    );
    // duplicate account id / keys
    const dup = await registerBody({ setupCode: env.SETUP_CODE as string });
    const dupBody = { ...dup.body, liso_id: ok.lisoId };
    expect((await call("/v1/accounts", { body: dupBody })).status).toBeGreaterThanOrEqual(400);
  });

  it("owner mode: later accounts need an admin-minted, single-use invite code", async () => {
    const r1 = await registerBody();
    expect((await json(call("/v1/accounts", { body: r1.body }), 403)).error.code).toBe(
      "registration_closed",
    );
    const inv = await json(
      call("/v1/registration-invites", { token: adminToken, body: { expires_in_seconds: 600 } }),
      201,
    );
    expect(inv.code).toMatch(/^LISO-/);
    const r2 = await registerBody({ inviteCode: inv.code });
    const member = await json(call("/v1/accounts", { body: r2.body }), 201);
    expect(member.account.is_admin).toBe(false);
    const r3 = await registerBody({ inviteCode: inv.code });
    expect((await json(call("/v1/accounts", { body: r3.body }), 403)).error.code).toBe(
      "invalid_invite_code",
    );
    // non-admins cannot mint in owner mode
    const denied = await json(
      call("/v1/registration-invites", { token: member.session.access_token, body: {} }),
      403,
    );
    expect(denied.error.code).toBe("forbidden");
    // ...but can in invite mode
    const minted = await direct(
      "/v1/registration-invites",
      {},
      { REGISTRATION_MODE: "invite" },
      undefined,
      member.session.access_token,
    );
    expect(minted.status).toBe(201);
  });

  it("open mode: anyone can register (policy permitting)", async () => {
    const r = await registerBody();
    const res = await direct("/v1/accounts", r.body, { REGISTRATION_MODE: "open" });
    expect(res.status).toBe(201);
    expect((await res.json<any>()).account.is_admin).toBe(false);

    class Closed extends UnrestrictedSelfHostPolicy {
      override async canRegister() {
        return { allow: false as const, code: "registration_closed" as const, message: "quota" };
      }
    }
    const r2 = await registerBody();
    const denied = await direct(
      "/v1/accounts",
      r2.body,
      { REGISTRATION_MODE: "open" },
      createSyncApp({ policy: new Closed() }),
    );
    expect(denied.status).toBe(403);
  });

  it("rate limits through the policy hook", async () => {
    class Limited extends UnrestrictedSelfHostPolicy {
      override async rateLimit() {
        return false;
      }
    }
    const res = await direct(
      "/v1/auth/challenge",
      {},
      {},
      createSyncApp({ policy: new Limited() }),
    );
    expect(res.status).toBe(429);
    expect((await res.json<any>()).error.code).toBe("rate_limited");
  });
});
