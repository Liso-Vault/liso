import { createExecutionContext } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { ChangesResponse, EmergencyGrant, EmergencyVaultListResponse } from "@liso/contracts";
import { describe, expect, it } from "vitest";
import { createSyncApp } from "../src/app.ts";
import {
  type EmergencyInviteContext,
  type PolicyDecision,
  UnrestrictedSelfHostPolicy,
} from "../src/hooks/policy.ts";
import {
  addDevice,
  BASE,
  b64,
  call,
  challenge,
  createVault,
  json,
  mutation,
  newAccount,
  pqSign,
  sign,
  type TestAccount,
} from "./helpers.ts";

const DAY = 86_400_000;
/** A §15.5-shaped v3 entry (4593 bytes); the server only checks the shape. */
const entry = (fill = 5) => b64(4593, fill);

async function inviteContact(grantor: TestAccount, grantee: TestAccount, waitDays = 7) {
  const r = await json<{ grant: EmergencyGrant }>(
    call("/v1/emergency/contacts", {
      token: grantor.device.token,
      body: { grantee_account_id: grantee.accountId, wait_days: waitDays },
    }),
    201,
  );
  return EmergencyGrant.parse(r.grant);
}

/** Grantor with one owned vault holding a record, contact confirmed with that vault's key. */
async function confirmedGrant(waitDays = 7) {
  const grantor = await newAccount();
  const grantee = await newAccount();
  const vaultId = await createVault(grantor, grantor.device.token, "personal");
  await json(
    call(`/v1/vaults/${vaultId}/mutations`, {
      token: grantor.device.token,
      body: { mutations: [mutation("item1", 0)] },
    }),
    200,
  );
  const g = await inviteContact(grantor, grantee, waitDays);
  await json(
    call(`/v1/emergency/granted/${g.grant_id}/accept`, { token: grantee.device.token, body: {} }),
    200,
  );
  const confirmed = await json<{ grant: EmergencyGrant }>(
    call(`/v1/emergency/contacts/${g.grant_id}/confirm`, {
      token: grantor.device.token,
      body: { keys: [{ vault_id: vaultId, epoch: 1, entry: entry() }] },
    }),
    200,
  );
  expect(confirmed.grant.status).toBe("confirmed");
  expect(confirmed.grant.keys).toEqual([{ vault_id: vaultId, epoch: 1 }]);
  return { grantor, grantee, vaultId, grantId: g.grant_id };
}

function vaults(acc: TestAccount, grantId: string) {
  return call(`/v1/emergency/granted/${grantId}/vaults`, { token: acc.device.token });
}

function changes(acc: TestAccount, grantId: string, vaultId: string) {
  return call(`/v1/emergency/granted/${grantId}/vaults/${vaultId}/changes?since=0`, {
    token: acc.device.token,
  });
}

async function code(res: Promise<Response>, status: number): Promise<string> {
  return (await json(res, status)).error.code;
}

describe("emergency access: lifecycle", () => {
  it("invite -> accept -> confirm -> request -> approve early -> read and export", async () => {
    const { grantor, grantee, vaultId, grantId } = await confirmedGrant();
    const requested = await json<{ grant: EmergencyGrant }>(
      call(`/v1/emergency/granted/${grantId}/request`, { token: grantee.device.token, body: {} }),
      200,
    );
    expect(requested.grant.status).toBe("recovery_requested");
    expect(requested.grant.release_at).toBe((requested.grant.requested_at as number) + 7 * DAY);
    expect(requested.grant.keys).toBeUndefined(); // the contact never sees key refs

    // The grantor sees the open request (in-app banner).
    const mine = await json<{ grants: EmergencyGrant[] }>(
      call("/v1/emergency/contacts", { token: grantor.device.token }),
      200,
    );
    expect(mine.grants.map((g) => g.status)).toEqual(["recovery_requested"]);

    expect(await code(vaults(grantee, grantId), 403)).toBe("forbidden");
    expect(await code(changes(grantee, grantId, vaultId), 403)).toBe("forbidden");

    const approved = await json<{ grant: EmergencyGrant }>(
      call(`/v1/emergency/contacts/${grantId}/approve`, { token: grantor.device.token, body: {} }),
      200,
    );
    expect(approved.grant.status).toBe("recovery_approved");
    expect(approved.grant.approved_at).not.toBeNull();

    const list = EmergencyVaultListResponse.parse(await json(vaults(grantee, grantId), 200));
    expect(list.grantor_account_id).toBe(grantor.accountId);
    expect(list.vaults).toEqual([
      { vault_id: vaultId, kind: "personal", sealed_vault_keys: { "1": entry() } },
    ]);
    const feed = ChangesResponse.parse(await json(changes(grantee, grantId, vaultId), 200));
    expect(feed.records.map((r) => r.record_id)).toEqual(["item1"]);

    // View only: the contact is still no member and cannot write or read through vault routes.
    expect(
      await code(
        call(`/v1/vaults/${vaultId}/mutations`, {
          token: grantee.device.token,
          body: { mutations: [mutation("item2", 0)] },
        }),
        403,
      ),
    ).toBe("forbidden");
    expect(await code(call(`/v1/vaults/${vaultId}`, { token: grantee.device.token }), 403)).toBe(
      "forbidden",
    );
  });

  it("opens on its own once the wait passes without a rejection (lazy timer)", async () => {
    const { grantee, grantId, vaultId } = await confirmedGrant(3);
    await json(
      call(`/v1/emergency/granted/${grantId}/request`, { token: grantee.device.token, body: {} }),
      200,
    );
    // Not yet: two days into a three-day wait.
    await env.DB.prepare("UPDATE emergency_grants SET requested_at = ? WHERE grant_id = ?")
      .bind(Date.now() - 2 * DAY, grantId)
      .run();
    expect(await code(vaults(grantee, grantId), 403)).toBe("forbidden");
    // Wait over.
    const requestedAt = Date.now() - 3 * DAY - 1000;
    await env.DB.prepare("UPDATE emergency_grants SET requested_at = ? WHERE grant_id = ?")
      .bind(requestedAt, grantId)
      .run();
    const list = await json<{ grants: EmergencyGrant[] }>(
      call("/v1/emergency/granted", { token: grantee.device.token }),
      200,
    );
    expect(list.grants[0]).toMatchObject({
      status: "recovery_approved",
      approved_at: requestedAt + 3 * DAY,
    });
    await json(vaults(grantee, grantId), 200);
    await json(changes(grantee, grantId, vaultId), 200);
  });

  it("reject closes the request (also after release) and revoke deletes keys", async () => {
    const { grantor, grantee, grantId, vaultId } = await confirmedGrant();
    await json(
      call(`/v1/emergency/granted/${grantId}/request`, { token: grantee.device.token, body: {} }),
      200,
    );
    const rejected = await json<{ grant: EmergencyGrant }>(
      call(`/v1/emergency/contacts/${grantId}/reject`, { token: grantor.device.token, body: {} }),
      200,
    );
    expect(rejected.grant).toMatchObject({
      status: "confirmed",
      requested_at: null,
      approved_at: null,
    });
    // A request whose wait passed can still be cut off by rejecting.
    await json(
      call(`/v1/emergency/granted/${grantId}/request`, { token: grantee.device.token, body: {} }),
      200,
    );
    await env.DB.prepare("UPDATE emergency_grants SET requested_at = ? WHERE grant_id = ?")
      .bind(Date.now() - 8 * DAY, grantId)
      .run();
    await json(vaults(grantee, grantId), 200);
    await json(
      call(`/v1/emergency/contacts/${grantId}/reject`, { token: grantor.device.token, body: {} }),
      200,
    );
    expect(await code(vaults(grantee, grantId), 403)).toBe("forbidden");
    expect(await code(changes(grantee, grantId, vaultId), 403)).toBe("forbidden");

    // Revoke after use.
    await json(
      call(`/v1/emergency/granted/${grantId}/request`, { token: grantee.device.token, body: {} }),
      200,
    );
    await json(
      call(`/v1/emergency/contacts/${grantId}/approve`, { token: grantor.device.token, body: {} }),
      200,
    );
    await json(
      call(`/v1/emergency/contacts/${grantId}`, { method: "DELETE", token: grantor.device.token }),
      200,
    );
    expect(await code(vaults(grantee, grantId), 404)).toBe("not_found");
    expect(await code(changes(grantee, grantId, vaultId), 404)).toBe("not_found");
    expect(
      await env.DB.prepare("SELECT COUNT(*) AS n FROM emergency_keys WHERE grant_id = ?")
        .bind(grantId)
        .first("n"),
    ).toBe(0);
  });

  it("enforces the state machine", async () => {
    const grantor = await newAccount();
    const grantee = await newAccount();
    await createVault(grantor, grantor.device.token, "personal");
    const g = await inviteContact(grantor, grantee);
    expect(g).toMatchObject({ status: "invited", wait_days: 7, access_type: "view" });
    // Not accepted yet: no confirm, no request.
    expect(
      await code(
        call(`/v1/emergency/contacts/${g.grant_id}/confirm`, {
          token: grantor.device.token,
          body: { keys: [] },
        }),
        409,
      ),
    ).toBe("conflict");
    expect(
      await code(
        call(`/v1/emergency/granted/${g.grant_id}/request`, {
          token: grantee.device.token,
          body: {},
        }),
        409,
      ),
    ).toBe("conflict");
    await json(
      call(`/v1/emergency/granted/${g.grant_id}/accept`, { token: grantee.device.token, body: {} }),
      200,
    );
    // Accepted but not confirmed: no request, no extra keys, nothing to approve.
    expect(
      await code(
        call(`/v1/emergency/granted/${g.grant_id}/request`, {
          token: grantee.device.token,
          body: {},
        }),
        409,
      ),
    ).toBe("conflict");
    expect(
      await code(
        call(`/v1/emergency/contacts/${g.grant_id}/keys`, {
          token: grantor.device.token,
          body: { keys: [] },
        }),
        409,
      ),
    ).toBe("conflict");
    expect(
      await code(
        call(`/v1/emergency/contacts/${g.grant_id}/approve`, {
          token: grantor.device.token,
          body: {},
        }),
        409,
      ),
    ).toBe("conflict");
    // Wait days can change at any time, within 1..30.
    const changed = await json<{ grant: EmergencyGrant }>(
      call(`/v1/emergency/contacts/${g.grant_id}/wait`, {
        token: grantor.device.token,
        body: { wait_days: 30 },
      }),
      200,
    );
    expect(changed.grant.wait_days).toBe(30);
    await json(
      call(`/v1/emergency/contacts/${g.grant_id}/wait`, {
        token: grantor.device.token,
        body: { wait_days: 31 },
      }),
      400,
    );
  });

  it("validates invites: self, unknown account, duplicates, wait range, five contacts", async () => {
    const grantor = await newAccount();
    const other = await newAccount();
    const body = (id: string, wait = 7) => ({ grantee_account_id: id, wait_days: wait });
    expect(
      await code(
        call("/v1/emergency/contacts", {
          token: grantor.device.token,
          body: body(grantor.accountId),
        }),
        400,
      ),
    ).toBe("validation_failed");
    expect(
      await code(
        call("/v1/emergency/contacts", {
          token: grantor.device.token,
          body: body(crypto.randomUUID()),
        }),
        404,
      ),
    ).toBe("not_found");
    await json(
      call("/v1/emergency/contacts", {
        token: grantor.device.token,
        body: body(other.accountId, 0),
      }),
      400,
    );
    await inviteContact(grantor, other);
    expect(
      await code(
        call("/v1/emergency/contacts", {
          token: grantor.device.token,
          body: body(other.accountId),
        }),
        409,
      ),
    ).toBe("conflict");
    for (let i = 0; i < 4; i++) await inviteContact(grantor, await newAccount());
    const sixth = await json(
      call("/v1/emergency/contacts", {
        token: grantor.device.token,
        body: body((await newAccount()).accountId),
      }),
      400,
    );
    expect(sixth.error.details).toMatchObject({ reason: "emergency_contact_limit", limit: 5 });
  });
});

describe("emergency access: authorization", () => {
  it("only the two parties see a grant, each from their own side", async () => {
    const { grantor, grantee, grantId, vaultId } = await confirmedGrant();
    const stranger = await newAccount();
    // Strangers learn nothing (404, not 403).
    for (const path of [
      `/v1/emergency/granted/${grantId}/vaults`,
      `/v1/emergency/granted/${grantId}/vaults/${vaultId}/changes`,
    ]) {
      expect(await code(call(path, { token: stranger.device.token }), 404)).toBe("not_found");
    }
    for (const [path, method] of [
      [`/v1/emergency/granted/${grantId}/accept`, "POST"],
      [`/v1/emergency/granted/${grantId}/request`, "POST"],
      [`/v1/emergency/granted/${grantId}`, "DELETE"],
      [`/v1/emergency/contacts/${grantId}/approve`, "POST"],
      [`/v1/emergency/contacts/${grantId}/reject`, "POST"],
      [`/v1/emergency/contacts/${grantId}`, "DELETE"],
    ] as const) {
      expect(
        await code(
          call(path, {
            method,
            token: stranger.device.token,
            ...(method === "POST" ? { body: {} } : {}),
          }),
          404,
        ),
      ).toBe("not_found");
    }
    // The contact cannot act as grantor (approve its own request) and vice versa.
    await json(
      call(`/v1/emergency/granted/${grantId}/request`, { token: grantee.device.token, body: {} }),
      200,
    );
    expect(
      await code(
        call(`/v1/emergency/contacts/${grantId}/approve`, {
          token: grantee.device.token,
          body: {},
        }),
        404,
      ),
    ).toBe("not_found");
    expect(
      await code(
        call(`/v1/emergency/contacts/${grantId}/keys`, {
          token: grantee.device.token,
          body: { keys: [] },
        }),
        404,
      ),
    ).toBe("not_found");
    expect(await code(vaults(grantor, grantId), 404)).toBe("not_found");
    // Lists are per side.
    const strangerLists = await Promise.all([
      json(call("/v1/emergency/contacts", { token: stranger.device.token }), 200),
      json(call("/v1/emergency/granted", { token: stranger.device.token }), 200),
    ]);
    expect(strangerLists.map((l) => l.grants.length)).toEqual([0, 0]);
    // Unauthenticated.
    expect((await call("/v1/emergency/contacts")).status).toBe(401);
  });

  it("keys only for vaults the grantor owns; feeds only for covered vaults", async () => {
    const { grantor, grantee, grantId, vaultId } = await confirmedGrant();
    const someoneElse = await newAccount();
    const foreignVault = await createVault(someoneElse);
    const uncovered = await createVault(grantor, grantor.device.token, "shared");
    expect(
      await code(
        call(`/v1/emergency/contacts/${grantId}/keys`, {
          token: grantor.device.token,
          body: { keys: [{ vault_id: foreignVault, epoch: 1, entry: entry() }] },
        }),
        403,
      ),
    ).toBe("forbidden");
    // Shape: v3 (4593 bytes) only; classical v1 (169B), v2 (1284B) and arbitrary lengths are refused.
    await json(
      call(`/v1/emergency/contacts/${grantId}/keys`, {
        token: grantor.device.token,
        body: { keys: [{ vault_id: vaultId, epoch: 2, entry: b64(4593, 8) }] },
      }),
      200,
    );
    for (const bytes of [105, 169, 1284, 4592, 4594]) {
      await json(
        call(`/v1/emergency/contacts/${grantId}/keys`, {
          token: grantor.device.token,
          body: { keys: [{ vault_id: vaultId, epoch: 4, entry: b64(bytes, 9) }] },
        }),
        400,
      );
    }
    await json(
      call(`/v1/emergency/granted/${grantId}/request`, { token: grantee.device.token, body: {} }),
      200,
    );
    await json(
      call(`/v1/emergency/contacts/${grantId}/approve`, { token: grantor.device.token, body: {} }),
      200,
    );
    expect(await code(changes(grantee, grantId, uncovered), 403)).toBe("forbidden");
    expect(await code(changes(grantee, grantId, foreignVault), 403)).toBe("forbidden");
    // A vault added later is covered once the grantor's client uploads its key.
    await json(
      call(`/v1/emergency/contacts/${grantId}/keys`, {
        token: grantor.device.token,
        body: { keys: [{ vault_id: uncovered, epoch: 1, entry: entry(6) }] },
      }),
      200,
    );
    await json(changes(grantee, grantId, uncovered), 200);
    const list = EmergencyVaultListResponse.parse(await json(vaults(grantee, grantId), 200));
    expect(list.vaults.map((v) => v.vault_id).sort()).toEqual([uncovered, vaultId].sort());

    // Deleting a vault drops its keys.
    await json(
      call(`/v1/vaults/${uncovered}`, { method: "DELETE", token: grantor.device.token }),
      200,
    );
    const after = EmergencyVaultListResponse.parse(await json(vaults(grantee, grantId), 200));
    expect(after.vaults.map((v) => v.vault_id)).toEqual([vaultId]);
  });

  it("a revoked device of either party is refused", async () => {
    const { grantor, grantee, grantId } = await confirmedGrant();
    const phone = await addDevice(grantee);
    await json(
      call(`/v1/devices/${phone.deviceId}/revoke`, { token: grantee.device.token, body: {} }),
      200,
    );
    expect(await code(call("/v1/emergency/granted", { token: phone.token }), 403)).toBe(
      "device_revoked",
    );
    const laptop = await addDevice(grantor);
    await json(
      call(`/v1/devices/${laptop.deviceId}/revoke`, { token: grantor.device.token, body: {} }),
      200,
    );
    expect(
      await code(
        call(`/v1/emergency/contacts/${grantId}/approve`, { token: laptop.token, body: {} }),
        403,
      ),
    ).toBe("device_revoked");
  });

  it("the contact can leave; account deletion removes every grant", async () => {
    const a = await confirmedGrant();
    await json(
      call(`/v1/emergency/granted/${a.grantId}`, {
        method: "DELETE",
        token: a.grantee.device.token,
      }),
      200,
    );
    const left = await json<{ grants: EmergencyGrant[] }>(
      call("/v1/emergency/contacts", { token: a.grantor.device.token }),
      200,
    );
    expect(left.grants).toEqual([]);

    const b = await confirmedGrant();
    const ch = await challenge();
    const delStmt = { challenge: ch, account_id: b.grantee.accountId };
    await json(
      call("/v1/account", {
        method: "DELETE",
        token: b.grantee.device.token,
        body: {
          challenge: ch,
          signature: await sign(b.grantee.identity, "account_delete", delStmt),
          pq_signature: pqSign(b.grantee.pqIdentity, "account_delete", delStmt),
        },
      }),
      200,
    );
    for (const table of ["emergency_grants", "emergency_keys"]) {
      expect(
        await env.DB.prepare(`SELECT COUNT(*) AS n FROM ${table} WHERE grant_id = ?`)
          .bind(b.grantId)
          .first("n"),
      ).toBe(0);
    }
  });
});

describe("canInviteEmergencyContact policy hook", () => {
  it("passes the contact count and returns the hook's denial", async () => {
    const grantor = await newAccount();
    const a = await newAccount();
    const b = await newAccount();
    const seen: EmergencyInviteContext[] = [];
    class OneContact extends UnrestrictedSelfHostPolicy {
      override async canInviteEmergencyContact(
        ctx: EmergencyInviteContext,
      ): Promise<PolicyDecision> {
        seen.push(ctx);
        return ctx.contacts < 1
          ? { allow: true }
          : {
              allow: false,
              code: "quota_exceeded",
              message: "premium",
              details: { reason: "needs_plan_emergency" },
            };
      }
    }
    const app = createSyncApp({ policy: new OneContact() });
    const post = (grantee: TestAccount) =>
      app.fetch(
        new Request(`${BASE}/v1/emergency/contacts`, {
          method: "POST",
          headers: {
            Authorization: `Bearer ${grantor.device.token}`,
            "Content-Type": "application/json",
          },
          body: JSON.stringify({ grantee_account_id: grantee.accountId, wait_days: 7 }),
        }),
        env,
        createExecutionContext(),
      );
    expect((await post(a)).status).toBe(201);
    const denied = await post(b);
    expect(denied.status).toBe(402);
    expect((await denied.json<any>()).error.details).toEqual({ reason: "needs_plan_emergency" });
    expect(seen).toEqual([
      { accountId: grantor.accountId, granteeAccountId: a.accountId, contacts: 0 },
      { accountId: grantor.accountId, granteeAccountId: b.accountId, contacts: 1 },
    ]);
  });
});
