import { env } from "cloudflare:workers";
import { WS_CLOSE } from "@liso/contracts";
import { describe, expect, it } from "vitest";
import { fileObjectKey } from "../src/hooks/blobstore.ts";
import { UnrestrictedSelfHostPolicy } from "../src/hooks/policy.ts";
import { deleteAccountCascade } from "../src/lib/account-deletion.ts";
import {
  accountSocket,
  call,
  challenge,
  createVault,
  invite,
  json,
  mutation,
  newAccount,
  pqSign,
  sign,
  type TestAccount,
  withTimeout,
} from "./helpers.ts";
import { durableRowCount, seedLegacyAccount } from "./legacy-seed.ts";

async function deleteBody(acc: TestAccount, extra: Record<string, unknown> = {}) {
  const ch = await challenge();
  const stmt = { challenge: ch, account_id: acc.accountId };
  return {
    challenge: ch,
    signature: await sign(acc.identity, "account_delete", stmt),
    pq_signature: pqSign(acc.pqIdentity, "account_delete", stmt),
    ...extra,
  };
}

describe("account deletion (PLAN §5.2)", () => {
  it("requires an identity signature", async () => {
    const acc = await newAccount();
    const ch = await challenge();
    const stmt = { challenge: ch, account_id: acc.accountId };
    const bad = {
      challenge: ch,
      signature: await sign(acc.device.key, "account_delete", stmt),
      pq_signature: pqSign(acc.pqIdentity, "account_delete", stmt),
    };
    expect(
      (
        await json(
          call("/v1/account", { method: "DELETE", token: acc.device.token, body: bad }),
          401,
        )
      ).error.code,
    ).toBe("invalid_signature");
  });

  it("refuses while owning shared vaults with members, then deletes owned vaults and leaves others", async () => {
    const alice = await newAccount();
    const bob = await newAccount();
    const shared = await createVault(alice);
    const personal = await createVault(alice, alice.device.token, "personal");
    const bobs = await createVault(bob);
    await json(invite(alice, shared, bob), 201);
    await json(
      call(`/v1/vaults/${shared}/invites/accept`, { token: bob.device.token, body: {} }),
      200,
    );
    await json(invite(bob, bobs, alice), 201);
    await json(
      call(`/v1/vaults/${bobs}/invites/accept`, { token: alice.device.token, body: {} }),
      200,
    );
    await json(
      call(`/v1/vaults/${personal}/mutations`, {
        token: alice.device.token,
        body: { mutations: [mutation("p", 0)] },
      }),
      200,
    );

    const blocked = await json(
      call("/v1/account", {
        method: "DELETE",
        token: alice.device.token,
        body: await deleteBody(alice),
      }),
      409,
    );
    expect(blocked.error.code).toBe("owner_transfer_required");
    expect(blocked.error.details.vaults).toEqual([shared]);

    const sock = await accountSocket(alice);
    const bobSock = await accountSocket(bob);
    const res = await json(
      call("/v1/account", {
        method: "DELETE",
        token: alice.device.token,
        body: await deleteBody(alice, { delete_owned_shared_vaults: true }),
      }),
      200,
    );
    expect(res.vaults_deleted.sort()).toEqual([shared, personal].sort());
    expect(res.vaults_left).toEqual([bobs]);
    expect((await withTimeout(sock.closed)).code).toBe(WS_CLOSE.accountDeleted);
    expect(
      await bobSock.next(
        (m) => m.type === "membership_changed" && m.vault_id === shared && m.change === "deleted",
      ),
    ).toBeTruthy();

    // gone everywhere
    expect((await json(call("/v1/account", { token: alice.device.token }), 404)).error.code).toBe(
      "not_found",
    );
    expect(
      await env.DB.prepare("SELECT 1 FROM accounts WHERE account_id = ?")
        .bind(alice.accountId)
        .first(),
    ).toBeNull();
    expect(
      await env.DB.prepare("SELECT 1 FROM vault_index WHERE vault_id IN (?, ?)")
        .bind(shared, personal)
        .first(),
    ).toBeNull();
    expect(
      (await json(call(`/v1/vaults/${shared}`, { token: bob.device.token }), 404)).error.code,
    ).toBe("not_found");
    const members = await json(
      call(`/v1/vaults/${bobs}/members`, { token: bob.device.token }),
      200,
    );
    expect(members.members.find((m: any) => m.account_id === alice.accountId).status).toBe("left");
    expect(
      (await json(call("/v1/vaults", { token: bob.device.token }), 200)).vaults.map(
        (v: any) => v.vault_id,
      ),
    ).toEqual([bobs]);
    bobSock.ws.close(1000);
  });

  it("unlinks the spent registration invite and calls the policy's accountDeleted hook", async () => {
    const acc = await newAccount();
    const { createExecutionContext } = await import("cloudflare:test");
    const { createSyncApp } = await import("../src/app.ts");
    const { UnrestrictedSelfHostPolicy } = await import("../src/hooks/policy.ts");
    const { BASE } = await import("./helpers.ts");
    const deleted: string[] = [];
    class Hooked extends UnrestrictedSelfHostPolicy {
      async accountDeleted(accountId: string) {
        deleted.push(accountId);
      }
    }
    const res = await createSyncApp({ policy: new Hooked() }).fetch(
      new Request(`${BASE}/v1/account`, {
        method: "DELETE",
        headers: {
          Authorization: `Bearer ${acc.device.token}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify(await deleteBody(acc)),
      }),
      env,
      createExecutionContext(),
    );
    expect(res.status).toBe(200);
    expect(deleted).toEqual([acc.accountId]);
    expect(
      await env.DB.prepare("SELECT 1 FROM registration_invites WHERE used_by = ?")
        .bind(acc.accountId)
        .first(),
    ).toBeNull();
  });

  it("declines pending invites and sweeps R2 objects left under owned vaults", async () => {
    const alice = await newAccount();
    const bob = await newAccount();
    const bobs = await createVault(bob);
    await json(invite(bob, bobs, alice), 201);
    const personal = await createVault(alice, alice.device.token, "personal");
    const stray = fileObjectKey(personal, crypto.randomUUID());
    await env.FILES?.put(stray, new Uint8Array(4));

    const res = await json(
      call("/v1/account", {
        method: "DELETE",
        token: alice.device.token,
        body: await deleteBody(alice),
      }),
      200,
    );
    expect(res).toEqual({ deleted: true, vaults_deleted: [personal], vaults_left: [] });
    expect(await env.FILES?.head(stray)).toBeNull();
    const members = await json(
      call(`/v1/vaults/${bobs}/members`, { token: bob.device.token }),
      200,
    );
    expect(members.members.find((m: any) => m.account_id === alice.accountId).status).toBe(
      "declined",
    );
  });
});

describe("operator account deletion (deleteAccountCascade)", () => {
  const policy = new UnrestrictedSelfHostPolicy();

  it("deletes an account whose Durable Objects hold 2.0 (pre-PQ) rows and no D1 accounts row", async () => {
    const seed = await seedLegacyAccount();
    const r = await deleteAccountCascade(env, policy, seed.accountId, {
      force: true,
      operator: true,
    });
    expect(r).toEqual({
      vaults_deleted: [seed.vaultId],
      vaults_left: [],
      files_deleted: 2, // the listed file and the orphan object
      invites_declined: 0,
      d1_account: false,
      durable_account: true,
    });
    expect(await durableRowCount("ACCOUNT", seed.accountId)).toBe(0);
    expect(await durableRowCount("VAULT", seed.vaultId)).toBe(0);
    expect(await env.FILES?.head(fileObjectKey(seed.vaultId, seed.fileId))).toBeNull();
    expect(await env.FILES?.head(seed.orphanKey)).toBeNull();
    for (const sql of [
      "SELECT 1 FROM vault_index WHERE owner_account_id = ?1",
      "SELECT 1 FROM vault_members_index WHERE account_id = ?1",
      "SELECT 1 FROM usage_rollups WHERE account_id = ?1",
    ])
      expect(await env.DB.prepare(sql).bind(seed.accountId).first()).toBeNull();
  });

  it("handles D1-only data, including an indexed vault with no Durable Object storage", async () => {
    const accountId = crypto.randomUUID();
    const vaultId = crypto.randomUUID();
    const stray = fileObjectKey(vaultId, crypto.randomUUID());
    await env.FILES?.put(stray, new Uint8Array(2));
    await env.DB.batch([
      env.DB.prepare(
        `INSERT INTO accounts (account_id, liso_id, recovery_auth_pubkey, identity_pubkey, pq_sharing_pubkey,
           pq_identity_pubkey, pq_recovery_auth_pubkey, key_binding_sig, pq_key_binding_sig, is_admin, created_at)
         VALUES (?1, ?1, ?1, 'x', 'x', 'x', ?1, 'x', 'x', 0, 1)`,
      ).bind(accountId),
      env.DB.prepare(
        "INSERT INTO vault_index (vault_id, owner_account_id, kind, created_at) VALUES (?, ?, 'personal', 1)",
      ).bind(vaultId, accountId),
    ]);
    const r = await deleteAccountCascade(env, policy, accountId, { force: true, operator: true });
    expect(r).toMatchObject({
      vaults_deleted: [vaultId],
      files_deleted: 1,
      d1_account: true,
      durable_account: false,
    });
    expect(
      await env.DB.prepare("SELECT 1 FROM accounts WHERE account_id = ?").bind(accountId).first(),
    ).toBeNull();
    expect(
      await env.DB.prepare("SELECT 1 FROM vault_index WHERE vault_id = ?").bind(vaultId).first(),
    ).toBeNull();
    expect(await env.FILES?.head(stray)).toBeNull();
  });

  it("keeps a vault whose D1 owner row is stale (the VaultDO names another owner)", async () => {
    const bob = await newAccount();
    const bobs = await createVault(bob);
    const ghost = crypto.randomUUID();
    await env.DB.prepare("UPDATE vault_index SET owner_account_id = ? WHERE vault_id = ?")
      .bind(ghost, bobs)
      .run();
    const r = await deleteAccountCascade(env, policy, ghost, { force: true, operator: true });
    expect(r.vaults_deleted).toEqual([]);
    expect(await json(call(`/v1/vaults/${bobs}`, { token: bob.device.token }), 200)).toMatchObject({
      vault_id: bobs,
    });
  });
});
