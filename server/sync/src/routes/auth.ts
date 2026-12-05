import {
  AuthChallengeRequest,
  type AuthChallengeResponse,
  DeviceEnrollRequest,
  LIMITS,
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
  lisoIdFor,
  requireHybridStatement,
  requireSecret,
  requireStatement,
  sha256B64,
  timingSafeEqualStr,
  verifyMlDsa65Statement,
  verifyStatement,
} from "../lib/crypto.ts";
import { fail } from "../lib/errors.ts";
import {
  type AppEnv,
  accountStub,
  type Ctx,
  clientIp,
  emitServerEvent,
  parseJson,
  rateLimit,
} from "../lib/http.ts";
import { failMoved, findMovedNotice } from "../lib/moved.ts";
import { observeNetwork } from "../lib/network.ts";

/** True when both signatures of a hybrid statement verify (never throws). */
async function hybridOk(opts: Parameters<typeof requireHybridStatement>[0]): Promise<boolean> {
  try {
    await requireHybridStatement(opts);
    return true;
  } catch {
    return false;
  }
}

export async function adminAccountId(c: Ctx): Promise<string | null> {
  const row = await c.env.DB.prepare(
    "SELECT value FROM server_state WHERE key = 'admin_account_id'",
  ).first<{
    value: string;
  }>();
  return row?.value ?? null;
}

/**
 * Verifies the v2 cross-signed key binding statement (SPEC §8.4, §10.3) binding the account's
 * Ed25519 identity key, X-Wing sharing key, and ML-DSA-65 identity key.
 */
async function verifyRegistrationKeyBinding(req: RegisterRequest): Promise<void> {
  const binding = {
    v: 2,
    account_id: req.account_id,
    identity_pubkey: req.identity_pubkey,
    pq_sharing_pubkey: req.pq_sharing_pubkey,
    pq_identity_pubkey: req.pq_identity_pubkey,
  };
  await requireStatement(
    req.identity_pubkey,
    req.key_binding_sig,
    "key_binding",
    binding,
    "key binding signature",
  );
  if (
    !(await verifyMlDsa65Statement(
      req.pq_identity_pubkey,
      req.pq_key_binding_sig,
      "key_binding_pq",
      binding,
    ))
  ) {
    fail("invalid_signature", "post-quantum key binding signature does not verify");
  }
}

export function registerAuthRoutes(app: Hono<AppEnv>): void {
  app.post("/v1/auth/challenge", async (c) => {
    await rateLimit(c, "auth", clientIp(c) ?? "unknown");
    await parseJson(c, AuthChallengeRequest);
    const { challenge, expiresAt } = await issueChallenge(
      requireSecret(c.env.TOKEN_SECRET),
      c.var.deps.clock.now(),
    );
    return c.json({ challenge, expires_at: expiresAt } satisfies AuthChallengeResponse);
  });

  app.post("/v1/auth/session", async (c) => {
    const ip = clientIp(c) ?? "unknown";
    await rateLimit(c, "auth", ip);
    const req = await parseJson(c, SessionRequest);
    await rateLimit(c, "auth", `${ip}:${req.device_id}`);
    const checked = await checkChallenge(
      requireSecret(c.env.TOKEN_SECRET),
      req.challenge,
      c.var.deps.clock.now(),
    );
    // S14: check D1 before instantiating AccountDO; S4b: uniform unauthorized error.
    const exists = await c.env.DB.prepare("SELECT 1 AS ok FROM accounts WHERE account_id = ?")
      .bind(req.account_id)
      .first<{ ok: number }>();
    if (!exists) {
      // A moved and deleted account answers only its own devices (S4b stays uniform otherwise).
      const moved = await findMovedNotice(
        c.env,
        { accountId: req.account_id },
        c.var.deps.clock.now(),
      );
      const dev = moved?.devices.find((d) => d.device_id === req.device_id);
      if (moved && dev) {
        const ok = await hybridOk({
          edPub: dev.device_pubkey,
          edSig: req.signature,
          pqPub: dev.pq_device_pubkey,
          pqSig: req.pq_signature,
          purpose: "auth",
          statement: {
            challenge: req.challenge,
            account_id: req.account_id,
            device_id: req.device_id,
          },
        });
        if (ok) failMoved(moved.notice);
      }
      fail("unauthorized", "authentication failed");
    }
    const session = await accountStub(c.env, req.account_id).createSession(
      req.device_id,
      req.challenge,
      checked,
      req.signature,
      req.pq_signature,
      observeNetwork(c.req.raw),
    );
    return c.json(session);
  });

  app.post("/v1/auth/recovery", async (c) => {
    const ip = clientIp(c) ?? "unknown";
    await rateLimit(c, "recovery", ip);
    const req = await parseJson(c, RecoveryLoginRequest);
    await rateLimit(c, "recovery", req.recovery_auth_pubkey);
    const checked = await checkChallenge(
      requireSecret(c.env.TOKEN_SECRET),
      req.challenge,
      c.var.deps.clock.now(),
    );
    const row = await c.env.DB.prepare(
      "SELECT account_id FROM accounts WHERE recovery_auth_pubkey = ? AND pq_recovery_auth_pubkey = ?",
    )
      .bind(req.recovery_auth_pubkey, req.pq_recovery_auth_pubkey)
      .first<{ account_id: string }>();
    // S4b: uniform unauthorized error until signature verification passes.
    if (!row) {
      const moved = await findMovedNotice(
        c.env,
        {
          recoveryAuthPubkey: req.recovery_auth_pubkey,
          pqRecoveryAuthPubkey: req.pq_recovery_auth_pubkey,
        },
        c.var.deps.clock.now(),
      );
      if (
        moved &&
        (await hybridOk({
          edPub: req.recovery_auth_pubkey,
          edSig: req.signature,
          pqPub: req.pq_recovery_auth_pubkey,
          pqSig: req.pq_signature,
          purpose: "recovery_auth",
          statement: { challenge: req.challenge, recovery_auth_pubkey: req.recovery_auth_pubkey },
        }))
      ) {
        failMoved(moved.notice);
      }
      fail("unauthorized", "authentication failed");
    }
    const account = await accountStub(c.env, row.account_id).recoveryLogin(
      req.recovery_auth_pubkey,
      req.pq_recovery_auth_pubkey,
      req.challenge,
      checked,
      req.signature,
      req.pq_signature,
    );
    return c.json({ account } satisfies RecoveryLoginResponse);
  });

  app.post("/v1/devices/enroll", async (c) => {
    const ip = clientIp(c) ?? "unknown";
    await rateLimit(c, "enroll", ip);
    const req = await parseJson(c, DeviceEnrollRequest);
    await rateLimit(c, "enroll", `${ip}:${req.statement.account_id}`);
    // Same window check the AccountDO makes first, so a stale statement reads the same for any id.
    const skew = LIMITS.statementSkewSeconds * 1000;
    if (Math.abs(req.statement.created_at - c.var.deps.clock.now()) > skew)
      fail("bad_request", "statement created_at outside the allowed window");
    // S14: check D1 before instantiating AccountDO.
    const exists = await c.env.DB.prepare("SELECT 1 AS ok FROM accounts WHERE account_id = ?")
      .bind(req.statement.account_id)
      .first<{ ok: number }>();
    if (!exists) {
      // S4b: answer like a wrong identity signature on a real account. Do the same Ed25519
      // verification (against the request's device key; it cannot authorize anything) so the
      // reply is not a shortcut, then fail with the error `requireHybridStatement` gives.
      await verifyStatement(
        req.statement.device_pubkey,
        req.identity_signature,
        "device_enroll",
        req.statement,
      );
      fail("invalid_signature", "identity signature does not verify");
    }
    const res = await accountStub(c.env, req.statement.account_id).enrollDevice(
      req,
      observeNetwork(c.req.raw),
    );
    emitServerEvent(c, "device.added", req.statement.account_id);
    return c.json(res, 201);
  });

  /**
   * Registration (PLAN §6.7). `owner`/`invite`: the first account needs the setup code and
   * becomes admin; later accounts need an invite code. `open`: anyone (policy permitting).
   */
  app.post("/v1/accounts", async (c) => {
    const ip = clientIp(c);
    await rateLimit(c, "registration", ip ?? "unknown");
    const req = await parseJson(c, RegisterRequest);
    const now = c.var.deps.clock.now();
    const secret = requireSecret(c.env.TOKEN_SECRET);
    const checked = await checkChallenge(secret, req.challenge, now);
    await verifyRegistrationKeyBinding(req);
    // crypto-spec §9.2: the Liso ID is bound to both identity keys. Checking it here stops
    // anyone from claiming another person's Liso ID (for example before they move here).
    if ((await lisoIdFor(req.identity_pubkey, req.pq_identity_pubkey)) !== req.liso_id)
      fail("validation_failed", "liso_id does not match the identity keys");
    await requireHybridStatement({
      edPub: req.recovery_auth_pubkey,
      edSig: req.recovery_signature,
      pqPub: req.pq_recovery_auth_pubkey,
      pqSig: req.pq_recovery_signature,
      purpose: "register",
      statement: {
        challenge: req.challenge,
        account_id: req.account_id,
        liso_id: req.liso_id,
        identity_pubkey: req.identity_pubkey,
        recovery_auth_pubkey: req.recovery_auth_pubkey,
        pq_sharing_pubkey: req.pq_sharing_pubkey,
        pq_identity_pubkey: req.pq_identity_pubkey,
        pq_recovery_auth_pubkey: req.pq_recovery_auth_pubkey,
        key_binding_sig: req.key_binding_sig,
        pq_key_binding_sig: req.pq_key_binding_sig,
      },
      what: "recovery signature",
    });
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
        `INSERT INTO accounts (account_id, liso_id, recovery_auth_pubkey, identity_pubkey,
           pq_sharing_pubkey, key_binding_sig, pq_identity_pubkey, pq_recovery_auth_pubkey, pq_key_binding_sig,
           is_admin, created_at)
         VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`,
      ).bind(
        req.account_id,
        req.liso_id,
        req.recovery_auth_pubkey,
        req.identity_pubkey,
        req.pq_sharing_pubkey,
        req.key_binding_sig,
        req.pq_identity_pubkey,
        req.pq_recovery_auth_pubkey,
        req.pq_key_binding_sig,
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
      recovery_auth_pubkey: req.recovery_auth_pubkey,
      pq_sharing_pubkey: req.pq_sharing_pubkey,
      pq_identity_pubkey: req.pq_identity_pubkey,
      pq_recovery_auth_pubkey: req.pq_recovery_auth_pubkey,
      key_binding_sig: req.key_binding_sig,
      pq_key_binding_sig: req.pq_key_binding_sig,
      bundle: req.bundle,
      bundle_version: 1,
      is_admin: becomesAdmin,
      created_at: now,
    };
    try {
      const res = await accountStub(c.env, req.account_id).register(
        acc,
        req.device,
        checked,
        observeNetwork(c.req.raw),
      );
      emitServerEvent(c, "account.created", req.account_id);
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
