import { env } from "cloudflare:workers";
import { WS_CLOSE } from "@liso/contracts";
import { describe, expect, it } from "vitest";
import {
  accountSocket,
  call,
  challenge,
  createVault,
  invite,
  json,
  mutation,
  newAccount,
  sign,
  type TestAccount,
  withTimeout,
} from "./helpers.ts";

async function deleteBody(acc: TestAccount, extra: Record<string, unknown> = {}) {
  const ch = await challenge();
  return {
    challenge: ch,
    signature: await sign(acc.identity, "account_delete", {
      challenge: ch,
      account_id: acc.accountId,
    }),
    ...extra,
  };
}

describe("account deletion (PLAN §5.2)", () => {
  it("requires an identity signature", async () => {
    const acc = await newAccount();
    const ch = await challenge();
    const bad = {
      challenge: ch,
      signature: await sign(acc.device.key, "account_delete", {
        challenge: ch,
        account_id: acc.accountId,
      }),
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
});
