import { ENDPOINTS } from "@liso/contracts";
import { ready } from "@liso/crypto-ts";
import { beforeAll, describe, expect, it } from "vitest";
import {
  ApiClient,
  b64,
  batchEmergencyKeys,
  EMERGENCY_KEYS_PER_REQUEST,
  generateDeviceKeyPair,
  uploadEmergencyKeys,
} from "../src/index.js";

beforeAll(async () => {
  await ready();
});

const ACC = "0193a5c0-0000-7abc-8def-000000000aaa";
const ACC2 = "0193a5c0-0000-7abc-8def-000000000bbb";
const DEV = "0193a5c0-0000-7abc-8def-000000000ddd";
const GRANT = "0193a5c0-0000-7abc-8def-000000000eee";
const VAULT = "0193a5c0-0000-7abc-8def-000000000fff";

const grant = {
  grant_id: GRANT,
  grantor_account_id: ACC,
  grantee_account_id: ACC2,
  status: "confirmed",
  access_type: "view",
  wait_days: 7,
  created_at: 1,
  updated_at: 2,
  requested_at: null,
  release_at: null,
  approved_at: null,
};

function jsonRes(body: unknown) {
  return new Response(JSON.stringify(body), {
    status: 200,
    headers: { "Content-Type": "application/json" },
  });
}

describe("ApiClient emergency access", () => {
  it("calls every emergency endpoint of the contracts with the right method and path", async () => {
    const seen: string[] = [];
    const bodies: Record<string, unknown> = {};
    const fetch = async (url: string, init?: RequestInit) => {
      const u = new URL(url);
      if (u.pathname === "/v1/auth/challenge")
        return jsonRes({ challenge: b64(new Uint8Array(64).fill(3)), expires_at: 9e15 });
      if (u.pathname === "/v1/auth/session")
        return jsonRes({
          access_token: "t".repeat(20),
          token_type: "Bearer",
          expires_at: 9e15,
          account_id: ACC,
          device_id: DEV,
        });
      const key = `${init?.method} ${u.pathname}`;
      seen.push(key);
      if (init?.body) bodies[key] = JSON.parse(String(init.body));
      if (init?.method === "DELETE") return jsonRes({ ok: true });
      if (u.pathname.endsWith("/changes")) {
        expect(u.searchParams.get("since")).toBe("4");
        return jsonRes({
          vault_id: VAULT,
          records: [],
          next_since: 4,
          has_more: false,
          current_seq: 4,
          current_epoch: 1,
        });
      }
      if (u.pathname.endsWith("/vaults"))
        return jsonRes({ grant_id: GRANT, grantor_account_id: ACC, vaults: [] });
      if (init?.method === "GET") return jsonRes({ grants: [grant] });
      return jsonRes({ grant });
    };
    const api = new ApiClient({ serverUrl: "https://sync.test", fetch });
    const kp = generateDeviceKeyPair();
    api.setCredential({
      accountId: ACC,
      deviceId: DEV,
      deviceSecretKey: kp.secretKey,
      pqDeviceSecretKey: kp.pqSecretKey,
    });
    const keys = { keys: [{ vault_id: VAULT, epoch: 1, entry: "A".repeat(6124) }] };
    await api.emergencyContacts();
    await api.emergencyInvite({ grantee_account_id: ACC2, wait_days: 7 });
    await api.emergencyConfirm(GRANT, keys);
    await api.emergencyKeys(GRANT, keys);
    await api.emergencyWait(GRANT, { wait_days: 3 });
    await api.emergencyApprove(GRANT);
    await api.emergencyReject(GRANT);
    await api.emergencyRevoke(GRANT);
    await api.emergencyGranted();
    await api.emergencyAccept(GRANT);
    await api.emergencyRequest(GRANT);
    await api.emergencyLeave(GRANT);
    await api.emergencyVaults(GRANT);
    await api.emergencyChanges(GRANT, VAULT, 4);

    const expected = ENDPOINTS.filter((e) => e.name.startsWith("emergency")).map(
      (e) => `${e.method} ${e.path.replace(":grant_id", GRANT).replace(":vault_id", VAULT)}`,
    );
    expect(seen.sort()).toEqual([...expected].sort());
    expect(bodies[`POST /v1/emergency/contacts/${GRANT}/confirm`]).toEqual(keys);
    expect(bodies["POST /v1/emergency/contacts"]).toEqual({
      grantee_account_id: ACC2,
      wait_days: 7,
    });
  });

  it("batches emergency key uploads at keysPerRequest = 100", async () => {
    expect(EMERGENCY_KEYS_PER_REQUEST).toBe(100);
    const entries = Array.from({ length: 250 }, (_, i) => ({
      vault_id: VAULT,
      epoch: i + 1,
      entry: "A".repeat(6124),
    }));
    expect(batchEmergencyKeys(entries).map((b) => b.length)).toEqual([100, 100, 50]);

    const calls: { path: string; count: number }[] = [];
    const fetch = async (url: string, init?: RequestInit) => {
      const u = new URL(url);
      if (u.pathname === "/v1/auth/challenge")
        return jsonRes({ challenge: b64(new Uint8Array(64).fill(3)), expires_at: 9e15 });
      if (u.pathname === "/v1/auth/session")
        return jsonRes({
          access_token: "t".repeat(20),
          token_type: "Bearer",
          expires_at: 9e15,
          account_id: ACC,
          device_id: DEV,
        });
      const body = JSON.parse(String(init?.body)) as { keys: unknown[] };
      calls.push({ path: u.pathname, count: body.keys.length });
      return jsonRes({ grant });
    };
    const api = new ApiClient({ serverUrl: "https://sync.test", fetch });
    const kp = generateDeviceKeyPair();
    api.setCredential({
      accountId: ACC,
      deviceId: DEV,
      deviceSecretKey: kp.secretKey,
      pqDeviceSecretKey: kp.pqSecretKey,
    });
    await uploadEmergencyKeys(api, GRANT, entries, { confirm: true });
    expect(calls).toEqual([
      { path: `/v1/emergency/contacts/${GRANT}/confirm`, count: 100 },
      { path: `/v1/emergency/contacts/${GRANT}/keys`, count: 100 },
      { path: `/v1/emergency/contacts/${GRANT}/keys`, count: 50 },
    ]);
  });
});
