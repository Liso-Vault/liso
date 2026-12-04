// SPDX-License-Identifier: AGPL-3.0-only
import type { Hono } from "hono";
import { z } from "zod";
import { fail } from "../lib/errors.ts";
import {
  type AppEnv,
  type Ctx,
  clientIp,
  parseJson,
  rateLimit,
  requireActiveAuth,
} from "../lib/http.ts";

export const SEND_ID_RE = /^[A-Za-z0-9_-]{8,64}$/;

const MAX_SEND_CIPHERTEXT_CHARS = 192 * 1024; // ~128 KiB plaintext + framing + base64
const MIN_TTL_SECONDS = 60;
const MAX_TTL_SECONDS = 30 * 86_400; // 30 days
const MAX_ACTIVE_SENDS_PER_ACCOUNT = 100;

const CreateSendSchema = z.object({
  ciphertext: z.string().min(16).max(MAX_SEND_CIPHERTEXT_CHARS),
  has_password: z.boolean().optional().default(false),
  max_views: z.number().int().min(1).max(1000).nullable().optional(),
  ttl_seconds: z
    .number()
    .int()
    .min(MIN_TTL_SECONDS)
    .max(MAX_TTL_SECONDS)
    .optional()
    .default(86_400),
});

type SendRow = {
  id: string;
  owner_account_id: string;
  ciphertext: string;
  has_password: number;
  max_views: number | null;
  views: number;
  expires_at: number;
  created_at: number;
};

function randomSendId(): string {
  const bytes = new Uint8Array(12);
  crypto.getRandomValues(bytes);
  return btoa(String.fromCharCode(...bytes))
    .replace(/\+/g, "-")
    .replace(/\//g, "_")
    .replace(/=+$/g, "");
}

const LINK_PREVIEW_BOT_RE =
  /Slackbot|Discordbot|Twitterbot|facebookexternalhit|WhatsApp|TelegramBot|LinkedInBot|Applebot|iMessageLinkPreview|SkypeUriPreview|Embedly/i;

async function claimSend(c: Ctx, id: string) {
  if (!SEND_ID_RE.test(id)) {
    fail("not_found", "send not found or expired");
  }
  const now = c.get("deps").clock.now();
  // Atomic increment prevents TOCTOU race conditions on max_views (e.g. burn-after-reading).
  const updated = await c.env.DB.prepare(
    `UPDATE sends
        SET views = views + 1
      WHERE id = ?
        AND expires_at > ?
        AND (max_views IS NULL OR views < max_views)
     RETURNING id, ciphertext, has_password, views, max_views, expires_at`,
  )
    .bind(id, now)
    .first<Omit<SendRow, "owner_account_id" | "created_at">>();

  if (!updated) {
    // Opportunistically delete any expired or view-exhausted row.
    await c.env.DB.prepare(
      "DELETE FROM sends WHERE id = ? AND (expires_at <= ? OR (max_views IS NOT NULL AND views >= max_views))",
    )
      .bind(id, now)
      .run();
    fail("not_found", "send not found or expired");
  }

  if (updated.max_views !== null && updated.views >= updated.max_views) {
    // Burn-after-reading: purge ciphertext immediately once max_views is reached.
    await c.env.DB.prepare("DELETE FROM sends WHERE id = ?").bind(id).run();
  }

  return c.json({
    id: updated.id,
    ciphertext: updated.ciphertext,
    has_password: updated.has_password === 1,
    views: updated.views,
    max_views: updated.max_views,
    expires_at: updated.expires_at,
  });
}

/**
 * Zero-knowledge ephemeral encrypted links (Liso Send).
 *
 * The server only stores opaque client-encrypted ciphertext, view counters, and expiry timestamps.
 * The decryption key stays in the URL fragment (`#k=...`) and is never sent to this server.
 */
export function registerSendRoutes(app: Hono<AppEnv>): void {
  // Create a new encrypted Send (authenticated).
  app.post("/v1/sends", async (c) => {
    const auth = await requireActiveAuth(c);
    await rateLimit(c, "pairing", `send-create:${auth.accountId}`);
    const body = await parseJson(c, CreateSendSchema);
    const now = c.get("deps").clock.now();

    // Opportunistically prune expired or exhausted sends before checking quota.
    await c.env.DB.prepare(
      "DELETE FROM sends WHERE expires_at <= ? OR (max_views IS NOT NULL AND views >= max_views)",
    )
      .bind(now)
      .run();

    const countRow = await c.env.DB.prepare(
      `SELECT COUNT(*) AS n
         FROM sends
        WHERE owner_account_id = ?
          AND expires_at > ?
          AND (max_views IS NULL OR views < max_views)`,
    )
      .bind(auth.accountId, now)
      .first<{ n: number }>();
    if ((countRow?.n ?? 0) >= MAX_ACTIVE_SENDS_PER_ACCOUNT) {
      fail("rate_limited", "too many active sends; delete one first");
    }

    const id = randomSendId();
    const expiresAt = now + body.ttl_seconds * 1000;
    const maxViews = body.max_views ?? null;

    await c.env.DB.prepare(
      `INSERT INTO sends
         (id, owner_account_id, ciphertext, has_password, max_views, views, expires_at, created_at)
       VALUES (?, ?, ?, ?, ?, 0, ?, ?)`,
    )
      .bind(
        id,
        auth.accountId,
        body.ciphertext,
        body.has_password ? 1 : 0,
        maxViews,
        expiresAt,
        now,
      )
      .run();

    return c.json(
      {
        id,
        has_password: body.has_password,
        max_views: maxViews,
        views: 0,
        expires_at: expiresAt,
        created_at: now,
      },
      201,
    );
  });

  // List the authenticated account's active sends (metadata only).
  app.get("/v1/sends", async (c) => {
    const auth = await requireActiveAuth(c);
    const now = c.get("deps").clock.now();
    const rows = await c.env.DB.prepare(
      `SELECT id, has_password, max_views, views, expires_at, created_at
         FROM sends
        WHERE owner_account_id = ?
          AND expires_at > ?
          AND (max_views IS NULL OR views < max_views)
        ORDER BY created_at DESC`,
    )
      .bind(auth.accountId, now)
      .all<Omit<SendRow, "owner_account_id" | "ciphertext">>();

    return c.json({
      sends: (rows.results ?? []).map((r) => ({
        id: r.id,
        has_password: r.has_password === 1,
        max_views: r.max_views,
        views: r.views,
        expires_at: r.expires_at,
        created_at: r.created_at,
      })),
    });
  });

  // Fetch Send metadata WITHOUT incrementing views or returning ciphertext (PUBLIC).
  app.get("/v1/sends/:id/meta", async (c) => {
    await rateLimit(c, "pairing", `send-meta:${clientIp(c) ?? "unknown"}`);
    const id = c.req.param("id") ?? "";
    if (!SEND_ID_RE.test(id)) {
      fail("not_found", "send not found or expired");
    }
    const now = c.get("deps").clock.now();
    const row = await c.env.DB.prepare(
      `SELECT id, has_password, views, max_views, expires_at
         FROM sends
        WHERE id = ?
          AND expires_at > ?
          AND (max_views IS NULL OR views < max_views)`,
    )
      .bind(id, now)
      .first<Omit<SendRow, "owner_account_id" | "ciphertext" | "created_at">>();

    if (!row) {
      await c.env.DB.prepare(
        "DELETE FROM sends WHERE id = ? AND (expires_at <= ? OR (max_views IS NOT NULL AND views >= max_views))",
      )
        .bind(id, now)
        .run();
      fail("not_found", "send not found or expired");
    }

    const remainingViews = row.max_views === null ? null : Math.max(0, row.max_views - row.views);
    return c.json({
      id: row.id,
      has_password: row.has_password === 1,
      views: row.views,
      max_views: row.max_views,
      remaining_views: remainingViews,
      expires_at: row.expires_at,
    });
  });

  // Atomically claim an encrypted Send payload (PUBLIC — POST prevents crawler/preload burns).
  app.post("/v1/sends/:id/claim", async (c) => {
    await rateLimit(c, "pairing", `send-get:${clientIp(c) ?? "unknown"}`);
    const id = c.req.param("id") ?? "";
    return claimSend(c, id);
  });

  // Fetch an encrypted Send payload (PUBLIC — unauthenticated, zero-knowledge, backwards-compatible).
  app.get("/v1/sends/:id", async (c) => {
    await rateLimit(c, "pairing", `send-get:${clientIp(c) ?? "unknown"}`);
    const ua = c.req.header("User-Agent") ?? "";
    if (LINK_PREVIEW_BOT_RE.test(ua)) {
      fail("forbidden", "link preview crawlers cannot open encrypted sends");
    }
    const id = c.req.param("id") ?? "";
    return claimSend(c, id);
  });

  // Revoke and immediately delete a Send (owner only).
  app.delete("/v1/sends/:id", async (c) => {
    const auth = await requireActiveAuth(c);
    const id = c.req.param("id") ?? "";
    const res = await c.env.DB.prepare("DELETE FROM sends WHERE id = ? AND owner_account_id = ?")
      .bind(id, auth.accountId)
      .run();
    if ((res.meta?.changes ?? 0) === 0) {
      fail("not_found", "send not found");
    }
    return c.json({ ok: true });
  });
}
