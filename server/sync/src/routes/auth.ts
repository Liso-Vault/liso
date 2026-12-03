import {
  AuthChallengeRequest,
  type AuthChallengeResponse,
  DeviceEnrollRequest,
  RecoveryLoginRequest,
  type RecoveryLoginResponse,
  RegisterRequest,
  SessionRequest,
} from "@liso/contracts";
import type { Hono } from "hono";
import type { AccountRecord } from "../durable/account.ts";
import { registrationMode } from "../lib/config.ts";
import {
  checkChallenge,
  issueChallenge,
  requireSecret,
  requireStatement,
  sha256B64,
  timingSafeEqualStr,
} from "../lib/crypto.ts";
import { fail } from "../lib/errors.ts";
import { type AppEnv, accountStub, type Ctx, clientIp, parseJson, rateLimit } from "../lib/http.ts";

export async function adminAccountId(c: Ctx): Promise<string | null> {
  const row = await c.env.DB.prepare(
    "SELECT value FROM server_state WHERE key = 'admin_account_id'",
  ).first<{
    value: string;
  }>();
  return row?.value ?? null;
}

export function registerAuthRoutes(app: Hono<AppEnv>): void {
  app.post("/v1/auth/challenge", async (c) => {
    await parseJson(c, AuthChallengeRequest);
    await rateLimit(c, "auth", clientIp(c) ?? "unknown");
    const { challenge, expiresAt } = await issueChallenge(
      requireSecret(c.env.TOKEN_SECRET),
      c.var.deps.clock.now(),
    );
    return c.json({ challenge, expires_at: expiresAt } satisfies AuthChallengeResponse);
  });

  app.post("/v1/auth/session", async (c) => {
    const req = await parseJson(c, SessionRequest);
    await rateLimit(c, "auth", req.device_id);
    const checked = await checkChallenge(
      requireSecret(c.env.TOKEN_SECRET),
      req.challenge,
      c.var.deps.clock.now(),
    );
    const session = await accountStub(c.env, req.account_id).createSession(
      req.device_id,
      req.challenge,
      checked,
      req.signature,
    );
    return c.json(session);
  });

  app.post("/v1/auth/recovery", async (c) => {
    const req = await parseJson(c, RecoveryLoginRequest);
    await rateLimit(c, "recovery", req.recovery_auth_pubkey);
    await rateLimit(c, "recovery", clientIp(c) ?? "unknown");
    const checked = await checkChallenge(
      requireSecret(c.env.TOKEN_SECRET),
      req.challenge,
      c.var.deps.clock.now(),
    );
    const row = await c.env.DB.prepare(
      "SELECT account_id FROM accounts WHERE recovery_auth_pubkey = ?",
    )
      .bind(req.recovery_auth_pubkey)
      .first<{ account_id: string }>();
    if (!row) fail("unauthorized", "unknown recovery key");
    const account = await accountStub(c.env, row.account_id).recoveryLogin(
      req.recovery_auth_pubkey,
      req.challenge,
      checked,
      req.signature,
    );
    return c.json({ account } satisfies RecoveryLoginResponse);
  });

  app.post("/v1/devices/enroll", async (c) => {
    const req = await parseJson(c, DeviceEnrollRequest);
    await rateLimit(c, "enroll", req.statement.account_id);
    const res = await accountStub(c.env, req.statement.account_id).enrollDevice(req);
    return c.json(res, 201);
  });

  /**
   * Registration (PLAN §6.7). `owner`/`invite`: the first account needs the setup code and
   * becomes admin; later accounts need an invite code. `open`: anyone (policy permitting).
   */
  app.post("/v1/accounts", async (c) => {
    const req = await parseJson(c, RegisterRequest);
    const ip = clientIp(c);
    await rateLimit(c, "registration", ip ?? "unknown");
    const now = c.var.deps.clock.now();
    const secret = requireSecret(c.env.TOKEN_SECRET);
    const checked = await checkChallenge(secret, req.challenge, now);
    await requireStatement(
      req.recovery_auth_pubkey,
      req.recovery_signature,
      "register",
      {
        challenge: req.challenge,
        account_id: req.account_id,
        liso_id: req.liso_id,
        identity_pubkey: req.identity_pubkey,
        sharing_pubkey: req.sharing_pubkey,
        recovery_auth_pubkey: req.recovery_auth_pubkey,
      },
      "recovery signature",
    );
    if (req.device.statement.account_id !== req.account_id)
      fail("bad_request", "device statement is for another account");

    const mode = registrationMode(c.env);
    const admin = await adminAccountId(c);
    let becomesAdmin = false;
    let inviteHash: string | null = null;

    if (req.setup_code !== undefined && !admin) {
      if (!c.env.SETUP_CODE) fail("server_misconfigured", "SETUP_CODE is not configured");
      if (!timingSafeEqualStr(req.setup_code, c.env.SETUP_CODE))
        fail("invalid_setup_code", "wrong setup code");
      becomesAdmin = true;
    } else if (mode !== "open") {
      if (!admin) {
        fail(
          req.setup_code !== undefined ? "invalid_setup_code" : "registration_closed",
          "this server needs its setup code first",
        );
      }
      if (!req.invite_code) fail("registration_closed", "registration needs an invite code");
      inviteHash = await sha256B64(req.invite_code);
      const inv = await c.env.DB.prepare(
        "SELECT used_by, expires_at FROM registration_invites WHERE code_hash = ?",
      )
        .bind(inviteHash)
        .first<{ used_by: string | null; expires_at: number }>();
      if (!inv || inv.used_by || inv.expires_at <= now)
        fail("invalid_invite_code", "invite code is invalid or used");
    }

    const decision = await c.var.deps.policy.canRegister(
      { accountId: req.account_id, mode, becomesAdmin, ip },
      c.env,
    );
    if (!decision.allow) fail(decision.code, decision.message, decision.details);

    const stmts = [
      c.env.DB.prepare(
        `INSERT INTO accounts (account_id, liso_id, recovery_auth_pubkey, identity_pubkey, sharing_pubkey, is_admin, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?)`,
      ).bind(
        req.account_id,
        req.liso_id,
        req.recovery_auth_pubkey,
        req.identity_pubkey,
        req.sharing_pubkey,
        becomesAdmin ? 1 : 0,
        now,
      ),
    ];
    if (becomesAdmin) {
      // PK conflict aborts the batch if another admin won a race.
      stmts.unshift(
        c.env.DB.prepare(
          "INSERT INTO server_state (key, value) VALUES ('admin_account_id', ?)",
        ).bind(req.account_id),
      );
    }
    if (inviteHash) {
      stmts.push(
        c.env.DB.prepare(
          "UPDATE registration_invites SET used_by = ?, used_at = ? WHERE code_hash = ? AND used_by IS NULL AND expires_at > ?",
        ).bind(req.account_id, now, inviteHash, now),
      );
    }
    let results: D1Result[];
    try {
      results = await c.env.DB.batch(stmts);
    } catch (err) {
      const msg = String((err as Error).message ?? err);
      if (
        /server_state/.test(msg) ||
        (becomesAdmin && /UNIQUE|PRIMARY/.test(msg) && /admin/.test(msg))
      ) {
        fail("invalid_setup_code", "setup code already used");
      }
      if (/UNIQUE|constraint/i.test(msg))
        fail("account_exists", "account, Liso ID or recovery key already registered");
      throw err;
    }
    const rollback = async () => {
      await c.env.DB.batch([
        c.env.DB.prepare("DELETE FROM accounts WHERE account_id = ?").bind(req.account_id),
        ...(becomesAdmin
          ? [
              c.env.DB.prepare(
                "DELETE FROM server_state WHERE key = 'admin_account_id' AND value = ?",
              ).bind(req.account_id),
            ]
          : []),
      ]);
    };
    if (inviteHash && (results.at(-1)?.meta.changes ?? 0) !== 1) {
      await rollback();
      fail("invalid_invite_code", "invite code is invalid or used");
    }

    const acc: AccountRecord = {
      account_id: req.account_id,
      liso_id: req.liso_id,
      identity_pubkey: req.identity_pubkey,
      sharing_pubkey: req.sharing_pubkey,
      recovery_auth_pubkey: req.recovery_auth_pubkey,
      bundle: req.bundle,
      bundle_version: 1,
      is_admin: becomesAdmin,
      created_at: now,
    };
    try {
      const res = await accountStub(c.env, req.account_id).register(acc, req.device, checked);
      return c.json(res, 201);
    } catch (err) {
      await rollback();
      if (inviteHash) {
        await c.env.DB.prepare(
          "UPDATE registration_invites SET used_by = NULL, used_at = NULL WHERE code_hash = ? AND used_by = ?",
        )
          .bind(inviteHash, req.account_id)
          .run();
      }
      throw err;
    }
  });
}
