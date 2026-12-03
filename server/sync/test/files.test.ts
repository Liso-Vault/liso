import { createExecutionContext, runDurableObjectAlarm, runInDurableObject } from "cloudflare:test";
import { env } from "cloudflare:workers";
import { LIMITS } from "@liso/contracts";
import { describe, expect, it } from "vitest";
import { createSyncApp } from "../src/app.ts";
import type { VaultDO } from "../src/durable/vault.ts";
import { fileObjectKey } from "../src/hooks/blobstore.ts";
import { BASE, call, createVault, json, mutation, newAccount } from "./helpers.ts";

function bytes(n: number, seed: number): Uint8Array {
  const b = new Uint8Array(n);
  for (let i = 0; i < n; i++) b[i] = (i * 7 + seed) & 0xff;
  return b;
}

describe("files via R2 multipart (PLAN §6.6)", () => {
  it("uploads 8 MiB parts, completes, downloads ranges, commits via a manifest mutation", async () => {
    const acc = await newAccount();
    const t = acc.device.token;
    const vaultId = await createVault(acc);
    const fileId = crypto.randomUUID();
    const size = LIMITS.filePartBytes + 1000;
    const created = await json(
      call(`/v1/vaults/${vaultId}/files`, { token: t, body: { file_id: fileId, size } }),
      201,
    );
    expect(created.file).toMatchObject({
      status: "pending",
      uploaded: false,
      part_count: 2,
      part_size: LIMITS.filePartBytes,
    });

    const p1 = bytes(LIMITS.filePartBytes, 1);
    const p2 = bytes(1000, 2);
    // wrong size for a non-final part is refused
    const short = await call(`/v1/vaults/${vaultId}/files/${fileId}/parts/1`, {
      method: "PUT",
      token: t,
      raw: p2,
      headers: { "Content-Type": "application/octet-stream" },
    });
    expect(short.status).toBe(400);
    // completing early is refused
    expect(
      (
        await json(
          call(`/v1/vaults/${vaultId}/files/${fileId}/complete`, { token: t, body: {} }),
          409,
        )
      ).error.code,
    ).toBe("upload_incomplete");

    await json(
      call(`/v1/vaults/${vaultId}/files/${fileId}/parts/2`, { method: "PUT", token: t, raw: p2 }),
      200,
    );
    await json(
      call(`/v1/vaults/${vaultId}/files/${fileId}/parts/1`, { method: "PUT", token: t, raw: p1 }),
      200,
    );
    // download before completion is refused
    expect((await call(`/v1/vaults/${vaultId}/files/${fileId}`, { token: t })).status).toBe(409);
    const done = await json(
      call(`/v1/vaults/${vaultId}/files/${fileId}/complete`, { token: t, body: {} }),
      200,
    );
    expect(done.file).toMatchObject({ uploaded: true, status: "pending", parts_received: 2 });

    const full = await call(`/v1/vaults/${vaultId}/files/${fileId}`, { token: t });
    expect(full.status).toBe(200);
    const all = new Uint8Array(await full.arrayBuffer());
    expect(all.length).toBe(size);
    expect(all.slice(LIMITS.filePartBytes)).toEqual(p2);

    const ranged = await call(`/v1/vaults/${vaultId}/files/${fileId}`, {
      token: t,
      headers: { Range: `bytes=${LIMITS.filePartBytes - 10}-${LIMITS.filePartBytes + 9}` },
    });
    expect(ranged.status).toBe(206);
    expect(ranged.headers.get("Content-Range")).toBe(
      `bytes ${LIMITS.filePartBytes - 10}-${LIMITS.filePartBytes + 9}/${size}`,
    );
    const slice = new Uint8Array(await ranged.arrayBuffer());
    expect(slice).toEqual(new Uint8Array([...p1.slice(-10), ...p2.slice(0, 10)]));
    const suffix = await call(`/v1/vaults/${vaultId}/files/${fileId}`, {
      token: t,
      headers: { Range: "bytes=-5" },
    });
    expect(new Uint8Array(await suffix.arrayBuffer())).toEqual(p2.slice(-5));

    // a manifest record commits the file
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: t,
        body: { mutations: [mutation("manifest", 0, { fileIds: [fileId] })] },
      }),
      200,
    );
    const info = await json(call(`/v1/vaults/${vaultId}/files/${fileId}/info`, { token: t }), 200);
    expect(info.file.status).toBe("committed");
    expect(info.file.committed_at).toBeTypeOf("number");

    // a manifest naming an unfinished upload is rejected
    const pendingId = crypto.randomUUID();
    await json(
      call(`/v1/vaults/${vaultId}/files`, { token: t, body: { file_id: pendingId, size: 10 } }),
      201,
    );
    const rej = await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: t,
        body: { mutations: [mutation("m2", 0, { fileIds: [pendingId] })] },
      }),
      409,
    );
    expect(rej.results[0].error).toBe("upload_incomplete");

    await json(call(`/v1/vaults/${vaultId}/files/${fileId}`, { method: "DELETE", token: t }), 200);
    expect(await env.FILES!.head(fileObjectKey(vaultId, fileId))).toBeNull();
  });

  it("deletes stale pending uploads from the alarm, keeps committed ones", async () => {
    const acc = await newAccount();
    const t = acc.device.token;
    const vaultId = await createVault(acc);
    const stale = crypto.randomUUID();
    const kept = crypto.randomUUID();
    for (const id of [stale, kept]) {
      await json(
        call(`/v1/vaults/${vaultId}/files`, { token: t, body: { file_id: id, size: 4 } }),
        201,
      );
      await json(
        call(`/v1/vaults/${vaultId}/files/${id}/parts/1`, {
          method: "PUT",
          token: t,
          raw: new Uint8Array([1, 2, 3, 4]),
        }),
        200,
      );
      await json(call(`/v1/vaults/${vaultId}/files/${id}/complete`, { token: t, body: {} }), 200);
    }
    await json(
      call(`/v1/vaults/${vaultId}/mutations`, {
        token: t,
        body: { mutations: [mutation("keep", 0, { fileIds: [kept] })] },
      }),
      200,
    );
    const stub = env.VAULT.get(env.VAULT.idFromName(vaultId));
    await runInDurableObject(stub, (_i: VaultDO, state) => {
      state.storage.sql.exec("UPDATE files SET created_at = ?", Date.now() - 2 * 86_400_000);
    });
    await runDurableObjectAlarm(stub);
    expect(
      (await json(call(`/v1/vaults/${vaultId}/files/${stale}/info`, { token: t }), 404)).error.code,
    ).toBe("not_found");
    expect(await env.FILES!.head(fileObjectKey(vaultId, stale))).toBeNull();
    expect(
      (await json(call(`/v1/vaults/${vaultId}/files/${kept}/info`, { token: t }), 200)).file.status,
    ).toBe("committed");
    expect(await env.FILES!.head(fileObjectKey(vaultId, kept))).not.toBeNull();
  });

  it("vault deletion removes its R2 objects", async () => {
    const acc = await newAccount();
    const t = acc.device.token;
    const vaultId = await createVault(acc);
    const id = crypto.randomUUID();
    await json(
      call(`/v1/vaults/${vaultId}/files`, { token: t, body: { file_id: id, size: 3 } }),
      201,
    );
    await json(
      call(`/v1/vaults/${vaultId}/files/${id}/parts/1`, {
        method: "PUT",
        token: t,
        raw: new Uint8Array([9, 9, 9]),
      }),
      200,
    );
    await json(call(`/v1/vaults/${vaultId}/files/${id}/complete`, { token: t, body: {} }), 200);
    await json(call(`/v1/vaults/${vaultId}`, { method: "DELETE", token: t }), 200);
    expect(await env.FILES!.head(fileObjectKey(vaultId, id))).toBeNull();
  });

  it("answers files_disabled without an R2 binding", async () => {
    const acc = await newAccount();
    const vaultId = await createVault(acc);
    const res = await createSyncApp().fetch(
      new Request(`${BASE}/v1/vaults/${vaultId}/files`, {
        method: "POST",
        headers: {
          Authorization: `Bearer ${acc.device.token}`,
          "Content-Type": "application/json",
        },
        body: JSON.stringify({ file_id: crypto.randomUUID(), size: 10 }),
      }),
      { ...env, FILES: undefined },
      createExecutionContext(),
    );
    expect(res.status).toBe(501);
    expect((await res.json<any>()).error.code).toBe("files_disabled");
  });

  it("authorizes before the storage policy charges the owner (S6q)", async () => {
    const owner = await newAccount();
    const stranger = await newAccount();
    const vaultId = await createVault(owner);
    const charged: { accountId: string; bytes: number }[] = [];
    const { UnrestrictedSelfHostPolicy } = await import("../src/hooks/policy.ts");
    class Recording extends UnrestrictedSelfHostPolicy {
      override async checkStorage(...args: unknown[]) {
        charged.push({ accountId: args[0] as string, bytes: args[2] as number });
        return { allow: true as const };
      }
    }
    const app = createSyncApp({ policy: new Recording() });
    const post = (path: string, token: string, body: unknown) =>
      app.fetch(
        new Request(`${BASE}${path}`, {
          method: "POST",
          headers: { Authorization: `Bearer ${token}`, "Content-Type": "application/json" },
          body: JSON.stringify(body),
        }),
        env,
        createExecutionContext(),
      );
    const fileId = crypto.randomUUID();
    const denied = await post(`/v1/vaults/${vaultId}/files`, stranger.device.token, {
      file_id: fileId,
      size: 1_000_000_000,
    });
    expect(denied.status).toBe(403);
    const mut = await post(`/v1/vaults/${vaultId}/mutations`, stranger.device.token, {
      mutations: [mutation("x", 0)],
    });
    expect(mut.status).toBe(403);
    expect(charged).toEqual([]);

    // A member is charged once; an idempotent retry of the same file is not charged again.
    expect(
      (await post(`/v1/vaults/${vaultId}/files`, owner.device.token, { file_id: fileId, size: 10 }))
        .status,
    ).toBe(201);
    expect(
      (await post(`/v1/vaults/${vaultId}/files`, owner.device.token, { file_id: fileId, size: 10 }))
        .status,
    ).toBe(201);
    expect(charged).toEqual([{ accountId: owner.accountId, bytes: 10 }]);
  });
});
