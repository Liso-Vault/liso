import { applyD1Migrations, reset } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { beforeAll, describe, expect, it } from "vitest";
import { call, challenge, json, newAccount, pqSign, sign } from "./helpers.ts";

describe("Liso Send (/v1/sends)", () => {
  let aliceToken = "";
  let bobToken = "";

  beforeAll(async () => {
    await reset();
    await applyD1Migrations(env.DB, env.TEST_MIGRATIONS);

    aliceToken = (await newAccount()).device.token;
    bobToken = (await newAccount()).device.token;
  });

  it("creates, lists, fetches unauthenticated, and burns after max_views=1", async () => {
    const created = await json(
      call("/v1/sends", {
        token: aliceToken,
        body: {
          ciphertext: "eyJ2IjoxLCJwdSI6ZmFsc2UsIm4iOiJhYmNkIiwiY3QiOiJlZmdoIn0",
          has_password: false,
          max_views: 1,
          ttl_seconds: 3600,
        },
      }),
      201,
    );
    expect(created.id).toBeTruthy();
    expect(created.views).toBe(0);
    expect(created.max_views).toBe(1);

    const listed = await json(call("/v1/sends", { token: aliceToken }), 200);
    expect(listed.sends.some((s: { id: string }) => s.id === created.id)).toBe(true);

    // Public unauthenticated fetch succeeds once
    const fetched = await json(call(`/v1/sends/${created.id}`), 200);
    expect(fetched.ciphertext).toBe("eyJ2IjoxLCJwdSI6ZmFsc2UsIm4iOiJhYmNkIiwiY3QiOiJlZmdoIn0");
    expect(fetched.views).toBe(1);

    // Second fetch returns 404 (burned after reading)
    const burned = await json(call(`/v1/sends/${created.id}`), 404);
    expect(burned.error.code).toBe("not_found");
  });

  it("enforces owner-only deletion", async () => {
    const created = await json(
      call("/v1/sends", {
        token: aliceToken,
        body: {
          ciphertext: "eyJ2IjoxLCJwdSI6dHJ1ZSwibiI6IjEyMzQiLCJjdCI6IjU2NzgifQ",
          has_password: true,
          max_views: 5,
          ttl_seconds: 3600,
        },
      }),
      201,
    );

    // Bob cannot delete Alice's send
    const forbidden = await json(
      call(`/v1/sends/${created.id}`, { method: "DELETE", token: bobToken }),
      404,
    );
    expect(forbidden.error.code).toBe("not_found");

    // Alice can delete it
    const deleted = await json(
      call(`/v1/sends/${created.id}`, { method: "DELETE", token: aliceToken }),
      200,
    );
    expect(deleted.ok).toBe(true);

    // Now gone for everyone
    const gone = await json(call(`/v1/sends/${created.id}`), 404);
    expect(gone.error.code).toBe("not_found");
  });

  it("prevents concurrent burn-after-reading races and blocks link-preview bots without consuming a view", async () => {
    const created = await json(
      call("/v1/sends", {
        token: aliceToken,
        body: {
          ciphertext: "eyJ2IjoxLCJwdSI6ZmFsc2UsIm4iOiJyYWNlIiwiY3QiOiJ0ZXN0In0",
          has_password: false,
          max_views: 1,
          ttl_seconds: 3600,
        },
      }),
      201,
    );

    // Link-preview crawler must be rejected WITHOUT consuming the single view
    const botRes = await call(`/v1/sends/${created.id}`, {
      headers: { "User-Agent": "Slackbot-LinkExpanding 1.0 (+https://api.slack.com/robots)" },
    });
    expect(botRes.status).toBe(403);

    // Concurrent legitimate fetches on max_views=1: exactly ONE succeeds (200), the other fails (404)
    const [r1, r2] = await Promise.all([
      call(`/v1/sends/${created.id}`),
      call(`/v1/sends/${created.id}`),
    ]);
    const statuses = [r1.status, r2.status].sort((a, b) => a - b);
    expect(statuses).toEqual([200, 404]);
  });

  it("purges owned sends when an account is deleted", async () => {
    const temp = await newAccount();
    const created = await json(
      call("/v1/sends", {
        token: temp.device.token,
        body: {
          ciphertext: "eyJ2IjoxLCJwdSI6ZmFsc2UsIm4iOiJkZWwiLCJjdCI6ImFjY3QifQ",
          has_password: false,
          max_views: 5,
          ttl_seconds: 3600,
        },
      }),
      201,
    );

    const ch = await challenge();
    const delStmt = {
      challenge: ch,
      account_id: temp.accountId,
    };
    const sig = await sign(temp.identity, "account_delete", delStmt);
    const pqSig = pqSign(temp.pqIdentity, "account_delete", delStmt);
    await json(
      call("/v1/account", {
        method: "DELETE",
        token: temp.device.token,
        body: { challenge: ch, signature: sig, pq_signature: pqSig, force: true },
      }),
      200,
    );

    const gone = await json(call(`/v1/sends/${created.id}`), 404);
    expect(gone.error.code).toBe("not_found");
  });

  it("GET /v1/sends/:id/meta returns metadata repeatedly without incrementing views or leaking ciphertext", async () => {
    const created = await json(
      call("/v1/sends", {
        token: aliceToken,
        body: {
          ciphertext: "eyJ2IjoxLCJwdyI6dHJ1ZSwibiI6Im1ldGEiLCJjdCI6InNlY3JldCJ9",
          has_password: true,
          max_views: 2,
          ttl_seconds: 3600,
        },
      }),
      201,
    );

    for (let i = 0; i < 3; i++) {
      const meta = await json(call(`/v1/sends/${created.id}/meta`), 200);
      expect(meta.id).toBe(created.id);
      expect(meta.has_password).toBe(true);
      expect(meta.views).toBe(0);
      expect(meta.max_views).toBe(2);
      expect(meta.remaining_views).toBe(2);
      expect(meta.expires_at).toBe(created.expires_at);
      expect("ciphertext" in meta).toBe(false);
    }

    // Burn both views via POST /claim
    const first = await json(call(`/v1/sends/${created.id}/claim`, { method: "POST" }), 200);
    expect(first.views).toBe(1);
    expect(first.ciphertext).toBe("eyJ2IjoxLCJwdyI6dHJ1ZSwibiI6Im1ldGEiLCJjdCI6InNlY3JldCJ9");

    const midMeta = await json(call(`/v1/sends/${created.id}/meta`), 200);
    expect(midMeta.views).toBe(1);
    expect(midMeta.remaining_views).toBe(1);

    const second = await json(call(`/v1/sends/${created.id}/claim`, { method: "POST" }), 200);
    expect(second.views).toBe(2);

    // Exhausted send now returns 404 on /meta
    const goneMeta = await json(call(`/v1/sends/${created.id}/meta`), 404);
    expect(goneMeta.error.code).toBe("not_found");
  });

  it("POST /v1/sends/:id/claim atomically claims once on max_views=1 under concurrency", async () => {
    const created = await json(
      call("/v1/sends", {
        token: aliceToken,
        body: {
          ciphertext: "eyJ2IjoxLCJwdyI6ZmFsc2UsIm4iOiJjbGFpbSIsImN0Ijoib25jZSJ9",
          has_password: false,
          max_views: 1,
          ttl_seconds: 3600,
        },
      }),
      201,
    );

    const [r1, r2] = await Promise.all([
      call(`/v1/sends/${created.id}/claim`, { method: "POST" }),
      call(`/v1/sends/${created.id}/claim`, { method: "POST" }),
    ]);
    const statuses = [r1.status, r2.status].sort((a, b) => a - b);
    expect(statuses).toEqual([200, 404]);

    const winner = r1.status === 200 ? r1 : r2;
    const payload = (await winner.json()) as { ciphertext: string; views: number };
    expect(payload.ciphertext).toBe("eyJ2IjoxLCJwdyI6ZmFsc2UsIm4iOiJjbGFpbSIsImN0Ijoib25jZSJ9");
    expect(payload.views).toBe(1);
  });

  it("GET /send/:id serves zero-knowledge HTML with strict security headers, does not burn views, and blocks path XSS", async () => {
    const created = await json(
      call("/v1/sends", {
        token: aliceToken,
        body: {
          ciphertext: "eyJ2IjoxLCJwdyI6ZmFsc2UsIm4iOiJ2aWV3IiwiY3QiOiJodG1sIn0",
          has_password: false,
          max_views: 1,
          ttl_seconds: 3600,
        },
      }),
      201,
    );

    const res = await call(`/send/${created.id}`);
    expect(res.status).toBe(200);
    expect(res.headers.get("Content-Type")).toContain("text/html");
    expect(res.headers.get("Cache-Control")).toBe("no-store");
    expect(res.headers.get("Referrer-Policy")).toBe("no-referrer");
    expect(res.headers.get("X-Content-Type-Options")).toBe("nosniff");
    expect(res.headers.get("X-Frame-Options")).toBe("DENY");
    expect(res.headers.get("Content-Security-Policy")).toContain("default-src 'none'");
    expect(res.headers.get("Content-Security-Policy")).toContain("frame-ancestors 'none'");

    const html = await res.text();
    expect(html).toContain("Liso Send");
    expect(html).toContain("Reveal Secret");
    // Must never interpolate the send id into the HTML document
    expect(html).not.toContain(created.id);

    // Viewing the HTML shell must NOT increment views
    const meta = await json(call(`/v1/sends/${created.id}/meta`), 200);
    expect(meta.views).toBe(0);
    expect(meta.remaining_views).toBe(1);

    // Path XSS attempt must be rejected and never reflected
    const xssRes = await call(`/send/${encodeURIComponent("<script>alert(1)</script>")}`);
    expect(xssRes.status).toBe(404);
    expect(xssRes.headers.get("Cache-Control")).toBe("no-store");
    expect(xssRes.headers.get("Referrer-Policy")).toBe("no-referrer");
    expect(xssRes.headers.get("X-Frame-Options")).toBe("DENY");
    const xssBody = await xssRes.text();
    expect(xssBody).not.toContain("<script>alert(1)</script>");
    expect(xssBody).not.toContain("alert(1)");
  });
});
